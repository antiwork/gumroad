# frozen_string_literal: true

require "spec_helper"

describe SendRelaunchWaveJob do
  let(:seller) { create(:named_user) }
  let(:post) { create(:audience_post, :published, seller:, relaunch_send: true) }
  let(:blast) { create(:blast, :just_requested, post:) }
  let(:gate) { RelaunchBlastGate.find_by!(post_email_blast: blast) }

  before do
    PostResendApi.mails.clear
    PostSendgridApi.mails.clear
    stub_const("RelaunchBlastGate::MIN_STAGED_AUDIENCE", 20)
  end

  def start_wave
    SendPostBlastEmailsJob.new.perform(blast.id)
  end

  def resend_event(type, email, mail, with_headers: true)
    HandleResendEventJob.new.perform(
      "type" => "email.#{type}",
      "data" => { "to" => [email], "created_at" => Time.current.iso8601,
                  "tags" => mail.fetch(:tags).to_h { |tag| [tag.fetch(:name), tag.fetch(:value)] },
                  "headers" => with_headers ? mail.fetch(:headers).map { |name, value| { "name" => name, "value" => value } } : nil }
    )
  end

  def evaluate_wave
    travel_to(gate.reload.check_at + 1.second) { RelaunchBlastGateJob.new.perform(gate.id) }
  end

  it "stops after every follower in the first wave bounces" do
    create_list(:active_follower, 20, user: seller)
    start_wave
    described_class.drain
    expect(PostResendApi.mails.size).to eq(3)
    PostResendApi.mails.each { |email, mail| resend_event("bounced", email, mail) }
    expect(gate.report.to_h).to eq(audience_size: 20, planned: 3, accepted: 3, delivered: 0, bounced: 3, failed: 0, complained: 0)

    evaluate_wave
    start_wave

    expect(blast.reload.delivery_status).to eq("paused")
    expect(PostResendApi.mails.size).to eq(3)
  end

  it "retries the first wave after a rendering error or a provider rejection" do
    create_list(:active_follower, 20, user: seller)
    start_wave
    allow_any_instance_of(PostResendApi).to receive(:fetch_rendered_template).and_raise("Cannot render this post")
    expect { described_class.new.perform(gate.id, 0) }.to raise_error("Cannot render this post")
    expect(gate.recipients.where(handoff_pending: true)).to be_empty
    allow_any_instance_of(PostResendApi).to receive(:fetch_rendered_template).and_call_original
    allow(Rails.env).to receive(:test?).and_return(false)
    allow(GlobalConfig).to receive(:get).and_call_original
    allow(GlobalConfig).to receive(:get).with("RESEND_CREATORS_API_KEY").and_return("test-key")
    allow(Resend::Batch).to receive(:send).and_raise(Resend::Error::InvalidRequestError, "request rejected")
    expect { described_class.new.perform(gate.id, 0) }.to raise_error(Resend::Error::InvalidRequestError)
    expect(gate.recipients.where(handoff_pending: true)).to be_empty
    allow(Rails.env).to receive(:test?).and_call_original
    described_class.new.perform(gate.id, 0)
    expect(gate.reload).to be_awaiting
    expect(gate.report.accepted).to eq(3)
  end

  it "counts terminal provider failures without converting them to bounces" do
    create_list(:active_follower, 20, user: seller)
    start_wave
    described_class.drain
    PostResendApi.mails.each_with_index do |(email, mail), index|
      resend_event(%w[failed suppressed delivered].fetch(index), email, mail, with_headers: false)
    end
    expect(gate.report).to have_attributes(failed: 2, bounced: 0, delivered: 1, decision: :stop)
  end

  it "keeps the quota slot and avoids a second handoff after an uncertain provider acceptance" do
    create_list(:active_follower, 20, user: seller)
    start_wave
    allow_any_instance_of(PostResendApi).to receive(:create_email_info_records).and_raise(IOError, "post-accept write failed")
    expect { described_class.new.perform(gate.id, 0) }.to raise_error(IOError)
    expect(gate.recipients.where(handoff_pending: true, processed: false).count).to eq(3)
    expect(blast.reload.first_email_delivered_at).to be_nil
    expect(PostResendApi).not_to receive(:process)
    described_class.new.perform(gate.id, 0)
    expect(gate.reload).to be_sending
    expect(SellerLargeBlastQuota).not_to receive(:release)
    PostEmailBlast.stop_for_removed_post(blast.id)
    expect(gate.reload).to be_stopped
  end

  it "holds when most first-wave recipients leave before the handoff" do
    create_list(:active_follower, 20, user: seller)
    start_wave
    first_wave = AudienceMember.where(id: gate.recipients.select(:audience_member_id))
    Follower.where(email: first_wave.order(:id).limit(2).pluck(:email), followed_id: seller.id).each(&:mark_deleted!)
    described_class.drain
    expect(PostResendApi.mails.size).to eq(1)
    PostResendApi.mails.each { |email, mail| resend_event("delivered", email, mail) }
    evaluate_wave
    expect(gate.reload).to be_held
    expect(gate.report).to have_attributes(planned: 3, accepted: 1, delivered: 1)
    expect(SendPostBlastEmailsJob.jobs).to be_empty
  end

  it "releases with confirmed results when a single first-wave recipient leaves" do
    create_list(:active_follower, 20, user: seller)
    start_wave
    email = AudienceMember.where(id: gate.recipients.select(:audience_member_id)).first.email
    Follower.find_by!(followed_id: seller.id, email:).mark_deleted!
    described_class.drain
    expect(PostResendApi.mails.size).to eq(2)
    PostResendApi.mails.each { |address, mail| resend_event("delivered", address, mail) }
    evaluate_wave
    expect(gate.reload).to be_released
  end

  it "keeps the hold after an unsubscribe and ignores first-wave jobs after release" do
    followers = create_list(:active_follower, 20, user: seller)
    start_wave
    described_class.drain
    followers.find { |follower| !PostResendApi.mails.key?(follower.email) }.mark_deleted!
    start_wave
    expect(PostResendApi.mails.size).to eq(3)

    PostResendApi.mails.each { |email, mail| resend_event("delivered", email, mail) }
    expect(gate.report.delivered).to eq(3)
    expect(blast.reload.delivery_status).to eq("awaiting_release")
    evaluate_wave
    described_class.new.perform(gate.id, 0)
    expect(blast.reload.completed_at).to be_nil
    start_wave
    expect(PostResendApi.mails.size).to eq(19)
    expect(blast.reload.completed_at).to be_present
  end

  it "sends no queued first-wave batches after a stop" do
    create_list(:active_follower, 20, user: seller)
    start_wave
    RelaunchBlastGate.stop!(blast.id)
    described_class.drain
    expect(PostResendApi.mails).to be_empty
    expect(blast.reload.delivery_status).to eq("paused")
  end

  it "closes the gate on removal before it releases an unused quota slot" do
    create_list(:active_follower, 20, user: seller)
    start_wave
    post.mark_deleted!
    expect(SellerLargeBlastQuota).to receive(:release).with(seller_id: seller.id, blast_id: blast.id, kind: "post_blast")
    described_class.drain
    expect(gate.reload).to be_stopped
    expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
    expect(PostResendApi.mails).to be_empty
  end

  it "holds an accepted wave with missing callbacks and ignores events for a different blast" do
    create_list(:active_follower, 20, user: seller)
    start_wave
    described_class.drain
    other = RelaunchBlastGate.create!(post_email_blast: create(:blast, post:), audience_size: 200, state: :awaiting)
    other.recipients.create!(audience_member_id: 100, batch_number: 0, accepted: true, bounced: true)
    evaluate_wave
    expect(gate.reload).to be_held
    expect(blast.reload.delivery_status).to eq("on_hold")
    expect(gate.report.bounced).to eq(0)
    expect(blast.reload.completed_at).to be_nil
  end

  it "records SendGrid complaints once and uses the configured Relaunch domain and pool" do
    stub_const("RelaunchBlastGate::MIN_STAGED_AUDIENCE", 1)
    follower = create(:active_follower, email: "person@gmx.de", user: seller)
    start_wave
    expect_any_instance_of(PostSendgridApi).to receive(:build_mail).and_wrap_original do |method|
      method.call.tap { |payload| expect(payload.fetch("ip_pool_name")).to eq("relaunch-test") }
    end
    described_class.drain
    mail = PostSendgridApi.mails.fetch(follower.email)
    expect(mail.fetch(:from)).to eq("#{seller.username}@#{RELAUNCH_MAIL_DOMAIN}")
    event = mail.fetch(:custom_args).stringify_keys.merge("event" => "spamreport", "email" => follower.email)
    HandleSendgridEventJob.new.perform({ "_json" => [event] })
    expect(gate.report.complained).to eq(0)
    2.times { HandleSendgridEventJob.new.perform({ "_json" => [event] }, true) }
    expect(gate.report.complained).to eq(1)
    HandleSendgridEventJob.new.perform({ "_json" => [event.merge("event" => "dropped")] }, true)
    expect(gate.report.failed).to eq(1)
    evaluate_wave
    expect(blast.reload.delivery_status).to eq("paused")
  end

  it "sends a follow-up to the original recipients without starting another first wave" do
    followers = create_list(:active_follower, 20, user: seller)
    followers.each { |follower| create(:sent_post_email, post:, email: follower.email) }
    resend = create(:blast, :just_requested, post:, recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)
    SendPostBlastEmailsJob.new.perform(resend.id)
    expect(PostResendApi.mails.keys).to match_array(followers.map(&:email))
    expect(resend.reload.completed_at).to be_present
    expect(RelaunchBlastGate.count).to be_zero
  end

  it "stops a first wave if the offer expires while Resend renders the batch" do
    deadline = 1.hour.from_now
    post.update!(relaunch_offer_ends_at: deadline.to_i)
    create_list(:active_follower, 20, user: seller)
    start_wave
    allow_any_instance_of(PostResendApi).to receive(:build_emails).and_wrap_original do |render|
      render.call.tap { travel_to(deadline + 1.second) }
    end
    allow(Rails.env).to receive(:test?).and_return(false)
    allow(GlobalConfig).to receive(:get).and_call_original
    allow(GlobalConfig).to receive(:get).with("RESEND_CREATORS_API_KEY").and_return("test-key")
    expect(Resend::Batch).not_to receive(:send)
    described_class.drain
    expect(blast.reload.delivery_status).to eq("sale_ended")
    expect(gate.recipients.where(handoff_pending: true)).to be_empty
  ensure
    travel_back
  end

  it "stops a released remainder if the offer expires while SendGrid builds the mail" do
    deadline = 1.hour.from_now
    post.update!(relaunch_offer_ends_at: deadline.to_i)
    create(:active_follower, user: seller, email: "subscriber@gmx.de")
    RelaunchBlastGate.create!(post_email_blast: blast, audience_size: 200, state: :released)
    allow_any_instance_of(PostSendgridApi).to receive(:build_mail).and_wrap_original do |render|
      render.call.tap { travel_to(deadline + 1.second) }
    end
    allow(Rails.env).to receive(:test?).and_return(false)
    endpoint = double("SendGrid mail send")
    allow(SendGrid::API).to receive(:new).and_return(double(client: double(mail: double(_: endpoint))))
    expect(endpoint).not_to receive(:post)
    start_wave
    expect(blast.reload.delivery_status).to eq("sale_ended")
    expect(blast.completed_at).to be_nil
  ensure
    travel_back
  end

  it "stops queued first-wave mail when the discount expires" do
    post.update!(relaunch_offer_ends_at: 1.hour.from_now.to_i)
    create_list(:active_follower, 20, user: seller)
    start_wave
    travel 2.hours do
      described_class.drain
      expect(PostResendApi.mails).to be_empty
      expect(blast.reload.delivery_status).to eq("sale_ended")
    end
  end

  it "does not stage a small audience or a quota-deferred blast" do
    create_list(:active_follower, 2, user: seller)
    allow(SellerLargeBlastQuota).to receive(:allow?).and_return(false)
    start_wave
    expect(PostResendApi.mails).to be_empty
    expect(RelaunchBlastGate.count).to eq(0)
    allow(SellerLargeBlastQuota).to receive(:allow?).and_return(true)
    start_wave
    expect(PostResendApi.mails.size).to eq(2)
    expect(RelaunchBlastGate.count).to eq(0)
  end

  it "retries a failed callback write and counts duplicate Resend complaints once" do
    create_list(:active_follower, 20, user: seller)
    start_wave
    described_class.drain
    email, mail = PostResendApi.mails.first
    allow(RelaunchBlastRecipient).to receive(:record).and_raise(ActiveRecord::ConnectionNotEstablished)
    expect { resend_event("complained", email, mail) }.to raise_error(ActiveRecord::ConnectionNotEstablished)
    allow(RelaunchBlastRecipient).to receive(:record).and_call_original
    2.times { resend_event("complained", email, mail) }
    expect(gate.report.complained).to eq(1)
  end
end
