# frozen_string_literal: true

require "spec_helper"

describe RelaunchBlastGate do
  it "counts an authenticated receipt only for the addressed recipient and post" do
    blast = create(:blast)
    gate = described_class.create!(post_email_blast: blast, state: :awaiting)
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
        report = described_class::Report.new(planned: accepted, accepted:, delivered:, bounced:, complained:)
        expect(report.decision).to eq(decision)
      end
    end
  end
end
