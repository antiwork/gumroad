# frozen_string_literal: true

require "spec_helper"

describe Purchase::BaseService do
  let(:service_class) do
    Class.new(described_class) do
      def initialize(purchase) = @purchase = purchase
      def run = handle_purchase_success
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
