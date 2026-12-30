# frozen_string_literal: true

require "spec_helper"

describe Purchase::PingNotification, :vcr do
  describe "#payload_for_ping_notification" do
    it "reports the named collaborator's credit without the direct affiliate's credit" do
      create(:merchant_account, user: nil, currency: Currency::USD)
      seller = create(:user, bears_affiliate_fee: true)
      product = create(:product, user: seller, price_cents: 225_00)
      collaborator = create(:collaborator, seller:, products: [product], affiliate_basis_points: 5000)
      direct_affiliate = create(:direct_affiliate, seller:, products: [product], affiliate_basis_points: 1000)
      purchase = create(:purchase, link: product, affiliate: collaborator, direct_affiliate_id: direct_affiliate.id)
      purchase.increment_affiliates_balance!

      payload = purchase.reload.payload_for_ping_notification

      expect(payload[:affiliate]).to eq(collaborator.affiliate_user.form_email)
      expect(payload[:affiliate_credit_amount_cents]).to eq(8_633)
      expect(purchase.affiliate_credit_cents).to eq(10_883)
    end

    it "contains the correct resource_name" do
      purchase = create(:purchase, stripe_refunded: true)

      [ResourceSubscription::SALE_RESOURCE_NAME, ResourceSubscription::REFUNDED_RESOURCE_NAME].each do |resource_name|
        params = purchase.payload_for_ping_notification(resource_name:)
        expect(params[:resource_name]).to eq(resource_name)
      end
    end

    describe "checkout_id" do
      let(:seller) { create(:user) }
      let(:order) { create(:order) }
      let(:purchase) { create(:purchase, link: create(:product, user: seller)) }

      before { Feature.activate_user(:sale_checkout_id, seller) }

      def checkout_id_of(purchase, resource_name: ResourceSubscription::SALE_RESOURCE_NAME)
        purchase.reload.payload_for_ping_notification(resource_name:)[:checkout_id]
      end

      it "is shared by every sale of one checkout and stays the same on a refund" do
        other_purchase = create(:purchase, link: create(:product, user: seller))
        separate_purchase = create(:purchase, link: create(:product, user: seller))
        order.purchases << [purchase, other_purchase]
        create(:order).purchases << separate_purchase

        expect(checkout_id_of(purchase)).to eq(order.external_id)
        expect(checkout_id_of(other_purchase)).to eq(order.external_id)
        expect(checkout_id_of(purchase, resource_name: ResourceSubscription::REFUNDED_RESOURCE_NAME)).to eq(order.external_id)
        expect(checkout_id_of(separate_purchase)).not_to eq(order.external_id)
      end

      it "gives a giftee's sale the checkout of the gifter's purchase" do
        product = purchase.link
        gifter_purchase = create(:purchase, link: product, is_gift_sender_purchase: true)
        giftee_purchase = create(:purchase, link: product, is_gift_receiver_purchase: true, purchase_state: "gift_receiver_purchase_successful")
        create(:gift, link: product, gifter_purchase:, giftee_purchase:)
        order.purchases << gifter_purchase

        expect(checkout_id_of(giftee_purchase)).to eq(order.external_id)
      end

      it "gives a product inside a bundle the checkout of the bundle's purchase" do
        product_purchase = create(:purchase, link: create(:product, user: seller), is_bundle_product_purchase: true)
        BundleProductPurchase.create!(bundle_purchase: purchase, product_purchase:)
        order.purchases << purchase

        expect(checkout_id_of(product_purchase)).to eq(order.external_id)
      end

      it "is omitted for a sale without a checkout" do
        expect(purchase.payload_for_ping_notification(resource_name: "sale")).not_to have_key(:checkout_id)
      end

      it "is omitted without a resource_name, which is how license verification reads the payload" do
        order.purchases << purchase

        expect(purchase.reload.payload_for_ping_notification).not_to have_key(:checkout_id)
      end

      it "is omitted while the feature is off for the seller" do
        Feature.deactivate_user(:sale_checkout_id, seller)
        order.purchases << purchase

        expect(purchase.reload.payload_for_ping_notification(resource_name: "sale")).not_to have_key(:checkout_id)
      end

      it "keeps the value of a seller's own custom field with the same name" do
        order.purchases << purchase
        purchase.purchase_custom_fields << build(:purchase_custom_field, name: "checkout_id", value: "from the buyer")

        # PostToPingEndpointsWorker stringifies the keys before delivery, so one of the two values wins there.
        payload = purchase.reload.payload_for_ping_notification(resource_name: "sale").deep_stringify_keys
        expect(payload["checkout_id"]).to eq("from the buyer")
      end
    end

    it "contains the 'refunded' key if the input resource_name is 'refunded'" do
      purchase = create(:purchase, stripe_refunded: true)
      params = purchase.payload_for_ping_notification(resource_name: ResourceSubscription::REFUNDED_RESOURCE_NAME)

      expect(params[:refunded]).to be(true)
    end

    it "contains the 'disputed' key set to true if purchase is chargebacked, else false" do
      purchase = create(:purchase)
      params = purchase.payload_for_ping_notification(resource_name: ResourceSubscription::DISPUTE_RESOURCE_NAME)

      expect(params[:disputed]).to be(false)

      purchase.chargeback_date = Date.today
      purchase.save!
      params = purchase.reload.payload_for_ping_notification(resource_name: ResourceSubscription::DISPUTE_RESOURCE_NAME)

      expect(params[:disputed]).to be(true)
    end

    it "contains the 'dispute_won' key set to true if purchase is chargeback_reversed, else false" do
      purchase = create(:purchase, chargeback_date: Date.today)
      params = purchase.payload_for_ping_notification(resource_name: ResourceSubscription::DISPUTE_WON_RESOURCE_NAME)

      expect(params[:dispute_won]).to be(false)

      purchase.chargeback_reversed = true
      purchase.save!
      params = purchase.reload.payload_for_ping_notification(resource_name: ResourceSubscription::DISPUTE_WON_RESOURCE_NAME)

      expect(params[:dispute_won]).to be(true)
    end

    it "has the correct value for 'discover_fee_charged'" do
      purchase = create(:purchase, was_discover_fee_charged: true)
      params = purchase.reload.payload_for_ping_notification

      expect(params[:discover_fee_charged]).to be(true)
    end

    it "has the correct value for 'can_contact'" do
      purchase = create(:purchase, can_contact: nil)
      params = purchase.reload.payload_for_ping_notification

      expect(params[:can_contact]).to be(false)
    end

    it "has the correct value for 'referrer'" do
      referrer  = "https://myreferrer.com"
      purchase  = create(:purchase, referrer:)
      params    = purchase.reload.payload_for_ping_notification

      expect(params[:referrer]).to eq(referrer)
    end

    it "has the correct value for 'gumroad_fee'" do
      purchase = create(:purchase, price_cents: 500)
      params   = purchase.reload.payload_for_ping_notification

      expect(params[:gumroad_fee]).to be(145) # 500 * 0.129 + 50c + 30c
    end

    it "has the correct value for 'card'" do
      purchaser = create(:user, credit_card: create(:credit_card))
      purchase  = create(:purchase, price_cents: 500, purchaser:)
      params    = purchase.reload.payload_for_ping_notification

      expect(params[:card]).to eq({
                                    bin: nil,
                                    expiry_month: nil,
                                    expiry_year: nil,
                                    type: "visa",
                                    visual: "**** **** **** 4062"
                                  })
    end

    it "has the correct link information" do
      purchase = create(:purchase)
      product = purchase.link
      unique_permalink = product.unique_permalink
      custom_permalink = "GreatestProductEver"
      product.update!(custom_permalink:)

      payload = purchase.reload.payload_for_ping_notification

      expect(payload[:permalink]).to eq(custom_permalink)
      expect(payload[:product_permalink]).to eq(product.long_url)
      expect(payload[:short_product_id]).to eq(unique_permalink)
    end

    it "doesn't set the card expiry month and year fields" do
      purchase = create(:purchase, card_expiry_month: 11, card_expiry_year: 2022)
      payload = purchase.reload.payload_for_ping_notification

      expect(payload[:card][:expiry_month]).to be_nil
      expect(payload[:card][:expiry_year]).to be_nil
    end

    describe "custom fields" do
      let(:purchase) { create(:purchase) }

      context "when purchase has custom fields set" do
        before do
          purchase.purchase_custom_fields << build(:purchase_custom_field, name: "name", value: "Amy")
        end

        it "includes the purchase's custom fields" do
          params = purchase.payload_for_ping_notification(resource_name: ResourceSubscription::SALE_RESOURCE_NAME)

          expect(params[:custom_fields].keys).to eq ["name"]
          expect(params[:custom_fields]["name"]).to eq "Amy"
        end
      end

      context "when the purchase does not have custom fields set" do
        context "and is not a subscription purchase" do
          it "does not include the 'custom_fields' key" do
            params = purchase.payload_for_ping_notification(resource_name: ResourceSubscription::SALE_RESOURCE_NAME)

            expect(params.has_key?(:custom_fields)).to eq false
          end
        end

        context "and is a subscription purchase" do
          let(:sub) { create(:subscription) }
          let(:original_purchase) { create(:membership_purchase, subscription: sub) }
          let(:purchase) { create(:membership_purchase, subscription: sub, is_original_subscription_purchase: false) }

          it "includes the subscription's 'custom_fields'" do
            original_purchase.purchase_custom_fields << build(:purchase_custom_field, name: "name", value: "Amy")
            params = purchase.payload_for_ping_notification(resource_name: ResourceSubscription::SALE_RESOURCE_NAME)

            expect(params[:custom_fields].keys).to eq ["name"]
            expect(params[:custom_fields]["name"]).to eq "Amy"

            original_purchase.purchase_custom_fields.destroy_all
            sub.reload

            params = purchase.payload_for_ping_notification(resource_name: ResourceSubscription::SALE_RESOURCE_NAME)
            expect(params.has_key?(:custom_fields)).to eq false
          end
        end
      end
    end

    describe "is_multiseat_license" do
      context "when the purchased product is licensed" do
        it "includes the 'is_multiseat_license' key" do
          product = create(:membership_product, is_licensed: true, is_multiseat_license: true)
          purchase = create(:membership_purchase, link: product, license: create(:license))
          params = purchase.payload_for_ping_notification(resource_name: ResourceSubscription::SALE_RESOURCE_NAME)
          expect(params.has_key?(:is_multiseat_license)).to eq true
          expect(params[:is_multiseat_license]).to eq true

          product = create(:membership_product, is_licensed: true, is_multiseat_license: false)
          purchase = create(:membership_purchase, link: product, license: create(:license))
          params = purchase.payload_for_ping_notification(resource_name: ResourceSubscription::SALE_RESOURCE_NAME)
          expect(params.has_key?(:is_multiseat_license)).to eq true
          expect(params[:is_multiseat_license]).to eq false
        end
      end

      context "when the purchased product is licensed but not a subscription" do
        it "includes the 'is_multiseat_license' key" do
          product = create(:product, is_licensed: true, is_multiseat_license: true)
          purchase = create(:purchase, link: product, license: create(:license))
          params = purchase.payload_for_ping_notification(resource_name: ResourceSubscription::SALE_RESOURCE_NAME)
          expect(params.has_key?(:is_multiseat_license)).to eq true
          expect(params[:is_multiseat_license]).to eq true
        end
      end

      context "when the purchased product is not licensed" do
        it "does not include the 'is_multiseat_license' key" do
          product = create(:membership_product, is_licensed: false)
          purchase = create(:membership_purchase, link: product)
          params = purchase.payload_for_ping_notification(resource_name: ResourceSubscription::SALE_RESOURCE_NAME)

          expect(params.has_key?(:is_multiseat_license)).to eq false
        end
      end
    end
  end

  context "when the product is physical with variants" do
    let(:variant) { create(:variant) }
    let(:purchase) { create(:purchase, variant_attributes: [variant]) }

    before do
      purchase.link.is_physical = true
    end

    it "includes sku_id in the payload" do
      params = purchase.payload_for_ping_notification

      expect(params[:sku_id]).to eq(variant.external_id)
      expect(params[:original_sku_id]).to be_nil
    end
  end

  describe "tax and the listed price" do
    let(:seller) { create(:user) }
    let(:product) { create(:product, user: seller, price_cents: 10_00) }

    before { create(:zip_tax_rate, country: "GB", state: nil, zip_code: nil, combined_rate: 0.20, is_seller_responsible: false) }

    def buy(country: "United Kingdom", **attributes)
      purchase = build(:purchase_in_progress, link: product, seller:, country:, ip_country: country, **attributes)
      purchase.skip_preparing_for_charge = true
      purchase.prepare_for_charge!
      purchase
    end

    def payload(purchase)
      purchase.payload_for_ping_notification.slice(:price, :price_including_listed_tax_cents, :tax_cents, :tax_included_in_price)
    end

    it "reports tax that was added on top" do
      expect(payload(buy)).to eq(price: 10_00, price_including_listed_tax_cents: 10_00, tax_cents: 2_00, tax_included_in_price: false)
    end

    it "reports tax that was inside the listed price" do
      Feature.activate_user(TaxInclusivePricing::FEATURE, seller)

      expect(payload(buy)).to eq(price: 8_33, price_including_listed_tax_cents: 10_00, tax_cents: 1_67, tax_included_in_price: true)
    end

    it "reports the listed price for a business that did not pay the tax inside it" do
      Feature.activate_user(TaxInclusivePricing::FEATURE, seller)
      allow_any_instance_of(RegionalVatIdValidationService).to receive(:process).and_return(true)

      expect(payload(buy(business_vat_id: "GB123456789"))).to include(price: 8_33, price_including_listed_tax_cents: 10_00, tax_cents: 0)
    end

    it "leaves out tax_included_in_price on a sale without tax" do
      expect(payload(buy(country: "Brazil"))).to eq(price: 10_00, price_including_listed_tax_cents: 10_00, tax_cents: 0)
    end

    it "reports the listed price of a gift" do
      Feature.activate_user(TaxInclusivePricing::FEATURE, seller)
      gifter_purchase = buy
      giftee_purchase = create(:purchase, link: product, price_cents: 0, is_gift_receiver_purchase: true, purchase_state: "gift_receiver_purchase_successful")
      create(:gift, link: product, gifter_purchase:, giftee_purchase:)

      expect(giftee_purchase.reload.payload_for_ping_notification).to include(
        price: 0, price_including_listed_tax_cents: 0, gift_price: 8_33, gift_price_including_listed_tax_cents: 10_00
      )
    end
  end
end
