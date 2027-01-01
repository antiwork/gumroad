# frozen_string_literal: true

require "spec_helper"

describe FollowFormReopenedNoticeJob do
  let(:seller) { create(:user) }

  before { Feature.activate(described_class::FEATURE) }

  def closure_notice!(seller, at: 20.days.ago)
    seller.comments.create!(author_name: FlagFollowHarvesterJob::NOTICE_AUTHOR_NAME, comment_type: Comment::COMMENT_TYPE_NOTE,
                            content: "closed", created_at: at)
  end

  def reopened_note!(seller, at:)
    seller.comments.create!(author_name: described_class::REOPENED_AUTHOR_NAME, comment_type: Comment::COMMENT_TYPE_NOTE,
                            content: "open again", created_at: at)
  end

  def unconfirmed_requests!(seller, created_at: 2.days.ago, count: 120)
    Follower.insert_all!(Array.new(count) do |i|
      { followed_id: seller.id, email: "r#{i}-#{SecureRandom.hex(4)}@example.com", confirmed_at: nil, created_at:, updated_at: Time.current }
    end)
  end

  def have_mailed(seller)
    have_enqueued_mail(ContactingCreatorMailer, :follow_form_reopened).with(seller.id)
  end

  it "mails a seller once after the old requests leave the window" do
    closure_notice!(seller)
    unconfirmed_requests!(seller, created_at: 31.days.ago)

    expect do
      described_class.new.perform
      described_class.new.perform
    end.to have_mailed(seller).once

    expect(seller.reload.comments.where(author_name: described_class::REOPENED_AUTHOR_NAME).count).to eq(1)
  end

  it "does not mail while the form is still closed, even when the cached count says open" do
    closure_notice!(seller)
    Follower::ConfirmRateGate.new(seller).stats
    unconfirmed_requests!(seller)

    expect { described_class.new.perform }.not_to have_enqueued_mail(ContactingCreatorMailer, :follow_form_reopened)
    expect(seller.reload.comments.where(author_name: described_class::REOPENED_AUTHOR_NAME)).not_to exist
  end

  it "waits while the form is open but a few more unconfirmed requests would close it again" do
    closure_notice!(seller)
    unconfirmed_requests!(seller, count: 60)

    expect(Follower::ConfirmRateGate.new(seller)).not_to be_closed
    expect { described_class.new.perform }.not_to have_enqueued_mail(ContactingCreatorMailer, :follow_form_reopened)
  end

  it "mails once few enough unconfirmed requests are left in the window" do
    closure_notice!(seller)
    unconfirmed_requests!(seller, count: 49)

    expect { described_class.new.perform }.to have_mailed(seller).once
  end

  it "does not mail a seller we never told about a closure" do
    seller

    expect { described_class.new.perform }.not_to have_enqueued_mail(ContactingCreatorMailer, :follow_form_reopened)
  end

  it "does not mail a flagged or suspended seller" do
    %w[flagged_for_fraud suspended_for_fraud].each do |state|
      other = create(:user, user_risk_state: state)
      closure_notice!(other)
    end

    expect { described_class.new.perform }.not_to have_enqueued_mail(ContactingCreatorMailer, :follow_form_reopened)
  end

  it "holds the mail about a second closure until a window has passed since the last one" do
    reopened_note!(seller, at: 20.days.ago)
    closure_notice!(seller, at: 15.days.ago)
    expect { described_class.new.perform }.not_to have_enqueued_mail(ContactingCreatorMailer, :follow_form_reopened)

    travel_to(11.days.from_now) do
      expect { described_class.new.perform }.to have_mailed(seller).once
    end
  end

  it "skips a seller whose count is cut off, and still mails the next one" do
    other = create(:user)
    closure_notice!(seller)
    closure_notice!(other)
    allow_any_instance_of(Follower::ConfirmRateGate).to receive(:recount!).and_wrap_original do |original|
      raise ActiveRecord::StatementTimeout, "execution expired" if original.receiver.instance_variable_get(:@seller) == seller
      original.call
    end

    expect { described_class.new.perform }.to have_mailed(other).once
    expect(seller.reload.comments.where(author_name: described_class::REOPENED_AUTHOR_NAME)).not_to exist
  end

  it "does nothing while the feature is off" do
    Feature.deactivate(described_class::FEATURE)
    closure_notice!(seller)

    expect { described_class.new.perform }.not_to have_enqueued_mail(ContactingCreatorMailer, :follow_form_reopened)
  end

  it "runs once a day" do
    schedule = YAML.load_file(Rails.root.join("config/sidekiq_schedule.yml"))

    expect(schedule["follow_form_reopened_notice_job"]).to include("class" => "FollowFormReopenedNoticeJob", "cron" => "20 15 * * *")
  end
end
