# frozen_string_literal: true

require "spec_helper"

describe Api::Mobile::InstallmentsController do
  let(:seller) { create(:user) }
  let(:reader) { create(:user) }
  let(:product) { create(:subscription_product, user: seller) }
  let(:post) { create(:installment, link: product, published_at: Time.current) }
  let(:audience_post) { create(:audience_post, seller:, published_at: Time.current) }
  let(:params) { { id: post.external_id, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN, access_token: access_token_for(reader) } }

  def access_token_for(user)
    create("doorkeeper/access_token", application: create(:oauth_application), resource_owner_id: user.id, scopes: "mobile_api").token
  end

  def expect_no_related_object
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq({
      success: false,
      message: "Could not find related object to the installment."
    }.as_json)
  end

  it "requires a signed-in account" do
    purchase = create(:purchase, link: post.link, purchaser: reader)

    expect do
      get :show, params: params.except(:access_token).merge(purchase_id: purchase.external_id)
    end.not_to change(UrlRedirect, :count)

    expect(response).to have_http_status(:unauthorized)
  end

  it "returns an error response for a unknown installment" do
    get :show, params: params.merge(id: "xxx")

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq({
      success: false,
      message: "Could not find installment"
    }.as_json)
  end

  it "returns error if none of purchase, subscription, or followers is provided" do
    get :show, params: params

    expect_no_related_object
  end

  it "returns error if the given purchase does not exist" do
    get :show, params: params.merge(purchase_id: "xxx")

    expect_no_related_object
  end

  describe "with a purchase" do
    let(:product) { create(:product, user: seller) }
    let(:purchase) { create(:purchase, link: product, purchaser: reader) }

    it "returns the post to the buyer" do
      get :show, params: params.merge(purchase_id: purchase.external_id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({ success: true, installment: post.installment_mobile_json_data(purchase:) }.as_json)
    end

    it "creates no content link for another account's purchase" do
      purchase.update!(purchaser: create(:user))
      get_params = params.merge(purchase_id: purchase.external_id)

      expect { get :show, params: get_params }.not_to change(UrlRedirect, :count)

      expect_no_related_object
    end

    it "creates no content link when the post is from another seller" do
      get_params = params.merge(id: create(:audience_post, published_at: Time.current).external_id, purchase_id: purchase.external_id)

      expect { get :show, params: get_params }.not_to change(UrlRedirect, :count)

      expect_no_related_object
    end

    it "refuses a post for a product the buyer does not have, unless it was emailed to them" do
      other_post = create(:installment, link: create(:product, user: seller), published_at: Time.current)

      get :show, params: params.merge(id: other_post.external_id, purchase_id: purchase.external_id)
      expect_no_related_object

      create(:creator_contacting_customers_email_info_delivered, installment: other_post, purchase:)
      get :show, params: params.merge(id: other_post.external_id, purchase_id: purchase.external_id)
      expect(response).to have_http_status(:ok)
    end

    it "waits for the workflow email before returning a scheduled message" do
      message = create(:workflow_installment, link: product, seller:, published_at: 1.day.ago)
      get_params = params.merge(id: message.external_id, purchase_id: purchase.external_id)
      expect { get :show, params: get_params }.not_to change(UrlRedirect, :count)
      expect_no_related_object

      create(:creator_contacting_customers_email_info_sent, installment: message, purchase:)
      get :show, params: get_params
      expect(response).to have_http_status(:ok)
    end

    it "requires a purchase that grants access to the product" do
      failed = create(:failed_purchase, link: product, purchaser: reader)
      get_params = params.merge(purchase_id: failed.external_id)
      expect { get :show, params: get_params }.not_to change(UrlRedirect, :count)
      expect_no_related_object
    end

    it "does not use a purchase as proof of a follow or an affiliation" do
      %i[follower_post affiliate_post].each do |type|
        other_post = create(type, :published, seller:)
        get :show, params: params.merge(id: other_post.external_id, purchase_id: purchase.external_id)
        expect_no_related_object
      end
    end

    it "uses a seller post sent to another purchase at the same address" do
      seller_post = create(:seller_post, :published, seller:, opened_post_id: post.external_id)
      other_purchase = create(:purchase, link: create(:product, user: seller), email: purchase.email)
      create(:creator_contacting_customers_email_info_sent, installment: seller_post, purchase: other_purchase)

      expect(purchase.product_installments).to include(seller_post)
      get_params = params.merge(id: seller_post.external_id, purchase_id: purchase.external_id)
      get :show, params: get_params
      expect(response).to have_http_status(:ok)

      seller_post.update!(created_before: 1.week.ago)
      get :show, params: get_params
      expect(response).to have_http_status(:ok)
    end

    it "uses the actual email when the seller targeted readers of another post" do
      post.update!(opened_post_id: create(:published_installment, link: product).external_id)
      get_params = params.merge(purchase_id: purchase.external_id)
      get :show, params: get_params
      expect_no_related_object

      create(:creator_contacting_customers_email_info_delivered, installment: post, purchase:)
      get :show, params: get_params
      expect(response).to have_http_status(:ok)
    end

    it "requires a previous email when the product post excludes the buyer" do
      post.update!(created_before: 1.day.ago)
      get_params = params.merge(purchase_id: purchase.external_id)

      expect { get :show, params: get_params }.not_to change(UrlRedirect, :count)
      expect_no_related_object

      create(:creator_contacting_customers_email_info_sent, installment: post, purchase:)
      get :show, params: get_params
      expect(response).to have_http_status(:ok)
    end
  end

  describe "with a subscription" do
    let(:subscription) { create(:subscription, link: product, user: reader) }

    before { create(:purchase, is_original_subscription_purchase: true, link: product, subscription:, purchaser: reader) }

    it "returns the post to the member" do
      get :show, params: params.merge(subscription_id: subscription.external_id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({ success: true, installment: post.installment_mobile_json_data(subscription:) }.as_json)
    end

    it "keeps post access after a paid renewal when the seller refunds the signup" do
      signup = subscription.original_purchase
      signup.update!(stripe_refunded: true)
      get :show, params: params.merge(subscription_id: subscription.external_id)
      expect_no_related_object

      renewal = create(:purchase, link: product, subscription:, purchaser: reader, is_original_subscription_purchase: false)
      get :show, params: params.merge(subscription_id: subscription.external_id)
      expect(response).to have_http_status(:ok)
      get :show, params: params.merge(purchase_id: signup.external_id)
      expect(response).to have_http_status(:ok)

      renewal.update!(is_access_revoked: true)
      get :show, params: params.merge(subscription_id: subscription.external_id)
      expect_no_related_object
    end

    it "allows only the sent cancellation post when the membership blocks access after cancellation" do
      product.update!(block_access_after_membership_cancellation: true)
      subscription.update!(cancelled_at: 1.hour.ago, deactivated_at: 1.hour.ago)
      purchase = subscription.original_purchase
      workflow = create(:workflow, seller:, link: product, workflow_trigger: Workflow::MEMBER_CANCELLATION_WORKFLOW_TRIGGER)
      cancellation = create(:published_installment, link: product, workflow:)
      get_params = params.merge(subscription_id: subscription.external_id)

      create(:creator_contacting_customers_email_info_sent, installment: post, purchase:)
      get :show, params: get_params
      expect_no_related_object
      get :show, params: get_params.merge(id: cancellation.external_id)
      expect_no_related_object

      create(:creator_contacting_customers_email_info_sent, installment: cancellation, purchase:)
      get :show, params: get_params.merge(id: cancellation.external_id)
      expect(response).to have_http_status(:ok)
    end

    describe "a post sent to a renewal" do
      let(:signup) { subscription.original_purchase }
      let!(:renewal) { create(:purchase, link: product, subscription:, purchaser: reader, is_original_subscription_purchase: false) }

      before do
        post.update!(created_before: 1.day.ago)
        create(:creator_contacting_customers_email_info_sent, installment: post, purchase: renewal)
      end

      it "opens from the membership, the signup and the renewal" do
        [{ subscription_id: subscription.external_id }, { purchase_id: signup.external_id }, { purchase_id: renewal.external_id }].each do |context|
          get :show, params: params.merge(context)
          expect(response).to have_http_status(:ok)
        end
        expect(UrlRedirect.where(installment: post, purchase: renewal).count).to eq(1)
      end

      it "opens from another paid renewal and after the signup is refunded" do
        later_renewal = create(:purchase, link: product, subscription:, purchaser: reader, is_original_subscription_purchase: false)
        signup.update!(stripe_refunded: true)

        subscription_params = { subscription_id: subscription.external_id }
        [subscription_params, { purchase_id: later_renewal.external_id }].each do |context|
          get :show, params: params.merge(context)
          expect(response).to have_http_status(:ok)
        end

        [renewal, later_renewal].each { _1.update!(stripe_refunded: true) }
        [subscription_params, { purchase_id: renewal.external_id }].each do |context|
          get :show, params: params.merge(context)
          expect_no_related_object
        end
      end

      it "refuses a refunded, disputed or revoked renewal" do
        [{ stripe_refunded: true }, { stripe_refunded: false, chargeback_date: Time.current }, { chargeback_date: nil, is_access_revoked: true }].each do |attributes|
          renewal.update!(attributes)
          [{ subscription_id: subscription.external_id }, { purchase_id: renewal.external_id }].each do |context|
            get :show, params: params.merge(context)
            expect_no_related_object
          end
        end
      end

      it "refuses another account" do
        get :show, params: params.merge(purchase_id: renewal.external_id, access_token: access_token_for(create(:user)))
        expect_no_related_object
      end

      it "refuses the previous owner after a transfer, also for a renewal that stayed with them" do
        new_owner = create(:user)
        subscription.update!(user: new_owner)
        signup.update!(purchaser: new_owner, email: new_owner.email)

        [{ purchase_id: renewal.external_id }, { purchase_id: signup.external_id }, { subscription_id: subscription.external_id }].each do |context|
          get :show, params: params.merge(context)
          expect_no_related_object
        end
        get :show, params: params.merge(subscription_id: subscription.external_id, access_token: access_token_for(new_owner))
        expect_no_related_object

        renewal.update!(purchaser: new_owner, email: new_owner.email)
        get :show, params: params.merge(purchase_id: renewal.external_id, access_token: access_token_for(new_owner))
        expect(response).to have_http_status(:ok)
      end

      it "stays closed after cancellation when the membership blocks access" do
        product.update!(block_access_after_membership_cancellation: true)
        subscription.update!(cancelled_at: 1.hour.ago, deactivated_at: 1.hour.ago)

        get :show, params: params.merge(purchase_id: renewal.external_id)
        expect_no_related_object
      end
    end

    it "opens a sent cancellation post after a signup refund only while a renewal is paid" do
      product.update!(block_access_after_membership_cancellation: true)
      subscription.update!(cancelled_at: 1.hour.ago, deactivated_at: 1.hour.ago)
      signup = subscription.original_purchase
      workflow = create(:workflow, seller:, link: product, workflow_trigger: Workflow::MEMBER_CANCELLATION_WORKFLOW_TRIGGER)
      cancellation = create(:published_installment, link: product, workflow:)
      get_params = params.merge(id: cancellation.external_id, subscription_id: subscription.external_id)
      renewal = create(:purchase, link: product, subscription:, purchaser: reader, is_original_subscription_purchase: false)
      signup.update!(stripe_refunded: true)

      get :show, params: get_params
      expect_no_related_object

      create(:creator_contacting_customers_email_info_sent, installment: cancellation, purchase: signup)
      get :show, params: get_params
      expect(response).to have_http_status(:ok)

      renewal.update!(stripe_refunded: true)
      get :show, params: get_params
      expect_no_related_object
    end

    it "does not count an unsent email for a member outside the audience" do
      post.update!(created_before: 1.day.ago)
      create(:creator_contacting_customers_email_info, installment: post, purchase: subscription.original_purchase)

      get :show, params: params.merge(subscription_id: subscription.external_id)
      expect_no_related_object
    end

    it "refuses another account" do
      get :show, params: params.merge(subscription_id: subscription.external_id, access_token: access_token_for(create(:user)))

      expect_no_related_object
    end
  end

  describe "with a gifted subscription" do
    let(:sender) { create(:user) }
    let(:subscription) { create(:subscription, link: product, user: reader) }
    let(:gift) { create(:gift, link: product, gifter_email: sender.email, giftee_email: reader.email) }
    let!(:payment) do
      create(:purchase, :gift_sender, link: product, subscription:, is_original_subscription_purchase: true,
                                      purchaser: sender, email: sender.email, gift_given: gift)
    end
    let!(:receipt) { create(:purchase, :gift_receiver, link: product, subscription:, purchaser: reader, email: reader.email, gift_received: gift) }

    it "keeps the sender's payment out of the library" do
      get :show, params: params.merge(purchase_id: payment.external_id, access_token: access_token_for(sender))
      expect_no_related_object
    end

    it "keeps post access with the recipient when the sender takes over billing" do
      Gift::ConvertToNonGiftService.new(gift: gift.reload, gifter_signed_off: true, giftee_signed_off: true).process!
      expect(subscription.reload.user).to eq(sender)

      get :show, params: params.merge(subscription_id: subscription.external_id)
      expect(response).to have_http_status(:ok)
      get :show, params: params.merge(subscription_id: subscription.external_id, access_token: access_token_for(sender))
      expect_no_related_object
      get :show, params: params.merge(purchase_id: payment.external_id, access_token: access_token_for(sender))
      expect_no_related_object
    end

    it "opens a post sent to a renewal only for the person who owns the content and paid for it" do
      post.update!(created_before: 1.day.ago)
      recipient_renewal = create(:purchase, link: product, subscription:, purchaser: reader, is_original_subscription_purchase: false)
      sender_renewal = create(:purchase, link: product, subscription:, purchaser: sender, email: sender.email, is_original_subscription_purchase: false)

      create(:creator_contacting_customers_email_info_sent, installment: post, purchase: sender_renewal)
      get :show, params: params.merge(purchase_id: sender_renewal.external_id, access_token: access_token_for(sender))
      expect_no_related_object
      get :show, params: params.merge(subscription_id: subscription.external_id)
      expect_no_related_object

      create(:creator_contacting_customers_email_info_sent, installment: post, purchase: recipient_renewal)
      get :show, params: params.merge(purchase_id: recipient_renewal.external_id)
      expect(response).to have_http_status(:ok)
      get :show, params: params.merge(purchase_id: sender_renewal.external_id, access_token: access_token_for(sender))
      expect_no_related_object
    end

    it "uses the recipient's delivery time in the post and both lists", :aggregate_failures do
      post.update!(published_at: 1.day.ago)
      sent_at = 2.hours.ago.change(usec: 0)
      create(:creator_contacting_customers_email_info_sent, installment: post, purchase: payment, sent_at: 3.hours.ago)
      create(:creator_contacting_customers_email_info_sent, installment: post, purchase: receipt, sent_at:)

      get :show, params: params.merge(subscription_id: subscription.external_id)
      expect(response.parsed_body.dig("installment", "published_at")).to eq(sent_at.as_json)
      get :show, params: params.merge(purchase_id: receipt.external_id)
      expect(response.parsed_body.dig("installment", "published_at")).to eq(sent_at.as_json)

      expect(subscription.updates_mobile_json_data).to include(hash_including(external_id: post.external_id, published_at: sent_at))
      expect(receipt.update_json_data_for_mobile).to include(hash_including(external_id: post.external_id, published_at: sent_at))
    end

    it "uses only the recipient's email history for a filtered post" do
      post.update!(created_before: 1.day.ago)
      create(:creator_contacting_customers_email_info_sent, installment: post, purchase: payment)
      get :show, params: params.merge(subscription_id: subscription.external_id)
      expect_no_related_object
      get :show, params: params.merge(purchase_id: receipt.external_id)
      expect_no_related_object

      create(:creator_contacting_customers_email_info_sent, installment: post, purchase: receipt)
      get :show, params: params.merge(subscription_id: subscription.external_id)
      expect(response).to have_http_status(:ok)
    end
  end

  describe "with an imported customer" do
    let(:imported_customer) { create(:imported_customer, importing_user: seller, email: reader.email, link: product) }

    it "does not create a link for another product from the same seller" do
      other_post = create(:published_installment, link: create(:product, user: seller))
      get_params = params.merge(id: other_post.external_id, imported_customer_id: imported_customer.external_id)

      expect { get :show, params: get_params }.not_to change(UrlRedirect, :count)
      expect_no_related_object
    end

    it "applies the audience purchase cutoff to an import" do
      audience_post.update!(not_purchased_since: 1.week.ago)
      get_params = params.merge(id: audience_post.external_id, imported_customer_id: imported_customer.external_id)
      get :show, params: get_params
      expect_no_related_object

      imported_customer.update!(purchase_date: 1.month.ago)
      get :show, params: get_params
      expect(response).to have_http_status(:ok)
    end

    it "checks the original purchase date against the product post filters" do
      imported_customer.update!(purchase_date: 1.month.ago)
      post.update!(created_after: 1.week.ago)

      get :show, params: params.merge(imported_customer_id: imported_customer.external_id)
      expect_no_related_object
    end

    it "keeps a sent post available after the seller changes the filter for an imported customer" do
      imported_customer.update!(purchase_date: 1.month.ago)
      post.update!(created_after: 1.week.ago)
      get_params = params.merge(imported_customer_id: imported_customer.external_id)
      create(:sent_post_email, post:, email: create(:user).email)
      get :show, params: get_params
      expect_no_related_object

      create(:sent_post_email, post:, email: reader.email)
      get :show, params: get_params
      expect(response).to have_http_status(:ok)
    end

    it "honors the product selection on a seller post" do
      seller_post = create(:seller_post, :published, seller:, bought_products: [product.unique_permalink])
      get_params = params.merge(id: seller_post.external_id, imported_customer_id: imported_customer.external_id)
      get :show, params: get_params
      expect(response).to have_http_status(:ok)

      seller_post.update!(bought_products: [create(:product, user: seller).unique_permalink])
      get :show, params: get_params
      expect_no_related_object
    end

    it "excludes a product the seller left out of the audience" do
      seller_post = create(:seller_post, :published, seller:, not_bought_products: [product.unique_permalink])

      get :show, params: params.merge(id: seller_post.external_id, imported_customer_id: imported_customer.external_id)
      expect_no_related_object
    end

    it "does not treat an import as the recipient of a private email" do
      private_post = create(:seller_post, :published, seller:, single_recipient_email: true, single_recipient_purchase_id: create(:purchase, link: product).id)

      get :show, params: params.merge(id: private_post.external_id, imported_customer_id: imported_customer.external_id)
      expect_no_related_object
    end

    it "returns the post to the customer and refuses another account" do
      get :show, params: params.merge(imported_customer_id: imported_customer.external_id)
      expect(response).to have_http_status(:ok)

      get :show, params: params.merge(imported_customer_id: imported_customer.external_id, access_token: access_token_for(create(:user)))
      expect_no_related_object
    end
  end

  describe "with a follower" do
    let(:follower) { create(:active_follower, user: seller, email: reader.email) }

    it "requires an active follow" do
      follower.mark_deleted!
      get :show, params: params.merge(id: audience_post.external_id, follower_id: follower.external_id)
      expect_no_related_object
    end

    it "keeps a post available to the address that received it before an unfollow" do
      follower_post = create(:follower_post, :published, seller:)
      create(:sent_post_email, post: follower_post, email: follower.email)
      follower.mark_deleted!

      get :show, params: params.merge(id: follower_post.external_id, follower_id: follower.external_id)
      expect(response).to have_http_status(:ok)
    end

    it "checks product targeting for followers and dates for audience posts" do
      follower_post = create(:follower_post, :published, seller:, bought_products: [product.unique_permalink])
      get :show, params: params.merge(id: follower_post.external_id, follower_id: follower.external_id)
      expect_no_related_object

      audience_post.update!(created_before: 1.week.ago)
      get :show, params: params.merge(id: audience_post.external_id, follower_id: follower.external_id)
      expect_no_related_object
    end

    it "checks the audience of a follower post before creating a link" do
      follower_post = create(:follower_post, :published, seller:, created_before: 1.day.ago)
      get_params = params.merge(id: follower_post.external_id, follower_id: follower.external_id)
      expect { get :show, params: get_params }.not_to change(UrlRedirect, :count)
      expect_no_related_object

      follower_post.update!(created_before: nil)
      get :show, params: get_params
      expect(response).to have_http_status(:ok)
    end

    it "shares an audience link without reusing a customer or subscription link" do
      shared = audience_post.generate_url_redirect_for_follower
      customer = create(:imported_customer, importing_user: seller, link: product)
      audience_post.generate_url_redirect_for_imported_customer(customer)
      audience_post.generate_url_redirect_for_subscription(create(:subscription, link: product))

      get :show, params: params.merge(id: audience_post.external_id, follower_id: follower.external_id)
      expect(response.parsed_body.dig("installment", "url_redirect_external_id")).to eq(shared.external_id)
    end

    it "returns an audience post to the follower" do
      get :show, params: params.merge(id: audience_post.external_id, follower_id: follower.external_id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({ success: true, installment: audience_post.installment_mobile_json_data(follower:) }.as_json)
    end

    it "refuses a post that needs a purchase" do
      get :show, params: params.merge(follower_id: follower.external_id)

      expect_no_related_object
    end

    it "refuses another account" do
      get :show, params: params.merge(id: audience_post.external_id, follower_id: follower.external_id, access_token: access_token_for(create(:user)))

      expect_no_related_object
    end

    it "refuses another seller's post" do
      get :show, params: params.merge(id: create(:audience_post, published_at: Time.current).external_id, follower_id: follower.external_id)

      expect_no_related_object
    end
  end
end
