# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe Settings::PaymentsController, :vcr, type: :controller, inertia: true do
  it_behaves_like "inherits from Sellers::BaseController"

  let(:seller) { create(:named_seller) }

  before :each do
    create(:user_compliance_info, country: "United States", user: seller)
    allow_any_instance_of(User).to receive(:external_id).and_return("6")
  end

  before do
    sign_in seller
  end

  context "when logged in user is admin of seller account" do
    include_context "with user signed in as admin for seller"

    it_behaves_like "authorize called for controller", Settings::Payments::UserPolicy do
      let(:record) { seller }
    end
  end

  describe "GET show" do
    include_context "with user signed in as admin for seller"

    before do
      seller.check_merchant_account_is_linked = true
      seller.save!
    end

    it "returns http success and renders Inertia component" do
      get :show

      expect(response).to be_successful
      expect(inertia.component).to eq("Settings/Payments/Show")
      settings_presenter = SettingsPresenter.new(pundit_user: controller.pundit_user)
      expected_props = settings_presenter.payments_props(remote_ip: request.remote_ip)
      # Compare only the expected props from inertia.props (ignore shared props)
      actual_props = inertia.props.slice(*expected_props.keys)
      # Convert actual countries hash keys from symbols to strings to match presenter output
      # Inertia RSpec helper returns symbol keys, but presenter uses string keys
      actual_props[:countries] = actual_props[:countries].transform_keys(&:to_s) if actual_props[:countries] && actual_props[:countries].keys.first.is_a?(Symbol)
      actual_props[:person_countries] = actual_props[:person_countries].transform_keys(&:to_s) if actual_props[:person_countries]
      actual_props[:representative_countries] = actual_props[:representative_countries].transform_keys(&:to_s) if actual_props[:representative_countries]
      expect(actual_props).to eq(expected_props)
    end

    describe "live business type reconcile" do
      it "queues one reconcile per seller per throttle window" do
        create(:merchant_account, user: seller)
        allow(ReconcileStripeLiveBusinessTypeJob).to receive(:perform_async)

        2.times { get :show }

        expect(ReconcileStripeLiveBusinessTypeJob).to have_received(:perform_async).with(seller.id).once
        expect($redis.ttl(RedisKey.stripe_live_business_type_reconcile_throttle(seller.id))).to be_within(5).of(1.hour.to_i)
      end

      it "queues nothing for a business seller" do
        create(:merchant_account, user: seller)
        seller.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_business, user: seller)

        get :show

        expect(ReconcileStripeLiveBusinessTypeJob.jobs.size).to eq(0)
      end

      it "queues nothing for a seller paid through their own connected Stripe account" do
        create(:merchant_account, user: seller)
        create(:merchant_account_stripe_connect, user: seller)

        get :show

        expect(ReconcileStripeLiveBusinessTypeJob.jobs.size).to eq(0)
      end

      it "queues nothing for a seller without a Gumroad-managed Stripe account" do
        get :show

        expect(ReconcileStripeLiveBusinessTypeJob.jobs.size).to eq(0)
      end

      it "still renders the page when Redis fails" do
        create(:merchant_account, user: seller)
        allow($redis).to receive(:set).and_call_original
        allow($redis).to receive(:set).with(RedisKey.stripe_live_business_type_reconcile_throttle(seller.id), any_args)
                                      .and_raise(Redis::CannotConnectError)
        expect(ErrorNotifier).to receive(:notify).with(an_instance_of(Redis::CannotConnectError), context: { user_id: seller.id })

        get :show

        expect(response).to be_successful
        expect(ReconcileStripeLiveBusinessTypeJob.jobs.size).to eq(0)
      end
    end

    describe "account_status prop" do
      it "does not show section for compliant user with no issues" do
        seller.mark_compliant!(author_name: "test")

        get :show

        account_status = inertia.props[:account_status]
        expect(account_status[:show_section]).to be false
        expect(account_status[:is_suspended]).to be false
        expect(account_status[:suspension_reason]).to be_nil
        expect(account_status).not_to have_key(:is_under_review)
      end

      it "shows section for user on probation" do
        seller.put_on_probation!(author_name: "test")

        get :show

        account_status = inertia.props[:account_status]
        expect(account_status[:show_section]).to be true
        expect(account_status[:is_suspended]).to be false
        expect(account_status[:suspension_reason]).to be_nil
        expect(account_status[:gumroad_status]).to include("under review")
        expect(account_status).not_to have_key(:is_under_review)
      end

      it "shows section for suspended user with reason" do
        seller.flag_for_tos_violation!(author_name: "test", bulk: true)
        seller.suspend_for_tos_violation!(author_name: "test", bulk: true)

        get :show

        account_status = inertia.props[:account_status]
        expect(account_status[:show_section]).to be true
        expect(account_status[:is_suspended]).to be true
        expect(account_status[:suspension_reason]).to eq("Your account has been suspended for a policy violation.")
      end

      it "shows section for user with fraud suspension" do
        seller.flag_for_fraud!(author_name: "test")
        seller.suspend_for_fraud!(author_name: "test")

        get :show

        account_status = inertia.props[:account_status]
        expect(account_status[:show_section]).to be true
        expect(account_status[:is_suspended]).to be true
        expect(account_status[:suspension_reason]).to eq("Your account has been suspended due to fraudulent activity.")
      end

      it "shows section when payouts are paused internally" do
        seller.update!(payouts_paused_internally: true, payouts_paused_by: "admin")

        get :show

        account_status = inertia.props[:account_status]
        expect(account_status[:show_section]).to be true
      end

      it "shows section with compliance actions when there are pending requests" do
        request = create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::TAX_ID)
        request.verification_error = { "message" => "Please provide your tax ID" }
        request.save!

        get :show

        account_status = inertia.props[:account_status]
        expect(account_status[:show_section]).to be true
        expect(account_status[:compliance_actions]).to include(message: "Please provide your tax ID.", href: nil)
      end
    end
  end

  describe "PUT update with an existing Stripe account" do
    it "sends a changed tax ID without recording or sending a new terms acceptance" do
      account = create(:merchant_account, user: seller)
      info = seller.alive_user_compliance_info
      create(:tos_agreement, user: seller, created_at: 30.days.ago)
      stripe_account = Stripe::Account.construct_from(
        id: account.charge_processor_merchant_id, object: "account", country: "US", business_type: "individual",
        metadata: { user_compliance_info_id: info.external_id }, capabilities: {}, requirements: { currently_due: [], past_due: [] }
      )
      allow(Stripe::Account).to receive(:retrieve).with(stripe_account.id).and_return(stripe_account)
      expect(Stripe::Account).to receive(:update).with(stripe_account.id, hash_excluding(:tos_acceptance)) do |_id, attributes|
        expect(attributes.dig(:individual, :id_number)).to eq("222334444")
        expect(attributes[:metadata]).not_to have_key(:tos_agreement_id)
        stripe_account
      end

      expect do
        put :update, params: { user: { individual_tax_id: "222334444" } }
      end.not_to change { seller.tos_agreements.count }
      expect(flash[:notice]).to eq("Thanks! You're all set.")
    end
  end

  describe "PUT update" do
    let(:user) { seller }

    before do
      create(:user_compliance_info_empty, country: "United States", user:)
    end

    let(:params) do
      {
        first_name: "barnabas",
        last_name: "barnabastein",
        street_address: "123 barnabas st",
        city: "barnabasville",
        state: "NY",
        zip_code: "94104",
        dba: "barnie",
        is_business: "off",
        ssn_last_four: "6789",
        dob_month: "3",
        dob_day: "4",
        dob_year: "1955",
        phone: "+1#{GUMROAD_MERCHANT_DESCRIPTOR_PHONE_NUMBER.tr("()-", "")}",
      }
    end

    let!(:request_1) { create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::LegalEntity::Address::STREET) }
    let!(:request_2) { create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Business::Address::STREET) }
    let!(:request_3) { create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::Address::STREET) }
    let!(:request_4) { create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Business::TAX_ID) }

    before do
      allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info).and_return(true)
    end

    def expect_save_success_flash_message
      expect(flash[:notice]).to eq("Thanks! You're all set.")
    end

    # gumroad-private#6228: these saves stored nothing and were answered "Thanks! You're all set."
    describe "bank details that cannot be saved, from a seller with no bank account on file" do
      it "asks for the account number when only the holder name was sent" do
        put :update, params: { user: params, bank_account: { type: AchAccount.name, account_holder_full_name: "Synthetic Holder" } }

        expect(flash[:notice]).to be_blank
        expect(session[:inertia_errors][:base]).to eq(["Please enter your account number."])
        expect(session[:inertia_errors][:field]).to eq("account_number")
        expect(user.reload.bank_accounts.alive).to be_empty
        expect(user.alive_user_compliance_info.first_name).not_to eq("barnabas")
      end

      it "refuses an account number sent without an account type" do
        put :update, params: { user: params, bank_account: { account_holder_full_name: "Synthetic Holder", account_number: "000123456789", account_number_confirmation: "000123456789" } }

        expect(flash[:notice]).to be_blank
        expect(session[:inertia_errors][:base]).to eq(["Your bank account wasn't saved. Reload the page and enter your details again."])
        expect(user.reload.bank_accounts.alive).to be_empty
      end
    end

    describe "bank details that cannot be saved, from a seller with a bank account on file" do
      it "refuses a holder name sent without an account type instead of answering success" do
        bank_account = create(:ach_account, user:)

        put :update, params: { user: params, bank_account: { account_holder_full_name: "Synthetic Holder" } }

        expect(flash[:notice]).to be_blank
        expect(session[:inertia_errors][:base]).to eq(["Your bank account wasn't saved. Reload the page and enter your details again."])
        expect(bank_account.reload.account_holder_full_name).not_to eq("Synthetic Holder")
      end

      it "saves the rest of the page when the stored holder name comes back with no account type" do
        create(:merchant_account, user: seller)
        bank_account = create(:ach_account, user:)

        put :update, params: { user: params, bank_account: { account_holder_full_name: bank_account.account_holder_full_name }, payout_frequency: "monthly" }

        expect(session[:inertia_errors]).to be_blank
        expect(seller.reload.payout_frequency).to eq("monthly")
      end
    end

    # Sentry GUMROAD-2HC: an unknown bank account type raised a bare RuntimeError (500).
    describe "unknown bank account type" do
      it "answers with the reload message instead of raising when a holder name is sent" do
        create(:merchant_account, user: seller)
        bank_account = create(:ach_account, user:)

        put :update, params: { user: params, bank_account: { type: "invalid-type", account_holder_full_name: "Synthetic Holder" } }

        expect(response).to redirect_to(settings_payments_path)
        expect(session[:inertia_errors][:base]).to eq(["Your bank account wasn't saved. Reload the page and enter your details again."])
        expect(bank_account.reload.account_holder_full_name).not_to eq("Synthetic Holder")
      end

      it "answers with the reload message instead of raising when an account number is sent" do
        put :update, params: { user: params, bank_account: { type: "invalid-type", account_holder_full_name: "Synthetic Holder", account_number: "000123456789", account_number_confirmation: "000123456789" } }

        expect(response).to redirect_to(settings_payments_path)
        expect(session[:inertia_errors][:base]).to eq(["Your bank account wasn't saved. Reload the page and enter your details again."])
        expect(user.reload.bank_accounts.alive).to be_empty
      end
    end

    # Sentry GUMROAD-2NK: `bank_account` sent as a bare String raised TypeError at
    # `params[:bank_account][:account_number]`. A card sent as a String, a payment_address sent
    # as an Array and a user sent as a String raised the same way further down the action.
    describe "payout method params sent in a non-object shape" do
      it "ignores a bank_account sent as a String and saves the rest of the page" do
        put :update, params: { user: params, bank_account: "btok_synthetic" }

        expect_save_success_flash_message
        expect(user.reload.bank_accounts.alive).to be_empty
        expect(user.alive_user_compliance_info.first_name).to eq("barnabas")
      end

      it "ignores a bank_account sent as an Array" do
        put :update, params: { user: params, bank_account: ["btok_synthetic"] }

        expect_save_success_flash_message
        expect(user.reload.bank_accounts.alive).to be_empty
      end

      it "ignores a card sent as a String" do
        put :update, params: { user: params, card: "tok_synthetic" }

        expect_save_success_flash_message
        expect(user.reload.bank_accounts.alive).to be_empty
      end

      it "ignores a payment_address sent as an Array" do
        put :update, params: { user: params, payment_address: ["new-paypal@example.com"] }

        expect_save_success_flash_message
        expect(user.reload.payment_address).not_to eq(["new-paypal@example.com"])
      end

      it "ignores a user sent as a String" do
        put :update, params: { user: "not-a-object" }

        expect(response).to redirect_to(settings_payments_path)
        expect(user.reload.alive_user_compliance_info.first_name).not_to eq("barnabas")
      end

      it "ignores tax ids sent as an Array or a Hash and saves the rest of the page" do
        put :update, params: { user: params.merge(individual_tax_id: ["222334444"], ssn_last_four: ["6789"]) }
        expect_save_success_flash_message
        expect(user.reload.alive_user_compliance_info.first_name).to eq("barnabas")
        expect(user.alive_user_compliance_info.individual_tax_id).to be_blank

        put :update, params: { user: params.merge(business_tax_id: { a: "123456789" }, is_business: "on", individual_tax_id: "222334444") }
        expect_save_success_flash_message
        expect(user.reload.alive_user_compliance_info.business_tax_id).to be_blank
      end

      it "ignores a date of birth sent as an Array or a Hash instead of raising" do
        put :update, params: { user: params.merge(dob_year: ["1955"]) }
        expect_save_success_flash_message
        expect(user.reload.alive_user_compliance_info.birthday).to be_nil

        put :update, params: { user: params.merge(dob_month: { a: "3" }) }
        expect_save_success_flash_message

        put :update, params: { user: params.merge(dob_year: ["1955"]), payment_address: "kept@example.com" }, as: :json
        expect(response).to redirect_to(settings_payments_path)
        expect(user.reload.alive_user_compliance_info.birthday).to be_nil
      end

      it "ignores an updated_country_code sent as an Array and keeps the country" do
        put :update, params: { user: params.merge(updated_country_code: ["GB"]) }

        expect_save_success_flash_message
        expect(user.reload.alive_user_compliance_info.country).to eq("United States")
      end

      it "ignores text fields sent as an Array or a Hash" do
        put :update, params: { user: params.merge(first_name: ["arr"], city: { a: "x" }, nationality: ["US"]) }

        expect_save_success_flash_message
        expect(user.reload.alive_user_compliance_info.first_name).to be_blank
        expect(user.alive_user_compliance_info.city).to be_blank
        expect(user.alive_user_compliance_info.nationality).to be_blank
      end

      it "ignores a date of birth sent as a JSON boolean" do
        put :update, params: { user: params.except(:ssn_last_four).merge(dob_year: true) }, as: :json

        expect_save_success_flash_message
        expect(user.reload.alive_user_compliance_info.birthday).to be_nil
        expect(user.alive_user_compliance_info.first_name).to eq("barnabas")
      end

      it "ignores an individual tax id sent as a JSON number" do
        put :update, params: { user: params.except(:ssn_last_four).merge(individual_tax_id: 222334444) }, as: :json

        expect_save_success_flash_message
        expect(user.reload.alive_user_compliance_info.individual_tax_id).to be_blank
        expect(user.alive_user_compliance_info.first_name).to eq("barnabas")
      end
    end

    describe "US outlying area handling (issue #394)" do
      def expect_territory_rejection_error
        expect(session[:inertia_errors][:base]).to include(
          a_string_matching(/Puerto Rico is not a valid compliance country/)
        )
      end

      it "rejects updated_country_code=PR" do
        put :update, params: { user: params.merge(updated_country_code: "PR") }
        expect_territory_rejection_error
      end

      it "rejects user[country]=PR via the compliance update" do
        put :update, params: { user: params.merge(country: "PR", is_business: true) }
        expect_territory_rejection_error
      end

      it "rejects user[business_country]=PR via the compliance update" do
        put :update, params: { user: params.merge(business_country: "PR", is_business: true) }
        expect_territory_rejection_error
      end

      %w[AS GU MP UM VI].each do |territory|
        it "allows user[country]=#{territory} because it is a valid PayPal payout country" do
          put :update, params: { user: params.merge(country: territory, is_business: true) }
          expect(session[:inertia_errors][:base]).to be_blank if session[:inertia_errors].present?
          expect(session.dig(:inertia_errors, :base) || []).not_to include(
            a_string_matching(/not a valid compliance country/)
          )
        end

        it "allows user[business_country]=#{territory} via the compliance update" do
          put :update, params: { user: params.merge(business_country: territory, is_business: true) }
          expect(session.dig(:inertia_errors, :base) || []).not_to include(
            a_string_matching(/not a valid compliance country/)
          )
        end
      end

      it "allows a normal US compliance update through unchanged" do
        put :update, params: { user: params.merge(country: "US") }
        expect(session[:inertia_errors]).to be_blank
      end

      it "lets an unmigrated PR seller update non-country settings (the form echoes their existing country=PR)" do
        pr_seller = create(:user, email: "pr-seller-#{SecureRandom.hex(4)}@example.com")
        create(:user_compliance_info_empty, user: pr_seller, country: "Puerto Rico")
        sign_in pr_seller

        put :update, params: { user: params.merge(country: "PR", first_name: "Sofia") }

        expect(session[:inertia_errors]).to be_blank
      end

      it "rejects a US seller attempting to change their business_country to PR while submitting a non-PR personal country" do
        put :update, params: { user: params.merge(country: "US", business_country: "PR", is_business: true) }
        expect_territory_rejection_error
      end
    end

    describe "French overseas department handling" do
      def expect_france_rejection_error
        expect(session[:inertia_errors][:base]).to include(
          a_string_matching(/Select France instead/)
        )
      end

      def expect_switch_rejection_error
        expect(session[:inertia_errors][:base]).to eq([Settings::PaymentsController::FRENCH_OVERSEAS_DEPARTMENT_SWITCH_MESSAGE])
      end

      it "rejects updated_country_code=GF with a message naming France" do
        put :update, params: { user: params.merge(updated_country_code: "GF") }
        expect_france_rejection_error
      end

      it "rejects user[country]=GP when the business has no country of its own, and user[business_country]=MQ" do
        put :update, params: { user: params.merge(country: "GP", is_business: true) }
        expect_france_rejection_error
        session.delete(:inertia_errors)
        put :update, params: { user: params.merge(business_country: "MQ", is_business: true) }
        expect_france_rejection_error
      end

      def make_french_business
        user.alive_user_compliance_info.dup_and_save! do |info|
          info.is_business = true
          info.business_country = "France"
        end
      end

      %w[GP GF].each do |department|
        it "lets the representative of a French business live in #{department}, while payouts follow the business country" do
          make_french_business

          put :update, params: { user: params.merge(is_business: true, business_country: "FR", country: department, business_name: "Barnabas SAS", business_street_address: "8 rue de la Paix", business_city: "Paris", business_zip_code: "75002", business_type: UserComplianceInfo::BusinessTypes::CORPORATION) }

          expect(session[:inertia_errors]).to be_blank
          expect_save_success_flash_message
          compliance_info = user.reload.alive_user_compliance_info
          expect(compliance_info.country).to eq(Compliance::Countries.mapping[department])
          expect(compliance_info.business_country).to eq("France")
          expect(compliance_info.legal_entity_country_code).to eq("FR")
          expect(user.reload.native_payouts_supported?).to be(true)
          expect(user.no_payout_rail_in_compliance_country?).to be(false)
        end
      end

      it "lets an existing French business move its representative to MQ without resending the business country" do
        make_french_business

        put :update, params: { user: params.merge(is_business: true, country: "MQ") }

        expect(session[:inertia_errors]).to be_blank
        expect(user.reload.alive_user_compliance_info.country).to eq("Martinique")
      end

      it "rejects switching a French business with a GP representative to individual, which would make GP the legal country" do
        make_french_business
        put :update, params: { user: params.merge(is_business: true, business_country: "FR", country: "GP") }, as: :json
        expect(session[:inertia_errors]).to be_blank

        # The form sends JSON, where `is_business: false` leaves the stored representative country in place.
        [
          params.merge(is_business: false, business_country: "FR", country: "GP"),
          params.merge(is_business: false, business_country: "FR", country: "FR"),
          params.merge(is_business: false, business_country: "FR", country: "GP", updated_country_code: "FR"),
          params.merge(is_business: false),
        ].each do |user_params|
          session.delete(:inertia_errors)
          put :update, params: { user: user_params }, as: :json
          expect_switch_rejection_error
        end
        session.delete(:inertia_errors)
        put :update, params: { user: params.merge(is_business: false, country: "GP") }
        expect_switch_rejection_error

        compliance_info = user.reload.alive_user_compliance_info
        expect(compliance_info.is_business).to be(true)
        expect(compliance_info.legal_entity_country_code).to eq("FR")
      end

      it "lets that seller switch to individual after setting their personal country to France, as the message says" do
        make_french_business
        put :update, params: { user: params.merge(is_business: true, business_country: "FR", country: "GP") }, as: :json
        put :update, params: { user: params.merge(is_business: true, business_country: "FR", country: "FR") }, as: :json
        expect(session[:inertia_errors]).to be_blank

        put :update, params: { user: params.merge(is_business: false, business_country: "FR", country: "FR") }, as: :json

        expect(session[:inertia_errors]).to be_blank
        compliance_info = user.reload.alive_user_compliance_info
        expect(compliance_info.is_business).to be(false)
        expect(compliance_info.legal_entity_country_code).to eq("FR")
      end

      it "rejects user[country]=GP when the submitted business country is unmappable and would be cleared" do
        make_french_business

        put :update, params: { user: params.merge(is_business: true, country: "GP", business_country: "ZZ") }, as: :json

        expect_france_rejection_error
        expect(user.reload.alive_user_compliance_info.legal_entity_country_code).to eq("FR")
      end

      it "lets a French business with a GP representative change country while switching to individual" do
        make_french_business
        put :update, params: { user: params.merge(is_business: true, business_country: "FR", country: "GP") }, as: :json
        expect(session[:inertia_errors]).to be_blank

        put :update, params: { user: params.merge(is_business: false, business_country: "FR", country: "GP", updated_country_code: "DE") }, as: :json

        expect(session[:inertia_errors]).to be_blank
        expect(flash[:country_change_warning]).to eq("Your country is now Germany. We didn’t save your other changes.")
        expect(user.reload.alive_user_compliance_info.legal_entity_country_code).to eq("DE")
      end

      it "still rejects user[country]=GP for an individual" do
        put :update, params: { user: params.merge(is_business: "off", country: "GP") }
        expect_france_rejection_error
      end

      it "lets an existing French Guiana seller update other settings (the form echoes country=GF)" do
        gf_seller = create(:user, email: "gf-seller-#{SecureRandom.hex(4)}@example.com")
        create(:user_compliance_info_empty, user: gf_seller, country: "French Guiana")
        sign_in gf_seller

        put :update, params: { user: params.merge(country: "GF", updated_country_code: "GF", business_country: "GF", first_name: "Sofia") }

        expect(session[:inertia_errors]).to be_blank
      end
    end

    describe "tos" do
      describe "with terms notice displayed" do
        describe "with time" do
          let(:time_freeze) { Time.zone.local(2015, 4, 1) }

          it "updates the tos last agreed at" do
            travel_to(time_freeze) do
              put :update, params: { user: params, terms_accepted: true }
            end
            user.reload
            expect(user.tos_agreements.last.created_at).to eq(time_freeze)
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :see_other
            expect(flash[:notice]).to eq("Thanks! You're all set.")
          end
        end

        describe "with ip" do
          let(:ip) { "54.234.242.13" }

          before do
            @request.remote_ip = ip
          end

          it "updates the tos last agreed ip" do
            put :update, params: { user: params, terms_accepted: true }
            user.reload
            expect(user.tos_agreements.last.ip).to eq(ip)
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :see_other
            expect(flash[:notice]).to eq("Thanks! You're all set.")
          end
        end
      end
    end

    it "updates payouts_paused_by_user" do
      expect do
        put :update, params: { payouts_paused_by_user: true }
      end.to change { user.reload.payouts_paused_by_user }.from(false).to(true)
    end

    context "when a Stripe webhook resumes payouts while the request is running" do
      before do
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE, payouts_paused_by_user: true)
        allow_any_instance_of(UpdateUserComplianceInfo).to receive(:process).and_wrap_original do |original, *args|
          result = original.call(*args)
          # Another process clears the Stripe pause after this request loaded the seller.
          User.find(user.id).update!(payouts_paused_internally: false, payouts_paused_by: nil)
          result
        end
      end

      it "saves the seller's preference without putting the cleared pause back" do
        put :update, params: { payouts_paused_by_user: false }

        user.reload
        expect(user.payouts_paused_by_user?).to eq(false)
        expect(user.payouts_paused_internally?).to eq(false)
        expect(user.payouts_paused_by).to be_nil
      end
    end

    context "when the seller paused their own payouts under a chargeback-rate hold" do
      before do
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM, payouts_paused_by_user: true)
        user.comments.create!(
          content: "Payouts automatically paused due to chargeback rate.",
          comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
          author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]
        )
      end

      it "lets them turn their own pause off, which restores the payout reserve and keeps the hold" do
        expect(user.chargeback_rate_payout_reserve_active?).to eq(false)

        put :update, params: { payouts_paused_by_user: false }

        user.reload
        expect(user.payouts_paused_by_user?).to eq(false)
        expect(user.payouts_paused_internally?).to eq(true)
        expect(user.payouts_paused_for_chargeback_rate?).to eq(true)
        expect(user.chargeback_rate_payout_reserve_active?).to eq(true)
      end
    end

    describe "minimum payout threshold" do
      def create_current_compliance_info_matching_form_params
        create(
          :user_compliance_info_empty,
          user:,
          first_name: params[:first_name],
          last_name: params[:last_name],
          street_address: params[:street_address],
          city: params[:city],
          state: params[:state],
          zip_code: params[:zip_code],
          country: "United States",
          is_business: false,
          individual_tax_id: params[:ssn_last_four],
          birthday: Date.new(params[:dob_year].to_i, params[:dob_month].to_i, params[:dob_day].to_i),
          phone: params[:phone],
        )
      end

      def enqueue_identity_verification_email_if_compliance_info_is_submitted
        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info) do
          ContactingCreatorMailer.stripe_identity_verification_failed(user.id, "Identity verification failed").deliver_later(queue: "critical")
        end
      end

      def payment_form_params
        params.merge(country: "US", business_country: "US")
      end

      it "updates the payout threshold for valid amounts" do
        expect do
          put :update, params: { payout_threshold_cents: 20_000 }
        end.to change { user.reload.payout_threshold_cents.to_i }.from(Payouts::MIN_AMOUNT_CENTS).to(20_000)

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Thanks! You're all set.")
      end

      it "returns an error for invalid amounts" do
        put :update, params: { payout_threshold_cents: 5_000 }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("Your payout threshold must be greater than the minimum payout amount")
        expect(user.reload.payout_threshold_cents).to eq(Payouts::MIN_AMOUNT_CENTS)
      end

      it "keeps an explicit change to $100 when the local minimum starts" do
        user.update!(payout_threshold_cents: 200_00)
        put :update, params: { payout_threshold_cents: 100_00 }

        Redis::Namespace.new(:currencies, redis: $redis).set("INR", "92.82")
        user.alive_user_compliance_info&.mark_deleted!
        create(:user_compliance_info_empty, user:, country: "India")
        Feature.activate_user(:local_payout_minimums, user)
        expect(User.find(user.id).minimum_payout_amount_cents).to eq(100_00)
      end

      it "does not mark an unchanged $100 default as the seller's choice" do
        put :update, params: { payout_threshold_cents: 100_00 }
        expect(user.reload.payout_threshold_chosen_by_seller).to be_falsey
      end

      context "with a local payout minimum" do
        before do
          Redis::Namespace.new(:currencies, redis: $redis).set("INR", "92.82")
          user.alive_user_compliance_info&.mark_deleted!
          create(:user_compliance_info_empty, user:, country: "India")
          Feature.activate_user(:local_payout_minimums, user)
        end

        it "preserves a chosen threshold when the exchange rate moves and the seller saves another setting" do
          user.update!(payout_threshold_cents: 12_00, payout_threshold_chosen_by_seller: true)
          rates = Redis::Namespace.new(:currencies, redis: $redis)
          rates.set("INR", "80")
          expect(User.find(user.id).minimum_payout_threshold_cents).to eq(12_00)

          put :update, params: { payout_frequency: "daily" }

          rates.set("INR", "92.82")
          expect(user.reload.payout_frequency).to eq("daily")
          expect(user.minimum_payout_amount_cents).to eq(12_00)
        end

        it "keeps the seller's threshold when local minimums turn off before an unrelated save" do
          user.update!(payout_threshold_cents: 150_00, payout_threshold_chosen_by_seller: true)
          Feature.deactivate_user(:local_payout_minimums, user)

          put :update, params: { payout_frequency: "daily" }

          expect(user.reload.payout_frequency).to eq("daily")
          expect(user.minimum_payout_amount_cents).to eq(150_00)
        end

        it "refuses a threshold below it and names it in the seller's currency" do
          put :update, params: { payout_threshold_cents: 9_99 }

          expect(session[:inertia_errors][:base]).to include("Your payout threshold must be at least $10 (based on ₹1,000).")
        end

        it "keeps the seller on the minimum, not its USD value today, when they save it" do
          put :update, params: { payout_threshold_cents: 10_00 }
          expect(user.reload.json_data["payout_threshold_cents"]).to be_nil

          Redis::Namespace.new(:currencies, redis: $redis).set("INR", "120")
          expect(User.find(user.id).minimum_payout_amount_cents).to eq(8_00)
        end

        it "stores a higher threshold as the seller's choice, including exactly $100" do
          put :update, params: { payout_threshold_cents: 100_00 }

          expect(User.find(user.id).minimum_payout_amount_cents).to eq(100_00)
        end
      end

      { "an array" => ["20000"], "a hash" => { "a" => "20000" } }.each do |label, value|
        it "ignores a payout threshold that arrives as #{label}" do
          put :update, params: { payout_threshold_cents: value }

          expect(response).to redirect_to(settings_payments_path)
          expect(response).to have_http_status :see_other
          expect(user.reload.payout_threshold_cents).to eq(Payouts::MIN_AMOUNT_CENTS)
        end
      end

      it "does not save a payout threshold that arrives as a JSON boolean" do
        expect do
          put :update, params: { payout_threshold_cents: true }, as: :json
        end.to raise_error(NoMethodError)

        expect(user.reload.payout_threshold_cents).to eq(Payouts::MIN_AMOUNT_CENTS)
      end

      it "does not resubmit unchanged compliance info when only the payout threshold changed" do
        create_current_compliance_info_matching_form_params
        enqueue_identity_verification_email_if_compliance_info_is_submitted
        initial_compliance_info_id = user.alive_user_compliance_info.id
        initial_compliance_info_count = UserComplianceInfo.count

        expect do
          put :update, params: { user: payment_form_params, payout_threshold_cents: 20_000 }
        end.not_to have_enqueued_mail(ContactingCreatorMailer, :stripe_identity_verification_failed)

        expect(StripeMerchantAccountManager).not_to have_received(:handle_new_user_compliance_info)
        expect(UserComplianceInfo.count).to eq(initial_compliance_info_count)
        expect(user.reload.alive_user_compliance_info.id).to eq(initial_compliance_info_id)
        expect(user.payout_threshold_cents.to_i).to eq(20_000)
        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
      end

      it "does not resubmit identical compliance info" do
        create_current_compliance_info_matching_form_params
        enqueue_identity_verification_email_if_compliance_info_is_submitted
        initial_compliance_info_id = user.alive_user_compliance_info.id
        initial_compliance_info_count = UserComplianceInfo.count

        expect do
          put :update, params: { user: payment_form_params }
        end.not_to have_enqueued_mail(ContactingCreatorMailer, :stripe_identity_verification_failed)

        expect(StripeMerchantAccountManager).not_to have_received(:handle_new_user_compliance_info)
        expect(UserComplianceInfo.count).to eq(initial_compliance_info_count)
        expect(user.reload.alive_user_compliance_info.id).to eq(initial_compliance_info_id)
        expect(request_1.reload.state).to eq("provided")
        expect(request_2.reload.state).to eq("requested")
        expect(request_3.reload.state).to eq("provided")
        expect(request_4.reload.state).to eq("requested")
        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
      end
    end

    describe "payout frequency" do
      it "updates the payout frequency for valid values" do
        expect do
          put :update, params: { payout_frequency: User::PayoutSchedule::MONTHLY }
        end.to change { user.reload.payout_frequency }.from(User::PayoutSchedule::WEEKLY).to(User::PayoutSchedule::MONTHLY)

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Thanks! You're all set.")
      end

      it "returns an error for invalid values" do
        put :update, params: { payout_frequency: "invalid" }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("Payout frequency must be daily, weekly, monthly, or quarterly")
        expect(user.reload.payout_frequency).to eq(User::PayoutSchedule::WEEKLY)
      end
    end

    describe "when the seller's json_data column is NULL" do
      # A NULL column is an ordinary state for a seller row created before json_data existed, or by any
      # code path that writes the column directly. Reading any json_data-backed accessor on such a row
      # must not leave the record dirty, because the next lock-based write in this action
      # (`user.with_lock` inside UpdatePayoutMethod and UpdateUserComplianceInfo) raises
      # "Locking a record with unpersisted changes is not supported".
      let(:all_params) do
        { user: params }.merge!(
          bank_account: {
            type: AchAccount.name,
            account_number: "000123456789",
            account_number_confirmation: "000123456789",
            routing_number: "110000000",
            account_holder_full_name: "gumbot",
          }
        )
      end

      before do
        user.update_column(:json_data, nil)
      end

      it "saves the payout method and the compliance info instead of raising" do
        expect { put :update, params: all_params }.not_to raise_error

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect_save_success_flash_message
        expect(user.reload.alive_user_compliance_info.first_name).to eq("barnabas")
        expect(user.reload.active_bank_account).to be_present
      end
    end

    describe "individual" do
      let(:all_params) do { user: params }.merge!(
        bank_account: {
          type: AchAccount.name,
          account_number: "000123456789",
          account_number_confirmation: "000123456789",
          routing_number: "110000000",
          account_holder_full_name: "gumbot"
        }
      ) end
      it "updates the compliance information and return the proper response" do
        put :update, params: all_params
        compliance_info = user.fetch_or_build_user_compliance_info
        expect(compliance_info.first_name).to eq "barnabas"
        expect(compliance_info.last_name).to eq "barnabastein"
        expect(compliance_info.street_address).to eq "123 barnabas st"
        expect(compliance_info.city).to eq "barnabasville"
        expect(compliance_info.state).to eq "NY"
        expect(compliance_info.zip_code).to eq "94104"
        expect(compliance_info.phone).to eq "+1#{GUMROAD_MERCHANT_DESCRIPTOR_PHONE_NUMBER.tr("()-", "")}"
        expect(compliance_info.is_business).to be(false)
        expect(compliance_info.individual_tax_id).to eq "6789"

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Thanks! You're all set.")
      end

      it "saves the compliance info and reports when the follow-up enqueue cannot reach Redis" do
        allow(DetectLegalEntityCountryDriftJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)
        allow(ErrorNotifier).to receive(:notify)
        expect(ErrorNotifier).to receive(:notify).with(an_instance_of(Redis::CannotConnectError), user_compliance_info_id: kind_of(Integer)).at_least(:once)

        put :update, params: { user: { first_name: "newfirst", last_name: "newlast" } }

        expect(user.reload.alive_user_compliance_info.first_name).to eq "newfirst"
        expect(response).to redirect_to(settings_payments_path)
        expect_save_success_flash_message
      end

      it "does not overwrite information for steps that the ui did not provide" do
        put :update, params: all_params
        put :update, params: { user: { first_name: "newfirst", last_name: "newlast" } }
        compliance_info = user.fetch_or_build_user_compliance_info
        expect(compliance_info.first_name).to eq "newfirst"
        expect(compliance_info.last_name).to eq "newlast"
        expect(compliance_info.street_address).to eq "123 barnabas st"
        expect(compliance_info.city).to eq "barnabasville"
        expect(compliance_info.state).to eq "NY"
        expect(compliance_info.zip_code).to eq "94104"
        expect(compliance_info.is_business).to be(false)

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Thanks! You're all set.")
      end

      it "does not overwrite information for steps that the ui did provide as blank" do
        put :update, params: all_params
        put :update, params: { user: { first_name: "newfirst", last_name: "newlast", individual_tax_id: "" } }
        compliance_info = user.fetch_or_build_user_compliance_info
        expect(compliance_info.first_name).to eq "newfirst"
        expect(compliance_info.last_name).to eq "newlast"
        expect(compliance_info.individual_tax_id).to be_present
        expect(compliance_info.individual_tax_id).to be_present

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Thanks! You're all set.")
      end

      it "clears only the requests that are present" do
        put :update, params: all_params
        put :update, params: { user: { first_name: "newfirst", last_name: "newlast" } }
        request_1.reload
        request_2.reload
        request_3.reload
        request_4.reload
        expect(request_1.state).to eq("provided")
        expect(request_2.state).to eq("requested")
        expect(request_3.state).to eq("provided")
        expect(request_4.state).to eq("requested")
      end

      describe "immediate stripe account creation" do
        let(:all_params) { { user: params } }

        describe "user has a bank account, and a merchant account already" do
          before do
            all_params.merge!(
              bank_account: {
                type: AchAccount.name,
                account_number: "000123456789",
                account_number_confirmation: "000123456789",
                routing_number: "110000000",
                account_holder_full_name: "gumbot"
              }
            )
            create(:merchant_account, user:)
          end

          it "does not try to create a new stripe account because user already has one" do
            expect(StripeMerchantAccountManager).not_to receive(:create_account)

            put :update, params: all_params

            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :see_other
            expect(flash[:notice]).to eq("Thanks! You're all set.")
          end
        end

        describe "user has a Stripe Connect account that is not routing charges" do
          let(:bank_account_params) do
            {
              type: AchAccount.name,
              account_number: "000123456789",
              account_number_confirmation: "000123456789",
              routing_number: "110000000",
              account_holder_full_name: "gumbot"
            }
          end
          let!(:connect_account) { create(:merchant_account_stripe_connect, user:) }

          before do
            user.update!(payment_address: "old-paypal@example.com", invalidated_paypal_payout_address: "older-paypal@example.com")
            expect(user.has_stripe_account_connected?).to be(false)
          end

          def expect_new_payout_method_rejected(payout_type, &block)
            payout_weekday = user.payout_weekday

            expect(&block).to not_change { user.bank_accounts.count }
              .and not_change { user.tos_agreements.count }
              .and not_change { user.reload.payment_address }
              .and not_change { user.reload.invalidated_paypal_payout_address }
              .and not_change { user.reload.alive_user_compliance_info.id }
              .and not_change { user.merchant_accounts.count }

            user.reload
            expect(HandleNewBankAccountWorker.jobs.size).to eq(0)
            expect(user.current_payout_processor).to eq(PayoutProcessorType::PAYPAL)
            expect(user.payout_weekday).to eq(payout_weekday)
            expect(user.check_merchant_account_is_linked).to be(false)
            expect(user.stripe_account).to be_nil
            expect(user.stripe_connect_account).to eq(connect_account)
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :found
            expect(session[:inertia_errors][:base]).to eq(["We can't set up #{payout_type} payouts for your account yet. Your current payout method has not been changed. Please contact support."])
          end

          { "form" => {}, "JSON" => { as: :json } }.each do |request_type, request_options|
            it "rejects a new bank account without writing anything (#{request_type} request)" do
              expect(StripeMerchantAccountManager).not_to receive(:create_account)

              expect_new_payout_method_rejected("bank account") do
                put :update, params: all_params.merge(bank_account: bank_account_params), **request_options
              end
            end
          end

          it "rejects a new debit card before asking Stripe about it" do
            expect(ChargeProcessor).not_to receive(:get_chargeable_for_params)

            expect_new_payout_method_rejected("debit card") do
              put :update, params: { card: { stripe_token: "tok_synthetic" } }
            end
          end

          it "rejects a new bank account sent along with a PayPal address" do
            expect_new_payout_method_rejected("bank account") do
              put :update, params: all_params.merge(bank_account: bank_account_params, payment_address: "new-paypal@example.com")
            end
          end

          it "rejects a new debit card sent along with a PayPal address" do
            expect(ChargeProcessor).not_to receive(:get_chargeable_for_params)

            expect_new_payout_method_rejected("debit card") do
              put :update, params: { card: { stripe_token: "tok_synthetic" }, payment_address: "new-paypal@example.com" }
            end
          end

          describe "and an existing bank account" do
            let!(:bank_account) { create(:ach_account, user:) }

            before do
              user.update!(payment_address: "")
              HandleNewBankAccountWorker.jobs.clear
            end

            it "saves an account holder name edit to the existing bank account" do
              put :update, params: { bank_account: { type: AchAccount.name, account_holder_full_name: "Synthetic Holder" } }

              expect_save_success_flash_message
              expect(user.reload.active_bank_account).to eq(bank_account)
              expect(bank_account.reload.account_holder_full_name).to eq("Synthetic Holder")
              expect(user.bank_accounts.count).to eq(1)
            end

            it "saves compliance details and payout preferences sent with the unchanged account holder name" do
              expect(StripeMerchantAccountManager).not_to receive(:create_account)

              put :update, params: all_params.merge(
                bank_account: { type: AchAccount.name, account_holder_full_name: bank_account.account_holder_full_name },
                payout_threshold_cents: 20_000,
                payout_frequency: User::PayoutSchedule::MONTHLY,
                payouts_paused_by_user: true
              )

              expect_save_success_flash_message
              user.reload
              expect(user.alive_user_compliance_info.first_name).to eq("barnabas")
              expect(user.payout_threshold_cents.to_i).to eq(20_000)
              expect(user.payout_frequency).to eq(User::PayoutSchedule::MONTHLY)
              expect(user.payouts_paused_by_user).to be(true)
              expect(user.active_bank_account).to eq(bank_account)
              expect(user.bank_accounts.count).to eq(1)
              expect(user.stripe_account).to be_nil
              expect(HandleNewBankAccountWorker.jobs.size).to eq(0)
            end
          end

          it "saves compliance details without a payout method change" do
            put :update, params: all_params

            expect_save_success_flash_message
            expect(user.reload.alive_user_compliance_info.first_name).to eq("barnabas")
          end

          it "saves a PayPal address" do
            user.alive_user_compliance_info.dup_and_save { |nuci| nuci.country = "Brazil" }

            put :update, params: { payment_address: "new-paypal@example.com" }

            expect_save_success_flash_message
            expect(user.reload.payment_address).to eq("new-paypal@example.com")
          end

          it "saves a new bank account when a gumroad-managed account already exists" do
            create(:merchant_account, user:)
            expect(StripeMerchantAccountManager).not_to receive(:create_account)

            put :update, params: all_params.merge(bank_account: bank_account_params)

            expect_save_success_flash_message
            expect(user.reload.active_bank_account).to be_an_instance_of(AchAccount)
            expect(HandleNewBankAccountWorker.jobs.size).to eq(1)
          end

          it "keeps the connected-account rejection when Connect is routing charges" do
            user.update!(check_merchant_account_is_linked: true)

            expect do
              put :update, params: all_params.merge(bank_account: bank_account_params)
            end.to not_change { user.bank_accounts.count }.and not_change { user.tos_agreements.count }

            expect(session[:inertia_errors][:base]).to eq(["You cannot change your payout method to bank account because you have a stripe account connected."])
          end

          describe "and the managed account rollout is on for the seller" do
            before do
              Feature.activate_user(User::FeatureStatus::MANAGED_ACCOUNT_BESIDE_INACTIVE_CONNECT_FEATURE, user)
            end

            it "saves a new bank account and creates a Gumroad-managed account beside the Connect row" do
              expect(StripeMerchantAccountManager).to receive(:create_account).with(user).and_call_original

              put :update, params: all_params.merge(bank_account: bank_account_params)

              expect_save_success_flash_message
              user.reload
              expect(user.active_bank_account).to be_an_instance_of(AchAccount)
              expect(user.payment_address).to eq("")
              expect(user.stripe_account).to be_present
              expect(user.stripe_connect_account).to eq(connect_account)
              expect(user.has_stripe_account_connected?).to be(false)
              expect(user.current_payout_processor).to eq(PayoutProcessorType::STRIPE)
              expect(HandleNewBankAccountWorker.jobs.size).to eq(1)
            end

            it "saves a new debit card and creates a Gumroad-managed account beside the Connect row" do
              card_token = CardParamsSpecHelper.success_debit_visa.to_stripejs_token
              expect(StripeMerchantAccountManager).to receive(:create_account).with(user).and_call_original

              put :update, params: all_params.merge(card: { stripe_token: card_token })

              expect_save_success_flash_message
              user.reload
              expect(user.active_bank_account).to be_an_instance_of(CardBankAccount)
              expect(user.active_bank_account.credit_card.visual).to eq("**** **** **** 5556")
              # A card is attached to the managed account by the account.updated event, never at creation.
              expect(user.active_bank_account.stripe_bank_account_id).to be_nil
              expect(user.payment_address).to eq("")
              expect(user.stripe_account).to be_present
              expect(user.stripe_connect_account).to eq(connect_account)
              expect(user.has_stripe_account_connected?).to be(false)
              expect(user.current_payout_processor).to eq(PayoutProcessorType::STRIPE)
            end

            it "keeps the connected-account rejection when Connect is routing charges" do
              user.update!(check_merchant_account_is_linked: true)
              expect(StripeMerchantAccountManager).not_to receive(:create_account)

              expect do
                put :update, params: all_params.merge(bank_account: bank_account_params)
              end.to not_change { user.bank_accounts.count }

              expect(session[:inertia_errors][:base]).to eq(["You cannot change your payout method to bank account because you have a stripe account connected."])
            end

            it "still rejects a new bank account when the rollout is on only for a different seller" do
              Feature.deactivate_user(User::FeatureStatus::MANAGED_ACCOUNT_BESIDE_INACTIVE_CONNECT_FEATURE, user)
              Feature.activate_user(User::FeatureStatus::MANAGED_ACCOUNT_BESIDE_INACTIVE_CONNECT_FEATURE, create(:user))
              expect(StripeMerchantAccountManager).not_to receive(:create_account)

              expect_new_payout_method_rejected("bank account") do
                put :update, params: all_params.merge(bank_account: bank_account_params)
              end
            end
          end
        end

        describe "user has only a stale hollow merchant account" do
          before do
            all_params.merge!(
              bank_account: {
                type: AchAccount.name,
                account_number: "000123456789",
                account_number_confirmation: "000123456789",
                routing_number: "110000000",
                account_holder_full_name: "gumbot"
              }
            )
            create(:merchant_account, user:, charge_processor_merchant_id: nil, charge_processor_alive_at: nil, created_at: 1.year.ago)
          end

          it "creates a stripe merchant account instead of treating the leftover row as done" do
            expect(StripeMerchantAccountManager).to receive(:create_account).with(user).and_call_original

            put :update, params: all_params

            expect(user.reload.stripe_account).to be_present
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :see_other
            expect(flash[:notice]).to eq("Thanks! You're all set.")
          end
        end

        describe "user does not have a bank account, or a merchant account" do
          it "does not try to create a new stripe account because user does not have a bank account" do
            expect(StripeMerchantAccountManager).not_to receive(:create_account)

            put :update, params: all_params

            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :see_other
            expect(flash[:notice]).to eq("Thanks! You're all set.")
          end
        end

        describe "user has a bank account but not a merchant account" do
          it "creates a new stripe merchant account for the user" do
            all_params.merge!(
              bank_account: {
                type: AchAccount.name,
                account_number: "000123456789",
                account_number_confirmation: "000123456789",
                routing_number: "110000000",
                account_holder_full_name: "gumbot"
              }
            )

            expect(StripeMerchantAccountManager).to receive(:create_account).with(user).and_call_original

            put :update, params: all_params

            expect(user.reload.stripe_account).to be_present
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :see_other
            expect(flash[:notice]).to eq("Thanks! You're all set.")
          end

          it "raises error if stripe account creation fails" do
            all_params.merge!(
              bank_account: {
                type: AchAccount.name,
                account_number: "123123123",
                account_number_confirmation: "123123123",
                routing_number: "110000000",
                account_holder_full_name: "gumbot"
              }
            )

            expect(StripeMerchantAccountManager).to receive(:create_account).with(user).and_call_original

            put :update, params: all_params

            expect(user.reload.stripe_account).to be_nil
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :found
            expect(session[:inertia_errors][:base]).to include("You must use a test bank account number in test mode. Try 000123456789 or see more options at https://stripe.com/docs/connect/testing#account-numbers.")
          end

          it "names the values Stripe refused when it can't match them against its bank directory" do
            all_params.merge!(
              bank_account: {
                type: UzbekistanBankAccount.name,
                account_number: "99934500012345670024",
                account_number_confirmation: "99934500012345670024",
                bank_code: "JSCLUZ22XXX",
                branch_code: "00401",
                account_holder_full_name: "gumbot"
              }
            )

            expect(StripeMerchantAccountManager).to receive(:create_account).and_raise(
              Stripe::InvalidRequestError.new("We couldn't find the bank for that bank/branch code", "bank_account[routing_number]")
            )

            put :update, params: all_params

            expect(response).to redirect_to(settings_payments_path)
            error = session[:inertia_errors][:base].first
            expect(error).to include("bank code JSCLUZ22XXX and branch code 00401")
            expect(error).to include("check both")
            expect(error).not_to include("branch code is the half")
          end

          it "handles Stripe::APIError gracefully instead of raising a 500" do
            all_params.merge!(
              bank_account: {
                type: AchAccount.name,
                account_number: "000123456789",
                account_number_confirmation: "000123456789",
                routing_number: "110000000",
                account_holder_full_name: "gumbot"
              }
            )

            expect(StripeMerchantAccountManager).to receive(:create_account).and_raise(Stripe::APIError.new("An unknown error occurred"))

            put :update, params: all_params

            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :found
            expect(session[:inertia_errors][:base]).to eq([StripeMerchantAccountManager.no_verdict_seller_message(Stripe::APIError.new("An unknown error occurred"))])
            expect(session[:inertia_errors][:base].first).to include("Nothing you entered was rejected")
          end

          it "handles MerchantRegistrationUserNotReadyError gracefully instead of raising a 500" do
            all_params.merge!(
              bank_account: {
                type: AchAccount.name,
                account_number: "000123456789",
                account_number_confirmation: "000123456789",
                routing_number: "110000000",
                account_holder_full_name: "gumbot"
              }
            )

            expect(StripeMerchantAccountManager).to receive(:create_account).and_raise(MerchantRegistrationUserNotReadyError.new(user.id, "is not supported yet"))

            put :update, params: all_params

            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :found
            expect(session[:inertia_errors][:base]).to eq(["Bank payouts are not supported in your country yet. Please use PayPal instead."])
            expect(session[:inertia_errors]).not_to have_key(:status)
          end

          it "handles MerchantRegistrationUserAlreadyHasAccountError gracefully instead of raising a 500" do
            all_params.merge!(
              bank_account: {
                type: AchAccount.name,
                account_number: "000123456789",
                account_number_confirmation: "000123456789",
                routing_number: "110000000",
                account_holder_full_name: "gumbot"
              }
            )

            expect(StripeMerchantAccountManager).to receive(:create_account).and_raise(
              MerchantRegistrationUserAlreadyHasAccountError.new(user.id, StripeChargeProcessor.charge_processor_id)
            )

            put :update, params: all_params

            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :found
            expect(session[:inertia_errors][:base]).to eq(["We're already setting up payouts for your account. Refresh this page in a moment to see its status."])
            expect(session[:inertia_errors][:status]).to eq("info")
          end

          it "reports payout setup as underway when a concurrent request creates the merchant account first", vcr: { record: :none } do
            all_params.merge!(
              bank_account: {
                type: AchAccount.name,
                account_number: "000123456789",
                account_number_confirmation: "000123456789",
                routing_number: "110000000",
                account_holder_full_name: "gumbot"
              }
            )

            # The other request passes the same controller guard, then persists inside create_account's
            # user lock the row create_account writes before calling Stripe. Inject that write right after
            # this request's guard so its own re-check under the lock is what finds it.
            guard_checks = 0
            allow(StripeMerchantAccountManager).to receive(:blocks_new_managed_account?).and_wrap_original do |original, checked_user|
              blocked = original.call(checked_user)
              guard_checks += 1
              create(:merchant_account, user: checked_user, country: "US", currency: "usd", charge_processor_merchant_id: nil, charge_processor_alive_at: nil) if guard_checks == 1
              blocked
            end
            expect(StripeMerchantAccountManager).to receive(:create_account).with(user).and_call_original
            expect(Stripe::Account).not_to receive(:create)

            put :update, params: all_params

            expect(guard_checks).to eq(2)
            expect(user.merchant_accounts.alive.stripe.count).to eq(1)
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :found
            expect(session[:inertia_errors][:base]).to eq(["We're already setting up payouts for your account. Refresh this page in a moment to see its status."])
            expect(session[:inertia_errors][:status]).to eq("info")
          end
        end
      end

      describe "user enters a birthday accidentally that is under 13 years old given todays date" do
        before do
          put :update, params: { user: params }
          params.merge!(
            dob_month: "1",
            dob_day: "1",
            dob_year: Time.current.year.to_s
          )
        end

        it "returns an error" do
          put :update, params: { user: params }
          expect(response).to redirect_to(settings_payments_path)
          expect(response).to have_http_status :found
          expect(session[:inertia_errors][:base]).to include("You must be 13 years old to use Gumroad.")
        end

        it "leaves the previous user compliance info data unchanged" do
          old_user_compliance_info_id = user.alive_user_compliance_info.id
          old_user_compliance_info_birthday = user.alive_user_compliance_info.birthday
          put :update, params: { user: params }
          expect(user.alive_user_compliance_info.id).to eq(old_user_compliance_info_id)
          expect(user.alive_user_compliance_info.birthday).to eq(old_user_compliance_info_birthday)
        end
      end

      describe "creator enters an invalid zip code" do
        before do
          params.merge!(
            zip_code: "9410494104",
          )
        end

        it "returns an error response" do
          put :update, params: { user: params }
          expect(response).to redirect_to(settings_payments_path)
          expect(response).to have_http_status :found
          expect(session[:inertia_errors][:base]).to include("You entered a ZIP Code that doesn't exist within your country.")
        end
      end

      describe "a stored US business switching to an individual outside the US" do
        before do
          user.alive_user_compliance_info.dup_and_save! do |info|
            info.is_business = true
            info.country = "Paraguay"
            info.business_country = "United States"
          end
        end

        it "validates the ZIP against the country the save leaves behind" do
          put :update, params: { user: params.except(:is_business, :business_country, :business_zip_code).merge(is_business: false, zip_code: "001422") }, as: :json

          expect(session[:inertia_errors]).to be_blank
        end

        it "still rejects an invalid US ZIP when the save keeps a US legal entity" do
          put :update, params: { user: params.merge(is_business: true, business_country: "US", business_zip_code: "9410494104") }

          expect(session[:inertia_errors][:base]).to include("You entered a ZIP Code that doesn't exist within your country.")
        end
      end

      describe "creator enters a military (APO/FPO/DPO) zip code" do
        # 09330 is APO AE, 34001 is APO AA and 96349 is FPO AP.
        { "09330" => "AE", "34001" => "AA", "96349" => "AP" }.each do |zip_code, state_code|
          it "rejects the individual zip code #{zip_code} (#{state_code}) without saving it" do
            individual_params = params.except(:is_business).merge(zip_code:)

            expect do
              put :update, params: { user: individual_params }
            end.not_to change { user.reload.alive_user_compliance_info.id }

            expect(response).to redirect_to(settings_payments_path)
            expect(session[:inertia_errors][:base].first).to include("military (APO/FPO/DPO) ZIP codes", "physical US street address")
            expect(session[:inertia_errors][:field]).to eq("zip_code")
            expect(user.alive_user_compliance_info.zip_code).not_to eq(zip_code)
            expect(user.comments.with_type_payout_note.count).to eq(0)
          end
        end

        it "rejects a military zip+4" do
          put :update, params: { user: params.except(:is_business).merge(zip_code: "09330-1234") }

          expect(session[:inertia_errors][:base].first).to include("military (APO/FPO/DPO) ZIP codes")
          expect(session[:inertia_errors][:field]).to eq("zip_code")
        end

        it "rejects a military business zip code and names the business field" do
          put :update, params: { user: params.merge(is_business: true, business_country: "US", business_zip_code: "09330") }

          expect(response).to redirect_to(settings_payments_path)
          expect(session[:inertia_errors][:base].first).to include("military (APO/FPO/DPO) ZIP codes")
          expect(session[:inertia_errors][:field]).to eq("business_zip_code")
        end

        it "rejects a military representative zip code on a business account and names the personal field" do
          put :update, params: { user: params.merge(is_business: true, business_country: "US", business_zip_code: "10001", zip_code: "96349") }

          expect(response).to redirect_to(settings_payments_path)
          expect(session[:inertia_errors][:base].first).to include("military (APO/FPO/DPO) ZIP codes")
          expect(session[:inertia_errors][:field]).to eq("zip_code")
        end

        it "does not treat a same-numbered postal code as military when the business is outside the US" do
          put :update, params: { user: params.merge(is_business: true, business_country: "DE", business_zip_code: "09330", zip_code: "10001") }

          expect(session[:inertia_errors]&.dig(:base)&.first.to_s).not_to include("military")
        end

        it "does not block unrelated saves when the seller's stored zip code is already military" do
          user.alive_user_compliance_info.dup_and_save! { |info| info.zip_code = "09330" }

          put :update, params: { user: params.except(:is_business).merge(zip_code: "09330"), payout_threshold_cents: 10_000 }

          expect(session[:inertia_errors]&.dig(:base)&.first.to_s).not_to include("military")
          expect(user.reload.payout_threshold_cents.to_i).to eq(10_000)
        end

        it "checks the individual zip code when a stored business account switches to individual" do
          user.alive_user_compliance_info.dup_and_save! do |info|
            info.is_business = true
            info.business_country = "Germany"
          end

          put :update, params: { user: params.merge(is_business: false, zip_code: "34001") }

          expect(session[:inertia_errors][:base].first).to include("military (APO/FPO/DPO) ZIP codes")
          expect(session[:inertia_errors][:field]).to eq("zip_code")
        end

        it "rechecks an unchanged military personal zip code when the account switches to a business" do
          user.alive_user_compliance_info.dup_and_save! { |info| info.zip_code = "09330" }

          put :update, params: { user: params.merge(is_business: true, business_country: "US", business_zip_code: "10001", zip_code: "09330") }

          expect(session[:inertia_errors][:base].first).to include("military (APO/FPO/DPO) ZIP codes")
          expect(session[:inertia_errors][:field]).to eq("zip_code")
        end

        it "refuses to create the Stripe account while an unchanged military zip code is saved and a bank account is added" do
          user.alive_user_compliance_info.dup_and_save! { |info| info.zip_code = "09330" }

          expect(StripeMerchantAccountManager).not_to receive(:create_account)
          expect do
            put :update, params: {
              user: params.except(:is_business).merge(zip_code: "09330"),
              bank_account: { type: AchAccount.name, account_number: "000123456789", account_number_confirmation: "000123456789", routing_number: "110000000", account_holder_full_name: "gumbot" },
            }
          end.not_to change { user.reload.alive_bank_accounts.count }

          expect(session[:inertia_errors][:base].first).to include("military (APO/FPO/DPO) ZIP codes")
          expect(session[:inertia_errors][:field]).to eq("zip_code")
        end

        it "refuses to create the Stripe account for a saved bank account while an unchanged military zip code is saved" do
          user.alive_user_compliance_info.dup_and_save! { |info| info.zip_code = "09330" }
          create(:ach_account, user:)

          expect(StripeMerchantAccountManager).not_to receive(:create_account)
          put :update, params: { user: params.except(:is_business).merge(zip_code: "09330") }

          expect(session[:inertia_errors][:base].first).to include("military (APO/FPO/DPO) ZIP codes")
          expect(session[:inertia_errors][:field]).to eq("zip_code")
        end

        it "keeps the existing bank account when a replacement is rejected because a military zip code is saved" do
          user.alive_user_compliance_info.dup_and_save! { |info| info.zip_code = "09330" }
          existing = create(:ach_account, user:)

          expect(StripeMerchantAccountManager).not_to receive(:create_account)
          put :update, params: {
            user: params.except(:is_business).merge(zip_code: "09330"),
            bank_account: { type: AchAccount.name, account_number: "000123456789", account_number_confirmation: "000123456789", routing_number: "110000000", account_holder_full_name: "gumbot" },
          }

          expect(session[:inertia_errors][:field]).to eq("zip_code")
          expect(user.reload.active_bank_account.id).to eq(existing.id)
        end

        it "does not create a Stripe account when a PayPal address arrives with bank fields and a military zip code is saved" do
          user.alive_user_compliance_info.dup_and_save! { |info| info.zip_code = "09330" }
          create(:ach_account, user:, account_holder_full_name: "gumbot")

          expect(StripeMerchantAccountManager).not_to receive(:create_account)
          put :update, params: {
            user: params.except(:is_business).merge(zip_code: "09330"),
            payment_address: "seller@example.com",
            bank_account: { type: AchAccount.name, account_holder_full_name: "gumbot two" },
          }

          expect(session[:inertia_errors][:base].first).to include("military (APO/FPO/DPO) ZIP codes")
          expect(session[:inertia_errors][:field]).to eq("zip_code")
          expect(user.reload.active_bank_account.account_holder_full_name).to eq("gumbot")
        end

        it "rolls back the whole save when it would create a Stripe account from a saved military zip code" do
          user.alive_user_compliance_info.dup_and_save! { |info| info.zip_code = "09330" }
          create(:ach_account, user:)

          expect(StripeMerchantAccountManager).not_to receive(:create_account)
          put :update, params: { user: params.except(:is_business).merge(zip_code: "09330"), payout_threshold_cents: 25_000 }

          expect(session[:inertia_errors][:field]).to eq("zip_code")
          expect(user.reload.payout_threshold_cents.to_i).not_to eq(25_000)
        end

        it "rolls back a save without the form fields when it would create a Stripe account from a saved military zip code" do
          user.alive_user_compliance_info.dup_and_save! { |info| info.zip_code = "09330" }
          create(:ach_account, user:)

          expect(StripeMerchantAccountManager).not_to receive(:create_account)
          put :update, params: { payouts_paused_by_user: true }

          expect(session[:inertia_errors][:field]).to eq("zip_code")
          expect(user.reload.payouts_paused_by_user?).to eq(false)
        end

        it "does not wrap the save in a transaction once the seller has a Stripe account, so a Stripe update is never rolled back" do
          user.alive_user_compliance_info.dup_and_save! { |info| info.zip_code = "09330" }
          create(:merchant_account, user:)
          depth = nil
          baseline = ActiveRecord::Base.connection.open_transactions
          allow_any_instance_of(UpdateUserComplianceInfo).to receive(:process) do
            depth = ActiveRecord::Base.connection.open_transactions
            { success: true }
          end

          put :update, params: { user: params.except(:is_business).merge(zip_code: "09330") }

          expect(depth).to eq(baseline)
        end

        it "checks a saved military zip code on a first bank account even when the form sends a blank zip code" do
          user.alive_user_compliance_info.dup_and_save! { |info| info.zip_code = "09330" }

          expect(StripeMerchantAccountManager).not_to receive(:create_account)
          put :update, params: {
            user: params.except(:is_business).merge(zip_code: ""),
            bank_account: { type: AchAccount.name, account_number: "000123456789", account_number_confirmation: "000123456789", routing_number: "110000000", account_holder_full_name: "gumbot" },
          }

          expect(session[:inertia_errors][:field]).to eq("zip_code")
          expect(user.reload.alive_bank_accounts.count).to eq(0)
        end

        it "does not block unrelated saves for a saved military zip code when the account cannot get a Stripe account" do
          user.alive_user_compliance_info.dup_and_save! do |info|
            info.is_business = true
            info.business_country = "Germany"
            info.zip_code = "09330"
          end
          create(:ach_account, user:)
          allow_any_instance_of(User).to receive(:native_payouts_supported?).and_return(false)

          put :update, params: { user: params.merge(is_business: true, business_country: "DE", business_zip_code: "10115", zip_code: "09330"), payout_threshold_cents: 25_000 }

          expect(session[:inertia_errors]&.dig(:base)&.first.to_s).not_to include("military")
          expect(user.reload.payout_threshold_cents.to_i).to eq(25_000)
        end

        it "checks a saved military zip code when an individual switches to a UAE business and adds a bank account" do
          user.alive_user_compliance_info.dup_and_save! { |info| info.zip_code = "09330" }

          expect(StripeMerchantAccountManager).not_to receive(:create_account)
          put :update, params: {
            user: params.merge(is_business: true, business_country: "AE", business_zip_code: "", zip_code: ""),
            bank_account: { type: AchAccount.name, account_number: "000123456789", account_number_confirmation: "000123456789", routing_number: "110000000", account_holder_full_name: "gumbot" },
          }

          expect(session[:inertia_errors][:field]).to eq("zip_code")
          expect(user.reload.alive_bank_accounts.count).to eq(0)
        end

        it "lets a seller with a saved bank account switch to PayPal while an unchanged military zip code is stored" do
          user.alive_user_compliance_info.dup_and_save! { |info| info.zip_code = "09330" }
          create(:ach_account, user:)

          put :update, params: { user: params.except(:is_business).merge(zip_code: "09330"), payment_address: "seller@example.com" }

          expect(session[:inertia_errors]&.dig(:base)&.first.to_s).not_to include("military")
        end

        it "does not block unrelated saves for a US business with a stored military business zip and no business country" do
          user.alive_user_compliance_info.dup_and_save! do |info|
            info.is_business = true
            info.business_country = nil
            info.business_zip_code = "09330"
          end

          put :update, params: { user: params.merge(is_business: true, business_country: "US", business_zip_code: "09330", zip_code: "10001"), payout_threshold_cents: 10_000 }

          expect(session[:inertia_errors]&.dig(:base)&.first.to_s).not_to include("military")
          expect(user.reload.payout_threshold_cents.to_i).to eq(10_000)
        end

        it "still accepts a physical US zip code" do
          put :update, params: { user: params.except(:is_business).merge(zip_code: "10001") }

          expect(session[:inertia_errors]).to be_blank
          expect(user.reload.alive_user_compliance_info.zip_code).to eq("10001")
        end
      end

      describe "user is verified" do
        before do
          put :update, params: { user: params }
          user.merchant_accounts << create(:merchant_account, charge_processor_verified_at: Time.current)
        end

        # An unchanged save reads the live business type, so it needs an account that exists on Stripe.
        def point_merchant_account_at_live_individual_account
          stripe_account = Stripe::Account.create(
            type: "custom",
            country: "US",
            business_type: "individual",
            capabilities: { transfers: { requested: true }, card_payments: { requested: true } }
          )
          user.stripe_account.update!(charge_processor_merchant_id: stripe_account.id)
        end

        describe "user saves existing data unchanged" do
          before do
            point_merchant_account_at_live_individual_account
            put :update, params: { user: params }
          end

          it "returns success" do
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :see_other
            expect(flash[:notice]).to eq("Thanks! You're all set.")
          end

          it "the users current compliance info should contain the same data" do
            compliance_info = user.fetch_or_build_user_compliance_info
            expect(compliance_info.first_name).to eq "barnabas"
            expect(compliance_info.last_name).to eq "barnabastein"
            expect(compliance_info.street_address).to eq "123 barnabas st"
            expect(compliance_info.city).to eq "barnabasville"
            expect(compliance_info.state).to eq "NY"
            expect(compliance_info.zip_code).to eq "94104"
            expect(compliance_info.is_business).to be(false)
            expect(compliance_info.individual_tax_id).to eq "6789"
          end
        end

        describe "user wishes to edit a frozen field (e.g. first name)" do
          before do
            error_message = "Invalid request: You cannot change legal_entity[first_name] via API if an account is verified."
            allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info).and_raise(Stripe::InvalidRequestError.new(error_message, nil))
            params.merge!(first_name: "barny")
            put :update, params: { user: params }
          end

          it "returns an error with the actual Stripe error message" do
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :found
            expect(session[:inertia_errors][:base]).to eq(["Invalid request: You cannot change legal_entity[first_name] via API if an account is verified."])
          end

          it "the users current compliance info should be changed" do
            compliance_info = user.fetch_or_build_user_compliance_info
            expect(compliance_info.first_name).to eq "barny"
            expect(compliance_info.last_name).to eq "barnabastein"
            expect(compliance_info.street_address).to eq "123 barnabas st"
            expect(compliance_info.city).to eq "barnabasville"
            expect(compliance_info.state).to eq "NY"
            expect(compliance_info.zip_code).to eq "94104"
            expect(compliance_info.is_business).to be(false)
            expect(compliance_info.individual_tax_id).to eq "6789"
          end
        end

        describe "user wishes to edit a frozen field (e.g. dob that may be edited if nil)" do
          let(:params) do
            {
              first_name: "barnabas",
              last_name: "barnabastein",
              street_address: "123 barnabas st",
              city: "barnabasville",
              state: "NY",
              zip_code: "94104",
              dba: "barnie",
              is_business: "off",
              ssn_last_four: "6789"
            }
          end

          before do
            params.merge!(dob_month: "02", dob_day: "01", dob_year: "1980")
            put :update, params: { user: params }
          end

          it "returns success" do
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :see_other
            expect(flash[:notice]).to eq("Thanks! You're all set.")
          end

          it "the users current compliance info should be changed" do
            compliance_info = user.fetch_or_build_user_compliance_info
            expect(compliance_info.first_name).to eq "barnabas"
            expect(compliance_info.last_name).to eq "barnabastein"
            expect(compliance_info.street_address).to eq "123 barnabas st"
            expect(compliance_info.city).to eq "barnabasville"
            expect(compliance_info.state).to eq "NY"
            expect(compliance_info.zip_code).to eq "94104"
            expect(compliance_info.is_business).to be(false)
            expect(compliance_info.individual_tax_id).to eq "6789"
            expect(compliance_info.birthday).to eq(Date.new(1980, 2, 1))
          end
        end

        describe "user wishes to edit a non-frozen feild (e.g. address)" do
          before do
            params.merge!(street_address: "124 Barnabas St")
            put :update, params: { user: params }
          end

          it "returns success" do
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :see_other
            expect(flash[:notice]).to eq("Thanks! You're all set.")
          end

          it "the users current compliance info should contain the new address" do
            compliance_info = user.fetch_or_build_user_compliance_info
            expect(compliance_info.first_name).to eq "barnabas"
            expect(compliance_info.last_name).to eq "barnabastein"
            expect(compliance_info.street_address).to eq "124 Barnabas St"
            expect(compliance_info.city).to eq "barnabasville"
            expect(compliance_info.state).to eq "NY"
            expect(compliance_info.zip_code).to eq "94104"
            expect(compliance_info.is_business).to be(false)
            expect(compliance_info.individual_tax_id).to eq "6789"
          end
        end

        it "allows the user to change the account type from individual to business" do
          point_merchant_account_at_live_individual_account
          # Save the account type as "individual"
          put :update, params: { user: params }

          # Then try to switch to the "business" account type
          params.merge!(
            is_business: "on",
            business_street_address: "123 main street",
            business_city: "sf",
            business_state: "CA",
            business_zip_code: "94107",
            business_type: UserComplianceInfo::BusinessTypes::LLC,
            business_tax_id: "123-123-123"
          )
          put :update, params: { user: params }

          expect(response).to redirect_to(settings_payments_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Thanks! You're all set.")

          compliance_info = user.alive_user_compliance_info
          expect(compliance_info.first_name).to eq "barnabas"
          expect(compliance_info.last_name).to eq "barnabastein"
          expect(compliance_info.street_address).to eq "123 barnabas st"
          expect(compliance_info.city).to eq "barnabasville"
          expect(compliance_info.state).to eq "NY"
          expect(compliance_info.zip_code).to eq "94104"
          expect(compliance_info.individual_tax_id).to eq "6789"

          expect(compliance_info.is_business).to be(true)
          expect(compliance_info.business_street_address).to eq "123 main street"
          expect(compliance_info.business_city).to eq "sf"
          expect(compliance_info.business_state).to eq "CA"
          expect(compliance_info.business_zip_code).to eq "94107"
          expect(compliance_info.business_type).to eq "llc"
          expect(compliance_info.business_tax_id).to eq "123123123"
        end
      end

      describe "user is verified, and their compliance info was old and is_business=nil when we created their merchant account" do
        before do
          params.merge!(
            is_business: nil
          )
          put :update, params: { user: params }
          compliance_info = user.fetch_or_build_user_compliance_info
          expect(compliance_info.is_business).to be(nil)
          user.merchant_accounts << create(:merchant_account, charge_processor_verified_at: Time.current)
        end

        describe "user submits their compliance info, and the new form submits is_business=off" do
          before do
            params.merge!(
              is_business: "off"
            )
            put :update, params: { user: params }
          end

          it "returns success" do
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :see_other
            expect(flash[:notice]).to eq("Thanks! You're all set.")
          end

          it "the users current compliance info should contain the same details" do
            compliance_info = user.fetch_or_build_user_compliance_info
            expect(compliance_info.first_name).to eq "barnabas"
            expect(compliance_info.last_name).to eq "barnabastein"
            expect(compliance_info.street_address).to eq "123 barnabas st"
            expect(compliance_info.city).to eq "barnabasville"
            expect(compliance_info.state).to eq "NY"
            expect(compliance_info.zip_code).to eq "94104"
            expect(compliance_info.individual_tax_id).to eq "6789"
          end

          it "the users current compliance info should contain is_business=false" do
            compliance_info = user.fetch_or_build_user_compliance_info
            expect(compliance_info.is_business).to be(false)
          end
        end
      end
    end

    describe "business" do
      let(:business_params) do
        params.merge(
          is_business: "on",
          business_street_address: "123 main street",
          business_city: "sf",
          business_state: "CA",
          business_zip_code: "94107",
          business_type: UserComplianceInfo::BusinessTypes::LLC,
          business_tax_id: "123-123-123"
        )
      end

      it "updates the compliance information and return the proper response" do
        put :update, params: { user: business_params }
        compliance_info = user.fetch_or_build_user_compliance_info
        expect(compliance_info.first_name).to eq "barnabas"
        expect(compliance_info.last_name).to eq "barnabastein"
        expect(compliance_info.street_address).to eq "123 barnabas st"
        expect(compliance_info.city).to eq "barnabasville"
        expect(compliance_info.state).to eq "NY"
        expect(compliance_info.zip_code).to eq "94104"
        expect(compliance_info.individual_tax_id).to eq "6789"

        expect(compliance_info.is_business).to be(true)
        expect(compliance_info.business_street_address).to eq "123 main street"
        expect(compliance_info.business_city).to eq "sf"
        expect(compliance_info.business_state).to eq "CA"
        expect(compliance_info.business_zip_code).to eq "94107"
        expect(compliance_info.business_type).to eq "llc"
        expect(compliance_info.business_tax_id).to eq "123123123"

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Thanks! You're all set.")
      end

      it "clears the requests that are present" do
        put :update, params: { user: business_params }
        request_1.reload
        request_2.reload
        request_3.reload
        request_4.reload
        expect(request_1.state).to eq("provided")
        expect(request_2.state).to eq("provided")
        expect(request_3.state).to eq("provided")
        expect(request_4.state).to eq("provided")
      end

      it "allows the user to change the account type from business to individual after verification" do
        # Save the account type as "business" and mark verified
        put :update, params: { user: business_params }
        user.merchant_accounts << create(:merchant_account, charge_processor_verified_at: Time.current)

        # Then try to switch to the "individual" account type
        business_params.merge!(is_business: "off")
        put :update, params: { user: business_params }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Thanks! You're all set.")

        compliance_info = user.alive_user_compliance_info
        expect(compliance_info.first_name).to eq "barnabas"
        expect(compliance_info.last_name).to eq "barnabastein"
        expect(compliance_info.street_address).to eq "123 barnabas st"
        expect(compliance_info.city).to eq "barnabasville"
        expect(compliance_info.state).to eq "NY"
        expect(compliance_info.zip_code).to eq "94104"
        expect(compliance_info.is_business).to be(false)
        expect(compliance_info.individual_tax_id).to eq "6789"

        expect(compliance_info.business_street_address).to eq "123 main street"
        expect(compliance_info.business_city).to eq "sf"
        expect(compliance_info.business_state).to eq "CA"
        expect(compliance_info.business_zip_code).to eq "94107"
        expect(compliance_info.business_type).to eq "llc"
        expect(compliance_info.business_tax_id).to eq "123123123"
      end
    end

    describe "P.O. Box validation" do
      before do
        compliance_info = user.alive_user_compliance_info
        compliance_info.dup_and_save! do |new_compliance_info|
          new_compliance_info.country = "Ghana"
        end
      end

      it "rejects an individual Ghana address that uses a P.O. Box" do
        expect do
          put :update, params: { user: params.merge(street_address: "P.O. Box 123, High street") }
        end.to_not change { user.reload.alive_user_compliance_info.street_address }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("We require a valid physical address in Ghana. We cannot accept a P.O. Box as a valid address.")
      end

      it "allows unrelated full-form updates when a legacy Ghana P.O. Box address is unchanged" do
        user.alive_user_compliance_info.dup_and_save! do |new_compliance_info|
          new_compliance_info.street_address = "PO Box 99, Accra"
        end

        expect do
          put :update, params: {
            user: params.merge(
              first_name: "newfirst",
              last_name: "newlast",
              is_business: false,
              country: "GH",
              street_address: "PO Box 99, Accra"
            )
          }
        end.to change { user.reload.alive_user_compliance_info.first_name }.to("newfirst")

        expect(user.reload.alive_user_compliance_info.last_name).to eq("newlast")
        expect(user.alive_user_compliance_info.street_address).to eq("PO Box 99, Accra")
        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Thanks! You're all set.")
      end

      it "allows unrelated full-form updates when a hidden legacy Ghana business P.O. Box is unchanged for an individual" do
        user.alive_user_compliance_info.dup_and_save! do |new_compliance_info|
          new_compliance_info.business_street_address = "PO Box 77, Accra"
        end

        expect do
          put :update, params: {
            user: params.merge(
              first_name: "newfirst",
              last_name: "newlast",
              is_business: false,
              country: "GH",
              business_street_address: "PO Box 77, Accra",
              business_country: "GH"
            )
          }
        end.to change { user.reload.alive_user_compliance_info.first_name }.to("newfirst")

        expect(user.reload.alive_user_compliance_info.last_name).to eq("newlast")
        expect(user.alive_user_compliance_info.business_street_address).to eq("PO Box 77, Accra")
        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Thanks! You're all set.")
      end

      it "rejects a business Ghana address that uses a P.O. Box" do
        expect do
          put :update, params: {
            user: params.merge(
              is_business: "on",
              business_country: "Ghana",
              business_street_address: "PO Box 456",
              business_city: "Accra",
              business_state: "",
              business_zip_code: "00233",
              business_type: UserComplianceInfo::BusinessTypes::LLC,
              business_tax_id: "123-123-123"
            )
          }
        end.to_not change { user.reload.alive_user_compliance_info.business_street_address }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("We require a valid physical address in Ghana. We cannot accept a P.O. Box as a valid address.")
      end

      it "rejects a submitted beneficiary Ghana P.O. Box even when the business address is valid" do
        expect do
          put :update, params: {
            user: params.merge(
              is_business: "on",
              street_address: "PO Box 789",
              business_country: "Ghana",
              business_street_address: "12 Independence Ave",
              business_city: "Accra",
              business_state: "",
              business_zip_code: "00233",
              business_type: UserComplianceInfo::BusinessTypes::LLC,
              business_tax_id: "123-123-123"
            )
          }
        end.to_not change { user.reload.alive_user_compliance_info.street_address }

        expect(user.reload.alive_user_compliance_info.business_street_address).to be_nil
        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("We require a valid physical address in Ghana. We cannot accept a P.O. Box as a valid address.")
      end

      it "rejects a Ghana beneficiary P.O. Box when the submitted country would not be persisted" do
        expect do
          put :update, params: { user: { country: "FR", street_address: "PO Box 999" } }
        end.to_not change { user.reload.alive_user_compliance_info.street_address }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("We require a valid physical address in Ghana. We cannot accept a P.O. Box as a valid address.")
      end

      it "rejects a Ghana beneficiary P.O. Box when the submitted country cannot be mapped" do
        expect do
          put :update, params: { user: { is_business: "on", country: "Ghana", street_address: "PO Box 999" } }
        end.to_not change { user.reload.alive_user_compliance_info.street_address }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("We require a valid physical address in Ghana. We cannot accept a P.O. Box as a valid address.")
      end

      it "rejects a Ghana business beneficiary P.O. Box when is_business is omitted" do
        user.alive_user_compliance_info.dup_and_save! do |new_compliance_info|
          new_compliance_info.is_business = true
        end

        expect do
          put :update, params: { user: { country: "FR", street_address: "PO Box 5" } }
        end.to_not change { user.reload.alive_user_compliance_info.street_address }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("We require a valid physical address in Ghana. We cannot accept a P.O. Box as a valid address.")
      end

      it "rejects toggling business mode on when a legacy Ghana beneficiary P.O. Box remains on file" do
        user.alive_user_compliance_info.dup_and_save! do |new_compliance_info|
          new_compliance_info.street_address = "PO Box 11, Accra"
        end

        expect do
          put :update, params: { user: { is_business: "on" } }
        end.to_not change { user.reload.alive_user_compliance_info.is_business }

        expect(user.reload.alive_user_compliance_info.street_address).to eq("PO Box 11, Accra")
        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("We require a valid physical address in Ghana. We cannot accept a P.O. Box as a valid address.")
      end

      it "rejects planting a Ghana business P.O. Box while business mode is off" do
        expect do
          put :update, params: { user: { is_business: false, business_street_address: "PO Box 1" } }
        end.to_not change { user.reload.alive_user_compliance_info.business_street_address }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("We require a valid physical address in Ghana. We cannot accept a P.O. Box as a valid address.")
      end

      it "rejects toggling business mode on when a dormant Ghana business P.O. Box remains on file" do
        user.alive_user_compliance_info.dup_and_save! do |new_compliance_info|
          new_compliance_info.business_street_address = "PO Box 22, Accra"
        end

        expect do
          put :update, params: { user: { is_business: "on" } }
        end.to_not change { user.reload.alive_user_compliance_info.is_business }

        expect(user.reload.alive_user_compliance_info.business_street_address).to eq("PO Box 22, Accra")
        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("We require a valid physical address in Ghana. We cannot accept a P.O. Box as a valid address.")
      end
    end

    describe "egypt bank account whose code Stripe's directory cannot resolve" do
      let(:user) { create(:user) }

      before do
        create(:user_compliance_info, user:, country: "Egypt")
        sign_in user
        allow(Stripe::Token).to receive(:create).and_raise(
          Stripe::InvalidRequestError.new("We couldn't find the bank for that BIC", "bank_account[routing_number]", code: "routing_number_invalid")
        )
      end

      it "does not save the account and tells the form which field to flag" do
        expect do
          put :update, params: {
            bank_account: {
              type: EgyptBankAccount.name,
              bank_code: "QNBAEGCX027",
              account_number: "EG800002000156789012345180002",
              account_number_confirmation: "EG800002000156789012345180002",
              account_holder_full_name: "gumbot",
            }
          }
        end.not_to change(BankAccount, :count)

        expect(response).to redirect_to(settings_payments_path)
        expect(session[:inertia_errors][:base].first).to include("QNBAEGCX rather than QNBAEGCX027")
        expect(session[:inertia_errors][:field]).to eq("bank_code")
      end
    end

    describe "egypt bank account whose branch Stripe's directory cannot resolve" do
      let(:user) { create(:user) }

      before do
        create(:user_compliance_info, user:, country: "Egypt")
        sign_in user
        allow(Stripe::Token).to receive(:create).and_raise(
          Stripe::InvalidRequestError.new("We couldn't find the bank for this account number", "bank_account[account_number]", code: "bank_account_unusable")
        )
      end

      it "does not save the account and flags the account number" do
        expect do
          put :update, params: {
            bank_account: {
              type: EgyptBankAccount.name,
              bank_code: "NBEGEGCX",
              account_number: "EG800002000156789012345180002",
              account_number_confirmation: "EG800002000156789012345180002",
              account_holder_full_name: "gumbot",
            }
          }
        end.not_to change(BankAccount, :count)

        expect(response).to redirect_to(settings_payments_path)
        expect(session[:inertia_errors][:base].first).to include("couldn't find the branch this account number belongs to")
        expect(session[:inertia_errors][:field]).to eq("account_number")
      end
    end

    describe "changing the legal country and bank account together" do
      include_context "with Stripe API stubs"

      context "when the seller becomes eligible for the recipient agreement" do
        let(:user) { create(:user) }
        let(:request_params) do
          {
            user: { is_business: true, business_country: "SM", country: "IT" },
            bank_account: {
              type: SanMarinoBankAccount.name,
              bank_code: "BASMSMSM",
              account_number: "SM86U0322509800000000270100",
              account_number_confirmation: "SM86U0322509800000000270100",
              account_holder_full_name: "Example Seller",
            },
          }
        end

        before do
          allow(Rails.env).to receive(:production?).and_return(true)
          create(:user_compliance_info, user:, country: "Italy")
          sign_in user
        end

        it "saves the new country and bank together" do
          allow(StripeMerchantAccountManager).to receive(:create_account)
          put :update, params: request_params

          expect(user.reload.alive_user_compliance_info.legal_entity_country_code).to eq("SM")
          expect(user.active_bank_account).to be_a(SanMarinoBankAccount)
        end

        it "rolls back the bank if the new country fails validation" do
          allow(UpdateUserComplianceInfo).to receive(:new).and_return(instance_double(UpdateUserComplianceInfo, process: { success: false, error_message: "Invalid address" }))
          expect { put :update, params: request_params }.not_to change(BankAccount, :count)
          expect(session[:inertia_errors][:base]).to eq(["Invalid address"])
          expect(user.comments.where(content: "Invalid address", author_id: GUMROAD_ADMIN_ID).count).to eq(1)
          expect(user.reload.alive_user_compliance_info.legal_entity_country_code).to eq("IT")
        end
      end

      it "checks the IBAN against the new business country before replacing the bank" do
        allow(Rails.env).to receive(:production?).and_return(true)
        user = create(:user)
        create(:user_compliance_info, user:, country: "San Marino")
        sign_in user
        iban = "SM86U0322509800000000270100"

        expect do
          put :update, params: {
            user: { is_business: true, business_country: "IT", country: "SM" },
            bank_account: {
              type: EuropeanBankAccount.name,
              account_number: iban,
              account_number_confirmation: iban,
              account_holder_full_name: "Example Seller",
            },
          }
        end.not_to change(BankAccount, :count)

        expect(session[:inertia_errors][:base].first).to include("We can't pay out to an IBAN from San Marino")
      end
    end

    describe "UAE bank account missing from the payout directory" do
      include_context "with Stripe API stubs"

      it "keeps the linked bank and points to the IBAN field when Stripe cannot find a replacement" do
        user = create(:user)
        create(:user_compliance_info_uae_business, user:)
        previous = create(:uae_bank_account, user:, stripe_bank_account_id: "ba_linked")
        sign_in user
        expect(Stripe::Account).not_to receive(:create)
        allow(Stripe::Token).to receive(:create).and_raise(
          Stripe::InvalidRequestError.new("We couldn't find the bank for this account number", "bank_account[account_number]", code: "bank_account_unusable")
        )

        expect do
          put :update, params: {
            bank_account: {
              type: UaeBankAccount.name,
              account_number: "AE109991234567890123456",
              account_number_confirmation: "AE109991234567890123456",
              account_holder_full_name: "gumbot",
            }
          }
        end.not_to change(BankAccount, :count)

        expect(user.reload.active_bank_account).to eq(previous)
        expect(response).to redirect_to(settings_payments_path)
        expect(session[:inertia_errors][:base].first).to include("Please enter an IBAN from a different bank.")
        expect(session[:inertia_errors][:field]).to eq("account_number")
      end
    end

    describe "uk bank account whose sort code Stripe's directory cannot find" do
      let(:user) { create(:user) }

      before do
        user.alive_user_compliance_info.update_columns(country: "United Kingdom")
        sign_in user
        allow(Stripe::Token).to receive(:create).and_raise(
          Stripe::InvalidRequestError.new("We couldn't find the bank for that sort code", "bank_account[routing_number]", code: "routing_number_invalid")
        )
      end

      it "does not save the account and flags the sort code" do
        expect do
          put :update, params: {
            bank_account: {
              type: UkBankAccount.name,
              sort_code: "60-84-64",
              account_number: "00012345",
              account_number_confirmation: "00012345",
              account_holder_full_name: "gumbot",
            }
          }
        end.not_to change(BankAccount, :count)

        expect(response).to redirect_to(settings_payments_path)
        expect(session[:inertia_errors][:base].first).to include("Please enter an account at a different bank.")
        expect(session[:inertia_errors][:field]).to eq("sort_code")
      end
    end

    describe "ach account" do
      let(:user) { create(:user) }
      before do
        sign_in user
      end

      describe "success" do
        let(:params) do
          {
            bank_account: {
              type: AchAccount.name,
              account_number: "000123456789",
              account_number_confirmation: "000123456789",
              routing_number: "110000000",
              account_holder_full_name: "gumbot"
            }
          }
        end

        let(:request) do
          create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::BANK_ACCOUNT)
        end

        before do
          request
        end

        it "creates the ach account" do
          put(:update, params:)

          bank_account = AchAccount.last
          expect(bank_account.account_number).to eq "000123456789"
          expect(bank_account.account_number_last_four).to eq "6789"
          expect(bank_account.routing_number).to eq "110000000"
          expect(bank_account.account_holder_full_name).to eq "gumbot"
          expect(bank_account.account_type).to eq "checking"
        end

        it "clears the request for the bank account" do
          put(:update, params:)

          request.reload
          expect(request.state).to eq("provided")
        end

        context "with invalid bank code" do
          before do
            params[:bank_account][:type] = "SingaporeanBankAccount"
            params[:bank_account][:bank_code] = "BKCH"
          end

          it "returns error" do
            put(:update, params:)

            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :found
            expect(session[:inertia_errors][:base]).to include("The bank code is invalid. and The branch code is invalid.")
          end
        end
      end

      describe "success with dashes/hyphens and leading/trailing spaces" do
        let(:params) do
          {
            bank_account: {
              type: AchAccount.name,
              account_number: "  000-1234-56789 ",
              account_number_confirmation: " 000-1234-56789  ",
              routing_number: "110000000",
              account_holder_full_name: "gumbot"
            }
          }
        end

        let(:request) do
          create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::BANK_ACCOUNT)
        end

        before do
          request
        end

        it "creates the ach account" do
          put(:update, params:)
          bank_account = AchAccount.last
          expect(bank_account.account_number).to eq "000123456789"
          expect(bank_account.account_number_last_four).to eq "6789"
          expect(bank_account.routing_number).to eq "110000000"
          expect(bank_account.account_holder_full_name).to eq "gumbot"
          expect(bank_account.account_type).to eq "checking"
        end

        it "clears the request for the bank account" do
          put(:update, params:)
          request.reload
          expect(request.state).to eq("provided")
        end
      end

      describe "switching to PayPal would forfeit the existing balance" do
        let(:params) { { payment_address: "paypal@example.com" } }
        let(:service) { instance_double(UpdatePayoutMethod, process: { error: :confirm_balance_forfeit }) }

        before do
          allow(UpdatePayoutMethod).to receive(:new).and_return(service)
        end

        it "asks the seller to confirm the forfeit" do
          put :update, params: params

          expect(response).to redirect_to(settings_payments_path)
          expect(session[:inertia_errors][:base]).to include("PayPal was not saved as your payout method. Click Update settings again to see the balance you would forfeit, then confirm.")
        end
      end

      describe "concurrent payout method change" do
        let(:params) { { card: { token: "tok_123" } } }
        let(:service) { instance_double(UpdatePayoutMethod, process: { error: :concurrent_payout_method_change }) }

        before do
          allow(UpdatePayoutMethod).to receive(:new).and_return(service)
        end

        it "shows a retry message" do
          put :update, params: params

          expect(response).to redirect_to(settings_payments_path)
          expect(response).to have_http_status :found
          expect(session[:inertia_errors][:base]).to include("Another change was submitted at the same time. Please try again.")
        end
      end

      describe "account number and repeated account number don't match" do
        let(:params) do
          {
            bank_account: {
              type: AchAccount.name,
              account_number: "123123123",
              account_number_confirmation: "222222222",
              routing_number: "110000000",
              account_holder_full_name: "gumbot"
            }
          }
        end

        let(:request) do
          create(:user_compliance_info_request, field_needed: UserComplianceInfoFields::BANK_ACCOUNT)
        end

        before do
          request
        end

        it "fails if the account numbers don't match" do
          put(:update, params:)
          expect(response).to redirect_to(settings_payments_path)
          expect(response).to have_http_status :found
          expect(session[:inertia_errors][:base]).to include("The account numbers do not match.")
        end

        it "does not clear the request for the bank account" do
          put(:update, params:)
          request.reload
          expect(request.state).to eq("requested")
        end
      end

      describe "account_number_confirmation is nil" do
        let(:params) do
          {
            bank_account: {
              type: AchAccount.name,
              account_number: "000123456789",
              routing_number: "110000000",
              account_holder_full_name: "gumbot"
            }
          }
        end

        it "returns a validation error instead of raising NoMethodError" do
          put(:update, params:)
          expect(response).to redirect_to(settings_payments_path)
          expect(response).to have_http_status :found
          expect(session[:inertia_errors][:base]).to include("The account numbers do not match.")
        end
      end

      describe "canadian bank account" do
        let(:user) { create(:user) }

        before do
          user.alive_user_compliance_info.update_columns(country: "Canada")
          sign_in user
        end

        describe "success" do
          let(:params) do
            {
              bank_account: {
                type: CanadianBankAccount.name,
                account_number: "000123456789",
                account_number_confirmation: "000123456789",
                transit_number: "11000",
                institution_number: "000",
                account_holder_full_name: "gumbot"
              }
            }
          end

          let(:request) do
            create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::BANK_ACCOUNT)
          end

          before do
            request
          end

          it "creates the ach account" do
            put(:update, params:)
            bank_account = CanadianBankAccount.last
            expect(bank_account.account_number).to eq "000123456789"
            expect(bank_account.account_number_last_four).to eq "6789"
            expect(bank_account.routing_number).to eq "11000-000"
            expect(bank_account.account_holder_full_name).to eq "gumbot"
          end

          it "clears the request for the bank account" do
            put(:update, params:)
            request.reload
            expect(request.state).to eq("provided")
          end
        end

        describe "account number and repeated account number don't match" do
          let(:params) do
            {
              bank_account: {
                type: CanadianBankAccount.name,
                account_number: "123123123",
                account_number_confirmation: "222222222",
                transit_number: "22222",
                institution_number: "111",
                account_holder_full_name: "gumbot"
              }
            }
          end

          let(:request) do
            create(:user_compliance_info_request, field_needed: UserComplianceInfoFields::BANK_ACCOUNT)
          end

          before do
            request
          end

          it "fails if the account numbers don't match" do
            put(:update, params:)
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :found
            expect(session[:inertia_errors][:base]).to include("The account numbers do not match.")
          end

          it "does not clear the request for the bank account" do
            put(:update, params:)
            request.reload
            expect(request.state).to eq("requested")
          end
        end
      end

      describe "australian bank account" do
        let(:user) { create(:user) }

        before do
          user.alive_user_compliance_info.update_columns(country: "Australia")
          sign_in user
        end

        describe "success" do
          let(:params) do
            {
              bank_account: {
                type: AustralianBankAccount.name,
                account_number: "000123456",
                account_number_confirmation: "000123456",
                bsb_number: "110000",
                account_holder_full_name: "gumbot"
              }
            }
          end

          let(:request) do
            create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::BANK_ACCOUNT)
          end

          before do
            request
          end

          it "creates the ach account" do
            put(:update, params:)
            bank_account = AustralianBankAccount.last
            expect(bank_account.account_number).to eq "000123456"
            expect(bank_account.account_number_last_four).to eq "3456"
            expect(bank_account.routing_number).to eq "110000"
            expect(bank_account.account_holder_full_name).to eq "gumbot"
            expect(user.reload.stripe_account).to be_present
          end

          it "clears the request for the bank account" do
            put(:update, params:)
            request.reload
            expect(request.state).to eq("provided")
          end
        end

        describe "account number and repeated account number don't match" do
          let(:params) do
            {
              bank_account: {
                type: AustralianBankAccount.name,
                account_number: "123123123",
                account_number_confirmation: "222222222",
                transit_number: "223222",
                account_holder_full_name: "gumbot"
              }
            }
          end

          let(:request) do
            create(:user_compliance_info_request, field_needed: UserComplianceInfoFields::BANK_ACCOUNT)
          end

          before do
            request
          end

          it "fails if the account numbers don't match" do
            put(:update, params:)
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :found
            expect(session[:inertia_errors][:base]).to include("The account numbers do not match.")
          end

          it "does not clear the request for the bank account" do
            put(:update, params:)
            request.reload
            expect(request.state).to eq("requested")
          end
        end
      end

      describe "uk bank account" do
        let(:user) { create(:user) }

        before do
          user.alive_user_compliance_info.update_columns(country: "United Kingdom")
          sign_in user
        end

        describe "success" do
          let(:params) do
            {
              bank_account: {
                type: UkBankAccount.name,
                account_number: "00012345",
                account_number_confirmation: "00012345",
                sort_code: "23-14-70",
                account_holder_full_name: "gumbot"
              }
            }
          end

          let(:request) do
            create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::BANK_ACCOUNT)
          end

          before do
            request
          end

          it "creates the ach account" do
            put(:update, params:)
            bank_account = UkBankAccount.last
            expect(bank_account.account_number).to eq "00012345"
            expect(bank_account.account_number_last_four).to eq "2345"
            expect(bank_account.routing_number).to eq "23-14-70"
            expect(bank_account.account_holder_full_name).to eq "gumbot"
          end

          it "clears the request for the bank account" do
            put(:update, params:)
            request.reload
            expect(request.state).to eq("provided")
          end
        end

        describe "account number and repeated account number don't match" do
          let(:params) do
            {
              bank_account: {
                type: UkBankAccount.name,
                account_number: "123123123",
                account_number_confirmation: "222222222",
                transit_number: "22-32-22",
                account_holder_full_name: "gumbot"
              }
            }
          end

          let(:request) do
            create(:user_compliance_info_request, field_needed: UserComplianceInfoFields::BANK_ACCOUNT)
          end

          before do
            request
          end

          it "fails if the account numbers don't match" do
            put(:update, params:)
            expect(response).to redirect_to(settings_payments_path)
            expect(response).to have_http_status :found
            expect(session[:inertia_errors][:base]).to include("The account numbers do not match.")
          end

          it "does not clear the request for the bank account" do
            put(:update, params:)
            request.reload
            expect(request.state).to eq("requested")
          end
        end
      end

      describe "gibraltar bank account" do
        let(:user) { create(:user) }

        before do
          user.alive_user_compliance_info.update_columns(country: "Gibraltar")
          sign_in user
        end

        describe "success" do
          let(:params) do
            {
              bank_account: {
                type: GibraltarBankAccount.name,
                account_number: "00012345",
                account_number_confirmation: "00012345",
                sort_code: "10-88-00",
                account_holder_full_name: "gumbot"
              }
            }
          end

          let(:request) do
            create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::BANK_ACCOUNT)
          end

          before do
            request
          end

          it "creates the gibraltar bank account" do
            put(:update, params:)
            bank_account = GibraltarBankAccount.last
            expect(bank_account.account_number).to eq "00012345"
            expect(bank_account.account_number_last_four).to eq "2345"
            expect(bank_account.routing_number).to eq "10-88-00"
            expect(bank_account.account_holder_full_name).to eq "gumbot"
          end

          it "clears the request for the bank account" do
            put(:update, params:)
            request.reload
            expect(request.state).to eq("provided")
          end
        end
      end
    end

    context "when setting the PayPal payout address" do
      before do
        user.update!(user_risk_state: "compliant", payment_address: "sam@example.com")
      end

      it "fails if payout address contains non-ASCII characters" do
        put :update, params: { payment_address: "sebastian.ripenås@example.com" }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("Email address cannot contain non-ASCII characters")
      end

      it "fails if bank payouts are supported in seller's country" do
        user.update!(payment_address: "")

        put :update, xhr: true, params: { payment_address: "sebastian@example.com" }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("PayPal payouts are not supported in your country.")
      end

      it "succeeds if bank payouts are not supported in seller's country" do
        user.alive_user_compliance_info.dup_and_save { |nuci| nuci.country = "Brazil" }

        put :update, params: { payment_address: "sebastian@example.com" }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Thanks! You're all set.")
        expect(user.reload.payment_address).to eq("sebastian@example.com")
      end

      it "resumes payouts if account is not flagged or suspended" do
        user.update!(payment_address: "")
        stripe_account = create(:merchant_account_stripe, user: user)
        create(:user_compliance_info_request, user: user, field_needed: UserComplianceInfoFields::Individual::TAX_ID)
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
        user.alive_user_compliance_info.dup_and_save { |nuci| nuci.country = "Brazil" }

        put :update, params: { payment_address: "sebastian@example.com" }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(user.reload.payment_address).to eq("sebastian@example.com")
        expect(stripe_account.reload.alive?).to be false
        expect(user.user_compliance_info_requests.requested.count).to eq(0)
        expect(user.payouts_paused_internally?).to be false
        expect(user.payouts_paused_by).to be nil
        expect(user.payouts_paused_by_source).to be nil
      end

      it "does not resume payouts if account is flagged or suspended" do
        user.update!(payment_address: "", user_risk_state: "flagged_for_fraud")
        stripe_account = create(:merchant_account_stripe, user: user)
        create(:user_compliance_info_request, user: user, field_needed: UserComplianceInfoFields::Individual::TAX_ID)
        user.update!(payouts_paused_internally: true)
        user.alive_user_compliance_info.dup_and_save { |nuci| nuci.country = "Brazil" }

        put :update, params: { payment_address: "sebastian@example.com" }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(user.reload.payment_address).to eq("sebastian@example.com")
        expect(stripe_account.reload.alive?).to be false
        expect(user.user_compliance_info_requests.requested.count).to eq(0)
        expect(user.payouts_paused_internally?).to be true
      end
    end

    context "when setting a debit card as the payout method", :vcr do
      before do
        user.update!(user_risk_state: "compliant", payment_address: nil)
        create(:card_bank_account, user:)

        @card_params = lambda do
          card_token = Stripe::Token.retrieve(CardParamsSpecHelper.success_debit_visa[:token])
          { card: { stripe_token: card_token.id } }
        end
      end

      it "succeeds when the previous payout method was a bank account" do
        user.active_bank_account.destroy!
        create(:uk_bank_account, user:)

        put :update, xhr: true, params: @card_params.call

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Thanks! You're all set.")

        user.reload
        active_bank_account = user.active_bank_account
        expect(active_bank_account).to be_an_instance_of(CardBankAccount)

        credit_card = active_bank_account.credit_card
        expect(credit_card.visual).to eq("**** **** **** 5556")
        expect(credit_card.expiry_month).to eq(11)
        expect(credit_card.expiry_year).to eq(2026)
      end
    end

    context "when updating country" do
      it "calls UpdateUserCountry service" do
        expect(UpdateUserCountry).to receive(:new).with(new_country_code: "GB", user:).and_call_original

        put :update, params: { user: { updated_country_code: "GB" } }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Country changed to United Kingdom.")
        expect(flash[:country_change_warning]).to be_nil
      end

      it "notifies error tracker if there is an error" do
        expect(ErrorNotifier).to receive(:notify).exactly(:once)
        allow_any_instance_of(User).to receive(:forfeit_unpaid_balance!).and_raise(StandardError)

        put :update, params: { user: { updated_country_code: "GB" } }

        expect(response).to redirect_to(settings_payments_path)
        expect(response).to have_http_status :found
        expect(session[:inertia_errors][:base]).to include("Country update failed")
      end

      it "rejects the change with a clear message when a payout is still processing" do
        create(:payment, user:, state: "processing")

        put :update, params: { user: { updated_country_code: "GB" } }

        expect(response).to redirect_to(settings_payments_path)
        expect(session[:inertia_errors][:base]).to include("You have a payout in progress. You can change your country once it has been processed.")
        expect(user.reload.alive_user_compliance_info.legal_entity_country_code).not_to eq("GB")
      end

      # The page is a single form with one save button, so sellers routinely change their country
      # and fill in their bank/identity details in the same submission. Only the country change is
      # applied; everything else is discarded because it belongs to the old country. The seller has
      # to be told that, otherwise the save looks successful and nothing persists (issue #1411).
      context "when the same request also carries payout or identity details" do
        let(:warning) { "Your country is now United Kingdom. We didn’t save your other changes." }

        it "tells the seller the bank details were not saved" do
          put :update, params: {
            user: { updated_country_code: "GB" },
            bank_account: {
              type: AchAccount.name,
              account_number: "0123456789",
              account_number_confirmation: "0123456789",
              routing_number: "110000000",
              account_holder_full_name: "barnabas barnabastein",
            },
          }

          expect(response).to redirect_to(settings_payments_path)
          expect(user.reload.alive_user_compliance_info.legal_entity_country_code).to eq("GB")
          expect(user.active_bank_account).to be_nil
          expect(flash[:notice]).to be_nil
          expect(flash[:country_change_warning]).to eq(warning)
        end

        # `params` also carries a tax ID, which trips its own branch — exclude it so this case can
        # only pass through the identity-field comparison it is named for.
        it "tells the seller the identity details were not saved" do
          put :update, params: { user: params.except(:ssn_last_four).merge(updated_country_code: "GB") }

          expect(user.reload.alive_user_compliance_info.first_name).to be_nil
          expect(flash[:country_change_warning]).to eq(warning)
        end

        it "tells the seller the PayPal payout address was not saved" do
          put :update, params: { user: { updated_country_code: "GB" }, payment_address: "barnabas@example.com" }

          expect(user.reload.payment_address).not_to eq("barnabas@example.com")
          expect(flash[:country_change_warning]).to eq(warning)
        end

        it "tells the seller a renamed bank account holder was not saved" do
          create(:ach_account, user:, account_holder_full_name: "barnabas barnabastein")

          put :update, params: {
            user: { updated_country_code: "GB" },
            bank_account: { type: AchAccount.name, account_holder_full_name: "barnabas barnabastein jr" },
          }

          expect(flash[:country_change_warning]).to eq(warning)
        end

        it "tells the seller a compliance field outside the common set was not saved" do
          put :update, params: { user: { updated_country_code: "GB", nationality: "GB", job_title: "Director" } }

          expect(flash[:country_change_warning]).to eq(warning)
        end

        it "tells the seller a newly typed tax ID was not saved" do
          put :update, params: { user: { updated_country_code: "GB", individual_tax_id: "123456789" } }

          expect(flash[:country_change_warning]).to eq(warning)
        end

        # The form renders a stored tax ID as bullets, and those bullets come back on save. That
        # is the stored value echoing, not the seller retyping their tax ID.
        it "keeps the plain message when the tax ID comes back masked" do
          put :update, params: { user: { updated_country_code: "GB", individual_tax_id: "•••••6789" } }

          expect(flash[:notice]).to eq("Country changed to United Kingdom.")
        end

        it "keeps the plain message when the bank account holder name is echoed unchanged" do
          create(:ach_account, user:, account_holder_full_name: "barnabas barnabastein")

          put :update, params: {
            user: { updated_country_code: "GB" },
            bank_account: { type: AchAccount.name, account_holder_full_name: "barnabas barnabastein" },
          }

          expect(flash[:notice]).to eq("Country changed to United Kingdom.")
        end

        it "tells the seller a switch to a business account was not saved" do
          put :update, params: { user: { updated_country_code: "GB", is_business: "on" } }

          expect(user.reload.alive_user_compliance_info.is_business?).to eq(false)
          expect(flash[:country_change_warning]).to eq(warning)
        end

        it "tells the seller a switch back to an individual account was not saved" do
          user.alive_user_compliance_info.mark_deleted!
          create(:user_compliance_info_business, user:)

          put :update, params: { user: { updated_country_code: "GB", is_business: "off" } }

          expect(flash[:country_change_warning]).to eq(warning)
        end

        # A business account changes its country through the `country` param rather than
        # `updated_country_code`, and that param is only persisted while the account is a business.
        it "tells the seller a business country change alongside the country change was not saved" do
          user.alive_user_compliance_info.mark_deleted!
          create(:user_compliance_info_business, user:, country: "United States", business_country: "United States")

          put :update, params: { user: { updated_country_code: "GB", is_business: "on", business_country: "CA" } }

          expect(flash[:country_change_warning]).to eq(warning)
        end

        it "keeps the plain message when the business country is echoed unchanged" do
          user.alive_user_compliance_info.mark_deleted!
          create(:user_compliance_info_business, user:, country: "United States", business_country: "United States")

          put :update, params: { user: { updated_country_code: "GB", is_business: "on", country: "US", business_country: "US" } }

          expect(flash[:notice]).to eq("Country changed to United Kingdom.")
        end

        # Payout preferences are saved on the seller lower down the same action, so the country
        # change discards them along with everything else on the page.
        it "tells the seller a new payout schedule was not saved" do
          put :update, params: { user: { updated_country_code: "GB" }, payout_frequency: User::PayoutSchedule::MONTHLY }

          expect(user.reload.payout_frequency).to eq(User::PayoutSchedule::WEEKLY)
          expect(flash[:country_change_warning]).to eq(warning)
        end

        it "tells the seller a new payout threshold was not saved" do
          put :update, params: { user: { updated_country_code: "GB" }, payout_threshold_cents: 20_000 }

          expect(user.reload.payout_threshold_cents).not_to eq(20_000)
          expect(flash[:country_change_warning]).to eq(warning)
        end

        it "keeps the plain message when the payout threshold arrives as an array" do
          put :update, params: { user: { updated_country_code: "GB" }, payout_threshold_cents: ["20000"] }

          expect(flash[:notice]).to eq("Country changed to United Kingdom.")
        end

        it "tells the seller a paused-payouts switch was not saved" do
          put :update, params: { user: { updated_country_code: "GB" }, payouts_paused_by_user: true }

          expect(user.reload.payouts_paused_by_user?).to eq(false)
          expect(flash[:country_change_warning]).to eq(warning)
        end

        # The page posts every payout preference back on each save, so the stored values coming
        # back unchanged are not something the seller just typed.
        it "keeps the plain message when the payout preferences only echo what is already stored" do
          put :update, params: {
            user: { updated_country_code: "GB" },
            payouts_paused_by_user: user.payouts_paused_by_user?,
            payout_frequency: user.payout_frequency,
            payout_threshold_cents: user.payout_threshold_cents,
            disable_buyer_local_currency: user.disable_buyer_local_currency,
            disable_buyer_currency_rounding: user.disable_buyer_currency_rounding,
          }

          expect(flash[:notice]).to eq("Country changed to United Kingdom.")
        end

        it "keeps the plain message when only the country was submitted" do
          put :update, params: { user: { updated_country_code: "GB", is_business: "off" } }

          expect(flash[:notice]).to eq("Country changed to United Kingdom.")
        end

        # The form loads every stored compliance value and posts them all back on save, so a
        # seller who only touches the country dropdown still submits their name, address and date
        # of birth. Those are not new input, so they must not trigger the longer warning.
        it "keeps the plain message when the submitted details only echo what is already stored" do
          user.alive_user_compliance_info.mark_deleted!
          stored = create(:user_compliance_info, user:, country: "United States")

          put :update, params: {
            user: {
              updated_country_code: "GB",
              first_name: stored.first_name,
              last_name: stored.last_name,
              street_address: stored.street_address,
              city: stored.city,
              state: stored.state,
              zip_code: stored.zip_code,
              phone: stored.phone,
              dob_year: stored.birthday.year.to_s,
              dob_month: stored.birthday.month.to_s,
              dob_day: stored.birthday.day.to_s,
            },
          }

          expect(flash[:notice]).to eq("Country changed to United Kingdom.")
        end
      end
    end
  end

  describe "POST set_country" do
    let(:user) { create(:user) }
    let(:params) { { country: "US", zip_code: "94104" } }

    before do
      sign_in user
    end

    it "forbids setting a French overseas department as the country" do
      %w[GF GP MQ YT MF].each do |code|
        post :set_country, params: params.merge(country: code), as: :json
        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body["error"]).to match(/Select France instead/)
      end
      expect(user.reload.fetch_or_build_user_compliance_info.country).to be_blank
    end

    it "updates the country and returns the proper response" do
      post :set_country, params:, as: :json

      expect(response).to be_successful

      user.reload
      compliance_info = user.fetch_or_build_user_compliance_info
      expect(compliance_info.country).to eq "United States"
    end

    it "saves the country and reports when the follow-up enqueue cannot reach Redis" do
      allow(DetectLegalEntityCountryDriftJob).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)
      allow(ErrorNotifier).to receive(:notify)
      expect(ErrorNotifier).to receive(:notify).with(an_instance_of(RedisClient::CannotConnectError), user_compliance_info_id: kind_of(Integer)).at_least(:once)

      post :set_country, params:, as: :json

      expect(response).to be_successful
      expect(user.reload.alive_user_compliance_info.country).to eq "United States"
    end

    describe "user compliance info" do
      it "creates a new user compliance info" do
        expect do
          post :set_country, params:, as: :json
        end.to change { UserComplianceInfo.count }.by(2)

        expect(response).to be_successful
      end

      it "creates compliance info without a country" do
        expect do
          post :set_country, params: params.except(:country), as: :json
        end.to change { UserComplianceInfo.count }.by(2)
        expect(response).to be_successful
      end
    end

    describe "user selects specific country" do
      describe "US" do
        it "sets the default currency to USD" do
          post :set_country, params:, as: :json

          expect(response).to be_successful
          user.reload
          expect(user.currency_type).to eq(Currency::USD)
        end
      end

      describe "CA" do
        it "sets the default currency to CAD" do
          post :set_country, params: params.merge(country: "CA"), as: :json

          expect(response).to be_successful
          user.reload
          expect(user.currency_type).to eq(Currency::CAD)
        end
      end

      describe "US outlying areas" do
        it "rejects PR so the catch-22 in issue #394 cannot recur via direct POST (PR is a US state)" do
          expect do
            post :set_country, params: params.merge(country: "PR"), as: :json
          end.not_to change { UserComplianceInfo.count }
          expect(response).to be_forbidden
        end

        {
          "GU" => "Guam",
          "VI" => "Virgin Islands, U.S.",
          "AS" => "American Samoa",
          "MP" => "Northern Mariana Islands",
          "UM" => "United States Minor Outlying Islands",
        }.each do |code, name|
          it "allows #{code} because it routes to PayPal payouts" do
            post :set_country, params: params.merge(country: code), as: :json
            expect(response).to be_successful
            user.reload
            expect(user.fetch_or_build_user_compliance_info.country).to eq(name)
          end
        end
      end
    end
  end

  describe "POST opt_in_to_au_backtax_collection" do
    let(:creator) { create(:user_with_compliance_info) }
    let(:params) { { signature: "Chuck Bartowski" } }

    before do
      sign_in creator
    end

    it "creates the backtax agreement and returns the proper response" do
      post :opt_in_to_au_backtax_collection, params:, as: :json

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)

      creator.reload
      expect(creator.backtax_agreements.count).to eq(1)
    end

    it "returns an error if the signature is not the same length as the name in the creator's settings" do
      post :opt_in_to_au_backtax_collection, params: params.merge(signature: "Chuck"), as: :json

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(false)
      expect(response.parsed_body["error"]).to eq("Please enter your exact name.")
    end
  end

  describe "GET paypal_connect" do
    def paypal_params(paypal_merchant_reference:)
      {
        merchantId: "6",
        merchantIdInPayPal: paypal_merchant_reference,
        permissionsGranted: "true",
        accountStatus: "BUSINESS_ACCOUNT",
        consentStatus: "true",
        productIntentID: "addipmt",
        isEmailConfirmed: "true"
      }
    end

    before do
      seller.mark_compliant!(author_name: "ContentModeration")
      session[:paypal_connect_tracking_id] = "6"
    end

    context "when the return does not match a connect started in this browser" do
      it "connects nothing when the session holds no tracking id" do
        session.delete(:paypal_connect_tracking_id)
        expect do
          get :paypal_connect, params: paypal_params(paypal_merchant_reference: "ATTACKERMERCH")
        end.not_to change { MerchantAccount.count }
        expect(flash[:notice]).to eq("There was an error connecting your PayPal account with Gumroad.")
      end

      it "connects nothing when merchantId only shares the seller's external_id prefix" do
        session[:paypal_connect_tracking_id] = "6-1700000000abc"
        expect do
          get :paypal_connect, params: paypal_params(paypal_merchant_reference: "ATTACKERMERCH").merge(merchantId: "6-x")
        end.not_to change { MerchantAccount.count }
        expect(flash[:notice]).to eq("There was an error connecting your PayPal account with Gumroad.")
      end

      it "uses the tracking id once" do
        get :paypal_connect, params: paypal_params(paypal_merchant_reference: "A8RLJ7R5E389A")
        expect(session[:paypal_connect_tracking_id]).to be_nil
      end
    end

    context "when the user has merchant migration enabled" do
      before do
        seller.check_merchant_account_is_linked = true
        seller.save
      end

      context "when PayPal account connection is successful" do
        it "creates a new MerchantAccount record and redirects the user on success" do
          current_time = Time.current.change(usec: 0)
          travel_to(current_time) do
            expect do
              get :paypal_connect, params: paypal_params(paypal_merchant_reference: "A8RLJ7R5E389A")
            end.to change { MerchantAccount.count }.by(1)
          end

          merchant_account = MerchantAccount.last
          expect(merchant_account.charge_processor_id).to eq(PaypalChargeProcessor.charge_processor_id)
          expect(merchant_account.charge_processor_merchant_id).to eq("A8RLJ7R5E389A")
          expect(merchant_account.charge_processor_alive_at).to eq(current_time)
          expect(merchant_account.meta["merchantId"]).to eq("6")
          expect(merchant_account.meta["permissionsGranted"]).to eq("true")
          expect(merchant_account.meta["accountStatus"]).to eq("BUSINESS_ACCOUNT")
          expect(merchant_account.meta["consentStatus"]).to eq("true")
          expect(merchant_account.meta["productIntentID"]).to eq("addipmt")
          expect(merchant_account.meta["isEmailConfirmed"]).to eq("true")
          expect(seller.reload.check_merchant_account_is_linked).to be(true)

          expect(response).to redirect_to(checkout_form_path)
        end
      end

      context "when active subscriptions use the connected PayPal account" do
        let!(:connected) { create(:merchant_account_paypal, user: seller, charge_processor_merchant_id: "B66YJBBNCRW6L", charge_processor_verified_at: Time.current) }

        before { allow_any_instance_of(User).to receive(:paypal_disconnect_allowed?).and_return(false) }

        it "refuses to replace it with a different PayPal account" do
          expect_any_instance_of(PaypalMerchantAccountManager).not_to receive(:update_merchant_account)

          get :paypal_connect, params: paypal_params(paypal_merchant_reference: "A8RLJ7R5E389A")

          expect(response).to redirect_to(checkout_form_path)
          expect(flash[:alert]).to include("Your PayPal account was not changed.")
          expect(seller.merchant_accounts.alive.paypal).to eq([connected])
        end

        it "lets the seller reconnect the same PayPal account" do
          get :paypal_connect, params: paypal_params(paypal_merchant_reference: "B66YJBBNCRW6L")

          expect(flash[:notice]).to eq("You have successfully connected your PayPal account with Gumroad.")
          expect(seller.merchant_accounts.alive.paypal).to eq([connected])
        end
      end

      context "when PayPal account connection is not successful" do
        it "redirects user to payments settings path" do
          get :paypal_connect, params: paypal_params(paypal_merchant_reference: nil)
          expect(response).to redirect_to(checkout_form_path)
        end

        it "allows same PayPal account to be connected even when it is already connected to the another Gumroad Account" do
          merchant_account = create(:merchant_account_paypal, charge_processor_merchant_id: "A8RLJ7R5E389A")
          expect do
            get :paypal_connect, params: paypal_params(paypal_merchant_reference: merchant_account.charge_processor_merchant_id)
          end.to change { MerchantAccount.count }.by(1)
        end

        context "when there is some error connecting PayPal account" do
          it "flashes PayPal account connection error" do
            get :paypal_connect, params: paypal_params(paypal_merchant_reference: nil)
            expect(response).to redirect_to(checkout_form_path)
            expect(flash[:notice]).to eq("There was an error connecting your PayPal account with Gumroad.")
          end
        end
      end
    end

    context "when the user has merchant migration enabled by way of the feature flag" do
      before do
        seller.check_merchant_account_is_linked = false
        seller.save

        Feature.activate_user(:merchant_migration, seller)
      end

      after do
        Feature.deactivate_user(:merchant_migration, seller)
      end

      context "when the PayPal account connection is successful" do
        it "does not set the `check_merchant_account_is_linked` property to `true` for the user on success" do
          expect do
            get :paypal_connect, params: paypal_params(paypal_merchant_reference: "A8RLJ7R5E389A")
          end.to change { MerchantAccount.count }.by(1)

          expect(seller.reload.check_merchant_account_is_linked).to be(false)
          expect(response).to redirect_to(checkout_form_path)
        end
      end
    end

    context "when PayPal account connection is successful" do
      it "creates a new MerchantAccount record and redirects the user on success" do
        current_time = Time.current.change(usec: 0)
        travel_to(current_time) do
          expect do
            get :paypal_connect, params: paypal_params(paypal_merchant_reference: "A8RLJ7R5E389A")
          end.to change { MerchantAccount.count }.by(1)
        end

        merchant_account = MerchantAccount.last
        expect(merchant_account.charge_processor_id).to eq(PaypalChargeProcessor.charge_processor_id)
        expect(merchant_account.charge_processor_merchant_id).to eq("A8RLJ7R5E389A")
        expect(merchant_account.charge_processor_alive_at).to eq(current_time)
        expect(merchant_account.meta["merchantId"]).to eq("6")
        expect(merchant_account.meta["permissionsGranted"]).to eq("true")
        expect(merchant_account.meta["accountStatus"]).to eq("BUSINESS_ACCOUNT")
        expect(merchant_account.meta["consentStatus"]).to eq("true")
        expect(merchant_account.meta["productIntentID"]).to eq("addipmt")
        expect(merchant_account.meta["isEmailConfirmed"]).to eq("true")
        expect(seller.reload.check_merchant_account_is_linked).to be(false)

        expect(response).to redirect_to(checkout_form_path)
      end
    end

    context "when PayPal account connection is not successful" do
      it "redirects user to payments settings path" do
        get :paypal_connect, params: paypal_params(paypal_merchant_reference: nil)
        expect(response).to redirect_to(checkout_form_path)
      end

      it "allows same PayPal account to be connected even when it is already connected to the another Gumroad Account" do
        merchant_account = create(:merchant_account_paypal, charge_processor_merchant_id: "A8RLJ7R5E389A")
        expect do
          get :paypal_connect, params: paypal_params(paypal_merchant_reference: merchant_account.charge_processor_merchant_id)
        end.to change { MerchantAccount.count }.by(1)
      end

      context "when there is some error connecting PayPal account" do
        it "flashes PayPal account connection error" do
          get :paypal_connect, params: paypal_params(paypal_merchant_reference: nil)
          expect(flash[:notice]).to eq("There was an error connecting your PayPal account with Gumroad.")
        end
      end

      context "when the user's country is not supported by paypal commerce platform" do
        before do
          seller.alive_user_compliance_info.update_columns(country: "India")
        end

        it "still connects the paypal account if paypal account is from a supported country" do
          get :paypal_connect, params: paypal_params(paypal_merchant_reference: "A8RLJ7R5E389A")
          expect(response).to redirect_to(checkout_form_path)
          expect(flash[:notice]).to eq("You have successfully connected your PayPal account with Gumroad.")
          expect(seller.merchant_accounts.count).to eq(1)
        end
      end

      # The refusal depends on MerchantAccount#paypal_account_details mapping PayPal's "C2" to "CN".
      context "when PayPal returns C2 instead of CN as country code for Chinese accounts" do
        before do
          seller.alive_user_compliance_info.update_columns(country: "China")
        end

        it "refuses the connection and leaves no live merchant account behind" do
          get :paypal_connect, params: paypal_params(paypal_merchant_reference: "MUWSRAF6QLQJG")

          expect(response).to redirect_to(checkout_form_path)
          expect(flash[:notice]).to eq("Your PayPal account could not be connected because this PayPal integration is not supported in your country.")
          expect(seller.merchant_accounts.alive.count).to eq(0)
        end

        it "does not re-run the country check on an already verified mainland-China account" do
          create(:merchant_account_paypal, user: seller, charge_processor_merchant_id: "MUWSRAF6QLQJG",
                                           charge_processor_verified_at: Time.current, charge_processor_alive_at: Time.current)

          get :paypal_connect, params: paypal_params(paypal_merchant_reference: "MUWSRAF6QLQJG")

          expect(response).to redirect_to(checkout_form_path)
          expect(flash[:notice]).to eq("You have successfully connected your PayPal account with Gumroad.")
          expect(seller.merchant_accounts.alive.paypal.count).to eq(1)
        end
      end

      context "when the user's paypal account country is not supported by paypal commerce platform" do
        it "redirects to payments settings page with proper error message" do
          expect(seller.alive_user_compliance_info.country).to eq("United States")

          get :paypal_connect, params: paypal_params(paypal_merchant_reference: "U6E6N859GJJYQ")

          expect(response).to redirect_to(checkout_form_path)
          expect(flash[:notice]).to eq("Your PayPal account could not be connected because this PayPal integration is not supported in your country.")
          expect(seller.merchant_accounts.alive.count).to eq(0)
        end
      end
    end
  end

  describe "POST remove_credit_card" do
    it "returns failure if credit card is required by the user, else removes the credit card and returns success" do
      user_with_credit_card = create(:user, credit_card: create(:credit_card))
      sign_in user_with_credit_card
      expect(user_with_credit_card.reload.credit_card).to_not be(nil)

      allow_any_instance_of(User).to receive(:requires_credit_card?).and_return(true)
      post :remove_credit_card
      expect(response).to have_http_status :bad_request
      expect(user_with_credit_card.reload.credit_card).not_to be(nil)

      allow_any_instance_of(User).to receive(:requires_credit_card?).and_return(false)
      post :remove_credit_card
      expect(response).to be_successful
      expect(user_with_credit_card.reload.credit_card).to be(nil)
    end
  end

  describe "payout settings management by team members" do
    before do
      allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info).and_return(true)
    end

    context "when signed in as admin for seller" do
      include_context "with user signed in as admin for seller"

      it "allows updating the payout threshold" do
        expect do
          put :update, params: { payout_threshold_cents: 20_000 }
        end.to change { seller.reload.payout_threshold_cents.to_i }.to(20_000)

        expect(response).to redirect_to(settings_payments_path)
      end

      it "creates an audit comment on the seller account attributing the change to the team admin" do
        expect do
          put :update, params: { payout_threshold_cents: 20_000 }
        end.to change { seller.reload.comments.count }.by(1)

        comment = seller.comments.last
        expect(comment.author_id).to eq(user_with_role_for_seller.id)
        expect(comment.comment_type).to eq(Comment::COMMENT_TYPE_NOTE)
        expect(comment.content).to eq("Payout settings updated by team admin #{user_with_role_for_seller.email}")
      end

      it "does not create an audit comment when the update is rejected" do
        expect do
          put :update, params: { payout_threshold_cents: seller.minimum_payout_threshold_cents - 1 }
        end.not_to change { seller.reload.comments.count }
      end

      it "does not fail the request when the audit comment cannot be written" do
        allow_any_instance_of(Comment).to receive(:save!).and_raise(ActiveRecord::RecordInvalid)
        expect(ErrorNotifier).to receive(:notify)

        expect do
          put :update, params: { payout_threshold_cents: 20_000 }
        end.to change { seller.reload.payout_threshold_cents.to_i }.to(20_000)

        expect(response).to redirect_to(settings_payments_path)
      end

      it "allows removing the saved debit card and logs an audit comment" do
        seller.update!(credit_card: create(:credit_card))
        allow_any_instance_of(User).to receive(:requires_credit_card?).and_return(false)

        expect do
          post :remove_credit_card
        end.to change { seller.reload.comments.count }.by(1)

        expect(response).to be_successful
        expect(seller.reload.credit_card).to be(nil)
        expect(seller.comments.last.content).to eq("Payout settings updated by team admin #{user_with_role_for_seller.email}")
      end
    end

    context "when signed in as owner" do
      it "does not create an audit comment" do
        expect do
          put :update, params: { payout_threshold_cents: 20_000 }
        end.not_to change { seller.reload.comments.count }

        expect(seller.reload.payout_threshold_cents.to_i).to eq(20_000)
      end
    end

    %w[marketing support accountant].each do |role|
      context "when signed in as #{role} for seller" do
        include_context "with user signed in with given role for seller", role

        it "forbids updating payout settings" do
          expect do
            put :update, params: { payout_threshold_cents: 20_000 }
          end.not_to change { seller.reload.payout_threshold_cents.to_i }

          expect(response).to redirect_to(dashboard_url)
          expect(flash[:alert]).to eq("Your current role as #{role.humanize} cannot perform this action.")
        end

        it "forbids removing the saved debit card" do
          seller.update!(credit_card: create(:credit_card))

          post :remove_credit_card

          expect(response).to redirect_to(dashboard_url)
          expect(seller.reload.credit_card).not_to be(nil)
        end
      end
    end
  end

  describe "GET remediation" do
    let!(:user) { create(:user) }
    let!(:user_compliance_info) { create(:user_compliance_info, user:) }
    let!(:bank_account) { create(:ach_account_stripe_succeed, user:) }
    let!(:tos_agreement) { create(:tos_agreement, user:) }

    before do
      sign_in user
    end

    it "does noting and redirects to payments settings page if there's no associated stripe account" do
      get :remediation

      expect(response).to redirect_to settings_payments_url
    end

    it "redirects to the payments settings page without contacting Stripe when the account is rejected" do
      merchant_account = create(:merchant_account, user:)
      merchant_account.update!(stripe_disabled_reason: "rejected.listed")
      expect(Stripe::AccountLink).not_to receive(:create)

      get :remediation

      expect(response).to redirect_to settings_payments_url
    end

    it "still creates a Stripe account link for a rejected account with an open verification request (appealable fork)" do
      # e.g. Japan `rejected.listed` collision: rejected, but Stripe still has
      # a live identity-document request — the remediation link must keep working.
      merchant_account = StripeMerchantAccountManager.create_account(user)
      merchant_account.update!(stripe_disabled_reason: "rejected.listed")
      create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID)
      allow(Stripe::AccountLink).to receive(:create).and_return(double(url: "https://connect.stripe.com/setup/s/test"))

      get :remediation

      expect(Stripe::AccountLink).to have_received(:create)
      expect(response).to redirect_to "https://connect.stripe.com/setup/s/test"
    end

    it "does nothing and redirects to payments settings page if there's no pending stripe information request and Stripe agrees" do
      merchant_account = StripeMerchantAccountManager.create_account(user)
      allow(Stripe::Account).to receive(:retrieve).with(merchant_account.charge_processor_merchant_id).and_return(
        Stripe::Account.construct_from(
          id: merchant_account.charge_processor_merchant_id,
          object: "account",
          requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] },
          future_requirements: { "currently_due" => [], "past_due" => [] }
        )
      )

      get :remediation

      expect(response).to redirect_to settings_payments_url
    end

    it "warns instead of clearing the seller when Stripe paused payouts with no requirements outstanding" do
      # `disabled_reason: "other"` with all three lists empty: Stripe pauses out of band
      # and owes us nothing, so every requirement check passes and the seller still can't
      # be paid. This is the case that must NOT get "You're all set".
      merchant_account = StripeMerchantAccountManager.create_account(user)
      user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
      allow(Stripe::Account).to receive(:retrieve).with(merchant_account.charge_processor_merchant_id).and_return(
        Stripe::Account.construct_from(
          id: merchant_account.charge_processor_merchant_id,
          object: "account",
          requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] },
          future_requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] }
        )
      )

      get :remediation

      expect(response).to redirect_to settings_payments_url
      expect(flash[:notice]).to be_nil
      expect(flash[:alert]).to include("Stripe has paused payouts")
      expect(flash[:alert]).to include("nothing for you to submit")
      expect(flash[:alert]).not_to include("chase")
    end

    it "still says 'all set' when the pause came from us rather than Stripe" do
      # An admin/system pause is ours to explain elsewhere on the page; only a
      # Stripe-sourced pause means nobody has told the seller what is wrong.
      merchant_account = StripeMerchantAccountManager.create_account(user)
      user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_ADMIN)
      allow(Stripe::Account).to receive(:retrieve).with(merchant_account.charge_processor_merchant_id).and_return(
        Stripe::Account.construct_from(
          id: merchant_account.charge_processor_merchant_id,
          object: "account",
          requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] },
          future_requirements: { "currently_due" => [], "past_due" => [] }
        )
      )

      get :remediation

      expect(response).to redirect_to settings_payments_url
      expect(flash[:notice]).to eq "Thanks! You're all set."
      expect(flash[:alert]).to be_nil
    end

    it "opens a Stripe AccountLink when local has no pending requests but Stripe still has open requirements" do
      merchant_account = StripeMerchantAccountManager.create_account(user)
      stripe_connect_account_id = merchant_account.charge_processor_merchant_id
      allow(Stripe::Account).to receive(:retrieve).with(stripe_connect_account_id).and_return(
        Stripe::Account.construct_from(
          id: stripe_connect_account_id,
          object: "account",
          requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => ["individual.id_number"] },
          future_requirements: { "currently_due" => [], "past_due" => [] }
        )
      )
      expect(Stripe::AccountLink).to receive(:create).with({
                                                             account: stripe_connect_account_id,
                                                             refresh_url: remediation_settings_payments_url,
                                                             return_url: verify_stripe_remediation_settings_payments_url,
                                                             type: "account_update",
                                                           }).and_call_original

      get :remediation

      expect(response.location).to match(Regexp.new("https://connect.stripe.com/setup/c/#{stripe_connect_account_id}/"))
    end

    context "when choosing the account link type" do
      let!(:merchant_account) { create(:merchant_account, user:) }

      before do
        allow(Stripe::AccountLink).to receive(:create).and_return(double(url: "https://connect.stripe.com/setup/s/test"))
      end

      def stub_stripe_requirements(requirements: {}, future_requirements: {})
        allow(Stripe::Account).to receive(:retrieve).with(merchant_account.charge_processor_merchant_id).and_return(
          Stripe::Account.construct_from(
            id: merchant_account.charge_processor_merchant_id,
            object: "account",
            charges_enabled: true,
            requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [], "pending_verification" => [] }.merge(requirements),
            future_requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] }.merge(future_requirements)
          )
        )
      end

      [
        ["currently_due", "individual.verification.document"],
        ["past_due", "individual.verification.document"],
        ["past_due", "person_123.verification.document"],
        ["currently_due", "company.verification.document"],
        ["currently_due", "individual.verification.additional_document"],
        ["past_due", "individual.verification.additional_document"],
        ["currently_due", "person_123.verification.additional_document"],
        ["currently_due", "individual.verification.proof_of_liveness"],
        ["past_due", "individual.verification.proof_of_liveness"],
        ["past_due", "person_123.verification.proof_of_liveness"],
        ["currently_due", "tos_acceptance.date"],
        ["past_due", "tos_acceptance.ip"],
      ].each do |due_list, requirement|
        it "requests account_onboarding when requirements.#{due_list} lists #{requirement}" do
          stub_stripe_requirements(requirements: { due_list => [requirement] })

          get :remediation

          expect(Stripe::AccountLink).to have_received(:create).with(hash_including(type: "account_onboarding"))
          expect(Stripe::Account).to have_received(:retrieve).once
          expect(response).to redirect_to "https://connect.stripe.com/setup/s/test"
        end
      end

      it "requests account_onboarding when a local document request is open and requirements.past_due lists individual.verification.document" do
        create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID)
        stub_stripe_requirements(requirements: { "past_due" => ["individual.verification.document"] })

        get :remediation

        expect(Stripe::AccountLink).to have_received(:create).with(hash_including(type: "account_onboarding"))
        expect(Stripe::Account).to have_received(:retrieve).once
      end

      {
        "requirements.eventually_due" => { requirements: { "eventually_due" => ["individual.verification.document"] } },
        "requirements.pending_verification" => { requirements: { "pending_verification" => ["individual.verification.document"] } },
        "future_requirements.currently_due" => { future_requirements: { "currently_due" => ["individual.verification.document"] } },
        "future_requirements.past_due" => { future_requirements: { "past_due" => ["individual.verification.document"] } },
        "requirements.eventually_due liveness" => { requirements: { "eventually_due" => ["individual.verification.proof_of_liveness"] } },
        "requirements.pending_verification liveness" => { requirements: { "pending_verification" => ["individual.verification.proof_of_liveness"] } },
      }.each do |location, stubbed_requirements|
        it "keeps account_update when the document is only in #{location}" do
          create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID)
          stub_stripe_requirements(**stubbed_requirements)

          get :remediation

          expect(Stripe::AccountLink).to have_received(:create).with(hash_including(type: "account_update"))
        end
      end

      it "keeps account_update and still opens the link when reading the account fails with a local request open" do
        create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID)
        allow(Stripe::Account).to receive(:retrieve).and_raise(Stripe::APIConnectionError.new("Stripe is down"))
        expect(ErrorNotifier).not_to receive(:notify)

        get :remediation

        expect(Stripe::AccountLink).to have_received(:create).with(hash_including(type: "account_update"))
        expect(response).to redirect_to "https://connect.stripe.com/setup/s/test"
        expect(flash[:alert]).to be_nil
      end
    end

    it "opens a Stripe AccountLink when Stripe still has future_requirements.eventually_due (volume-threshold case)" do
      merchant_account = StripeMerchantAccountManager.create_account(user)
      stripe_connect_account_id = merchant_account.charge_processor_merchant_id
      allow(Stripe::Account).to receive(:retrieve).with(stripe_connect_account_id).and_return(
        Stripe::Account.construct_from(
          id: stripe_connect_account_id,
          object: "account",
          requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] },
          future_requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => ["individual.id_number"] }
        )
      )
      expect(Stripe::AccountLink).to receive(:create).and_call_original

      get :remediation

      expect(response.location).to match(Regexp.new("https://connect.stripe.com/setup/c/#{stripe_connect_account_id}/"))
    end

    context "when the only open requirement is a pending_verification Stripe cannot finish" do
      def stub_unfinishable_review(stripe_connect_account_id, pending_verification: ["person_123.verification.document"],
                                   charges_enabled: false, payouts_enabled: nil, errors: [], current_deadline: nil)
        allow(Stripe::Account).to receive(:retrieve).with(stripe_connect_account_id).and_return(
          Stripe::Account.construct_from(
            id: stripe_connect_account_id,
            object: "account",
            charges_enabled:,
            payouts_enabled:,
            requirements: {
              "currently_due" => [],
              "past_due" => [],
              "eventually_due" => [],
              "pending_verification" => pending_verification,
              "errors" => errors,
              "current_deadline" => current_deadline,
            },
            future_requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] }
          )
        )
      end

      it "opens a Stripe AccountLink when a blocked review has nothing due, no errors and no deadline" do
        # All six "due" lists empty with charges off: the redirect here is the dead end.
        merchant_account = StripeMerchantAccountManager.create_account(user)
        stripe_connect_account_id = merchant_account.charge_processor_merchant_id
        stub_unfinishable_review(stripe_connect_account_id)
        expect(Stripe::AccountLink).to receive(:create).with(
          {
            account: stripe_connect_account_id,
            refresh_url: remediation_settings_payments_url,
            return_url: verify_stripe_remediation_settings_payments_url,
            type: "account_update",
          }
        ).and_call_original

        get :remediation

        expect(response.location).to match(Regexp.new("https://connect.stripe.com/setup/c/#{stripe_connect_account_id}/"))
      end

      it "keeps the reassuring redirect while the account can still take payments" do
        merchant_account = StripeMerchantAccountManager.create_account(user)
        stub_unfinishable_review(merchant_account.charge_processor_merchant_id, charges_enabled: true, payouts_enabled: true)
        expect(Stripe::AccountLink).not_to receive(:create)

        get :remediation

        expect(response).to redirect_to settings_payments_url
        expect(flash[:notice]).to eq "Thanks! You're all set."
      end

      it "keeps the reassuring redirect when Stripe reported an error on the pending requirement" do
        merchant_account = StripeMerchantAccountManager.create_account(user)
        stub_unfinishable_review(merchant_account.charge_processor_merchant_id,
                                 errors: [{ "code" => "verification_document_failed", "requirement" => "person_123.verification.document" }])
        expect(Stripe::AccountLink).not_to receive(:create)

        get :remediation

        expect(response).to redirect_to settings_payments_url
      end

      it "keeps the reassuring redirect when Stripe set a deadline that has not passed" do
        merchant_account = StripeMerchantAccountManager.create_account(user)
        stub_unfinishable_review(merchant_account.charge_processor_merchant_id, current_deadline: 7.days.from_now.to_i)
        expect(Stripe::AccountLink).not_to receive(:create)

        get :remediation

        expect(response).to redirect_to settings_payments_url
      end

      it "opens a Stripe AccountLink when payouts are disabled behind a review whose deadline has passed" do
        merchant_account = StripeMerchantAccountManager.create_account(user)
        stripe_connect_account_id = merchant_account.charge_processor_merchant_id
        stub_unfinishable_review(stripe_connect_account_id, charges_enabled: true, payouts_enabled: false,
                                                            pending_verification: ["individual.first_name", "individual.address.line1"],
                                                            current_deadline: 1.week.ago.to_i)
        expect(Stripe::AccountLink).to receive(:create).and_call_original

        get :remediation

        expect(response.location).to match(Regexp.new("https://connect.stripe.com/setup/c/#{stripe_connect_account_id}/"))
      end

      it "keeps the reassuring redirect when payouts are disabled but the review deadline is still ahead" do
        merchant_account = StripeMerchantAccountManager.create_account(user)
        stub_unfinishable_review(merchant_account.charge_processor_merchant_id, charges_enabled: true, payouts_enabled: false,
                                                                                current_deadline: 7.days.from_now.to_i)
        expect(Stripe::AccountLink).not_to receive(:create)

        get :remediation

        expect(response).to redirect_to settings_payments_url
      end

      it "still opens a Stripe AccountLink while Stripe lists a due requirement" do
        merchant_account = StripeMerchantAccountManager.create_account(user)
        allow(Stripe::Account).to receive(:retrieve).with(merchant_account.charge_processor_merchant_id).and_return(
          Stripe::Account.construct_from(
            id: merchant_account.charge_processor_merchant_id,
            object: "account",
            charges_enabled: false,
            requirements: {
              "currently_due" => ["person_123.verification.document"],
              "past_due" => [],
              "eventually_due" => [],
              "pending_verification" => [],
              "errors" => [],
              "current_deadline" => nil,
            },
            future_requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] }
          )
        )
        expect(Stripe::AccountLink).to receive(:create).with({
                                                               account: merchant_account.charge_processor_merchant_id,
                                                               refresh_url: remediation_settings_payments_url,
                                                               return_url: verify_stripe_remediation_settings_payments_url,
                                                               type: "account_onboarding",
                                                             }).and_call_original

        get :remediation

        expect(response.location).to match(Regexp.new("https://connect.stripe.com/setup/c/#{merchant_account.charge_processor_merchant_id}/"))
      end
    end

    it "falls back to the 'Thanks' redirect when Stripe::Account.retrieve raises and local has no pending requests" do
      merchant_account = StripeMerchantAccountManager.create_account(user)
      allow(Stripe::Account).to receive(:retrieve).with(merchant_account.charge_processor_merchant_id).and_raise(
        Stripe::APIConnectionError.new("Stripe is down")
      )
      expect(ErrorNotifier).to receive(:notify).with(instance_of(Stripe::APIConnectionError), context: { user_id: user.id })

      get :remediation

      expect(response).to redirect_to settings_payments_url
    end

    it "generates a remediation link for the associated Stripe account and redirects to it" do
      stripe_connect_account_id = StripeMerchantAccountManager.create_account(user).charge_processor_merchant_id

      create(:user_compliance_info_request,
             user:,
             field_needed: "interv_cmVxbXRfMVEyOTViUzhuV09PRjdyT0ZPamtGelgxv1000c65GRfs.supportability.intellectual_property_usage.form")

      expect(Stripe::AccountLink).to receive(:create).with({
                                                             account: stripe_connect_account_id,
                                                             refresh_url: remediation_settings_payments_url,
                                                             return_url: verify_stripe_remediation_settings_payments_url,
                                                             type: "account_update",
                                                           }).and_call_original

      get :remediation

      expect(response.location).to match(Regexp.new("https://connect.stripe.com/setup/c/#{stripe_connect_account_id}/"))
    end

    context "when Stripe::AccountLink.create raises Stripe::InvalidRequestError" do
      let!(:merchant_account) { create(:merchant_account, user:, charge_processor_merchant_id: "acct_rejected") }
      let!(:compliance_request) { create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::TAX_ID) }

      before do
        allow(Stripe::AccountLink).to receive(:create).and_raise(
          Stripe::InvalidRequestError.new("An account link cannot be created for this account because the account has been rejected.", nil)
        )
      end

      def stub_stripe_account_retrieve(disabled_reason:)
        allow(Stripe::Account).to receive(:retrieve).with("acct_rejected").and_return(
          Stripe::Account.construct_from(
            id: "acct_rejected",
            object: "account",
            requirements: { "disabled_reason" => disabled_reason, "currently_due" => [], "past_due" => [] }
          )
        )
      end

      it "redirects back to settings without alerting Sentry (rejected accounts are an expected terminal state)" do
        stub_stripe_account_retrieve(disabled_reason: "rejected.listed")
        expect(ErrorNotifier).not_to receive(:notify)

        get :remediation

        expect(response).to redirect_to(settings_payments_path)
        expect(flash[:alert]).to be_nil
      end

      it "notifies Sentry and shows the support alert for InvalidRequestErrors that are not the rejected-account-link error" do
        allow(Stripe::AccountLink).to receive(:create).and_raise(
          Stripe::InvalidRequestError.new("This account cannot be onboarded.", nil)
        )
        stub_stripe_account_retrieve(disabled_reason: nil)
        expect(ErrorNotifier).to receive(:notify).with(instance_of(Stripe::InvalidRequestError), context: { user_id: user.id })

        get :remediation

        expect(response).to redirect_to(settings_payments_path)
        expect(flash[:alert]).to eq("We couldn't open the verification page. Please contact support.")
      end

      it "records the disabled_reason returned by Stripe so the rejection alert renders on the next page load" do
        stub_stripe_account_retrieve(disabled_reason: "rejected.listed")

        get :remediation

        expect(merchant_account.reload.stripe_disabled_reason).to eq("rejected.listed")
      end

      it "records the disabled_reason even when the Stripe error message does not contain 'has been rejected'" do
        allow(Stripe::AccountLink).to receive(:create).and_raise(
          Stripe::InvalidRequestError.new("This account cannot be onboarded.", nil)
        )
        stub_stripe_account_retrieve(disabled_reason: "rejected.fraud")

        get :remediation

        expect(merchant_account.reload.stripe_disabled_reason).to eq("rejected.fraud")
      end

      it "does not overwrite an existing stripe_disabled_reason" do
        merchant_account.update!(stripe_disabled_reason: "rejected.listed")
        stub_stripe_account_retrieve(disabled_reason: "rejected.fraud")

        get :remediation

        expect(merchant_account.reload.stripe_disabled_reason).to eq("rejected.listed")
      end

      it "does not write a disabled_reason when Stripe returns none" do
        stub_stripe_account_retrieve(disabled_reason: nil)

        get :remediation

        expect(merchant_account.reload.stripe_disabled_reason).to be_nil
      end

      it "still redirects quietly when Stripe::Account.retrieve itself raises" do
        allow(Stripe::Account).to receive(:retrieve).with("acct_rejected").and_raise(
          Stripe::APIConnectionError.new("Stripe is down")
        )
        expect(ErrorNotifier).not_to receive(:notify)

        get :remediation

        expect(response).to redirect_to(settings_payments_path)
        expect(flash[:alert]).to be_nil
        expect(merchant_account.reload.stripe_disabled_reason).to be_nil
      end
    end
  end

  describe "GET verify_stripe_remediation" do
    let!(:user) { create(:user) }
    let!(:user_compliance_info) { create(:user_compliance_info, user:) }
    let!(:bank_account) { create(:ach_account_stripe_succeed, user:) }
    let!(:tos_agreement) { create(:tos_agreement, user:) }
    let!(:stripe_connect_account_id) { StripeMerchantAccountManager.create_account(user).charge_processor_merchant_id }

    before do
      sign_in user
    end

    it "redirects to the payments settings page without saying 'all set' while Stripe is still verifying the new account" do
      # The recorded account is fresh: charges off, every due list empty, only pending_verification
      # populated. That is the state the remediation link is offered for, so the return leg must not reassure.
      get :verify_stripe_remediation

      expect(response).to redirect_to settings_payments_url
      expect(flash[:notice]).to be_nil
      expect(flash[:alert]).to be_nil
      expect(flash[:info]).to include("Stripe is still reviewing your account")
    end

    it "does not show the 'Thanks' notice when Stripe still lists eventually_due requirements" do
      pending_request = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::TAX_ID)
      allow(Stripe::Account).to receive(:retrieve).with(stripe_connect_account_id).and_return(
        Stripe::Account.construct_from(
          id: stripe_connect_account_id,
          object: "account",
          requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => ["individual.id_number"] },
          future_requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] }
        )
      )

      get :verify_stripe_remediation

      expect(response).to redirect_to settings_payments_url
      expect(flash[:notice]).to be_nil
      expect(pending_request.reload).to be_provided
    end

    it "does not show the 'Thanks' notice when Stripe still lists future_requirements.eventually_due" do
      allow(Stripe::Account).to receive(:retrieve).with(stripe_connect_account_id).and_return(
        Stripe::Account.construct_from(
          id: stripe_connect_account_id,
          object: "account",
          requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] },
          future_requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => ["individual.id_number"] }
        )
      )

      get :verify_stripe_remediation

      expect(response).to redirect_to settings_payments_url
      expect(flash[:notice]).to be_nil
    end

    it "warns on the return trip when Stripe paused payouts with nothing outstanding" do
      # The seller has just come back from Stripe's own flow, which is the exact
      # moment "You're all set" is most convincing and most wrong.
      user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
      allow(Stripe::Account).to receive(:retrieve).with(stripe_connect_account_id).and_return(
        Stripe::Account.construct_from(
          id: stripe_connect_account_id,
          object: "account",
          requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] },
          future_requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] }
        )
      )

      get :verify_stripe_remediation

      expect(response).to redirect_to settings_payments_url
      expect(flash[:notice]).to be_nil
      expect(flash[:alert]).to include("Stripe has paused payouts")
    end

    context "when the hosted form moved the seller's Stripe account off individual" do
      let!(:stripe_connect_account_id) { create(:merchant_account, user:).charge_processor_merchant_id }
      let!(:pending_request) { create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::TAX_ID) }

      def stripe_account_with(business_type, currently_due: [])
        Stripe::Account.construct_from(
          id: stripe_connect_account_id,
          object: "account",
          business_type:,
          requirements: { "currently_due" => currently_due, "past_due" => [], "eventually_due" => [] },
          future_requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] }
        )
      end

      # Stripe reports the non_profit account until the sync flips it back to individual.
      def stub_reconcile(after_sync:)
        synced = false
        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info) { synced = true }
        allow(Stripe::Account).to receive(:retrieve).with(stripe_connect_account_id) do
          synced ? after_sync.call : stripe_account_with("non_profit", currently_due: ["company.tax_id"])
        end
      end

      it "re-syncs an individual seller and takes the flash and requests from the re-read account" do
        stub_reconcile(after_sync: -> { stripe_account_with("individual") })
        locked = false
        track_lock = ->(*, payload) { locked ||= payload[:sql].match?(/FROM `users`.*FOR UPDATE/m) }
        reconcile = StripeMerchantAccountManager.method(:reconcile_live_business_type)
        allow(StripeMerchantAccountManager).to receive(:reconcile_live_business_type) do |*args, **kwargs|
          expect(locked).to be(true)
          reconcile.call(*args, **kwargs)
        end

        ActiveSupport::Notifications.subscribed(track_lock, "sql.active_record") { get :verify_stripe_remediation }

        expect(StripeMerchantAccountManager).to have_received(:handle_new_user_compliance_info).with(user_compliance_info)
        expect(Stripe::Account).to have_received(:retrieve).twice
        expect(response).to redirect_to settings_payments_url
        expect(flash[:notice]).to eq("Thanks! You're all set.")
        expect(pending_request.reload).to be_provided
      end

      it "redirects without marking requests provided when the re-read fails" do
        stub_reconcile(after_sync: -> { raise Stripe::APIConnectionError, "timeout" })
        expect(ErrorNotifier).to receive(:notify).with(an_instance_of(Stripe::APIConnectionError), context: { user_id: user.id })

        get :verify_stripe_remediation

        expect(response).to redirect_to settings_payments_url
        expect(flash[:notice]).to be_nil
        expect(pending_request.reload).to be_requested
      end

      it "takes the flash and requests from the re-read account when the re-sync errors" do
        synced = false
        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info) do
          synced = true
          raise Stripe::APIConnectionError, "timeout"
        end
        allow(Stripe::Account).to receive(:retrieve).with(stripe_connect_account_id) do
          synced ? stripe_account_with("individual") : stripe_account_with("non_profit", currently_due: ["company.tax_id"])
        end
        expect(ErrorNotifier).to receive(:notify).with(an_instance_of(Stripe::APIConnectionError))

        get :verify_stripe_remediation

        expect(Stripe::Account).to have_received(:retrieve).twice
        expect(response).to redirect_to settings_payments_url
        expect(flash[:notice]).to eq("Thanks! You're all set.")
        expect(pending_request.reload).to be_provided
      end

      it "reads Stripe once for a business seller" do
        user_compliance_info.mark_deleted!
        create(:user_compliance_info_business, user:)
        allow(Stripe::Account).to receive(:retrieve).with(stripe_connect_account_id).and_return(stripe_account_with("company"))

        get :verify_stripe_remediation

        expect(Stripe::Account).to have_received(:retrieve).once
        expect(flash[:notice]).to eq("Thanks! You're all set.")
      end

      it "sends the seller back to the payments page when Stripe refuses the first account read" do
        allow(Stripe::Account).to receive(:retrieve).with(stripe_connect_account_id).and_raise(Stripe::RateLimitError.new("Request rate limit exceeded"))
        expect(ErrorNotifier).to receive(:notify).with(an_instance_of(Stripe::RateLimitError), context: { user_id: user.id })

        get :verify_stripe_remediation

        expect(response).to redirect_to settings_payments_url
        expect(flash[:notice]).to be_nil
      end
    end

    context "when Stripe still shows the pending-only review that opened the remediation link" do
      # The review state is stubbed, so a factory account is enough and no Stripe call is recorded.
      let!(:stripe_connect_account_id) { create(:merchant_account, user:).charge_processor_merchant_id }

      def stub_pending_only_review(charges_enabled:, payouts_enabled: nil, pending_verification: ["person_123.verification.document"],
                                   current_deadline: nil)
        allow(Stripe::Account).to receive(:retrieve).with(stripe_connect_account_id).and_return(
          Stripe::Account.construct_from(
            id: stripe_connect_account_id,
            object: "account",
            charges_enabled:,
            payouts_enabled:,
            requirements: {
              "currently_due" => [],
              "past_due" => [],
              "eventually_due" => [],
              "pending_verification" => pending_verification,
              "errors" => [],
              "current_deadline" => current_deadline,
            },
            future_requirements: { "currently_due" => [], "past_due" => [], "eventually_due" => [] }
          )
        )
      end

      it "does not say 'all set' while charges stay disabled with nothing due" do
        stub_pending_only_review(charges_enabled: false)

        get :verify_stripe_remediation

        expect(response).to redirect_to settings_payments_url
        expect(flash[:notice]).to be_nil
        expect(flash[:alert]).to be_nil
        expect(flash[:info]).to include("Stripe is still reviewing your account")
      end

      it "still says 'all set' once the account can take payments" do
        stub_pending_only_review(charges_enabled: true)

        get :verify_stripe_remediation

        expect(response).to redirect_to settings_payments_url
        expect(flash[:alert]).to be_nil
        expect(flash[:notice]).to eq("Thanks! You're all set.")
      end

      it "still says 'all set' when nothing is pending even though charges are off" do
        stub_pending_only_review(charges_enabled: false, pending_verification: [])

        get :verify_stripe_remediation

        expect(response).to redirect_to settings_payments_url
        expect(flash[:alert]).to be_nil
        expect(flash[:notice]).to eq("Thanks! You're all set.")
      end

      it "does not say 'all set' while payouts stay disabled behind a review whose deadline has passed" do
        stub_pending_only_review(charges_enabled: true, payouts_enabled: false, current_deadline: 1.week.ago.to_i)

        get :verify_stripe_remediation

        expect(response).to redirect_to settings_payments_url
        expect(flash[:notice]).to be_nil
        expect(flash[:alert]).to be_nil
        expect(flash[:info]).to include("Stripe is still reviewing your account")
      end

      it "warns about the Stripe payout pause instead of the review when both apply" do
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
        stub_pending_only_review(charges_enabled: true, payouts_enabled: false, current_deadline: 1.week.ago.to_i)

        get :verify_stripe_remediation

        expect(response).to redirect_to settings_payments_url
        expect(flash[:notice]).to be_nil
        expect(flash[:info]).to be_nil
        expect(flash[:alert]).to include("Stripe has paused payouts")
      end
    end

    context "when the only open requirement is a future one Stripe's hosted link does not collect" do
      let!(:stripe_connect_account_id) { create(:merchant_account, user:).charge_processor_merchant_id }
      let(:future_currently_due) { ["individual.address.state"] }
      let(:stripe_account) do
        {
          "object" => "account",
          "id" => stripe_connect_account_id,
          "type" => "custom",
          "country" => "ID",
          "business_type" => "individual",
          "charges_enabled" => true,
          "payouts_enabled" => true,
          "requirements" => {
            "current_deadline" => nil,
            "currently_due" => [],
            "eventually_due" => [],
            "past_due" => [],
            "pending_verification" => [],
            "errors" => [],
            "disabled_reason" => nil,
          },
          "future_requirements" => {
            "current_deadline" => 20.days.from_now.to_i,
            "currently_due" => future_currently_due,
            "eventually_due" => future_currently_due,
            "past_due" => [],
            "pending_verification" => [],
            "errors" => [],
          },
        }
      end

      def account_updated_event(id)
        { "id" => id, "type" => "account.updated", "account" => stripe_connect_account_id, "data" => { "object" => stripe_account } }
      end

      before do
        allow(Stripe::Account).to receive(:retrieve).with(stripe_connect_account_id) { Stripe::Account.construct_from(stripe_account) }
      end

      it "keeps an Indonesian seller's state request open and does not say 'all set'" do
        state_request = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::Address::STATE)

        get :verify_stripe_remediation

        expect(response).to redirect_to settings_payments_url
        expect(state_request.reload.state).to eq("requested")
        expect(flash[:notice]).to be_nil
      end

      context "for a business whose company address state is due" do
        let(:future_currently_due) { ["company.address.state"] }

        it "keeps the business state request open" do
          state_request = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::LegalEntity::Address::STATE)

          get :verify_stripe_remediation

          expect(state_request.reload.state).to eq("requested")
        end
      end

      it "does not let the next account.updated webhook reopen the request and email the seller again" do
        expect do
          StripeMerchantAccountManager.handle_stripe_event(account_updated_event("evt_state_requested"))
        end.to have_enqueued_mail(ContactingCreatorMailer, :more_kyc_needed).with(user.id, [UserComplianceInfoFields::Individual::Address::STATE])
        state_request = user.user_compliance_info_requests.requested.sole

        get :verify_stripe_remediation

        expect do
          StripeMerchantAccountManager.handle_stripe_event(account_updated_event("evt_state_still_requested"))
        end.not_to have_enqueued_mail(ContactingCreatorMailer, :more_kyc_needed)
        expect(user.user_compliance_info_requests.requested.sole).to eq(state_request)
      end

      it "still closes the request and says 'all set' once Stripe has nothing currently due" do
        stripe_account["future_requirements"].merge!("currently_due" => [], "eventually_due" => [])
        state_request = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::Address::STATE)

        get :verify_stripe_remediation

        expect(state_request.reload).to be_provided
        expect(flash[:notice]).to eq("Thanks! You're all set.")
      end

      it "still closes the request when the future requirement is only eventually due" do
        stripe_account["future_requirements"]["currently_due"] = []
        state_request = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::Address::STATE)

        get :verify_stripe_remediation

        expect(state_request.reload).to be_provided
        expect(flash[:notice]).to be_nil
      end
    end
  end
end
