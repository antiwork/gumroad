# frozen_string_literal: true

require "spec_helper"

describe ConfirmationsController do
  before do
    request.env["devise.mapping"] = Devise.mappings[:user]
    @user = create(:user, confirmed_at: nil)
  end

  describe "#create" do
    context "when the address still needs to be confirmed" do
      before do
        # Signup stamped confirmation_sent_at just now; move past the one-minute
        # enqueue floor the way a real "I never got the email" resend would be.
        @user.update_column(:confirmation_sent_at, 2.minutes.ago)
      end

      it "enqueues a resend that clears stale suppressions first, rather than sending inline" do
        expect do
          post :create, params: { user: { email: @user.email } }
        end.to change { ResendConfirmationEmailJob.jobs.size }.by(1)

        expect(ResendConfirmationEmailJob).to have_enqueued_sidekiq_job(@user.id)
      end
    end

    context "when a resend was already enqueued moments ago" do
      it "does not enqueue another one (per-user enqueue floor)" do
        @user.update_column(:confirmation_sent_at, 10.seconds.ago)

        expect do
          post :create, params: { user: { email: @user.email } }
        end.not_to change { ResendConfirmationEmailJob.jobs.size }
      end
    end

    context "when the address is already confirmed" do
      before { @user.confirm }

      it "does not enqueue a resend" do
        expect do
          post :create, params: { user: { email: @user.email } }
        end.not_to change { ResendConfirmationEmailJob.jobs.size }
      end
    end
  end

  describe "#show" do
    describe "already confirmed" do
      before do
        @confirmation_token = @user.confirmation_token
        @user.confirm
      end

      it "redirects a signed-out person to login" do
        get :show, params: { confirmation_token: @confirmation_token }
        expect(response).to redirect_to login_path
      end

      it "redirects a signed-in buyer to the library" do
        create(:purchase, purchaser: @user)
        sign_in @user

        get :show, params: { confirmation_token: @confirmation_token }

        expect(response).to redirect_to library_path
        expect(flash[:alert]).to eq("You have already been confirmed.")
      end

      it "says the account has already been confirmed" do
        get :show, params: { confirmation_token: @confirmation_token }
        expect(flash[:alert]).to eq("You have already been confirmed.")
      end
    end

    describe "a token that no longer resolves to a user" do
      it "explains the link is no longer valid rather than claiming the account was confirmed" do
        get :show, params: { confirmation_token: "superseded-token" }

        expect(response).to redirect_to login_path
        expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
        expect(flash[:alert]).to eq("This confirmation link is no longer valid. If you requested a new confirmation email, please use the link in the most recent one.")
      end

      it "redirects a signed-in buyer to the library" do
        create(:purchase, purchaser: @user)
        sign_in @user

        get :show, params: { confirmation_token: "superseded-token" }

        expect(response).to redirect_to library_path
        expect(flash[:alert]).to start_with("This confirmation link is no longer valid.")
      end

      it "redirects a signed-in seller to the dashboard" do
        create(:product, user: @user)
        sign_in @user

        get :show, params: { confirmation_token: "superseded-token" }

        expect(response).to redirect_to dashboard_path
      end
    end

    describe "a token that resolves but cannot confirm the pending address" do
      it "reports why the confirmation failed instead of claiming the account was confirmed" do
        create(:user, email: "taken@example.com")
        @user.update_columns(unconfirmed_email: "taken@example.com")

        get :show, params: { confirmation_token: @user.confirmation_token }

        expect(response).to redirect_to login_path
        expect(flash[:alert]).to eq("An account already exists with this email.")
        expect(@user.reload.unconfirmed_email).to eq("taken@example.com")
      end
    end

    describe "logged in" do
      before do
        sign_in @user
      end

      it "confirms the user" do
        expect do
          get :show, params: { confirmation_token: @user.confirmation_token }
        end.to change {
          @user.reload.confirmed?
        }.from(false).to(true)
      end

      it "invalidates the user's other sessions" do
        expect do
          get :show, params: { confirmation_token: @user.confirmation_token }
        end.to change { @user.reload.last_active_sessions_invalidated_at }.from(nil)
      end

      it "refreshes the current session's sign-in timestamp so it stays active" do
        request.env["warden"].session["last_sign_in_at"] = 1.hour.ago.to_i

        freeze_time do
          get :show, params: { confirmation_token: @user.confirmation_token }

          expect(request.env["warden"].session["last_sign_in_at"]).to eq(DateTime.current.to_i)
        end
      end
    end

    describe "when the person confirming is signed in as somebody else" do
      let(:seller) { create(:user) }
      let(:brand_account) do
        service = User::CreateBrandAccountService.new(
          creator: seller,
          email: "brand@example.com",
          username: "creatorbrand",
          name: "Creator Brand",
          account_created_ip: "1.2.3.4",
        )
        service.perform
        service.brand_user
      end

      before { sign_in seller }

      it "confirms the brand account without replacing the signed-in user's session" do
        expect do
          get :show, params: { confirmation_token: brand_account.confirmation_token }
        end.to change { brand_account.reload.confirmed? }.from(false).to(true)

        expect(request.env["warden"].user(:user)).to eq(seller)
      end

      it "does not invalidate the signed-in user's other sessions" do
        expect do
          get :show, params: { confirmation_token: brand_account.confirmation_token }
        end.to_not change { seller.reload.last_active_sessions_invalidated_at }
      end

      it "still invalidates the confirmed account's browser sessions, but not its mobile app sign-ins" do
        application = create(:oauth_application, uid: OauthApplication::MOBILE_API_OAUTH_APPLICATION_UID)
        mobile_token = create("doorkeeper/access_token", application:, resource_owner_id: brand_account.id, scopes: "mobile_api")

        expect do
          get :show, params: { confirmation_token: brand_account.confirmation_token }
        end.to change { brand_account.reload.last_active_sessions_invalidated_at }.from(nil)

        expect(mobile_token.reload.revoked_at).to be_nil
      end

      it "still invalidates the confirmed account's browser sessions when its stored data no longer passes validation" do
        brand_account.update_column(:payment_address, "not-an-email")

        freeze_time do
          get :show, params: { confirmation_token: brand_account.confirmation_token }

          expect(response).to redirect_to(dashboard_path)
          expect(brand_account.reload).to be_confirmed
          expect(brand_account.last_active_sessions_invalidated_at).to eq(DateTime.current)
          expect(request.env["warden"].user(:user)).to eq(seller)
        end
      end

      it "sends the signed-in user to their own home, not the confirmed account's" do
        buyer = create(:user, confirmed_at: nil)
        create(:purchase, purchaser: buyer)

        get :show, params: { confirmation_token: buyer.confirmation_token }

        expect(buyer.reload.confirmed?).to be(true)
        expect(response).to redirect_to(dashboard_path)
        expect(flash[:notice]).to eq("Your account has been successfully confirmed!")
      end
    end

    describe "logged out" do
      it "redirects user to settings page after confirmation" do
        get :show, params: { confirmation_token: @user.confirmation_token }
        expect(response).to redirect_to dashboard_url
      end

      it "confirms the user" do
        expect do
          get :show, params: { confirmation_token: @user.confirmation_token }
        end.to change {
          @user.reload.confirmed?
        }.from(false).to(true)
      end

      it "logs in the user" do
        expect do
          get :show, params: { confirmation_token: @user.confirmation_token }
        end.to change {
                 subject.logged_in_user.nil?
               }.from(true).to(false)
      end

      it "invalidates the user's active sessions and keeps the current session active" do
        old_email = @user.email
        @user.update!(unconfirmed_email: "new@example.com")

        freeze_time do
          expect do
            get :show, params: { confirmation_token: @user.confirmation_token }
          end.to change { @user.reload.email }.from(old_email).to("new@example.com")
           .and change { @user.unconfirmed_email }.from("new@example.com").to(nil)
           .and change { @user.last_active_sessions_invalidated_at }.from(nil).to(DateTime.current)

          expect(request.env["warden"].session["last_sign_in_at"]).to eq(DateTime.current.to_i)
        end
      end

      it "does not revoke the user's mobile OAuth tokens on confirmation" do
        application = create(:oauth_application, uid: OauthApplication::MOBILE_API_OAUTH_APPLICATION_UID)
        mobile_token = create("doorkeeper/access_token", application:, resource_owner_id: @user.id, scopes: "mobile_api creator_api account")

        expect do
          get :show, params: { confirmation_token: @user.confirmation_token }
        end.not_to change { mobile_token.reload.revoked_at }

        expect(mobile_token.reload.revoked?).to eq(false)
      end

      context "when the account was made from a receipt" do
        before { @user.update!(buyer_signup: true) }

        it "opens the page that builds the library, with the purchase already attached" do
          guest_purchase = create(:purchase, email: @user.email, purchaser: nil)

          get :show, params: { confirmation_token: @user.confirmation_token }

          expect(response).to redirect_to library_welcome_url
          expect(flash[:notice]).to be_nil
          expect(guest_purchase.reload.purchaser).to eq(@user)
        end

        it "opens the library itself when the account only confirms a new address" do
          @user.confirm
          create(:purchase, purchaser: @user, email: @user.email)
          @user.update!(email: "new@example.com")

          get :show, params: { confirmation_token: @user.confirmation_token }

          expect(response).to redirect_to library_url
          expect(flash[:notice]).to eq("Your account has been successfully confirmed!")
        end

        it "leaves somebody else who is signed in where they were going" do
          sign_in create(:user)
          create(:purchase, email: @user.email, purchaser: nil)

          get :show, params: { confirmation_token: @user.confirmation_token }

          expect(@user.reload).to be_confirmed
          expect(response).to redirect_to dashboard_url
        end

        it "attaches only the newest purchases in the request and leaves the rest to the job" do
          stub_const("User::MAX_PURCHASES_ATTACHED_ON_CONFIRMATION", 1)
          older_purchase = create(:purchase, email: @user.email, purchaser: nil)
          newest_purchase = create(:purchase, email: @user.email, purchaser: nil)

          get :show, params: { confirmation_token: @user.confirmation_token }

          expect(response).to redirect_to library_welcome_url
          expect(@user.purchases).to contain_exactly(newest_purchase)

          AttachPastPurchasesToUserWorker.drain

          expect(@user.purchases.reload).to contain_exactly(older_purchase, newest_purchase)
        end

        it "does not open an empty library" do
          create(:purchase, email: @user.email, purchaser: nil, is_reassignment_locked: true)
          create(:purchase, email: @user.email, purchaser: nil, is_gift_sender_purchase: true)
          create(:refunded_purchase, email: @user.email, purchaser: nil)

          get :show, params: { confirmation_token: @user.confirmation_token }

          expect(response).to redirect_to dashboard_url
          expect(@user.purchases).to be_empty
        end

        it "still confirms the account when attaching a purchase fails" do
          failing_purchase = create(:purchase, email: @user.email, purchaser: nil)
          other_purchase = create(:purchase, email: @user.email, purchaser: nil)
          fail_to_attach = true
          allow_any_instance_of(Purchase).to receive(:attach_to_user_and_card).and_wrap_original do |original, *args|
            raise "attach failed" if fail_to_attach && original.receiver == failing_purchase

            original.call(*args)
          end
          allow(ErrorNotifier).to receive(:notify)

          get :show, params: { confirmation_token: @user.confirmation_token }

          expect(@user.reload).to be_confirmed
          expect(response).to redirect_to library_welcome_url
          expect(@user.purchases).to contain_exactly(other_purchase)
          expect(ErrorNotifier).to have_received(:notify).with(
            an_object_having_attributes(message: "attach failed"),
            context: { purchase_id: failing_purchase.id, user_id: @user.id }
          ).once

          fail_to_attach = false
          AttachPastPurchasesToUserWorker.drain

          expect(@user.purchases.reload).to contain_exactly(failing_purchase, other_purchase)
        end
      end

      context "when the user has requested password reset instructions" do
        before do
          @user.send_reset_password_instructions
        end

        it "invalidates the user's reset password token" do
          expect(@user.reset_password_token).to be_present

          expect do
            get :show, params: { confirmation_token: @user.confirmation_token }
          end.to change { @user.reload.reset_password_token }.to(nil)
          .and change { @user.reset_password_sent_at }.to(nil)
        end

        [false, true].each do |affiliate_requests_processed|
          it "completes confirmation when the account's stored data no longer passes validation (affiliate requests processed: #{affiliate_requests_processed})" do
            @user.update!(pre_signup_affiliate_request_processed: affiliate_requests_processed)
            @user.update_column(:payment_address, "not-an-email")
            expect(@user.reload.reset_password_token).to be_present
            expect(@user.pre_signup_affiliate_request_processed).to be(affiliate_requests_processed)
            guest_purchase = create(:purchase, email: @user.email, purchaser: nil)
            token_when_queued = :not_queued
            allow(AttachPastPurchasesToUserWorker).to receive(:perform_async).and_wrap_original do |original, *args|
              token_when_queued = User.find(@user.id).reset_password_token
              original.call(*args)
            end

            freeze_time do
              get :show, params: { confirmation_token: @user.confirmation_token }

              expect(response).to redirect_to dashboard_url
              expect(flash[:notice]).to eq("Your account has been successfully confirmed!")
              expect(@user.reload).to be_confirmed
              expect(@user.reset_password_token).to be_nil
              expect(@user.last_active_sessions_invalidated_at).to eq(DateTime.current)
              expect(request.env["warden"].session["last_sign_in_at"]).to eq(DateTime.current.to_i)
            end
            expect(token_when_queued).to be_nil

            AttachPastPurchasesToUserWorker.drain

            expect(@user.purchases.visible_in_library).to contain_exactly(guest_purchase)
          end
        end
      end

      context "when user is already confirmed" do
        before do
          @user.confirm
        end

        it "does not invalidate the user's active sessions" do
          expect do
            get :show, params: { confirmation_token: @user.confirmation_token }
          end.to_not change { @user.reload.last_active_sessions_invalidated_at }
        end
      end
    end
  end
end
