# frozen_string_literal: true

require "spec_helper"

describe RequestAffiliateCrossSellService do
  let(:seller) { create(:user, name: "Offering seller") }
  let(:owner) { create(:user, name: "Owner") }
  let(:product) { create(:product, user: owner, name: "Poster pack") }

  before { Feature.activate_user(:affiliate_cross_sells, seller) }

  def service(url: product.long_url, commission_percentage: 30)
    described_class.new(seller:, url:, commission_percentage:)
  end

  describe "#product" do
    it "is another seller's published product" do
      expect(service.product).to eq(product)
      expect(service.error).to be_nil
    end

    it "is nil, with the reason, when the product can't be offered" do
      own = create(:product, user: seller)
      call = create(:call_product, user: create(:user, :eligible_for_service_products))
      Feature.activate_user(:add_on_only_products, owner)
      add_on = create(:product, user: owner, add_on_only: true)
      not_found = "We couldn't find a product at this URL. Paste the link to its Gumroad product page."
      {
        "https://example.org" => not_found,
        create(:product, user: owner, purchase_disabled_at: Time.current).long_url => not_found,
        create(:product, user: owner, archived: true).long_url => not_found,
        create(:product, user: owner, banned_at: Time.current).long_url => not_found,
        create(:product, user: create(:user, user_risk_state: "suspended_for_fraud")).long_url => not_found,
        own.long_url => "This is your own product. Choose it from the list instead.",
        call.long_url => "Calls cannot be offered as upsells.",
        add_on.long_url => "You can't offer this product because it isn't sold on its own. Paste the link to another product.",
      }.each do |url, error|
        request = service(url:)
        expect(request.product).to be_nil
        expect(request.error).to eq(error)
      end
    end

    it "is nil for the product's collaborator, who can't earn a second commission on it" do
      collaborator = create(:collaborator, seller: owner, affiliate_user: seller, products: [product])
      request = service.tap(&:product)
      expect(request.product).to be_nil
      expect(request.error).to eq("You can't offer this product because you already earn a share of it as a collaborator.")

      collaborator.update!(affiliate_user: create(:user))
      seller.reload
      expect(service.product).to eq(product)
    end

    it "is nil when the owner or the seller uses a Brazilian Stripe account, which affiliates don't support" do
      create(:merchant_account_stripe_connect, user: owner, country: "BR")
      owner.update!(check_merchant_account_is_linked: true)
      request = service.tap(&:product)
      expect(request.product).to be_nil
      expect(request.error).to eq("This seller can't have affiliates. Paste the link to another seller's product.")

      create(:merchant_account_stripe_connect, user: seller, country: "BR")
      seller.update!(check_merchant_account_is_linked: true)
      request = service(url: create(:product).long_url).tap(&:product)
      expect(request.product).to be_nil
      expect(request.error).to eq("You can't offer other sellers' products because you're using a Brazilian Stripe account. Choose one of your own products instead.")
    end

    it "is nil when the feature is off" do
      Feature.deactivate_user(:affiliate_cross_sells, seller)

      expect(service.product).to be_nil
    end

    it "is nil until the seller confirms the email address the owner will see" do
      seller.update_column(:confirmed_at, nil)

      request = service.tap(&:product)
      expect(request.product).to be_nil
      expect(request.error).to eq("You have to confirm your email address before you can do that.")
    end

    it "is nil when the owner turned affiliate requests off, until they add the seller themselves" do
      create(:self_service_affiliate_product, enabled: true, seller: owner, product:, affiliate_basis_points: 1500)
      owner.update!(disable_affiliate_requests: true)

      request = service.tap(&:product)
      expect(request.product).to be_nil
      expect(request.error).to eq("Owner doesn't accept affiliate requests. Paste the link to another seller's product.")

      create(:direct_affiliate, seller: owner, affiliate_user: seller, products: [product])
      expect(service.product).to eq(product)
    end

    it "is nil after the owner declined, until they add the seller themselves" do
      create(:affiliate_request, seller: owner, requester: seller, email: seller.email, product:, affiliate_basis_points: 3000).ignore!

      expect(service.product).to be_nil
      request = service.tap(&:product)
      expect(request.error).to eq("Owner declined your request for this product. Paste the link to another product.")

      create(:direct_affiliate, seller: owner, affiliate_user: seller, products: [product])
      expect(service.product).to eq(product)
    end
  end

  describe "#terms" do
    it "lets the seller propose a rate unless the owner publishes one" do
      expect(service.terms).to eq(status: "available", commission_percentage: nil)

      create(:self_service_affiliate_product, enabled: true, seller: owner, product:, affiliate_basis_points: 1500)
      expect(service.terms).to eq(status: "available", commission_percentage: 15)
    end

    it "shows an open request and an existing affiliation" do
      service.request!
      expect(service.terms).to eq(status: "pending", commission_percentage: 30)

      AffiliateRequest.last.approve!
      expect(service.terms).to eq(status: "affiliated", commission_percentage: 30)
    end
  end

  describe "#request!" do
    it "asks the owner for that product at the proposed rate" do
      expect { service.request! }.to change { owner.affiliate_requests.count }.by(1)

      expect(owner.affiliate_requests.last).to have_attributes(
        requester: seller,
        product:,
        affiliate_basis_points: 3000,
        state: "created",
        email: seller.email,
        name: "Offering seller",
        promotion_text: "Wants to offer Poster pack as an upsell. If you approve, they become an affiliate for this product. They earn 30% when someone buys it at their checkout or through their affiliate link."
      )
    end

    it "requires confirmation when the owner publishes a different rate after the seller proposes one" do
      expect(service.terms[:commission_percentage]).to be_nil
      create(:self_service_affiliate_product, enabled: true, seller: owner, product:, affiliate_basis_points: 1500)

      request = service(commission_percentage: 75)
      expect { request.request! }.not_to change(AffiliateRequest, :count)
      expect(request.error).to eq("The commission changed. Review it before saving.")

      service(commission_percentage: 15).request!
      expect(AffiliateRequest.last.affiliate_basis_points).to eq(1500)
    end

    it "rejects a rate that is not a whole percentage from 1 to 75" do
      [nil, "", 0, 76, -5, "12.5", "abc"].each do |commission_percentage|
        request = service(commission_percentage:)
        expect { request.request! }.not_to change(AffiliateRequest, :count)
        expect(request.error).to eq("Enter a commission between 1% and 75%.")
      end
    end

    it "reuses an open request and needs none from an affiliate" do
      service.request!
      request = service(commission_percentage: 50)
      expect { request.request! }.not_to change(AffiliateRequest, :count)
      expect(request.error).to eq("The commission changed. Review it before saving.")
      expect(service.tap(&:request!).error).to be_nil

      AffiliateRequest.last.approve!
      expect { service.request! }.not_to change(AffiliateRequest, :count)
    end

    it "asks a product's new owner, whatever the former owner answered" do
      service.request!
      product.update_column(:user_id, create(:user).id)
      expect { service.request! }.to change { product.reload.user.affiliate_requests.count }.by(1)

      AffiliateRequest.last.ignore!
      expect(service.product).to be_nil

      product.update_column(:user_id, create(:user).id)
      expect { service.request! }.to change { product.reload.user.affiliate_requests.count }.by(1)
    end

    it "locks the seller before any other read, so it sees what a concurrent save committed" do
      request = service
      reads = []
      subscriber = ->(*, payload) { reads << payload[:sql] if payload[:sql].start_with?("SELECT") }
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { request.request! }

      expect(reads.first).to match(/FROM `users`.*FOR UPDATE/)
    end

    it "stops at the daily limit" do
      stub_const("#{described_class}::DAILY_REQUEST_LIMIT", 1)
      service(url: create(:product).long_url).request!

      request = service
      expect { request.request! }.not_to change(AffiliateRequest, :count)
      expect(request.error).to eq("You can send up to 1 affiliate requests a day. Please try again tomorrow.")

      travel_to(25.hours.from_now) { expect { service.request! }.to change(AffiliateRequest, :count).by(1) }
    end
  end

  describe "#approve_automatically" do
    before { Feature.activate_user(:auto_approve_affiliates, owner) }

    it "requires confirmation when the owner changes the rate between lookup and save" do
      offer = create(:self_service_affiliate_product, enabled: true, seller: owner, product:, affiliate_basis_points: 3000)
      shown = service.terms[:commission_percentage]
      expect(shown).to eq(30)
      offer.update!(affiliate_basis_points: 100)

      request = service(commission_percentage: shown)
      expect do
        request.request!
        request.approve_automatically
      end.to not_change(AffiliateRequest, :count).and not_change(DirectAffiliate, :count)
      expect(request.error).to eq("The commission changed. Review it before saving.")

      service(commission_percentage: 1).tap(&:request!).approve_automatically
      expect(service.terms).to eq(status: "affiliated", commission_percentage: 1)
    end

    it "keeps the full published commission when the seller confirms a fractional rate" do
      create(:self_service_affiliate_product, enabled: true, seller: owner, product:, affiliate_basis_points: 1250)
      shown = service.terms[:commission_percentage]
      expect(shown).to eq(12.5)
      request = service(commission_percentage: shown)
      request.request!
      expect(owner.affiliate_requests.sole).to have_attributes(affiliate_basis_points: 1250, affiliate_percentage: 12.5, promotion_text: a_string_including("12.5%"))

      request.approve_automatically
      expect(service.terms).to eq(status: "affiliated", commission_percentage: 12.5)
    end

    it "approves at the owner's published rate" do
      create(:self_service_affiliate_product, enabled: true, seller: owner, product:, affiliate_basis_points: 1500)

      service(commission_percentage: 15).tap(&:request!).approve_automatically
      expect(AffiliateRequest.last).to be_approved
      expect(seller.products_to_cross_sell_as_affiliate).to eq([product])
    end

    it "waits for the owner if they change the rate after the request but before automatic approval" do
      offer = create(:self_service_affiliate_product, enabled: true, seller: owner, product:, affiliate_basis_points: 3000)
      request = service.tap(&:request!)
      offer.update!(affiliate_basis_points: 100)

      request.approve_automatically

      expect(owner.affiliate_requests.sole).to be_created
      expect(owner.direct_affiliates).to be_empty
    end

    it "leaves the owner to answer a seller whose affiliation they ended or narrowed" do
      create(:self_service_affiliate_product, enabled: true, seller: owner, product:, affiliate_basis_points: 1500)
      service(commission_percentage: 15).tap(&:request!).approve_automatically
      affiliate = owner.direct_affiliates.sole

      affiliate.product_affiliates.destroy_all
      service(commission_percentage: 15).tap(&:request!).approve_automatically
      expect(AffiliateRequest.last).to be_created

      AffiliateRequest.last.destroy!
      affiliate.mark_deleted!
      service(commission_percentage: 15).tap(&:request!).approve_automatically
      expect(AffiliateRequest.last).to be_created
      expect(seller.products_to_cross_sell_as_affiliate).to be_empty
    end

    it "leaves a rate the seller proposed for the owner to answer" do
      request = service.tap(&:request!)
      request.approve_automatically
      expect(AffiliateRequest.last).to be_created

      # The owner publishes a rate just after the seller sent theirs.
      create(:self_service_affiliate_product, enabled: true, seller: owner, product:, affiliate_basis_points: 1500)
      request.approve_automatically
      expect(AffiliateRequest.last).to be_created
      expect(owner.direct_affiliates).to be_empty
    end
  end
end
