# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe Library::TransfersController, type: :controller, inertia: true do
  it_behaves_like "inherits from Sellers::BaseController"

  let(:sender) { create(:user) }
  let(:recipient) { create(:user, email: "new@example.com") }
  let!(:purchase) { create(:purchase, purchaser: sender, email: sender.email) }

  before { Feature.activate(LibraryTransfer::FEATURE) }

  def offer(purchase: nil)
    LibraryTransfer.create!(sender:, to_email: recipient.email, purchase:)
  end

  describe "authorization" do
    before { sign_in sender }

    { create: :post, destroy: :delete, show: :get, accept: :post }.each do |action, verb|
      it_behaves_like "authorize called for action", verb, action do
        let(:record) { Purchase }
        let(:policy_klass) { PurchasePolicy }
        let(:policy_method) { :transfer? }
        let(:request_params) { { token: "token" } }
      end
    end
  end

  describe "POST create" do
    before { sign_in sender }

    def expect_refusal(message, **params)
      expect { post :create, params: }.not_to have_enqueued_mail
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_message"]).to include(message)
      expect(LibraryTransfer.pending_for(sender)).to be_nil
    end

    it "offers one product and emails both people" do
      expect { post :create, params: { to_email: " New@Example.com ", purchase_id: purchase.external_id } }
        .to have_enqueued_mail(LibraryTransferMailer, :invite)
        .and have_enqueued_mail(LibraryTransferMailer, :requested)

      expect(response).to be_successful
      expect(LibraryTransfer.pending_for(sender)).to have_attributes(to_email: "new@example.com", purchase_id: purchase.id)
      expect(purchase.reload.purchaser).to eq(sender)
    end

    it "offers everything only when asked to" do
      post :create, params: { to_email: "new@example.com", everything: true }

      expect(response).to be_successful
      expect(LibraryTransfer.pending_for(sender)).to be_everything
    end

    it "refuses bad requests" do
      expect_refusal("valid email address", to_email: "nope", everything: true)
      expect_refusal("different email address", to_email: sender.email.upcase, everything: true)
      expect_refusal("nothing to transfer", to_email: "new@example.com")
      expect_refusal("can't be transferred", to_email: "new@example.com", purchase_id: "nope")
      expect_refusal("can't be transferred", to_email: "new@example.com", purchase_id: create(:purchase).external_id)
    end

    it "explains why a product can't move" do
      purchase.update!(is_reassignment_locked: true)
      expect_refusal("under review", to_email: "new@example.com", purchase_id: purchase.external_id)
    end

    it "refuses when the feature is off" do
      Feature.deactivate(LibraryTransfer::FEATURE)
      expect_refusal("aren't available", to_email: "new@example.com", everything: true)
    end

    it "refuses an unconfirmed sender" do
      sender.update_columns(confirmed_at: nil)
      expect_refusal("confirm your email", to_email: "new@example.com", everything: true)
    end

    it "refuses a sender whose first email address isn't confirmed yet" do
      sender.update_columns(email: nil, unconfirmed_email: "sender@example.com")
      expect_refusal("confirm your email", to_email: "new@example.com", everything: true)
    end

    it "stops after the daily limit" do
      LibraryTransfer::DAILY_LIMIT.times { LibraryTransfer.reserve_daily_send(sender) }
      expect_refusal("too many transfers", to_email: "new@example.com", everything: true)
    end
  end

  describe "DELETE destroy" do
    it "cancels the sender's offer" do
      transfer = offer
      sign_in sender

      delete :destroy

      expect(response).to be_successful
      expect(LibraryTransfer.find(transfer.token)).to be_nil
    end
  end

  describe "GET show" do
    def props
      inertia.props.deep_symbolize_keys.slice(:status, :transfer)
    end

    it "sends a signed-out visitor to login and back" do
      token = offer.token
      get :show, params: { token: }
      expect(response).to redirect_to(login_path(next: library_transfer_path(token)))
    end

    it "shows the recipient what they'd accept" do
      product = create(:membership_product_with_preset_tiered_pricing)
      membership = create(:membership_purchase, link: product, tier: product.tiers.first, price_cents: 300, purchaser: sender, email: sender.email)
      membership.subscription.update!(user: sender)
      token = offer.token
      sign_in recipient

      get :show, params: { token: }

      expect(inertia.component).to eq("Library/Transfer")
      expect(props[:status]).to eq("ready")
      expect(props[:transfer]).to include(token:, sender_email: sender.email, everything: true, product_count: 2, has_saved_card: false)
      expect(props[:transfer][:product_names]).to eq([membership.link.name, purchase.link.name])
      expect(props[:transfer][:memberships]).to match([{ name: membership.link.name, price: "$3 a month", renews_on: membership.subscription.end_time_of_subscription.to_date.to_fs(:long) }])
    end

    it "shows a business membership at the price without the tax that it does not pay" do
      membership = create(:membership_purchase, price_cents: 10_00, purchaser: sender, email: sender.email)
      membership.update!(was_priced_tax_inclusive: true, business_tax_removed_rate: "0.25")
      membership.subscription.update!(user: sender)
      sign_in recipient

      get :show, params: { token: offer(purchase: membership).token }

      expect(props[:transfer][:memberships]).to match([a_hash_including(price: "$8 a month")])
    end

    it "shows nothing about the offer to anyone else" do
      token = offer.token

      sign_in create(:user)
      get :show, params: { token: }
      expect(props).to eq(status: "wrong_account", transfer: nil)

      sign_in sender
      get :show, params: { token: }
      expect(props).to eq(status: "own", transfer: nil)
    end

    it "asks an unconfirmed recipient to confirm first" do
      recipient.update_columns(confirmed_at: nil)
      sign_in recipient
      get :show, params: { token: offer.token }
      expect(props).to eq(status: "unconfirmed", transfer: nil)
    end

    it "is unavailable once cancelled, switched off, or sent by a suspended account" do
      transfer = offer
      sign_in recipient

      Feature.deactivate(LibraryTransfer::FEATURE)
      get :show, params: { token: transfer.token }
      expect(props[:status]).to eq("unavailable")

      Feature.activate(LibraryTransfer::FEATURE)
      sender.update_columns(user_risk_state: "suspended_for_fraud")
      get :show, params: { token: transfer.token }
      expect(props[:status]).to eq("unavailable")

      sender.update_columns(user_risk_state: "compliant")
      LibraryTransfer.cancel_pending_for(sender)
      get :show, params: { token: transfer.token }
      expect(props[:status]).to eq("unavailable")
    end

    it "doesn't list a free membership as something to pay for" do
      membership = create(:membership_purchase, price_cents: 0, purchaser: sender, email: sender.email)
      membership.subscription.update!(user: sender)
      sign_in recipient

      get :show, params: { token: offer(purchase: membership).token }

      expect(props[:transfer]).to include(product_names: [membership.link.name], memberships: [])
    end

    it "lists a bundle once, since it moves whole" do
      bundle_purchase = create(:purchase, link: create(:product, :bundle), purchaser: sender, email: sender.email)
      bundle_purchase.create_artifacts_and_send_receipt!
      sign_in recipient

      get :show, params: { token: offer(purchase: bundle_purchase.product_purchases.first).token }
      expect(props[:transfer]).to include(product_names: [bundle_purchase.link.name], product_count: 1)

      get :show, params: { token: offer.token }
      expect(props[:transfer]).to include(product_names: [bundle_purchase.link.name, purchase.link.name], product_count: 2)
    end
  end

  describe "POST accept" do
    it "moves one product right away" do
      token = offer(purchase:).token
      sign_in recipient

      post :accept, params: { token: }

      expect(response).to redirect_to(library_path)
      expect(flash[:notice]).to eq("Transfer accepted.")
      expect(purchase.reload.purchaser).to eq(recipient)
      expect(LibraryTransfer.find(token)).to be_nil
    end

    it "moves everything in the background" do
      transfer = offer
      sign_in recipient

      post :accept, params: { token: transfer.token }

      expect(response).to redirect_to(library_path)
      expect(CompleteLibraryTransferJob).to have_enqueued_sidekiq_job(sender.id, recipient.id, transfer.requested_at.to_i)
    end

    it "moves nothing for anyone but the recipient" do
      token = offer(purchase:).token

      [create(:user), sender].each do |user|
        sign_in user
        post :accept, params: { token: }
        expect(response).to redirect_to(library_transfer_path(token))
      end

      expect(purchase.reload.purchaser).to eq(sender)
      expect(LibraryTransfer.find(token)).to be_present
    end

    it "moves nothing after the feature is switched off" do
      token = offer(purchase:).token
      Feature.deactivate(LibraryTransfer::FEATURE)
      sign_in recipient

      post :accept, params: { token: }

      expect(purchase.reload.purchaser).to eq(sender)
    end

    it "explains a refusal and keeps the link working" do
      token = offer(purchase:).token
      purchase.update!(is_reassignment_locked: true)
      sign_in recipient

      post :accept, params: { token: }

      expect(response).to redirect_to(library_transfer_path(token))
      expect(flash[:alert]).to include("under review")
      expect(LibraryTransfer.find(token)).to be_present
      expect(purchase.reload.purchaser).to eq(sender)
    end
  end
end
