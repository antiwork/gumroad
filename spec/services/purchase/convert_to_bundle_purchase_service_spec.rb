# frozen_string_literal: true

require "spec_helper"

describe Purchase::ConvertToBundlePurchaseService do
  let(:seller) { create(:named_seller) }
  let(:bundle) { create(:product, :bundle, user: seller) }
  let(:purchase) { create(:purchase, link: bundle) }

  it "marks the purchase as a bundle purchase" do
    expect { described_class.new(purchase).perform }
      .to change { purchase.reload.is_bundle_purchase }.from(false).to(true)
  end

  it "keeps the rest of the purchase as it was" do
    freeze_time
    before = purchase.reload.attributes.except("is_bundle_purchase", "flags")

    described_class.new(purchase).perform

    expect(purchase.reload.attributes.except("is_bundle_purchase", "flags")).to eq(before)
  end

  it "saves a purchase that no longer passes validations" do
    purchase.email = nil
    purchase.save!(validate: false)

    described_class.new(purchase).perform

    expect(purchase.reload.is_bundle_purchase).to eq(true)
  end

  it "rechecks access after it locks the purchase" do
    Purchase.find(purchase.id).update!(is_access_revoked: true)

    described_class.new(purchase).perform

    expect(purchase.reload.is_bundle_purchase?).to be(false)
  end

  it "leaves a refunded purchase alone" do
    refunded_purchase = create(:refunded_purchase, link: bundle)

    described_class.new(refunded_purchase).perform

    expect(refunded_purchase.reload.is_bundle_purchase).to eq(false)
  end

  it "leaves a purchase whose chargeback stands alone" do
    disputed_purchase = create(:purchase, link: bundle, chargeback_date: 6.months.ago)

    described_class.new(disputed_purchase).perform

    expect(disputed_purchase.reload.is_bundle_purchase).to eq(false)
  end

  it "converts a purchase whose chargeback was won" do
    won_purchase = create(:purchase, link: bundle, chargeback_date: 6.months.ago, chargeback_reversed: true)

    described_class.new(won_purchase).perform

    expect(won_purchase.reload.is_bundle_purchase).to eq(true)
  end
end
