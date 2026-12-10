# frozen_string_literal: true

require "spec_helper"

describe RelaunchBlastGateJob do
  let(:blast) { create(:blast, :just_requested, post: create(:audience_post, :published, relaunch_send: true)) }
  let(:gate) { RelaunchBlastGate.create!(post_email_blast: blast, audience_size: 200, state: :sending, check_at: Time.current) }

  it "recovers a first-wave enqueue failure from its stored deadline" do
    gate.recipients.create!(audience_member_id: 100, batch_number: 0)
    allow(SendRelaunchWaveJob).to receive(:perform_async).and_raise(RedisClient::Error)
    expect { described_class.new.perform(gate.id) }.to raise_error(RedisClient::Error)
    allow(SendRelaunchWaveJob).to receive(:perform_async).and_call_original

    described_class.new.perform
    described_class.drain

    expect(SendRelaunchWaveJob).to have_enqueued_sidekiq_job(gate.id, 0)
    expect(gate.reload.check_at).to be > Time.current
  end

  it "stops a held blast when an operator tries to release an expired discount" do
    blast.post.update!(relaunch_offer_ends_at: 1.hour.ago.to_i)
    gate.update!(state: :held, check_at: nil)
    RelaunchBlastGate.release!(blast.id)
    expect(gate.reload).to be_stopped
    expect(blast.reload.delivery_status).to eq("sale_ended")
    expect(SendPostBlastEmailsJob.jobs).to be_empty
  end

  it "uses a shortened discount window and disables manual resends after expiry" do
    promised = 5.days.from_now.change(usec: 0)
    offer = create(:universal_offer_code, user: blast.post.seller, valid_at: 1.day.ago, expires_at: promised)
    blast.post.update!(relaunch_offer_code_id: offer.id, relaunch_offer_ends_at: promised.to_i)
    offer.update!(expires_at: promised + 1.day)
    expect(blast.post.relaunch_offer_deadline).to eq(promised)
    offer.update!(expires_at: 1.hour.ago)
    gate.update!(state: :held)
    RelaunchBlastGate.release!(blast.id)
    expect(blast.reload.delivery_status).to eq("sale_ended")
    expect(SendPostBlastEmailsJob.jobs).to be_empty

    create(:blast, post: blast.post, requested_at: Time.current, completed_at: Time.current, first_email_delivered_at: 1.hour.ago)
    post = blast.post.reload
    expect(post).not_to be_resendable_to_non_openers
    expect(InstallmentPresenter.new(seller: post.seller, installment: post).list_props[:can_resend_to_non_openers]).to be(false)
  end

  it "checks the sale deadline before the usual six-hour wait" do
    deadline = 1.hour.from_now.change(usec: 0)
    blast.post.update!(relaunch_offer_ends_at: deadline.to_i)
    gate.finish_wave!
    expect(gate.reload.check_at).to eq(deadline)
  end

  it "closes a manual hold at the offer deadline without an operator" do
    deadline = 8.hours.from_now.change(usec: 0)
    blast.post.update!(relaunch_offer_ends_at: deadline.to_i)
    gate.update!(state: :awaiting)
    described_class.new.perform(gate.id)
    expect(gate.reload).to have_attributes(state: "held", check_at: deadline)
    travel_to(deadline) { described_class.new.perform(gate.id) }
    expect(gate.reload).to be_stopped
    expect(blast.reload.delivery_status).to eq("sale_ended")
  end

  it "recovers a completed first wave after the handoff timeout" do
    gate.recipients.create!(audience_member_id: 101, batch_number: 0, processed: true, accepted: true, delivered: true)
    travel RelaunchBlastGate::MAX_HANDOFF_TIME + 1.minute do
      described_class.new.perform(gate.id)
      expect(gate.reload).to be_awaiting
      expect(gate.check_at).to be_within(1.second).of(RelaunchBlastGate::GATE_DELAY.from_now)
    end
  end

  it "holds a stalled wave and lets an operator release it by blast ID" do
    gate.recipients.create!(audience_member_id: 100, batch_number: 0)
    travel RelaunchBlastGate::MAX_HANDOFF_TIME + 1.minute do
      described_class.new.perform(gate.id)
      expect(gate.reload).to be_held
      expect(InternalNotificationWorker.jobs.last.fetch("args")[2]).to include("RelaunchBlastGate.release!(#{blast.id})")
      allow(SendPostBlastEmailsJob).to receive(:perform_async).and_raise(RedisClient::Error)
      expect { RelaunchBlastGate.release!(blast.id) }.to raise_error(RedisClient::Error)
      allow(SendPostBlastEmailsJob).to receive(:perform_async).and_call_original
      described_class.new.perform
      described_class.drain
      RelaunchBlastGate.release!(blast.id)
      expect(SendPostBlastEmailsJob.jobs.pluck("args")).to eq([[blast.id]])
    end
  end
end
