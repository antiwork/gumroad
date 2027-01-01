# frozen_string_literal: true

require "spec_helper"

describe EarlyPayoutsController do
  let(:seller) { create(:user) }
  let(:early_payouts_service) { instance_double(EarlyPayoutsService) }

  before do
    sign_in seller
    allow(EarlyPayoutsService).to receive(:new).with(seller).and_return(early_payouts_service)
  end

  describe "#create" do
    it "sends the payout for the balance the seller confirmed" do
      expect(early_payouts_service).to receive(:perform).with(expected_amount_cents: 60_00).and_return({ success: true })

      post :create, params: { amount_cents: 60_00 }

      expect(response).to redirect_to(balance_path)
      expect(flash[:notice]).to eq("Your early payout is on its way.")
    end

    it "shows why the payout was not sent" do
      allow(early_payouts_service).to receive(:perform).and_return({ success: false, error: "Error message" })

      post :create, params: { amount_cents: 60_00 }

      expect(response).to redirect_to(balance_path)
      expect(flash[:alert]).to eq("Error message")
    end

    it "treats a missing or malformed amount as no confirmed balance" do
      expect(early_payouts_service).to receive(:perform).with(expected_amount_cents: nil).exactly(3).times.and_return({ success: false, error: "Error message" })

      post :create
      post :create, params: { amount_cents: "60.00" }
      post :create, params: { amount_cents: { "x" => "6000" } }

      expect(flash[:alert]).to eq("Error message")
    end
  end
end
