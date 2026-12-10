# frozen_string_literal: true

require "spec_helper"

describe RelaunchFollowupScheduleService do
  let(:seller) { create(:user, timezone: "Eastern Time (US & Canada)") }
  let!(:product) { create(:product, user: seller, name: "Field notes", price_cents: 20_00) }
  let(:now) { Time.utc(2027, 1, 4, 15) }
  let(:send_at) { Time.utc(2027, 1, 6, 15) }
  let(:sale_ends_at) { send_at + 72.hours }
  let(:post) { create(:installment, seller:, installment_type: Installment::AUDIENCE_TYPE, send_emails: true) }

  around { |example| travel_to(now) { example.run } }

  before do
    create(:installment_rule, installment: post, to_be_published_at: send_at)
  end

  def planned
    described_class.new(installment: post, sale_ends_at:).planned_times
  end

  describe "#planned_times" do
    it "books the non-opener resend a day after the send and the last-day note a day before the sale ends" do
      expect(planned).to eq(
        PostEmailBlast::RECIPIENT_FILTER_UNOPENED => send_at + 24.hours,
        PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK => sale_ends_at - 1.day
      )
    end

    it "books nothing when the seller left it a draft" do
      post.installment_rule.mark_deleted!

      expect(described_class.new(installment: post.reload, sale_ends_at:).planned_times).to eq({})
    end

    it "drops a follow-up whose moment has already passed" do
      # A sale that ends in ninety minutes: the last-day note is in the past, the resend is not.
      times = described_class.new(installment: post, sale_ends_at: now + 90.minutes).planned_times

      expect(times).to eq(PostEmailBlast::RECIPIENT_FILTER_UNOPENED => send_at + 24.hours)
    end

    it "drops a follow-up closer than the minimum lead, so it cannot land on the seller mid-send" do
      # Sale ends in 24h30m, so the note would be 30 minutes from now.
      times = described_class.new(installment: post, sale_ends_at: now + 24.hours + 30.minutes).planned_times

      expect(times).to eq(PostEmailBlast::RECIPIENT_FILTER_UNOPENED => send_at + 24.hours)
    end
  end

  describe "#schedule" do
    it "books one job per follow-up at its own time, carrying the rule version" do
      times = described_class.new(installment: post, sale_ends_at:).schedule

      expect(times.size).to eq(2)
      expect(RelaunchFollowupJob.jobs.size).to eq(2)
      booked = RelaunchFollowupJob.jobs.to_h { [_1["args"][1], Time.at(_1["at"])] }
      expect(booked[PostEmailBlast::RECIPIENT_FILTER_UNOPENED]).to be_within(1.second).of(send_at + 24.hours)
      expect(booked[PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK]).to be_within(1.second).of(sale_ends_at - 1.day)
      expect(RelaunchFollowupJob.jobs.map { _1["args"].last(2) }.uniq).to eq([[post.installment_rule.version, sale_ends_at.to_i]])
    end

    it "books a fresh set of jobs when the seller reschedules, carrying the new rule version" do
      described_class.new(installment: post, sale_ends_at:).schedule
      first_versions = RelaunchFollowupJob.jobs.map { _1["args"][2] }.uniq

      post.installment_rule.update!(to_be_published_at: send_at + 1.day)
      described_class.new(installment: post.reload, sale_ends_at: sale_ends_at + 1.day).schedule

      expect(first_versions.size).to eq(1)
      expect(RelaunchFollowupJob.jobs.size).to eq(4)
      # The job for the new time only fires for the new version, so the old set is inert.
      expect(RelaunchFollowupJob.jobs.map { _1["args"][2] }.uniq.size).to eq(2)
    end
  end
end
