# frozen_string_literal: true

require "spec_helper"

describe RelaunchFollowupJob do
  let(:seller) { create(:user, timezone: "Eastern Time (US & Canada)") }
  let!(:product) { create(:product, user: seller, name: "Field notes", price_cents: 20_00) }
  let(:post) { create(:installment, :published, seller:, installment_type: Installment::AUDIENCE_TYPE, send_emails: true) }
  let(:kind) { PostEmailBlast::RECIPIENT_FILTER_UNOPENED }

  before do
    create(:marketing_holdout_assignment, user: seller, program: Marketing::HoldoutAssignment::RELAUNCH_V1, marketing_holdout: false)
    Feature.activate_user(RelaunchDraftService::FEATURE, seller)
    create(:installment_rule, installment: post, to_be_published_at: 2.days.from_now)
    create(:post_email_blast, post:, requested_at: 1.hour.ago, first_email_delivered_at: 55.minutes.ago)
    # Read once, here: a reschedule in an example bumps the version, and the booked job keeps the
    # version it was booked for.
    @rule_version = post.installment_rule.version
  end

  attr_reader :rule_version

  after do
    PostEmailBlast::RESEND_RECIPIENT_FILTERS.each do |fired_kind|
      $redis.del(RedisKey.relaunch_followup_fired(post.id, fired_kind))
    end
  end

  def perform(overrides = {})
    described_class.new.perform(
      overrides.fetch(:installment_id, post.id),
      overrides.fetch(:kind, kind),
      overrides.fetch(:rule_version, rule_version),
      overrides[:sale_ends_at]
    )
  end

  it "waits for a staged original send to finish before booking a follow-up" do
    post.update!(relaunch_send: true)
    deadline = 1.day.from_now.to_i
    expect { perform(sale_ends_at: deadline) }.not_to change(PostEmailBlast.resends, :count)
    recheck = described_class.jobs.fetch(0)
    expect(recheck.fetch("args")).to eq([post.id, kind, rule_version, deadline])
    post.latest_regular_blast.update!(completed_at: Time.current)
    travel_to(Time.zone.at(recheck.fetch("at"))) do
      expect { described_class.new.perform(*recheck.fetch("args")) }.to change(PostEmailBlast.resends, :count).by(1)
    end
  end

  it "drops a delayed follow-up when the sale ends or the original stops" do
    post.update!(relaunch_send: true)
    perform(sale_ends_at: 5.minutes.ago.to_i)
    post.latest_regular_blast.update!(expired_at: Time.current)
    perform(sale_ends_at: 1.day.from_now.to_i)
    expect(described_class.jobs).to be_empty
    expect(PostEmailBlast.resends).to be_empty
  end

  it "books one resend of the seller's own email, and hands it to the normal send path" do
    expect { perform }.to change { PostEmailBlast.count }.by(1)

    blast = PostEmailBlast.last
    expect(blast).to have_attributes(post:, recipient_filter: kind)
    expect(blast.seller).to eq(seller)
    expect(SendPostBlastEmailsJob.jobs.map { _1["args"] }.flatten).to eq([blast.id])
  end

  it "books the last-day note as its own kind of resend" do
    expect { perform(kind: PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK) }.to change { PostEmailBlast.count }.by(1)

    expect(PostEmailBlast.last.recipient_filter).to eq(PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK)
  end

  it "fires at most once per follow-up, so a replayed job cannot send twice" do
    perform

    expect { perform }.not_to change { PostEmailBlast.count }
    expect(SendPostBlastEmailsJob.jobs.size).to eq(1)
  end

  it "marks each follow-up separately, so one firing does not block the other" do
    perform(kind: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)
    perform(kind: PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK)

    expect(PostEmailBlast.resends.pluck(:recipient_filter))
      .to contain_exactly(PostEmailBlast::RECIPIENT_FILTER_UNOPENED, PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK)
  end

  it "claims the blast with a once-only Redis marker, so a duplicate sender cannot double-book it" do
    perform

    expect($redis.get(RedisKey.relaunch_followup_fired(post.id, kind))).to be_present
  end

  it "does not send a second copy when the seller already resent to non-openers by hand" do
    create(:post_email_blast, post:, requested_at: 5.minutes.ago, recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)

    expect { perform }.not_to change { PostEmailBlast.resends.count }
  end

  it "releases the once-only marker when the blast cannot be created, so a retry still books it" do
    allow(PostEmailBlast).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(PostEmailBlast.new))

    expect { perform }.to raise_error(ActiveRecord::RecordInvalid)
    expect($redis.get(RedisKey.relaunch_followup_fired(post.id, kind))).to be_nil

    allow(PostEmailBlast).to receive(:create!).and_call_original
    expect { perform }.to change { PostEmailBlast.resends.count }.by(1)
  end

  it "does nothing for an unknown kind" do
    expect { perform(kind: "everything") }.not_to change { PostEmailBlast.count }
  end

  it "does nothing when the Relaunch flag no longer reaches the seller" do
    Feature.deactivate_user(RelaunchDraftService::FEATURE, seller)

    expect { perform }.not_to change { PostEmailBlast.count }
  end

  it "does nothing when the post was unpublished or stopped asking to email" do
    post.update!(published_at: nil)

    expect { perform }.not_to change { PostEmailBlast.count }
  end

  it "does nothing when the seller unscheduled the post" do
    post.installment_rule.mark_deleted!

    expect { perform }.not_to change { PostEmailBlast.count }
  end

  it "does nothing when the schedule moved after this job was booked" do
    post.installment_rule.update!(to_be_published_at: 4.days.from_now)

    expect { perform }.not_to change { PostEmailBlast.count }
  end

  it "does nothing when the original send was never delivered" do
    post.blasts.destroy_all

    expect { perform }.not_to change { PostEmailBlast.count }
  end

  it "sends nothing when the once-only marker cannot be set" do
    allow($redis).to receive(:set).and_raise(Redis::TimeoutError)
    allow(ErrorNotifier).to receive(:notify)

    expect { perform }.not_to change { PostEmailBlast.count }
    expect(ErrorNotifier).to have_received(:notify)
  end
end
