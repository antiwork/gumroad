# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe Settings::MainController, type: :controller, inertia: true do
  it_behaves_like "inherits from Sellers::BaseController"

  let(:seller) { create(:named_seller) }

  before do
    sign_in seller
  end

  it_behaves_like "authorize called for controller", Settings::Main::UserPolicy do
    let(:record) { seller }
  end

  describe "GET show" do
    include_context "with user signed in as admin for seller"

    let(:pundit_user) { SellerContext.new(user: user_with_role_for_seller, seller:) }

    it "returns http success and renders Inertia component" do
      get :show

      expect(response).to be_successful
      expect(inertia.component).to eq("Settings/Main/Show")
      settings_presenter = SettingsPresenter.new(pundit_user:)
      expected_props = settings_presenter.main_props
      # Compare only the expected props from inertia.props (ignore shared props)
      actual_props = inertia.props.slice(*expected_props.keys)
      expect(actual_props).to eq(expected_props)
    end
  end

  describe "PUT update" do
    let (:user_params) do
      { seller_refund_policy: { max_refund_period_in_days: "30", fine_print: nil } }
    end

    it "submits the form successfully" do
      put :update, params: { user: user_params.merge(email: "hello@example.com") }
      expect(response).to redirect_to(settings_main_path)
      expect(response).to have_http_status :see_other
      expect(flash[:notice]).to eq("Your account has been updated!")
      expect(seller.reload.unconfirmed_email).to eq("hello@example.com")
    end

    it "updates the username" do
      put :update, params: { user: user_params.merge(username: "gum") }
      expect(response).to redirect_to(settings_main_path)
      expect(response).to have_http_status :see_other
      expect(flash[:notice]).to eq("Your account has been updated!")
      expect(seller.reload.username).to eq("gum")
    end

    it "converts a blank username to nil" do
      seller.update!(username: "oldusername")

      expect { put :update, params: { user: user_params.merge(username: "") } }.to change {
        seller.reload.read_attribute(:username)
      }.from("oldusername").to(nil)
      expect(response).to redirect_to(settings_main_path)
      expect(response).to have_http_status :see_other
      expect(flash[:notice]).to eq("Your account has been updated!")
    end

    it "performs username validations" do
      put :update, params: { user: user_params.merge(username: "ab") }
      expect(response).to redirect_to(settings_main_path)
      expect(response).to have_http_status :found
      expect(flash[:alert]).to eq("Username is too short (minimum is 3 characters)")
    end

    it "returns error message and notifies Sentry when StandardError is raised" do
      allow_any_instance_of(User).to receive(:save!).and_raise(StandardError)
      expect(ErrorNotifier).to receive(:notify).with(an_instance_of(StandardError))
      put :update, params: { user: user_params.merge(email: "hello@example.com") }
      expect(response).to redirect_to(settings_main_path)
      expect(response).to have_http_status :found
      expect(flash[:alert]).to eq("Something broke. We're looking into what happened. Sorry about this!")
    end

    describe "expires products" do
      let(:product) { create(:product, user: seller) }

      before do
        product.user.update!(enable_recurring_subscription_charge_email: true)
        Rails.cache.write(product.scoped_cache_key("en"), "<html>Hello</html>")
        product.product_cached_values.create!
      end

      it "expires the user's products", :sidekiq_inline do
        put :update, params: { user: user_params.merge(enable_recurring_subscription_charge_email: false) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
        expect(Rails.cache.read(product.scoped_cache_key("en"))).to be(nil)
        expect(product.reload.product_cached_values.fresh).to eq([])
      end
    end

    it "sets error message and render show on invalid record" do
      put :update, params: { user: user_params.merge(email: "BAD EMAIL") }
      expect(response).to redirect_to(settings_main_path)
      expect(response).to have_http_status :found
      expect(flash[:alert]).to eq("Email is invalid")
    end

    it "does not notify Sentry when updating email to one that already exists" do
      create(:user, email: "existing@example.com")
      expect(ErrorNotifier).not_to receive(:notify)
      put :update, params: { user: user_params.merge(email: "existing@example.com") }
      expect(response).to redirect_to(settings_main_path)
      expect(response).to have_http_status :found
      expect(flash[:alert]).to eq("An account already exists with this email.")
    end

    describe "email changing" do
      describe "email is changed to something new" do
        before do
          seller.update_columns(email: "test@gumroad.com", unconfirmed_email: "test@gumroad.com")
        end

        it "sets unconfirmed_email column" do
          expect { put :update, params: { user: user_params.merge(email: "new@gumroad.com") } }.to change {
            seller.reload.unconfirmed_email
          }.from("test@gumroad.com").to("new@gumroad.com")
          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
        end

        it "does not change email column" do
          expect do
            put :update, params: { user: user_params.merge(email: "new@gumroad.com") }
          end.to_not change { seller.reload.email }.from("test@gumroad.com")
          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
        end

        it "sends email_changed notification" do
          expect do
            put :update, params: { user: user_params.merge(email: "another+email@example.com") }
          end.to have_enqueued_mail(UserSignupMailer, :email_changed)
          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
        end
      end

      describe "the address already awaiting confirmation is saved again" do
        before do
          seller.update_columns(email: "test@example.com", unconfirmed_email: "new@example.com", confirmation_token: "existing-token")
        end

        it "keeps the confirmation token so the link already sent stays valid" do
          expect do
            put :update, params: { user: user_params.merge(email: "new@example.com") }
          end.to_not change { seller.reload.confirmation_token }.from("existing-token")
          expect(seller.reload.unconfirmed_email).to eq("new@example.com")
          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
        end

        it "does not send another confirmation email" do
          expect do
            put :update, params: { user: user_params.merge(email: "new@example.com") }
          end.to_not have_enqueued_mail(UserSignupMailer, :confirmation_instructions)
        end

        it "still rotates the confirmation token when a different address is submitted" do
          expect do
            put :update, params: { user: user_params.merge(email: "another@example.com") }
          end.to change { seller.reload.confirmation_token }.from("existing-token")
          expect(seller.reload.unconfirmed_email).to eq("another@example.com")
        end

        it "keeps the confirmation token when the pending address comes back with surrounding whitespace" do
          expect do
            put :update, params: { user: user_params.merge(email: "  new@example.com  ") }
          end.to_not change { seller.reload.confirmation_token }.from("existing-token")
        end

        it "still saves the other submitted settings" do
          put :update, params: { user: user_params.merge(email: "new@example.com", username: "gum") }

          expect(seller.reload.username).to eq("gum")
          expect(response).to have_http_status :see_other
        end

        it "decides on the pending address inside the lock, not from a pre-lock read" do
          allow_any_instance_of(User).to receive(:with_lock).and_wrap_original do |method, *args, &block|
            # A second Settings save lands after this request started but before
            # it takes the lock, so the pre-lock read is already stale.
            User.where(id: seller.id).update_all(unconfirmed_email: "second@example.com")
            method.call(*args, &block)
          end

          put :update, params: { user: user_params.merge(email: "new@example.com") }

          expect(seller.reload.unconfirmed_email).to eq("new@example.com")
        end
      end

      describe "email is changed back to a confirmed email" do
        before(:each) do
          seller.update_columns(email: "test@gumroad.com", unconfirmed_email: "new@gumroad.com")
        end

        it "changes the unconfirmed_email to nil" do
          expect do
            put :update, params: { user: user_params.merge(email: "test@gumroad.com") }
          end.to change {
            seller.reload.unconfirmed_email
          }.from("new@gumroad.com").to(nil)
          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
        end

        it "doesn't send email_changed notification" do
          expect do
            put :update, params: { user: user_params.merge(email: seller.email) }
          end.not_to have_enqueued_mail(UserSignupMailer, :email_changed)
          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
        end
      end
    end

    it "updates the enable_free_downloads_email flag correctly" do
      seller.update!(enable_free_downloads_email: true)

      expect do
        put :update, params: { user: user_params.merge(enable_free_downloads_email: false) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.enable_free_downloads_email
      }.from(true).to(false)

      expect do
        put :update, params: { user: user_params.merge(enable_free_downloads_email: true) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.enable_free_downloads_email
      }.from(false).to(true)
    end

    it "updates the enable_free_downloads_push_notification flag correctly" do
      seller.update!(enable_free_downloads_push_notification: true)

      expect do
        put :update, params: { user: user_params.merge(enable_free_downloads_push_notification: false) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.enable_free_downloads_push_notification
      }.from(true).to(false)

      expect do
        put :update, params: { user: user_params.merge(enable_free_downloads_push_notification: true) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.enable_free_downloads_push_notification
      }.from(false).to(true)
    end

    it "updates the enable_recurring_subscription_charge_email flag correctly" do
      seller.update!(enable_recurring_subscription_charge_email: true)

      expect do
        put :update, params: { user: user_params.merge(enable_recurring_subscription_charge_email: false) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.enable_recurring_subscription_charge_email
      }.from(true).to(false)

      expect do
        put :update, params: { user: user_params.merge(enable_recurring_subscription_charge_email: true) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.enable_recurring_subscription_charge_email
      }.from(false).to(true)
    end

    it "updates the enable_recurring_subscription_charge_push_notification flag correctly" do
      seller.update!(enable_recurring_subscription_charge_push_notification: true)

      expect do
        put :update, params: { user: user_params.merge(enable_recurring_subscription_charge_push_notification: false) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.enable_recurring_subscription_charge_push_notification
      }.from(true).to(false)

      expect do
        put :update, params: { user: user_params.merge(enable_recurring_subscription_charge_push_notification: true) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.enable_recurring_subscription_charge_push_notification
      }.from(false).to(true)
    end

    it "updates the enable_payment_push_notification flag correctly" do
      seller.update!(enable_payment_push_notification: true)

      expect do
        put :update, params: { user: user_params.merge(enable_payment_push_notification: false) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.enable_payment_push_notification
      }.from(true).to(false)

      expect do
        put :update, params: { user: user_params.merge(enable_payment_push_notification: true) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.enable_payment_push_notification
      }.from(false).to(true)
    end

    it "updates the disable_comments_email flag correctly" do
      seller.update!(disable_comments_email: true)

      expect do
        put :update, params: { user: user_params.merge(disable_comments_email: false) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.disable_comments_email
      }.from(true).to(false)

      expect do
        put :update, params: { user: user_params.merge(disable_comments_email: true) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.disable_comments_email
      }.from(false).to(true)
    end

    it "updates the disable_reviews_email flag correctly" do
      expect do
        put :update, params: { user: user_params.merge(disable_reviews_email: true) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.disable_reviews_email
      }.from(false).to(true)

      expect do
        put :update, params: { user: user_params.merge(disable_reviews_email: false) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.disable_reviews_email
      }.from(true).to(false)
    end

    it "updates the disable_review_reminders flag correctly" do
      expect do
        put :update, params: { user: user_params.merge(disable_review_reminders: true) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.disable_review_reminders
      }.from(false).to(true)

      expect do
        put :update, params: { user: user_params.merge(disable_review_reminders: false) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.disable_review_reminders
      }.from(true).to(false)
    end

    it "saves the review reminder message, stripped, and clears it when blank" do
      put :update, params: { user: user_params.merge(review_reminder_message: "  Thanks for buying!  ") }
      expect(flash[:notice]).to eq("Your account has been updated!")
      expect(seller.reload.review_reminder_message).to eq("Thanks for buying!")

      put :update, params: { user: user_params.merge(review_reminder_message: " ") }
      expect(seller.reload.review_reminder_message).to be_nil
    end

    it "refuses a review reminder message over the limit" do
      put :update, params: { user: user_params.merge(review_reminder_message: "a" * 501) }
      expect(flash[:alert]).to eq("Personal message is too long. Keep it to 500 characters or fewer.")
      expect(seller.reload.review_reminder_message).to be_nil
    end

    it "turns buyer refund requests off and on, and leaves the choice alone when the form does not send it" do
      put :update, params: { user: user_params.merge(disable_buyer_refund_requests: true) }
      expect(flash[:notice]).to eq("Your account has been updated!")
      expect(seller.reload.disable_buyer_refund_requests?).to be(true)

      put :update, params: { user: user_params }
      expect(seller.reload.disable_buyer_refund_requests?).to be(true)

      put :update, params: { user: user_params.merge(disable_buyer_refund_requests: false) }
      expect(seller.reload.disable_buyer_refund_requests?).to be(false)
    end

    it "hides and shows links to the Gumroad app, and leaves the choice alone when the form does not send it" do
      put :update, params: { user: user_params.merge(hide_gumroad_app_links: true) }
      expect(flash[:notice]).to eq("Your account has been updated!")
      expect(seller.reload.hide_gumroad_app_links?).to be(true)

      put :update, params: { user: user_params }
      expect(seller.reload.hide_gumroad_app_links?).to be(true)

      put :update, params: { user: user_params.merge(hide_gumroad_app_links: false) }
      expect(seller.reload.hide_gumroad_app_links?).to be(false)
    end

    it "updates the show_nsfw_products flag correctly" do
      expect do
        put :update, params: { user: user_params.merge(show_nsfw_products: true) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.show_nsfw_products
      }.from(false).to(true)

      expect do
        put :update, params: { user: user_params.merge(show_nsfw_products: false) }
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Your account has been updated!")
      end.to change {
        seller.reload.show_nsfw_products
      }.from(true).to(false)
    end

    describe "seller refund policy" do
      context "when enabled" do
        before do
          seller.refund_policy.update!(max_refund_period_in_days: 0)
        end

        it "updates the seller refund policy fine print" do
          put :update, params: { user: { seller_refund_policy: { max_refund_period_in_days: "30", fine_print: "This is a fine print" } } }
          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")

          expect(seller.refund_policy.reload.max_refund_period_in_days).to eq(30)
          expect(seller.refund_policy.fine_print).to eq("This is a fine print")
        end

        it "rejects fine print that denies refunds with a visible error" do
          enable_fine_print_no_refunds_moderation!
          allow_any_instance_of(OpenAI::Client).to receive(:chat).and_return(
            { "choices" => [{ "message" => { "content" => %({"no_refunds": true}) } }] }
          )

          put :update, params: { user: { seller_refund_policy: { max_refund_period_in_days: "30", fine_print: "All sales are final. No refunds." } } }
          expect(response).to redirect_to(settings_main_path)
          expect(flash[:alert]).to eq("Fine print cannot state that refunds are not allowed")

          expect(seller.refund_policy.reload.fine_print).to be_nil
        end

        context "when seller_refund_policy_disabled_for_all feature flag is set to true" do
          before do
            Feature.activate(:seller_refund_policy_disabled_for_all)
          end

          it "does not update the seller refund policy" do
            put :update, params: { user: { seller_refund_policy: { max_refund_period_in_days: "30", fine_print: "This is a fine print" } } }
            expect(response).to redirect_to(settings_main_path)
            expect(response).to have_http_status :see_other
            expect(flash[:notice]).to eq("Your account has been updated!")

            expect(seller.refund_policy.reload.max_refund_period_in_days).to eq(0)
          end
        end
      end

      context "when not enabled" do
        before do
          seller.update!(refund_policy_enabled: false)
          seller.refund_policy.update!(max_refund_period_in_days: 0)
        end

        it "does not update the seller refund policy" do
          put :update, params: { user: { seller_refund_policy: { max_refund_period_in_days: "30", fine_print: "This is a fine print" } } }
          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")

          expect(seller.refund_policy.reload.max_refund_period_in_days).to eq(0)
          expect(seller.refund_policy.fine_print).to be_nil
        end
      end

      # Mirrors the state of a seller whose refund policy was enforced because of a high
      # dispute rate while account-level refund policies are switched off globally. The
      # enforced policy applies to the whole account and is managed by Gumroad: the seller
      # has to contact us with remediation steps and we apply changes on their behalf, so
      # the Settings write is skipped entirely.
      context "when a refund policy is enforced and the seller_refund_policy_disabled_for_all feature flag is set to true" do
        before do
          Feature.activate(:seller_refund_policy_disabled_for_all)
          seller.update!(refund_policy_enabled: false, refund_policy_enforced: true)
          seller.refund_policy.update!(max_refund_period_in_days: 30)
        end

        it "does not update the seller refund policy" do
          put :update, params: { user: { seller_refund_policy: { max_refund_period_in_days: "7", fine_print: "This is a fine print" } } }
          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :see_other

          expect(seller.refund_policy.reload.max_refund_period_in_days).to eq(30)
          expect(seller.refund_policy.fine_print).to be_nil
        end
      end

      # Even with account-level refund policies enabled, an enforced policy is managed by
      # Gumroad and can't be self-edited.
      context "when a refund policy is enforced and account-level refund policies are enabled" do
        before do
          seller.update!(refund_policy_enforced: true)
          seller.refund_policy.update!(max_refund_period_in_days: 30)
        end

        it "does not update the seller refund policy" do
          put :update, params: { user: { seller_refund_policy: { max_refund_period_in_days: "7", fine_print: "This is a fine print" } } }
          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :see_other

          expect(seller.refund_policy.reload.max_refund_period_in_days).to eq(30)
          expect(seller.refund_policy.fine_print).to be_nil
        end
      end

      context "product level support emails" do
        let(:product1) { create(:product, user: seller) }
        let(:product2) { create(:product, user: seller) }
        let(:other_seller) { create(:user) }
        let(:other_product) { create(:product, user: other_seller) }

        it "creates new support emails with associated products" do
          product_level_support_emails = [
            {
              email: "contact@example.com",
              product_ids: [product1.external_id, product2.external_id]
            },
            {
              email: "support@example.com",
              product_ids: []
            }
          ]

          put :update, params: { user: user_params.merge(product_level_support_emails:) }

          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
          expect(product1.reload.support_email).to eq("contact@example.com")
          expect(product2.reload.support_email).to eq("contact@example.com")
        end

        it "fails when email isn't valid" do
          product_level_support_emails = [
            { email: "invalid-email", product_ids: [product1.external_id] }
          ]
          put :update, params: { user: user_params.merge(product_level_support_emails:) }

          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :found
          expect(flash[:alert]).to eq("Something broke. We're looking into what happened. Sorry about this!")
        end

        it "only associates products belonging to current seller" do
          product_level_support_emails = [
            {
              email: "contact@example.com",
              product_ids: [product1.external_id, other_product.external_id]
            }
          ]

          put :update, params: { user: user_params.merge(product_level_support_emails:) }

          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
          expect(product1.reload.support_email).to eq("contact@example.com")
          expect(other_product.reload.support_email).to be_nil
        end

        it "clears all existing support emails if param is empty" do
          product1.update!(support_email: "support@example.com")
          product2.update!(support_email: "support@example.com")

          put :update, params: { user: user_params.merge(product_level_support_emails: []) }

          expect(response).to redirect_to(settings_main_path)
          expect(response).to have_http_status :see_other
          expect(flash[:notice]).to eq("Your account has been updated!")
          expect(product1.reload.support_email).to be_nil
          expect(product2.reload.support_email).to be_nil
        end
      end
    end

    describe "feature announcements" do
      def state
        FeatureAnnouncementSubscription.state_for(seller)
      end

      it "subscribes from the form's rendered version" do
        put :update, params: { user: user_params.merge(feature_announcements_subscribed: true, feature_announcements_version: 0) }

        expect(flash[:notice]).to eq("Your account has been updated!")
        expect(state).to eq(subscribed: true, version: 1)
      end

      it "does not let a form rendered before an unsubscribe link was used turn the emails back on" do
        FeatureAnnouncementSubscription.update_from_settings!(seller, subscribed: true, rendered_version: 0)
        FeatureAnnouncementSubscription.unsubscribe!(seller, source: "unsubscribe_link")

        put :update, params: { user: user_params.merge(feature_announcements_subscribed: true, feature_announcements_version: 1, username: "freshname") }

        expect(response).to redirect_to(settings_main_path)
        expect(flash[:notice]).to eq("Your account has been updated, but Feature announcements changed elsewhere, so that setting was not saved.")
        expect(state).to eq(subscribed: false, version: 2)
        expect(seller.reload.username).to eq("freshname")
      end

      it "fails closed when the version is missing" do
        put :update, params: { user: user_params.merge(feature_announcements_subscribed: true) }

        expect(state).to eq(subscribed: false, version: 0)
      end

      it "changes nothing for clients that don't send the field" do
        FeatureAnnouncementSubscription.unsubscribe!(seller, source: "unsubscribe_link")

        put :update, params: { user: user_params.merge(username: "othername") }

        expect(flash[:notice]).to eq("Your account has been updated!")
        expect(state).to eq(subscribed: false, version: 1)
      end

      it "keeps it separate from the personalized product announcements preference" do
        put :update, params: { user: user_params.merge(announcement_notification_enabled: false, feature_announcements_subscribed: true, feature_announcements_version: 0) }

        expect(seller.reload.announcement_notification_enabled).to be(false)
        expect(state[:subscribed]).to be(true)

        put :update, params: { user: user_params.merge(announcement_notification_enabled: true, feature_announcements_subscribed: false, feature_announcements_version: 1) }

        expect(seller.reload.announcement_notification_enabled).to be(true)
        expect(state).to eq(subscribed: false, version: 2)
      end

      it "rolls the change back when the rest of the form fails to save" do
        put :update, params: { user: user_params.merge(username: "ab", feature_announcements_subscribed: true, feature_announcements_version: 0) }

        expect(flash[:alert]).to be_present
        expect(state).to eq(subscribed: false, version: 0)
      end
    end
  end

  describe "POST resend_confirmation_email" do
    shared_examples_for "resends email confirmation" do
      it "resends email confirmation" do
        # The resend clears any stale SendGrid suppression first, so it runs in
        # the background via ResendConfirmationEmailJob rather than sending inline.
        expect { post :resend_confirmation_email }
          .to change { ResendConfirmationEmailJob.jobs.size }.by(1)

        expect(ResendConfirmationEmailJob).to have_enqueued_sidekiq_job(seller.id)
        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Confirmation email resent!")
      end
    end

    shared_examples_for "doesn't resend email confirmation" do
      it "doesn't resend email confirmation" do
        expect { post :resend_confirmation_email }
          .not_to change { ResendConfirmationEmailJob.jobs.size }

        expect(response).to redirect_to(settings_main_path)
        expect(response).to have_http_status :found
        expect(flash[:alert]).to eq("Sorry, something went wrong. Please try again.")
      end
    end

    context "when user has email and not confirmed" do
      before do
        seller.update_columns(confirmed_at: nil)
      end

      it_behaves_like "resends email confirmation"
    end

    context "when user has changed email after confirmation" do
      before do
        seller.confirm
        seller.update_attribute(:email, "some@gumroad.com")
        # The email change just stamped confirmation_sent_at; a real resend click
        # comes later ("I never got it"), past the one-minute enqueue floor.
        seller.update_column(:confirmation_sent_at, 2.minutes.ago)
      end

      it_behaves_like "resends email confirmation"
    end

    context "when user is confirmed" do
      before do
        seller.confirm
      end

      it_behaves_like "doesn't resend email confirmation"
    end

    context "when user doesn't have email" do
      before do
        seller.update_columns(email: nil)
      end

      it_behaves_like "doesn't resend email confirmation"
    end

    context "when signed in as an admin team member" do
      include_context "with user signed in as admin for seller"

      before do
        seller.update_columns(confirmed_at: nil)
      end

      it_behaves_like "resends email confirmation"
    end

    context "when signed in as a marketing team member" do
      include_context "with user signed in as marketing for seller"

      before do
        seller.update_columns(confirmed_at: nil)
      end

      it "doesn't resend email confirmation" do
        expect { post :resend_confirmation_email }
          .not_to change { ResendConfirmationEmailJob.jobs.size }

        expect(response).to redirect_to(dashboard_url)
      end
    end

    # The dashboard's confirm-your-email banner posts as JSON so the seller isn't
    # redirected to the Settings page mid-flow.
    context "when requesting JSON" do
      context "when the user is unconfirmed" do
        before do
          seller.update_columns(confirmed_at: nil)
        end

        it "resends email confirmation and renders success" do
          expect { post :resend_confirmation_email, format: :json }
            .to change { ResendConfirmationEmailJob.jobs.size }.by(1)

          expect(ResendConfirmationEmailJob).to have_enqueued_sidekiq_job(seller.id)
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body).to eq("success" => true)
        end
      end

      context "when the user is confirmed" do
        before do
          seller.confirm
        end

        it "doesn't resend email confirmation and renders failure" do
          expect { post :resend_confirmation_email, format: :json }
            .not_to change { ResendConfirmationEmailJob.jobs.size }

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body).to eq("success" => false)
        end
      end
    end
  end
end
