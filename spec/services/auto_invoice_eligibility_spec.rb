# frozen_string_literal: true

require "spec_helper"

describe AutoInvoiceEligibility do
  let(:buyer) { create(:user) }
  let(:purchase) { create(:purchase, purchaser: buyer) }

  it "is eligible without saved billing details" do
    expect(described_class.eligible?(purchase)).to be(true)
  end

  it "is not eligible when the buyer switched it off" do
    create(:billing_detail, purchaser: buyer, auto_email_invoice_enabled: false)
    expect(described_class.eligible?(purchase)).to be(false)
  end

  it "is not eligible for a free purchase" do
    expect(described_class.eligible?(create(:free_purchase))).to be(false)
  end
end
