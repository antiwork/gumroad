# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"

describe SubscriptionsController do
  let(:seller) { create(:named_seller) }
  let(:subscriber) { create(:user) }

  before do
    @product = create(:membership_product, subscription_duration: "monthly", user: seller)
    @subscription = create(:subscription, link: @product, user: subscriber)
    @purchase = create(:purchase, link: @product, subscription: @subscription, is_original_subscription_purchase: true)
  end

  context "within seller area" do
    include_context "with user signed in as admin for seller"

    describe "POST unsubscribe_by_seller" do
      it_behaves_like "authorize called for action", :post, :unsubscribe_by_seller do
        let(:record) { @subscription }
        let(:request_params) { { id: @subscription.external_id } }
      end

      it "unsubscribes the user from the seller" do
        travel_to(Time.current) do
          expect do
            post :unsubscribe_by_seller, params: { id: @subscription.external_id }
          end.to change { @subscription.reload.user_requested_cancellation_at.try(:utc).try(:to_i) }.from(nil).to(Time.current.to_i)
          expect(response).to be_successful
        end
      end

      it "sends the correct email" do
        mailer_double = double
        allow(mailer_double).to receive(:deliver_later)
        expect(CustomerLowPriorityMailer).to receive(:subscription_cancelled_by_seller).and_return(mailer_double)
        post :unsubscribe_by_seller, params: { id: @subscription.external_id }
        expect(response).to be_successful
      end
    end
  end

  context "within consumer area" do
    describe "POST unsubscribe_by_user" do
      before do
        cookies.encrypted[@subscription.cookie_key] = @subscription.external_id
      end

      it "unsubscribes the user" do
        travel_to(Time.current) do
          expect { post :unsubscribe_by_user, params: { id: @subscription.external_id } }
            .to change { @subscription.reload.user_requested_cancellation_at.try(:utc).try(:to_i) }.from(nil).to(Time.current.to_i)
        end
      end

      it "sends the correct email" do
        mail_double = double
        allow(mail_double).to receive(:deliver_later)
        expect(CustomerLowPriorityMailer).to receive(:subscription_cancelled).and_return(mail_double)
        post :unsubscribe_by_user, params: { id: @subscription.external_id }
      end

      it "does not send the incorrect email" do
        expect(CustomerLowPriorityMailer).to_not receive(:subscription_cancelled_by_seller)
        post :unsubscribe_by_user, params: { id: @subscription.external_id }
      end

      it "redirects to manage page with success notice" do
        post :unsubscribe_by_user, params: { id: @subscription.external_id }
        expect(response).to redirect_to(manage_subscription_path(@subscription.external_id))
        expect(flash[:notice]).to eq("Your membership has been cancelled.")
      end

      it "is not allowed for installment plans" do
        product = create(:product, :with_installment_plan, user: seller, price_cents: 30_00)
        purchase_with_installment_plan = create(:installment_plan_purchase, link: product, purchaser: subscriber)
        subscription = purchase_with_installment_plan.subscription
        cookies.encrypted[subscription.cookie_key] = subscription.external_id

        post :unsubscribe_by_user, params: { id: subscription.external_id }

        expect(response).to redirect_to(manage_subscription_path(subscription.external_id))
        expect(flash[:alert]).to include("Installment plans cannot be cancelled by the customer")
        expect(subscription.reload.cancelled_at).to be_nil
        expect(subscription.user_requested_cancellation_at).to be_nil
      end

      context "when the encrypted cookie is not present" do
        before do
          cookies.encrypted[@subscription.cookie_key] = nil
        end

        it "redirects to magic link page" do
          expect do
            post :unsubscribe_by_user, params: { id: @subscription.external_id }
          end.to_not change { @subscription.reload.user_requested_cancellation_at }

          expect(response).to redirect_to(new_subscription_magic_link_path(@subscription.external_id))
        end
      end
    end

    describe "POST accept_cancellation_offer" do
      let(:product) { create(:membership_product_with_preset_tiered_pricing, user: seller, recurrence_price_values: [{ "monthly": { enabled: true, price_cents: 10_00 } }, { "monthly": { enabled: true, price_cents: 20_00 } }]) }
      let(:card) { create(:indian_stripe_credit_card, card_country: Compliance::Countries::USA.alpha2) }
      let(:membership) { create(:subscription, link: product, credit_card: card) }

      before do
        create(:membership_purchase, subscription: membership, link: product, tier: product.tiers.first, price_cents: 10_00, displayed_price_cents: 10_00, credit_card: card)
        create(:percentage_cancellation_discount_offer_code, user: seller, products: [product], amount_percentage: 25)
        Feature.activate_user(Subscription::CancellationOffer::FEATURE, seller)
        cookies.encrypted[membership.cookie_key] = membership.external_id
      end

      def next_price = Subscription.find(membership.id).next_charge_price_cents
      def accept(price_cents: 7_50, payments: 3) = post(:accept_cancellation_offer, params: { id: membership.external_id, price_cents:, payments:, plan_revision: Subscription::CancellationOffer.new(membership).plan_revision })

      it "lowers the price of the next payment" do
        expect { accept }.to change { next_price }.from(10_00).to(7_50)

        expect(response).to redirect_to(manage_subscription_path(membership.external_id))
        expect(flash[:alert]).to be_nil
      end

      it "says why when the offer can't be taken" do
        expect { accept(price_cents: 5_00) }.not_to change { next_price }

        expect(response).to redirect_to(manage_subscription_path(membership.external_id))
        expect(flash[:alert]).to eq("This offer just changed. Check it and try again.")
      end

      it "is only for the member" do
        cookies.encrypted[membership.cookie_key] = nil

        expect { accept }.not_to change { next_price }

        expect(response).to redirect_to(new_subscription_magic_link_path(membership.external_id))
      end
    end

    describe "GET manage" do
      context "when subscription has ended" do
        it "returns 404" do
          expect { get :manage, params: { id: @subscription.external_id } }.not_to raise_error

          @subscription.end_subscription!

          expect { get :manage, params: { id: @subscription.external_id } }.to raise_error(ActionController::RoutingError)
        end
      end

      context "when installment plan is completed" do
        it "returns 404" do
          purchase = create(:installment_plan_purchase)
          subscription = purchase.subscription
          product = subscription.link

          subscription.update_columns(charge_occurrence_count: product.installment_plan.number_of_installments)

          (product.installment_plan.number_of_installments - 1).times do
            create(:purchase, link: product, subscription: subscription, purchaser: subscription.user)
          end

          cookies.encrypted[subscription.cookie_key] = subscription.external_id

          expect { get :manage, params: { id: subscription.external_id } }.to raise_error(ActionController::RoutingError)
        end
      end

      context "when encrypted cookie is present" do
        it "renders the manage page" do
          cookies.encrypted[@subscription.cookie_key] = @subscription.external_id
          get :manage, params: { id: @subscription.external_id }

          expect(response).to be_successful
        end
      end

      context "when the user is signed in" do
        it "renders the manage page" do
          sign_in subscriber
          get :manage, params: { id: @subscription.external_id }

          expect(response).to be_successful
        end
      end

      context "when the membership was transferred to another account" do
        let(:new_owner) { create(:user) }

        before do
          cookies.encrypted[@subscription.cookie_key] = @subscription.external_id
          @purchase.update!(purchaser: subscriber, email: subscriber.email)
          Purchase::TransferOwnershipService.new(from: subscriber, to: new_owner).perform(subscriber.purchases)
          @subscription.reload
        end

        it "ignores the cookie in the previous owner's browser" do
          get :manage, params: { id: @subscription.external_id }

          expect(response).to redirect_to(new_subscription_magic_link_path(@subscription.external_id))
        end

        it "renders the manage page for the new owner" do
          sign_in new_owner
          get :manage, params: { id: @subscription.external_id }

          expect(response).to be_successful
        end
      end

      context "when subscription is a gift" do
        let(:gifter) { create(:user) }
        let(:giftee) { create(:user) }
        let(:product) { create(:membership_product, user: seller) }
        let!(:gifted_subscription) { create(:subscription, link: product, user: giftee) }
        let!(:gifter_purchase) { create(:purchase, :gift_sender, link: product, purchaser: gifter, is_original_subscription_purchase: true, subscription: gifted_subscription) }
        let!(:giftee_purchase) { create(:purchase, :gift_receiver, link: product, purchaser: giftee, subscription: gifted_subscription) }
        let!(:gift) { create(:gift, gifter_purchase:, giftee_purchase:, link: product) }

        it "allows gifter to access manage page" do
          sign_in gifter
          get :manage, params: { id: gifted_subscription.external_id }

          expect(response).to be_successful
        end

        it "allows giftee to access manage page" do
          sign_in giftee
          get :manage, params: { id: gifted_subscription.external_id }

          expect(response).to be_successful
        end
      end

      context "when the token param is same as subscription's token" do
        it "renders the manage page" do
          @subscription.update!(token: "valid_token", token_expires_at: 1.day.from_now)
          get :manage, params: { id: @subscription.external_id, token: "valid_token" }

          expect(response).to be_successful
        end
      end

      context "when the token is provided but doesn't match with subscription's token" do
        it "redirects to the magic link page" do
          get :manage, params: { id: @subscription.external_id, token: "not_valid_token" }

          expect(response).to redirect_to(new_subscription_magic_link_path(@subscription.external_id, invalid: true))
        end
      end

      context "when CheckoutPresenter#subscription_manager_props returns nil" do
        it "returns 404 instead of raising NoMethodError on the inertia render" do
          cookies.encrypted[@subscription.cookie_key] = @subscription.external_id
          allow_any_instance_of(CheckoutPresenter).to receive(:subscription_manager_props).and_return(nil)

          expect { get :manage, params: { id: @subscription.external_id } }.to raise_error(ActionController::RoutingError)
        end
      end

      context "when the token is provided but it has expired" do
        it "redirects to the magic link page" do
          @subscription.update!(token: "valid_token", token_expires_at: 1.day.ago)
          get :manage, params: { id: @subscription.external_id, token: "valid_token" }

          expect(response).to redirect_to(new_subscription_magic_link_path(@subscription.external_id, invalid: true))
        end
      end

      context "when it renders manage page successfully" do
        it "sets subscription cookie" do
          @subscription.update!(token: "valid_token", token_expires_at: 1.day.from_now)

          get :manage, params: { id: @subscription.external_id, token: "valid_token" }
          expect(response.cookies[@subscription.cookie_key]).to_not be_nil
        end
      end

      it "sets X-Robots-Tag response header to avoid search engines indexing the page" do
        get :manage, params: { id: @subscription.external_id }

        expect(response.headers["X-Robots-Tag"]).to eq "noindex"
      end
    end
  end
end
