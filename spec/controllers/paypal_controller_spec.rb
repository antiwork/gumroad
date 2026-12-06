# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"

describe PaypalController, :vcr do
  include AffiliateCookie

  let(:window_location) { "https://127.0.0.1:3000/l/test?wanted=true" }
  let(:paypal_auth_token) { "Bearer A21AAF5T7EesDXLWLuLRvWyMYLvqXkVxpL_exqSEColXRRl47BxzjIKhdWgw-rD2NT_hXvDyKa1bz9FBNCP24WDrd33dtD0kg" }

  before do
    allow_any_instance_of(PaypalPartnerRestCredentials).to receive(:auth_token).and_return(paypal_auth_token)
  end

  describe "#billing_agreement_token" do
    before { allow_any_instance_of(PaypalRestApi).to receive(:timestamp).and_return("1572552322") }

    context "when request passes" do
      it "returns a valid billing agreement token id" do
        post :billing_agreement_token, params: { window_location: }

        expect(response.parsed_body["billing_agreement_token_id"]).to be_a(String)
        expect(response.parsed_body["billing_agreement_token_id"]).to_not be(nil)
      end
    end
  end

  describe "#billing_agreement" do
    context "when request is invalid" do
      it "returns nil" do
        post :billing_agreement, params: { billing_agreement_token_id: "invalid_billing_agreement_token_id" }
        expect(response.body).to eq("null")
      end
    end

    context "when request is valid" do
      let(:valid_billing_agreement_token_id) { "BA-7TR16712TA5219609" }

      it "returns a valid billing agreement" do
        post :billing_agreement, params: { billing_agreement_token_id: valid_billing_agreement_token_id }

        expect(response.parsed_body["id"]).to_not be(nil)
        expect(response.parsed_body["id"]).to be_a(String)
      end
    end
  end

  describe "#one_time_order" do
    let(:seller) { create(:named_seller) }
    let!(:merchant_account) { create(:merchant_account_paypal, user: seller, currency: "usd") }
    let(:product) { create(:product, user: seller, price_cents: 2500) }
    let(:params) do
      { permalink: product.unique_permalink, price_cents: 2500, quantity: 1, country: "US", state: "CA", postal_code: "94107" }
    end

    before do
      allow_any_instance_of(User).to receive(:native_paypal_payment_enabled?).and_return(true)
      allow(SalesTaxCalculator).to receive(:new).and_return(
        double(calculate: SalesTaxCalculation.new(price_cents: 2500, tax_cents: 0, zip_tax_rate: nil))
      )
    end

    it "creates the order server-side and returns its id and total" do
      expect(PaypalChargeProcessor).to receive(:create_order) do |purchase_unit_info|
        expect(purchase_unit_info[:merchant_id]).to eq(merchant_account.charge_processor_merchant_id)
        expect(purchase_unit_info[:total]).to eq(25)
        "PAYPAL-ORDER-1"
      end

      post :one_time_order, params:, as: :json

      expect(response).to be_successful
      expect(response.parsed_body).to eq("id" => "PAYPAL-ORDER-1", "total_cents" => 2500)
    end

    it "does not create an order for a permalink that is not a live product" do
      expect(PaypalChargeProcessor).not_to receive(:create_order)

      post :one_time_order, params: params.merge(permalink: "missing"), as: :json

      expect(response).to have_http_status(:not_found)
    end

    it "refuses a cart the server will not build an order for" do
      expect(PaypalChargeProcessor).not_to receive(:create_order)

      post :one_time_order, params: params.merge(quantity: 2), as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to include("single one-time purchase")
    end
  end

  describe "#connect" do
    let(:partner_referral_success_response) do
      {
        success: true,
        redirect_url: "http://dummy-paypal-url.com"
      }
    end

    let(:partner_referral_failure_response) do
      {
        success: false,
        error_message: "Invalid request. Please try again later."
      }
    end

    before do
      @user = create(:user)
      create(:user_compliance_info, user: @user)
      sign_in(@user)
      @user.mark_compliant!(author_name: "ContentModeration")

      allow_any_instance_of(PaypalMerchantAccountManager)
        .to receive(:create_partner_referral).and_return(partner_referral_success_response)
    end

    it "stores the tracking id it sent to PayPal in the session" do
      expect_any_instance_of(PaypalMerchantAccountManager).to receive(:create_partner_referral) do |_, _user, _url, tracking_id:|
        expect(tracking_id).to match(/\A#{@user.external_id}-\h{32}\z/)
        partner_referral_success_response
      end

      get :connect

      expect(session[:paypal_connect_tracking_id]).to match(/\A#{@user.external_id}-\h{32}\z/)
    end

    it_behaves_like "authorize called for action", :get, :connect do
      let(:record) { @user }
      let(:policy_klass) { Settings::Payments::UserPolicy }
      let(:policy_method) { :paypal_connect? }
    end

    context "when logged in user is admin of seller account" do
      let(:admin) { create(:user) }

      before do
        create(:team_membership, user: admin, seller: @user, role: TeamMembership::ROLE_ADMIN)

        cookies.encrypted[:current_seller_id] = @user.id
        sign_in admin
      end

      it_behaves_like "authorize called for action", :get, :connect do
        let(:record) { @user }
        let(:policy_klass) { Settings::Payments::UserPolicy }
        let(:policy_method) { :paypal_connect? }
      end
    end

    it "creates paypal partner-referral for the current user" do
      expect_any_instance_of(PaypalMerchantAccountManager).to receive(:create_partner_referral).and_return(partner_referral_success_response)
      get :connect
    end

    it "returns an error alert if user is from a country where PayPal Connect is not supported" do
      create(:user_compliance_info, user: @user, country: "Egypt")

      get :connect

      expect(response).to redirect_to(checkout_form_path)
      expect(flash[:alert]).to eq("Your PayPal account could not be connected because this PayPal integration is not supported in your country.")
    end

    context "when the user is in China" do
      before do
        create(:user_compliance_info, user: @user, country: "China")
      end

      it "returns an error alert if the user has no PayPal account connected" do
        get :connect

        expect(response).to redirect_to(checkout_form_path)
        expect(flash[:alert]).to eq("Your PayPal account could not be connected because this PayPal integration is not supported in your country.")
      end

      it "creates the partner-referral if the user already has a PayPal account connected" do
        create(:merchant_account_paypal, user: @user, charge_processor_verified_at: Time.current)

        get :connect

        expect(response).to redirect_to(partner_referral_success_response[:redirect_url])
      end
    end

    it "returns an error alert if user is not allowed to connect their PayPal account" do
      @user.update!(payment_address: "")

      get :connect

      expect(response).to redirect_to(checkout_form_path)
      expect(flash[:alert]).to eq("Your PayPal account could not be connected because you do not meet the eligibility requirements.")
    end

    context "when response is success" do
      it "redirects to the paypal url" do
        get :connect
        expect(response).to redirect_to(partner_referral_success_response[:redirect_url])
      end
    end

    context "when response is failure" do
      before do
        allow_any_instance_of(PaypalMerchantAccountManager)
          .to receive(:create_partner_referral).and_return(partner_referral_failure_response)
        get :connect
      end

      it "redirects to the checkout form path" do
        expect(response).to redirect_to(checkout_form_path)
      end

      it "show error in flash" do
        expect(flash[:notice]).to eq("Invalid request. Please try again later.")
      end
    end
  end

  describe "#disconnect" do
    before do
      @user = create(:user)
      sign_in(@user)
      @merchant_account = create(:merchant_account, user: @user,
                                                    charge_processor_merchant_id: "PaypalAccountID",
                                                    charge_processor_id: "paypal",
                                                    charge_processor_verified_at: Time.current,
                                                    charge_processor_alive_at: Time.current)
    end

    it_behaves_like "authorize called for action", :post, :disconnect do
      let(:record) { @user }
      let(:policy_klass) { Settings::Payments::UserPolicy }
      let(:policy_method) { :paypal_connect? }
    end

    context "when logged in user is admin of seller account" do
      let(:admin) { create(:user) }

      before do
        create(:team_membership, user: admin, seller: @user, role: TeamMembership::ROLE_ADMIN)

        cookies.encrypted[:current_seller_id] = @user.id
        sign_in admin
      end

      it_behaves_like "authorize called for action", :post, :disconnect do
        let(:record) { @user }
        let(:policy_klass) { Settings::Payments::UserPolicy }
        let(:policy_method) { :paypal_connect? }
      end
    end

    it "redirects if logged_in_user is not present" do
      sign_out(@user)

      post :disconnect

      expect(response).to redirect_to(login_url(next: request.path))
    end

    it "marks the paypal merchant account as deleted but does not clear the charge processor merchant id" do
      expect(@user.merchant_account(PaypalChargeProcessor.charge_processor_id).charge_processor_merchant_id).to eq("PaypalAccountID")

      post :disconnect

      expect(@user.merchant_account(PaypalChargeProcessor.charge_processor_id)).to be(nil)
      expect(@merchant_account.reload.charge_processor_merchant_id).to eq("PaypalAccountID")
    end

    it "allows disconnecting a paypal merchant account that is not charge_processor_alive" do
      @merchant_account.charge_processor_alive_at = nil
      @merchant_account.save!
      expect(@user.merchant_account(PaypalChargeProcessor.charge_processor_id)).to be(nil)
      expect(@user.merchant_accounts.alive.where(charge_processor_id: PaypalChargeProcessor.charge_processor_id).last.charge_processor_merchant_id).to eq("PaypalAccountID")

      post :disconnect

      expect(@user.merchant_account(PaypalChargeProcessor.charge_processor_id)).to be(nil)
      expect(@user.merchant_accounts.alive.where(charge_processor_id: PaypalChargeProcessor.charge_processor_id).count).to eq(0)
      expect(@merchant_account.reload.charge_processor_merchant_id).to eq("PaypalAccountID")
    end

    it "does nothing and redirects to the checkout form page if paypal disconnect is not allowed" do
      allow_any_instance_of(User).to receive(:paypal_disconnect_allowed?).and_return(false)

      post :disconnect
      expect(@user.merchant_account(PaypalChargeProcessor.charge_processor_id).charge_processor_merchant_id).to eq("PaypalAccountID")
      expect(response).to redirect_to(checkout_form_url)
      expect(flash[:notice]).to eq("You cannot disconnect your PayPal account because it is being used for active subscription or preorder payments.")
    end
  end
end
