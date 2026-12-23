# frozen_string_literal: true

require "spec_helper"

describe Purchase::ConvertToBundlePurchaseService do
  let(:seller) { create(:named_seller) }
  let(:bundle) { create(:product, :bundle, user: seller) }
  let(:purchase) { create(:purchase, link: bundle) }

  it "marks the purchase as a bundle purchase and adds the bundled products" do
    expect { described_class.new(purchase).perform }
      .to change { purchase.reload.is_bundle_purchase }.from(false).to(true)
    expect(purchase.product_purchases.map(&:link_id)).to match_array(bundle.bundle_products.map(&:product_id))
  end

  it "keeps the rest of the purchase as it was" do
    freeze_time
    before = purchase.reload.attributes.except("is_bundle_purchase", "flags")

    described_class.new(purchase).perform

    expect(purchase.reload.attributes.except("is_bundle_purchase", "flags")).to eq(before)
  end

  it "saves a purchase that no longer passes validations" do
    purchase.custom_fee_per_thousand = 5_000
    purchase.save!(validate: false)

    described_class.new(purchase).perform

    expect(purchase.reload.is_bundle_purchase).to eq(true)
  end

  it "changes nothing when one of the bundled products can't be added" do
    create(:bundle_product, bundle:, product: create(:physical_product, user: seller))

    expect do
      expect { described_class.new(purchase).perform }.to raise_error(ActiveRecord::RecordInvalid, /Street address can't be blank/)
    end.not_to have_enqueued_mail(CustomerLowPriorityMailer, :bundle_content_updated)

    expect(purchase.reload.is_bundle_purchase).to eq(false)
    expect(purchase.product_purchases).to be_empty
  end

  it "emails the buyer only after every open transaction commits" do
    purchase

    expect do
      Purchase.transaction do
        described_class.new(purchase).perform
        raise ActiveRecord::Rollback
      end
    end.not_to have_enqueued_mail(CustomerLowPriorityMailer, :bundle_content_updated)
    expect(purchase.reload.is_bundle_purchase).to eq(false)

    expect { described_class.new(purchase).perform }
      .to have_enqueued_mail(CustomerLowPriorityMailer, :bundle_content_updated).with(purchase.id).once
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
