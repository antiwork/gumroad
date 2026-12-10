# frozen_string_literal: true

require "spec_helper"

describe RelaunchBlastGate do
  it "fits Resend tag limits for a full-length email address and bigint IDs" do
    token = RelaunchBlastRecipient.event_token(2**63 - 1, post_id: 2**63 - 1, email: "a" * 254)
    expect(token).to match(/\A[A-Za-z0-9_-]{1,256}\z/)
  end

  it "counts an authenticated receipt only for the addressed recipient and post" do
    blast = create(:blast)
    gate = described_class.create!(post_email_blast: blast, audience_size: 200, state: :awaiting)
    recipient = gate.recipients.create!(audience_member_id: 100, batch_number: 0)
    token = RelaunchBlastRecipient.event_token(recipient.id, post_id: blast.post_id, email: "customer@example.com")
    event = instance_double(ResendEventInfo, type: :delivered, relaunch_recipient_id: token, email: "other@example.com", installment_id: blast.post_id)
    RelaunchBlastRecipient.record(event)
    expect(recipient.reload).not_to be_delivered
    allow(event).to receive_messages(email: "customer@example.com", installment_id: blast.post_id + 1)
    RelaunchBlastRecipient.record(event)
    expect(recipient.reload).not_to be_delivered
    allow(event).to receive(:installment_id).and_return(blast.post_id)
    RelaunchBlastRecipient.record(event)
    expect(recipient.reload).to be_delivered
  end

  describe "the release thresholds" do
    it "uses the original audience size when the first-wave size rounds up" do
      result = described_class::Report.new(audience_size: 209, planned: 32, accepted: 21, delivered: 21, bounced: 0, failed: 0, complained: 0)
      expect(result.decision).to eq(:release)
      result.accepted = result.delivered = 20
      expect(result.decision).to eq(:hold)
    end

    [
      [1000, 995, 5, 0, :release],
      [1000, 980, 20, 0, :hold],
      [1000, 970, 30, 0, :hold],
      [1000, 969, 31, 0, :stop],
      [1000, 1000, 0, 1, :hold],
      [1000, 1000, 0, 2, :stop],
      [1000, 998, 0, 0, :hold],
      [30, 0, 30, 0, :stop],
      [0, 0, 0, 0, :hold],
    ].each do |accepted, delivered, bounced, complained, decision|
      it "returns #{decision} for #{accepted} accepted, #{delivered} delivered, #{bounced} bounced and #{complained} complaints" do
        report = described_class::Report.new(audience_size: accepted * 6, planned: accepted, accepted:, delivered:, bounced:, failed: 0, complained:)
        expect(report.decision).to eq(decision)
      end
    end
  end
end
