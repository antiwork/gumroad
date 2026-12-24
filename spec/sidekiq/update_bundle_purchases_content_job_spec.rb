# frozen_string_literal: true

require "spec_helper"

describe UpdateBundlePurchasesContentJob do
  let(:seller) { create(:named_seller) }
  let(:purchaser) { create(:buyer_user) }
  let(:bundle) { create(:product, user: seller, is_bundle: true, has_outdated_purchases: true) }

  let(:product) { create(:product, user: seller, name: "Product", custom_fields: [create(:custom_field, name: "Key")]) }
  let!(:bundle_product) { create(:bundle_product, bundle:, product:, updated_at: 2.years.ago) }

  let(:versioned_product) { create(:product_with_digital_versions, user: seller, name: "Versioned product") }
  let!(:versioned_bundle_product) { create(:bundle_product, bundle:, product: versioned_product, variant: versioned_product.alive_variants.first, quantity: 3, updated_at: 1.year.from_now) }

  let(:purchase) { create(:purchase, link: bundle, created_at: 2.years.from_now) }
  let(:outdated_purchase) { create(:purchase, link: bundle, created_at: 1.year.ago) }

  before do
    purchase.create_artifacts_and_send_receipt!
    outdated_purchase.create_artifacts_and_send_receipt!
    outdated_purchase.product_purchases.last.destroy!
  end

  describe "#perform" do
    it "updates bundle purchase content for outdated purchases" do
      expect(Purchase::UpdateBundlePurchaseContentService).to receive(:new).with(outdated_purchase).and_call_original
      expect(Purchase::UpdateBundlePurchaseContentService).to_not receive(:new).with(purchase).and_call_original

      described_class.new.perform(bundle.id)
    end

    it "updates the other buyers before it fails for one who can't get the products" do
      invalid_purchase = create(:purchase, link: bundle, is_bundle_purchase: true, created_at: 1.year.ago)
      invalid_purchase.update_columns(email: "not-an-email")
      later_purchase = create(:purchase, link: bundle, is_bundle_purchase: true, created_at: 1.year.ago)

      expect { described_class.new.perform(bundle.id) }.to raise_error(ActiveRecord::RecordInvalid, /valid email required/)

      expect(invalid_purchase.product_purchases.reload).to be_empty
      expect(later_purchase.product_purchases.reload.map(&:link_id)).to contain_exactly(product.id, versioned_product.id)
    end

    context "when a purchase's chargeback was won" do
      # A won dispute sets chargeback_reversed but never clears chargeback_date
      # (Charge::Disputable#handle_event_dispute_won!), so the buyer still holds access and
      # must receive products added to the bundle later.
      let(:reversed_purchase) do
        create(:purchase, link: bundle, created_at: 1.year.ago, chargeback_date: 6.months.ago, chargeback_reversed: true)
      end
      let(:chargedback_purchase) do
        create(:purchase, link: bundle, created_at: 1.year.ago, chargeback_date: 6.months.ago)
      end

      before do
        reversed_purchase.create_artifacts_and_send_receipt!
        reversed_purchase.product_purchases.each(&:destroy!)
        chargedback_purchase.create_artifacts_and_send_receipt!
        chargedback_purchase.product_purchases.each(&:destroy!)
      end

      it "updates the reversed purchase's content and still skips a purchase whose chargeback stands" do
        described_class.new.perform(bundle.id)

        expect(reversed_purchase.product_purchases.reload.map(&:link_id)).to contain_exactly(product.id, versioned_product.id)
        expect(chargedback_purchase.product_purchases.reload).to be_empty
      end
    end

    context "when a purchase was made before the product became a bundle" do
      let(:buyer) { create(:user) }
      let!(:early_purchase) { create(:purchase, link: bundle, purchaser: buyer, email: buyer.email, created_at: 3.years.ago) }
      let!(:refunded_early_purchase) { create(:refunded_purchase, link: bundle, created_at: 3.years.ago) }

      before do
        early_purchase.create_url_redirect!
        BundleProduct.where(bundle:).update_all(created_at: 2.years.ago)
      end

      it "skips early and existing buyers whose access the seller revoked" do
        early_purchase.update!(is_access_revoked: true)
        outdated_purchase.update!(is_access_revoked: true)

        expect { described_class.new.perform(bundle.id, true) }.not_to change { outdated_purchase.product_purchases.reload.count }
        expect(early_purchase.reload.is_bundle_purchase?).to be(false)
        expect(early_purchase.product_purchases).to be_empty
      end

      it "does not convert buyers if the seller removes all products before the job runs" do
        bundle.bundle_products.update_all(deleted_at: Time.current)

        described_class.new.perform(bundle.id, true)

        expect(early_purchase.reload.is_bundle_purchase?).to be(false)
      end

      it "skips a buyer who can't get the products, keeps them eligible and updates everyone else" do
        invalid_purchase = create(:purchase, link: bundle, created_at: 4.years.ago)
        invalid_purchase.update_columns(email: "not-an-email")

        described_class.new.perform(bundle.id, true)

        expect(invalid_purchase.reload.is_bundle_purchase?).to be(false)
        expect(invalid_purchase.product_purchases).to be_empty
        expect(early_purchase.reload.product_purchases.map(&:link_id)).to contain_exactly(product.id, versioned_product.id)
        expect(outdated_purchase.product_purchases.reload.map(&:link_id)).to contain_exactly(product.id, versioned_product.id)
        expect(BundlePresenter.new(bundle: bundle.reload).edit_content_props).to include(has_pre_bundle_purchases: true)
      end

      it "tells the seller who was skipped and why until the update reaches them" do
        no_address_purchase = early_purchase
        invalid_purchase = create(:purchase, link: bundle, created_at: 4.years.ago)
        invalid_purchase.update_columns(email: "not-an-email", purchaser_id: nil)
        account_purchase = create(:purchase, link: bundle, purchaser: create(:user), created_at: 4.years.ago)
        account_purchase.update_columns(email: "also-not-an-email")
        physical_bundle_product = create(:bundle_product, bundle:, product: create(:physical_product, user: seller), created_at: 2.years.ago)
        skipped = -> { BundlePresenter.new(bundle: Link.find(bundle.id)).edit_content_props(pundit_user: SellerContext.new(user: seller, seller:))[:skipped_buyers].call }
        expect(skipped.call).to be_nil

        expect { described_class.new.perform(bundle.id, true) }.to raise_error(ActiveRecord::RecordInvalid)

        expect(skipped.call).to eq(
          count: 3,
          groups: [
            { reason: "shipping", count: 1, buyers: [{ id: no_address_purchase.external_id, label: buyer.email }] },
            { reason: "email", count: 1, buyers: [{ id: invalid_purchase.external_id, label: "not-an-email" }] },
            { reason: "account_email", count: 1, buyers: [{ id: account_purchase.external_id, label: "also-not-an-email" }] },
          ]
        )

        physical_bundle_product.mark_deleted!
        described_class.new.perform(bundle.id, true)

        expect(skipped.call).to include(count: 2, groups: [include(reason: "email"), include(reason: "account_email")])

        [invalid_purchase, account_purchase].each { _1.update_columns(email: "buyer@example.com") }
        described_class.new.perform(bundle.id, true)

        expect(skipped.call).to be_nil
      end

      it "reports a skipped gift once: for its recipient, or for its sender when only the sender was skipped" do
        skipped = -> { BundlePresenter.new(bundle: Link.find(bundle.id)).edit_content_props(pundit_user: SellerContext.new(user: seller, seller:))[:skipped_buyers].call }
        gift = create(:gift, link: bundle, giftee_email: "giftee@example.com")
        gifter_purchase = create(:purchase, link: bundle, is_gift_sender_purchase: true, created_at: 3.years.ago)
        giftee_purchase = create(:purchase, link: bundle, is_gift_receiver_purchase: true, purchase_state: "gift_receiver_purchase_successful", created_at: 3.years.ago)
        gift.update!(gifter_purchase:, giftee_purchase:)
        [gifter_purchase, giftee_purchase].each { _1.update_columns(email: "not-an-email") }

        described_class.new.perform(bundle.id, true)
        expect(skipped.call).to eq(count: 1, groups: [{ reason: "email", count: 1, buyers: [{ id: giftee_purchase.external_id, label: "not-an-email" }] }])

        giftee_purchase.update_columns(email: "giftee@example.com")
        gifter_purchase.update_columns(email: nil, purchaser_id: create(:user).id)
        described_class.new.perform(bundle.id, true)
        expect(giftee_purchase.reload.product_purchases).to be_present
        expect(skipped.call).to eq(count: 1, groups: [{ reason: "account_email", count: 1, buyers: [{ id: gifter_purchase.external_id, label: "No email address (gift sender)" }] }])
      end

      it "leaves it alone unless the seller includes it" do
        described_class.new.perform(bundle.id)

        expect(early_purchase.reload.is_bundle_purchase).to eq(false)
        expect(early_purchase.product_purchases).to be_empty
      end

      it "gives the buyer the bundled products once, sends one email and keeps the original content" do
        expect do
          2.times { described_class.new.perform(bundle.id, true) }
        end.to have_enqueued_mail(CustomerLowPriorityMailer, :bundle_content_updated).with(early_purchase.id).once

        expect(early_purchase.reload.is_bundle_purchase).to eq(true)
        expect(early_purchase.product_purchases.map(&:link_id)).to contain_exactly(product.id, versioned_product.id)
        expect(early_purchase.unbundled_purchases).to eq([early_purchase, *early_purchase.product_purchases])
        expect(LibraryPresenter.new(buyer).library_props[:results].map { _1[:purchase][:id] })
          .to contain_exactly(early_purchase.external_id, *early_purchase.product_purchases.map(&:external_id))
        expect(refunded_early_purchase.reload.is_bundle_purchase).to eq(false)
        expect(refunded_early_purchase.product_purchases).to be_empty
      end

      it "refunds the added products with the purchase" do
        described_class.new.perform(bundle.id, true)

        early_purchase.reload.mark_product_purchases_as_refunded!(is_partially_refunded: false)

        expect(early_purchase.product_purchases.reload.map(&:stripe_refunded)).to all(eq(true))
      end

      it "includes it in later updates" do
        described_class.new.perform(bundle.id, true)
        later_product = create(:product, user: seller)
        create(:bundle_product, bundle:, product: later_product)

        described_class.new.perform(bundle.id)

        expect(early_purchase.product_purchases.reload.map(&:link_id)).to include(later_product.id)
      end
    end
  end
end
