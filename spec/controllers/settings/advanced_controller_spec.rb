# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe Settings::AdvancedController, :vcr, type: :controller, inertia: true do
  it_behaves_like "inherits from Sellers::BaseController"

  let(:seller) { create(:named_seller) }

  include_context "with user signed in as admin for seller"

  it_behaves_like "authorize called for controller", Settings::Advanced::UserPolicy do
    let(:record) { seller }
  end

  describe "GET show" do
    it "returns http success and renders Inertia component" do
      get :show

      expect(response).to be_successful
      expect(inertia.component).to eq("Settings/Advanced/Show")
      settings_presenter = SettingsPresenter.new(pundit_user: controller.pundit_user)
      expected_props = settings_presenter.advanced_props
      # Compare only the expected props from inertia.props (ignore shared props)
      actual_props = inertia.props.slice(*expected_props.keys)
      expect(actual_props).to eq(expected_props)
    end
  end

  describe "PUT update" do
    it "submits the form successfully" do
      put :update, params: { user: { notification_endpoint: "https://example.com" } }

      expect(response).to redirect_to(settings_advanced_path)
      expect(response).to have_http_status :see_other
      expect(flash[:notice]).to eq("Your account has been updated!")
      expect(seller.reload.notification_endpoint).to eq("https://example.com")
    end

    it "returns error message when StandardError is raised" do
      allow_any_instance_of(User).to receive(:update).and_raise(StandardError)
      put :update, params: { user: { notification_endpoint: "https://example.com" } }

      expect(response).to redirect_to(settings_advanced_path)
      expect(response).to have_http_status :found
      expect(flash[:alert]).to eq("Something broke. We're looking into what happened. Sorry about this!")
    end

    context "with the websites that can show the checkout" do
      let(:params) { { user: { notification_endpoint: "https://example.com/ping" } } }

      before do
        Feature.activate_user(:embedded_checkout, seller)
        seller.update!(embedded_checkout_sites: ["https://old.example.com"])
      end

      it "saves them" do
        put :update, params: params.merge(embedded_checkout_sites: "example.com/shop\nhttps://*.example.org")

        expect(flash[:notice]).to eq("Your account has been updated!")
        expect(seller.reload.embedded_checkout_sites).to eq(%w[https://example.com https://*.example.org])
        expect(seller.notification_endpoint).to eq("https://example.com/ping")
      end

      it "empties the list" do
        put :update, params: params.merge(embedded_checkout_sites: "")

        expect(seller.reload.embedded_checkout_sites).to eq([])
      end

      it "saves nothing when an address is not usable" do
        put :update, params: params.merge(embedded_checkout_sites: "https://example.com\n*.com")

        expect(flash[:alert]).to eq("*.com is not a website address we can use. Write it like https://example.com.")
        expect(seller.reload.embedded_checkout_sites).to eq(["https://old.example.com"])
        expect(seller.notification_endpoint).to be_blank
      end

      it "refuses more websites than the limit" do
        put :update, params: params.merge(embedded_checkout_sites: Array.new(51) { "s#{_1}.example.com" }.join("\n"))

        expect(flash[:alert]).to eq("You can list up to 50 websites.")
        expect(seller.reload.embedded_checkout_sites).to eq(["https://old.example.com"])
      end

      it "keeps the list when the page sends none" do
        put(:update, params:)

        expect(seller.reload.embedded_checkout_sites).to eq(["https://old.example.com"])
      end

      it "keeps the list when the seller does not have the framed checkout" do
        Feature.deactivate_user(:embedded_checkout, seller)
        put :update, params: params.merge(embedded_checkout_sites: "example.org")

        expect(seller.reload.embedded_checkout_sites).to eq(["https://old.example.com"])
      end
    end

    context "when params contains a domain" do
      context "when logged_in_user has an existing custom_domain" do
        before do
          create(:custom_domain, user: seller, domain: "example-domain.com")
        end

        it "updates the custom_domain" do
          expect do
            put :update, params: { user: { enable_verify_domain_third_party_services: "0" }, domain: "test-custom-domain.gumroad.com" }
          end.to change {
            seller.reload.custom_domain.domain
          }.from("example-domain.com").to("test-custom-domain.gumroad.com")

          expect(response).to redirect_to(settings_advanced_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
        end

        context "when domain verification fails" do
          before do
            seller.custom_domain.update!(failed_verification_attempts_count: 2)

            allow_any_instance_of(CustomDomainVerificationService)
              .to receive(:process)
              .and_return(false)
          end

          it "does not increment the failed verification attempts count" do
            expect do
              put :update, params: { user: { enable_verify_domain_third_party_services: "0" }, domain: "invalid.example.com" }
            end.to_not change {
              seller.reload.custom_domain.failed_verification_attempts_count
            }
            expect(response).to redirect_to(settings_advanced_path)
            expect(response).to have_http_status :see_other
            expect(flash[:notice]).to be_present
          end
        end
      end

      context "when logged_in_user doesn't have an existing custom_domain" do
        it "creates a new custom_domain" do
          expect do
            put :update, params: { user: { enable_verify_domain_third_party_services: "0" }, domain: "test-custom-domain.gumroad.com" }
          end.to change { CustomDomain.alive.count }.by(1)

          expect(seller.custom_domain.domain).to eq "test-custom-domain.gumroad.com"
          expect(response).to redirect_to(settings_advanced_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
        end
      end
    end

    context "when params doesn't contain a domain" do
      context "when user has an existing custom_domain" do
        let(:custom_domain) { create(:custom_domain, user: seller, domain: "example.com") }

        it "doesn't delete the custom_domain" do
          expect do
            put :update, params: { user: { enable_verify_domain_third_party_services: "0" } }
          end.to change {
            CustomDomain.alive.count
          }.by(0)
          expect(custom_domain.reload.deleted_at).to be_nil
          expect(seller.reload.custom_domain).to eq custom_domain
          expect(response).to redirect_to(settings_advanced_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
        end
      end
    end

    context "when domain is set to empty string in params" do
      context "when user has an existing custom_domain" do
        let(:custom_domain) { create(:custom_domain, user: seller, domain: "example.com") }

        it "deletes the custom_domain" do
          expect do
            put :update, params: { user: { enable_verify_domain_third_party_services: "0" }, domain: "" }
          end.to change {
            custom_domain.reload.deleted?
          }.from(false).to(true)

          expect(seller.reload.custom_domain).to be_nil
          expect(response).to redirect_to(settings_advanced_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
        end
      end

      context "when user doesn't have an existing custom_domain" do
        it "renders success response" do
          expect { put :update, params: { user: { enable_verify_domain_third_party_services: "0" }, domain: "" } }.to change { CustomDomain.alive.count }.by(0)
          expect(response).to redirect_to(settings_advanced_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
        end
      end
    end

    describe "mass-block customer emails" do
      it "blocks the specified emails" do
        expect do
          put :update, params: { user: { notification_endpoint: "" }, blocked_customer_emails: "customer1@example.com\ncustomer2@example.com" }
        end.to change { seller.blocked_customer_objects.active.email.count }.by(2)

        expect(seller.blocked_customer_objects.active.email.pluck(:object_value)).to match_array(["customer1@example.com", "customer2@example.com"])
        expect(response).to redirect_to(settings_advanced_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end

      it "does not block the specified emails if they are already blocked" do
        ["customer1@example.com", "customer3@example.com"].each do |email|
          BlockedCustomerObject.block_email!(email:, seller_id: seller.id)
        end

        expect do
          put :update, params: { user: { notification_endpoint: "" }, blocked_customer_emails: "customer3@example.com\ncustomer2@example.com\ncustomer1@example.com" }
        end.to change { seller.blocked_customer_objects.active.email.count }.by(1)

        expect(seller.blocked_customer_objects.active.email.pluck(:object_value)).to match_array(["customer3@example.com", "customer2@example.com", "customer1@example.com"])
        expect(response).to redirect_to(settings_advanced_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end

      it "unblocks the emails that were previously blocked but are not specified in the 'blocked_customer_emails' param" do
        BlockedCustomerObject.block_email!(email: "customer1@example.com", seller_id: seller.id)

        expect do
          put :update, params: { user: { notification_endpoint: "" }, blocked_customer_emails: "customer2@example.com\njohn@example.com" }
        end.to change { seller.blocked_customer_objects.active.email.count }.from(1).to(2)

        expect(seller.blocked_customer_objects.active.email.pluck(:object_value)).to match_array(["customer2@example.com", "john@example.com"])
        expect(response).to redirect_to(settings_advanced_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end

      it "blocks an email again if it was previously blocked and then unblocked" do
        BlockedCustomerObject.block_email!(email: "john@example.com", seller_id: seller.id)
        expect(seller.blocked_customer_objects.active.email.pluck(:object_value)).to match_array(["john@example.com"])

        seller.blocked_customer_objects.active.email.first.unblock!
        expect(seller.blocked_customer_objects.active.email.count).to eq(0)

        expect do
          put :update, params: { user: { notification_endpoint: "" }, blocked_customer_emails: "john@example.com\nsmith@example.com" }
        end.to change { seller.blocked_customer_objects.active.email.count }.from(0).to(2)

        expect(seller.blocked_customer_objects.active.email.pluck(:object_value)).to match_array(["john@example.com", "smith@example.com"])
        expect(response).to redirect_to(settings_advanced_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end

      it "unblocks an email for a seller even if it is blocked by another seller" do
        BlockedCustomerObject.block_email!(email: "john@example.com", seller_id: seller.id)
        another_seller = create(:user)
        BlockedCustomerObject.block_email!(email: "john@example.com", seller_id: another_seller.id)

        expect do
          expect do
            put :update, params: { user: { notification_endpoint: "" }, blocked_customer_emails: "customer@example.com" }
          end.to change { seller.blocked_customer_objects.active.email.pluck(:object_value) }.from(["john@example.com"]).to(["customer@example.com"])
        end.to_not change { another_seller.blocked_customer_objects.active.email.pluck(:object_value) }

        expect(another_seller.blocked_customer_objects.active.email.pluck(:object_value)).to match_array(["john@example.com"])
        expect(response).to redirect_to(settings_advanced_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end

      it "does not block or unblock any emails if one of the specified emails is invalid" do
        BlockedCustomerObject.block_email!(email: "customer1@example.com", seller_id: seller.id)

        expect do
          put :update, params: { user: { notification_endpoint: "" }, blocked_customer_emails: "john@example.com\nrob@@example.com\n\njane       @example.com" }
        end.to_not change { seller.blocked_customer_objects.active.email.count }

        expect(seller.blocked_customer_objects.active.email.pluck(:object_value)).to match_array(["customer1@example.com"])
        expect(response).to redirect_to(settings_advanced_path)
        expect(response).to have_http_status :found
        expect(flash[:alert]).to eq("The email rob@@example.com cannot be blocked as it is invalid.")
      end

      it "unblocks all emails if the 'blocked_customer_emails' param is empty" do
        ["john@example.com", "smith@example.com"].each do |email|
          BlockedCustomerObject.block_email!(email:, seller_id: seller.id)
        end

        expect do
          put :update, params: { user: { notification_endpoint: "" }, blocked_customer_emails: "" }
        end.to change { seller.blocked_customer_objects.active.email.count }.from(2).to(0)

        expect(seller.blocked_customer_objects.active.email.count).to eq(0)
        expect(response).to redirect_to(settings_advanced_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end

      it "responds with a generic error if an unexpected error occurs" do
        expect(BlockedCustomerObject).to receive(:block_email!).and_raise(ActiveRecord::RecordInvalid)

        expect do
          put :update, params: { user: { notification_endpoint: "" }, blocked_customer_emails: "john@example.com" }
        end.to_not change { seller.blocked_customer_objects.active.email.count }

        expect(response).to redirect_to(settings_advanced_path)
        expect(response).to have_http_status :found
        expect(flash[:alert]).to eq("Sorry, something went wrong. Please try again.")
      end

      it "blocks the specified emails even if other form fields fail validations" do
        expect do
          put :update, params: { user: { notification_endpoint: "https://example.com" }, blocked_customer_emails: "john@example.com\n\nrob@example.com", domain: "invalid-domain" }
        end.to change { seller.blocked_customer_objects.active.email.count }.from(0).to(2)
         .and change { seller.reload.notification_endpoint }.from(nil).to("https://example.com")

        expect(seller.blocked_customer_objects.active.email.pluck(:object_value)).to match_array(["john@example.com", "rob@example.com"])
        expect(response).to redirect_to(settings_advanced_path)
        expect(response).to have_http_status :found
        expect(flash[:alert]).to eq("invalid-domain is not a valid domain name.")
      end
    end
  end

  describe "POST rotate_ping_signing_secret" do
    it "gives a seller who has not opted in a secret to configure their endpoint with" do
      post :rotate_ping_signing_secret, format: :json

      expect(response).to be_successful
      expect(seller.reload.ping_signing_secret).to match(/\A\h{64}\z/)
      expect(response.parsed_body["secret"]).to eq(seller.ping_signing_secret)
    end

    it "replaces the secret on a second call" do
      post :rotate_ping_signing_secret, format: :json
      first = seller.reload.ping_signing_secret

      post :rotate_ping_signing_secret, format: :json

      expect(seller.reload.ping_signing_secret).not_to eq(first)
    end

    it "keeps the secret out of version history", :versioning do
      post :rotate_ping_signing_secret, format: :json

      secret = response.parsed_body["secret"]
      expect(secret).to be_present
      expect(PaperTrail::Version.where("object LIKE :secret OR object_changes LIKE :secret", secret: "%#{secret}%")).to be_empty
    end
  end

  describe "DELETE disable_ping_signing" do
    it "stops signing pings for the seller" do
      seller.create_ping_signing_setting!(secret: "s3cret")

      delete :disable_ping_signing, format: :json

      expect(response).to be_successful
      expect(seller.reload.ping_signing_secret).to be_nil
    end
  end
end
