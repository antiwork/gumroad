# frozen_string_literal: true

require "spec_helper"

describe Purchase::BaseService do
  let(:service_class) do
    Class.new(described_class) do
      def initialize(purchase) = @purchase = purchase
      def run = handle_purchase_success
    end
  end

  describe "#handle_purchase_success charge limit" do
    let(:product) { create(:membership_product, duration_in_months: 6) }

    def subscription_after_success(**attrs)
      purchase = create(:purchase_in_progress, link: product, price: product.default_price, is_original_subscription_purchase: true, **attrs)
      service_class.new(purchase).run
      purchase.reload.subscription
    end

    it "ends a fixed-length membership after its configured charges" do
      subscription = subscription_after_success

      expect(subscription.charge_occurrence_count).to eq(6)
      expect(subscription).to have_fixed_length
    end

    it "leaves the membership open-ended when its buyer chose to renew" do
      subscription = subscription_after_success(renews_after_duration: true)

      expect(subscription.charge_occurrence_count).to be_nil
      expect(subscription).not_to have_fixed_length
    end
  end

  describe "#handle_purchase_success integrations" do
    it "enqueues ActivateIntegrationsWorker for a normal purchase only" do
      purchase = create(:purchase_in_progress)
      service_class.new(purchase).run
      expect(ActivateIntegrationsWorker.jobs.map { _1["args"] }).to eq([[purchase.id]])
    end

    it "enqueues ActivateIntegrationsWorker for the giftee purchase of a gift sender" do
      gift = create(:gift, gift_note: "x", giftee_email: "giftee@example.com", gifter_email: "gifter@example.com")
      gifter_purchase = create(:purchase_in_progress, link: gift.link, is_gift_sender_purchase: true, gift_given: gift)
      giftee_purchase = create(:purchase, link: gift.link, is_gift_receiver_purchase: true, gift_received: gift, purchase_state: "in_progress", email: "giftee@example.com")
      ActivateIntegrationsWorker.jobs.clear
      service_class.new(gifter_purchase.reload).run
      expect(ActivateIntegrationsWorker.jobs.map { _1["args"] }).to contain_exactly([gifter_purchase.id], [giftee_purchase.id])
    end
  end
end
