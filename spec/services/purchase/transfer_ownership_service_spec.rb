# frozen_string_literal: true

require "spec_helper"

describe Purchase::TransferOwnershipService do
  let(:from) { create(:user) }
  let(:to) { create(:user) }

  def owned_purchase(factory = :purchase, **attributes)
    create(factory, purchaser: from, email: from.email, **attributes)
  end

  def transfer(purchase)
    described_class.new(from:, to:).perform(Purchase.where(id: purchase.id))
  end

  describe ".transferable_purchases" do
    it "returns what the Library shows and skips products the buyer removed" do
      shown = owned_purchase
      removed = owned_purchase(is_deleted_by_buyer: true)
      owned_purchase(purchase_state: "failed")
      create(:purchase)

      expect(described_class.transferable_purchases(from)).to eq([shown])
      expect(described_class.transferable_purchases(from, purchase_id: removed.id)).to eq([removed])
    end

    it "skips purchases made after the given time" do
      old = owned_purchase(created_at: 2.days.ago)
      owned_purchase

      expect(described_class.transferable_purchases(from, purchased_before: 1.day.ago)).to eq([old])
    end
  end

  describe "#perform" do
    it "moves the purchase and its email, and replaces the download link" do
      purchase = owned_purchase
      url_redirect = create(:url_redirect, purchase:)
      old_token = url_redirect.token

      result = transfer(purchase)

      expect(result.moved.map(&:name)).to eq([purchase.link.name])
      expect(result.skipped).to be_empty
      expect(purchase.reload).to have_attributes(purchaser: to, email: to.email)
      expect(url_redirect.reload.token).not_to eq(old_token)
      expect(from.purchases).to be_empty
    end

    it "keeps a different receipt email and its download link" do
      purchase = owned_purchase
      purchase.update_columns(email: "colleague@example.com")
      url_redirect = create(:url_redirect, purchase:)

      transfer(purchase)

      expect(purchase.reload).to have_attributes(purchaser: to, email: "colleague@example.com")
      expect { url_redirect.reload }.not_to change(url_redirect, :token)
    end

    it "leaves an audit note without emails on both accounts" do
      purchase = owned_purchase
      transfer(purchase)

      [from, to].each do |user|
        note = user.comments.last
        expect(note.comment_type).to eq(Comment::COMMENT_TYPE_NOTE)
        expect(note.content).to eq("Library transfer from user #{from.id} to user #{to.id}. Purchases: #{purchase.id}. Subscriptions: none.")
      end
    end

    it "does nothing the second time" do
      purchase = owned_purchase
      transfer(purchase)

      result = nil
      expect { result = transfer(purchase) }.not_to change(Comment, :count)
      expect(result.moved).to be_empty
      expect(result.skipped).to be_empty
    end

    it "does not touch someone else's purchase" do
      purchase = create(:purchase, purchaser: create(:user))
      expect { transfer(purchase) }.not_to change { purchase.reload.attributes }
    end

    it "requires a different recipient" do
      expect { described_class.new(from:, to: from).perform(Purchase.none) }.to raise_error(ArgumentError)
      expect { described_class.new(from:).perform(Purchase.none) }.to raise_error(ArgumentError)
    end

    it "moves the rest when one purchase breaks" do
      broken = owned_purchase
      fine = owned_purchase
      allow_any_instance_of(described_class).to receive(:move_purchase).and_wrap_original do |original, purchase|
        raise "broken row" if purchase.id == broken.id
        original.call(purchase)
      end
      expect(ErrorNotifier).to receive(:notify).once

      result = described_class.new(from:, to:).perform(described_class.transferable_purchases(from))

      expect(result.moved.flat_map(&:purchases)).to eq([fine])
      expect(result.skipped.flat_map(&:purchases)).to eq([broken])
      expect(broken.reload.purchaser).to eq(from)
      expect(fine.reload.purchaser).to eq(to)
    end

    context "with a bundle" do
      let(:bundle_purchase) { owned_purchase(link: create(:product, :bundle)) }

      before { bundle_purchase.create_artifacts_and_send_receipt! }

      it "moves the whole bundle when one of its products is transferred" do
        products = bundle_purchase.product_purchases.to_a
        expect(products).not_to be_empty

        result = transfer(products.first)

        expect(result.moved.map(&:name)).to eq([bundle_purchase.link.name])
        expect([bundle_purchase, *products].map { _1.reload.purchaser }.uniq).to eq([to])
      end
    end

    context "with a membership" do
      let(:card) { create(:indian_stripe_credit_card) }
      let(:purchase) { owned_purchase(:membership_purchase) }
      let(:subscription) { purchase.subscription }

      before { subscription.update!(user: from, credit_card: card) }

      it "moves the membership and its charges, and never the sender's card" do
        from.update!(credit_card: card)
        charge = owned_purchase(link: purchase.link, subscription:, is_original_subscription_purchase: false)
        subscription.update!(stripe_mandate_id: "mandate_123", renewal_disabled_due_to_indian_card_mandate: true)
        old_token = subscription.refresh_token

        transfer(purchase)

        subscription.reload
        expect(subscription).to have_attributes(
          user: to,
          email: to.email,
          credit_card: nil,
          credit_card_to_charge: nil,
          stripe_mandate_id: nil,
          renewal_disabled_due_to_indian_card_mandate: false
        )
        expect(subscription.token).not_to eq(old_token)
        expect(subscription).to be_alive
        expect([purchase, charge].map { _1.reload.purchaser }).to eq([to, to])
      end

      it "renews on the recipient's saved card" do
        recipient_card = create(:indian_stripe_credit_card)
        to.update!(credit_card: recipient_card)

        transfer(purchase)

        expect(subscription.reload.credit_card_to_charge).to eq(recipient_card)
      end

      it "refuses while a charge is in progress" do
        create(:purchase_in_progress, link: purchase.link, subscription:, purchaser: from, email: from.email)

        expect(transfer(purchase).skipped.first.refusal_reason).to include("payment for this membership is in progress")
        expect(subscription.reload).to have_attributes(user: from, credit_card: card)
      end

      it "refuses after a failed payment" do
        create(:failed_purchase, link: purchase.link, subscription:, purchaser: from, email: from.email, created_at: 1.minute.from_now)

        expect(transfer(purchase).skipped.first.refusal_reason).to include("Ask the sender to update their payment method")
        expect(described_class.new(from:).refusal_reason(purchase)).to include("Update your payment method, then transfer it.")
        expect(subscription.reload.user).to eq(from)
      end

      it "refuses when the subscription is billed to another account" do
        subscription.update!(user: create(:user))

        expect(transfer(purchase).skipped.first.refusal_reason).to include("billed to a different account")
        expect(purchase.reload.purchaser).to eq(from)
      end
    end

    context "with a gifted membership" do
      it "moves the giftee's side and leaves the gifter's alone" do
        gifter_email = "gifter@example.com"
        product = create(:membership_product)
        gift = create(:gift, link: product, gifter_email:, giftee_email: from.email)
        subscription = create(:subscription, link: product, user: nil, credit_card: nil)
        gifter_purchase = create(:membership_purchase, :gift_sender, link: product, subscription:, email: gifter_email, gift_given: gift)
        giftee_purchase = create(:purchase, :gift_receiver, purchaser: from, email: from.email, link: product, subscription:, gift_received: gift, price_cents: 0, is_original_subscription_purchase: false)
        gift.update!(gifter_purchase:, giftee_purchase:)

        transfer(giftee_purchase)

        expect(giftee_purchase.reload).to have_attributes(purchaser: to, email: to.email)
        expect(gift.reload).to have_attributes(giftee_email: to.email, gifter_email:)
        expect(subscription.reload.user).to eq(to)
        expect(gifter_purchase.reload.email).to eq(gifter_email)
      end
    end
  end

  describe "#refusal_reason" do
    subject(:reason) { described_class.new(from:, to:).refusal_reason(purchase) }

    context "with an ordinary purchase" do
      let(:purchase) { owned_purchase }

      it { is_expected.to be_nil }
    end

    context "with a purchase locked by support" do
      let(:purchase) { owned_purchase(is_reassignment_locked: true) }

      it { is_expected.to include("under review") }
    end

    context "when the sender sells the product" do
      let(:purchase) { owned_purchase(link: create(:product, user: from)) }

      it { is_expected.to include("The sender sells this product") }

      it "speaks to the sender before a recipient is chosen" do
        expect(described_class.new(from:).refusal_reason(purchase)).to include("You sell this product, so your own copy")
      end
    end

    context "when the recipient sells the product" do
      let(:purchase) { owned_purchase(link: create(:product, user: to)) }

      it { is_expected.to include("You sell this product, so it can't be transferred to you.") }
    end

    context "with a pre-order that isn't released" do
      let(:purchase) { owned_purchase(:preorder_authorization_purchase) }

      it { is_expected.to include("after it's released") }
    end

    context "with a commission in progress" do
      let(:purchase) { owned_purchase(:commission_deposit_purchase, credit_card: create(:indian_stripe_credit_card)) }

      before { create(:commission, deposit_purchase: purchase) }

      it { is_expected.to include("after it's completed") }
    end

    context "with unpaid installments" do
      let(:purchase) { owned_purchase(:installment_plan_purchase) }

      it { is_expected.to include("after its installments are paid") }
    end
  end
end
