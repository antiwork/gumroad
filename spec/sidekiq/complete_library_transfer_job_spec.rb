# frozen_string_literal: true

require "spec_helper"

describe CompleteLibraryTransferJob do
  let(:sender) { create(:user) }
  let(:recipient) { create(:user) }
  let!(:purchase) { create(:purchase, purchaser: sender, email: sender.email, created_at: 1.hour.ago) }

  it "moves everything the sender had when they made the offer" do
    later_purchase = create(:purchase, purchaser: sender, email: sender.email)

    described_class.new.perform(sender.id, recipient.id, 1.minute.ago.to_i)

    expect(purchase.reload.purchaser).to eq(recipient)
    expect(later_purchase.reload.purchaser).to eq(sender)
  end

  it "does nothing when an account was suspended in the meantime" do
    sender.update_columns(user_risk_state: "suspended_for_fraud")

    described_class.new.perform(sender.id, recipient.id, Time.current.to_i)

    expect(purchase.reload.purchaser).to eq(sender)
  end
end
