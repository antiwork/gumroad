# frozen_string_literal: true

describe CustomerPresenter do
  let(:seller) { create(:named_seller) }

  describe "#missed_posts" do
    let(:product) { create(:product, user: seller) }
    let!(:post1) { create(:installment, link: product, published_at: 3.days.ago, name: "Post 1") }
    let!(:post2) { create(:installment, link: product, published_at: 2.days.ago, name: "Post 2") }
    let!(:post3) { create(:installment, link: product, published_at: 1.day.ago, name: "Post 3") }
    let!(:post4) { create(:installment, link: product, name: "Post 4") }
    let(:purchase) { create(:purchase, link: product) }

    before do
      create(:creator_contacting_customers_email_info_delivered, installment: post1, purchase:)
    end

    it "returns the correct props" do
      expect(described_class.new(purchase:).missed_posts).to eq(
        [
          {
            id: post3.external_id,
            name: "Post 3",
            url: post3.full_url,
            published_at: post3.published_at,
          },
          {
            id: post2.external_id,
            name: "Post 2",
            url: post2.full_url,
            published_at: post2.published_at,
          },
        ]
      )
    end

    context "when posts share the same published_at" do
      let(:published_at) { 1.day.ago }
      let!(:post2) { create(:installment, link: product, published_at:, name: "Post 2") }
      let!(:post3) { create(:installment, link: product, published_at:, name: "Post 3") }

      it "breaks ties deterministically by id ascending" do
        expect(described_class.new(purchase:).missed_posts.map { _1[:id] }).to eq(
          [post2.external_id, post3.external_id]
        )
      end
    end

    context "when the customer has unsubscribed" do
      before { purchase.update!(can_contact: false) }

      it "returns no posts" do
        expect(described_class.new(purchase:).missed_posts).to eq([])
      end
    end
  end

  describe "#customer" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller, name: "Product", price_cents: 100, is_physical: true, require_shipping: true) }
    let(:membership) { create(:membership_product_with_preset_tiered_pricing, user: seller, name: "Membership", is_multiseat_license: true, is_licensed: true, native_type: Link::NATIVE_TYPE_MEMBERSHIP) }
    let(:offer_code) { create(:percentage_offer_code, code: "code", products: [membership], amount_percentage: 100) }
    let(:purchase1) { create(:physical_purchase, product_review: product_review1, link: product, variant_attributes: [create(:sku, link: product)], full_name: "Customer 1", email: "customer1@gumroad.com", created_at: 1.day.ago, seller:, was_product_recommended: true, recommended_by: RecommendationType::GUMROAD_MORE_LIKE_THIS_RECOMMENDATION, is_purchasing_power_parity_discounted: true, ip_country: "United States", is_additional_contribution: true, is_bundle_purchase: true, can_contact: false) }
    let(:product_review1) { create(:product_review, rating: 4, message: "This is an amazing product!") }
    let!(:product_review_response) { create(:product_review_response, message: "Thank you!", user: seller, product_review: product_review1) }
    let(:purchase2) { create(:membership_purchase, link: membership, full_name: "Customer 2", email: "customer2@gumroad.com", purchaser: create(:user), seller:, is_original_subscription_purchase: true, offer_code:, is_gift_sender_purchase: true, affiliate: create(:direct_affiliate), is_preorder_authorization: true, preorder: create(:preorder), license: create(:license), chargeback_date: Time.current, card_type: CardType::PAYPAL, created_at: 7.months.ago) }
    let(:pundit_user) { SellerContext.new(user: seller, seller:) }

    before do
      purchase1.create_purchasing_power_parity_info!(factor: 0.5)
      create(:gift, giftee_email: "giftee@gumroad.com", giftee_purchase: create(:purchase), gifter_purchase: purchase2)
      purchase2.reload
      create(:upsell_purchase, purchase: purchase1, upsell: create(:upsell, seller:, product:, cross_sell: true))
      purchase2.subscription.update!(charge_occurrence_count: 2)
      create(:purchase_custom_field, purchase: purchase2, name: "Field 1", value: "Value")
      create(:purchase_custom_field, purchase: purchase2, name: "Field 2", value: false, type: CustomField::TYPE_CHECKBOX)
      create(:tip, purchase: purchase1, value_cents: 100)
    end

    it "returns the correct props for each customer" do
      allow_any_instance_of(License).to receive(:secure_external_id).with(scope: License::MANAGE_SECURE_ID_SCOPE, expires_at: anything).and_return("secure-license-id")
      allow(purchase1).to receive(:transaction_url_for_seller).and_return("https://google.com")
      allow(purchase1).to receive(:stripe_partially_refunded?).and_return(true)
      allow(purchase1).to receive(:stripe_refunded?).and_return(true)
      expect(described_class.new(purchase: purchase1).customer(pundit_user:)).to eq(
        {
          id: purchase1.external_id,
          email: "customer1@gumroad.com",
          giftee_email: nil,
          is_gift_sender_purchase: false,
          is_gift_receiver_purchase: false,
          name: "Customer 1",
          is_bundle_purchase: true,
          can_contact: false,
          is_existing_user: false,
          product: {
            name: "Product",
            permalink: product.unique_permalink,
            native_type: "digital"
          },
          quantity: 1,
          created_at: purchase1.created_at.iso8601,
          price: {
            cents: 100,
            cents_before_offer_code: 100,
            cents_refundable: 100,
            currency_type: "usd",
            recurrence: nil,
            is_single_charge: false,
            tip_cents: 100,
          },
          discount: nil,
          subscription: nil,
          is_multiseat_license: false,
          upsell: "Upsell",
          referrer: "Gumroad Product Recommendations",
          is_additional_contribution: true,
          ppp: { country: "United States", discount: "50%" },
          is_preorder: false,
          affiliate: nil,
          license: nil,
          shipping: {
            address: purchase1.shipping_information,
            price: "$0",
            tracking: { shipped: false },
            lulu_copies: [],
          },
          physical: {
            order_number: purchase1.external_id_numeric.to_s,
            sku: purchase1.sku&.custom_name_or_external_id,
          },
          review: {
            rating: 4,
            message: "This is an amazing product!",
            response: {
              message: "Thank you!",
            },
            videos: [],
          },
          call: nil,
          commission: nil,
          custom_fields: [],
          transaction_url_for_seller: "https://google.com",
          is_access_revoked: nil,
          refunded: true,
          partially_refunded: true,
          paypal_refund_expired: false,
          chargedback: false,
          dispute_lost: false,
          has_options: true,
          option: purchase1.variant_attributes.first.to_option,
          can_edit_option: true,
          utm_link: nil,
          download_count: nil,
        }
      )

      expect(described_class.new(purchase: purchase2).customer(pundit_user:)).to eq(
        {
          id: purchase2.external_id,
          email: "customer2@gumroad.com",
          giftee_email: "giftee@gumroad.com",
          is_gift_sender_purchase: true,
          is_gift_receiver_purchase: false,
          name: "Customer 2",
          is_bundle_purchase: false,
          can_contact: true,
          is_existing_user: true,
          product: {
            name: "Membership",
            permalink: membership.unique_permalink,
            native_type: "membership"
          },
          quantity: 1,
          created_at: purchase2.created_at.iso8601,
          price: {
            cents: 0,
            cents_before_offer_code: 0,
            cents_refundable: 0,
            currency_type: "usd",
            recurrence: "monthly",
            is_single_charge: false,
            tip_cents: nil,
          },
          discount: { type: "percent", percents: 100, code: "code" },
          subscription: {
            id: purchase2.subscription.external_id,
            status: "alive",
            remaining_charges: 1,
            is_installment_plan: false,
          },
          is_multiseat_license: true,
          upsell: nil,
          referrer: nil,
          is_additional_contribution: false,
          ppp: nil,
          is_preorder: true,
          affiliate: {
            email: purchase2.affiliate.affiliate_user.form_email,
            amount: "$0",
            type: "DirectAffiliate",
          },
          license: {
            id: "secure-license-id",
            enabled: true,
            key: purchase2.license.serial,
            uses: purchase2.license.uses,
            devices: nil,
          },
          call: nil,
          commission: nil,
          shipping: nil,
          physical: nil,
          review: nil,
          custom_fields: [
            { type: "text", attribute: "Field 1", value: "Value" },
            { type: "text", attribute: "Field 2", value: "false" },
          ],
          transaction_url_for_seller: nil,
          is_access_revoked: nil,
          refunded: false,
          partially_refunded: false,
          paypal_refund_expired: true,
          chargedback: true,
          dispute_lost: false,
          has_options: true,
          option: purchase2.variant_attributes.first.to_option,
          can_edit_option: true,
          utm_link: nil,
          download_count: 0,
        }
      )
    end

    it "gives the devices of the license key only where they are asked for" do
      purchase = create(:purchase, link: create(:product, user: seller, is_licensed: true, license_device_limit: 3))
      create(:license_device, license: create(:license, link: purchase.link, purchase:))
      Feature.activate_user(:license_device_limit, seller)
      presenter = described_class.new(purchase:)

      expect(presenter.customer(pundit_user:)[:license]).to include(devices: nil)
      expect(presenter.customer(pundit_user:, include_license_devices: true)[:license][:devices]).to include(limit: 3, count: 1)
    end

    it "only shows device names to team members who can manage the license" do
      purchase = create(:purchase, link: create(:product, user: seller, is_licensed: true, license_device_limit: 3))
      create(:license_device, license: create(:license, link: purchase.link, purchase:))
      Feature.activate_user(:license_device_limit, seller)
      presenter = described_class.new(purchase:)

      [TeamMembership::ROLE_MARKETING, TeamMembership::ROLE_ACCOUNTANT, TeamMembership::ROLE_SUPPORT].each do |role|
        user = create(:user)
        create(:team_membership, user:, seller:, role:)
        customer = presenter.customer(pundit_user: SellerContext.new(user:, seller:), include_license_devices: true)
        if role == TeamMembership::ROLE_SUPPORT
          expect(customer[:license][:devices]).to include(count: 1)
        else
          expect(customer[:license][:devices]).to be_nil
        end
      end
    end

    it "marks the price of a membership that charges only once, on the sale and in the buyer's history" do
      presenter = described_class.new(purchase: purchase2)
      expect(presenter.customer(pundit_user:)[:price]).to include(recurrence: "monthly", is_single_charge: false)
      expect(presenter.purchase_history_item[:price]).to include(recurrence: "monthly", is_single_charge: false)

      purchase2.subscription.update!(charge_occurrence_count: 1)

      expect(presenter.customer(pundit_user:)[:price]).to include(recurrence: "monthly", is_single_charge: true)
      expect(presenter.purchase_history_item[:price]).to include(recurrence: "monthly", is_single_charge: true)
    end

    it "leaves out the upsell of the affiliate who made the sale" do
      product = create(:product, user: seller)
      affiliate = create(:direct_affiliate, seller:, products: [product])
      Feature.activate_user(:affiliate_cross_sells, affiliate.affiliate_user)
      upsell = create(:upsell, seller: affiliate.affiliate_user, product:, cross_sell: true)
      purchase = create(:upsell_purchase, upsell:, purchase: create(:purchase, link: product, affiliate:)).purchase

      expect(described_class.new(purchase:).customer(pundit_user:)).to include(upsell: nil, affiliate: include(email: affiliate.affiliate_user.form_email))
    end

    context "when a digital product requires shipping" do
      let(:digital_product) { create(:product, user: seller, require_shipping: true) }
      let(:digital_purchase) do
        create(:purchase, link: digital_product, seller:, full_name: "Jane Buyer", street_address: "123 Main St", city: "San Francisco", state: "CA", zip_code: "94105", country: "United States")
      end

      it "exposes the address but not the mark-as-shipped clerk" do
        props = described_class.new(purchase: digital_purchase).customer(pundit_user:)

        expect(props[:shipping][:address]).to eq(digital_purchase.shipping_information)
        expect(props[:shipping][:tracking]).to be_nil
      end
    end

    context "when Lulu prints and ships the copy" do
      let(:paperback) { create(:variant, variant_category: create(:variant_category, link: create(:product, user: seller)), is_printed_edition: true) }
      let(:print_job) { create(:lulu_print_job, :sent, edition: create(:lulu_edition, :passed, base_variant: paperback)) }

      before { print_job.purchase.variant_attributes << paperback }

      def customer = described_class.new(purchase: print_job.purchase.reload).customer(pundit_user:)

      it "shows how far the copy is, and leaves the seller nothing to ship or to change" do
        expect(customer[:shipping]).to include(tracking: nil, lulu_copies: [LuluPrintJobPresenter.new(print_job).props])
        expect(customer[:can_edit_option]).to eq(false)
      end

      it "asks the seller to ship it when Lulu can't print it" do
        stub_const("GUMROAD_ADMIN_ID", create(:admin_user).id)
        print_job.update!(status: "refused")

        expect(customer[:shipping]).to include(tracking: { shipped: false }, lulu_copies: [include(status: "not_printed")])
        expect(customer[:can_edit_option]).to eq(true)
      end
    end

    context "when a shipment has a legacy invalid tracking_url" do
      it "does not expose the raw tracking_url" do
        shipment = create(:shipment, purchase: purchase1, shipped_at: Time.current)
        shipment.update_column(:tracking_url, "1Z999AA10123456784")

        props = described_class.new(purchase: purchase1.reload).customer(pundit_user:)

        expect(props[:shipping][:tracking]).to eq(shipped: true, url: nil)
      end
    end

    context "with a license" do
      it "mints a management token that stops working after the TTL" do
        token = described_class.new(purchase: purchase2).customer(pundit_user:)[:license][:id]

        expect(License.find_by_secure_external_id(token, scope: License::MANAGE_SECURE_ID_SCOPE)).to eq purchase2.license

        travel_to(License::MANAGE_TOKEN_TTL.from_now + 1.minute) do
          expect(License.find_by_secure_external_id(token, scope: License::MANAGE_SECURE_ID_SCOPE)).to be_nil
        end
      end
    end

    context "when the purchase is both charged back and fully refunded" do
      let(:refunded_chargeback_purchase) do
        create(:purchase, link: create(:product, user: seller), seller:, chargeback_date: Time.current, stripe_refunded: true)
      end

      it "reports it as refunded, not charged back" do
        props = described_class.new(purchase: refunded_chargeback_purchase).customer(pundit_user:)
        expect(props[:refunded]).to be(true)
        expect(props[:chargedback]).to be(false)
      end
    end

    context "purchase has a call" do
      let(:call) { create(:call) }

      it "includes the call" do
        expect(described_class.new(purchase: call.purchase).customer(pundit_user:)[:call]).to eq(
          {
            id: call.external_id,
            call_url: call.call_url,
            start_time: call.start_time.iso8601,
            end_time: call.end_time.iso8601,
          }
        )
      end
    end

    context "when a custom field was renamed after the buyer answered it" do
      let(:product) { create(:product, user: seller) }
      let(:purchase) { create(:purchase, link: product, seller:) }
      let(:custom_field) { create(:custom_field, seller:, name: "Your birthplace (city and country)") }

      before do
        purchase.purchase_custom_fields << PurchaseCustomField.build_from_custom_field(custom_field:, value: "Berlin")
        custom_field.update!(name: "Paid order ID (for eligibility)")
      end

      it "labels the answer with the field's current name" do
        expect(described_class.new(purchase:).customer(pundit_user:)[:custom_fields]).to eq(
          [{ type: "text", attribute: "Paid order ID (for eligibility)", value: "Berlin" }]
        )
      end

      it "keeps the label the buyer answered under once the field no longer exists" do
        custom_field.destroy!

        expect(described_class.new(purchase: purchase.reload).customer(pundit_user:)[:custom_fields]).to eq(
          [{ type: "text", attribute: "Your birthplace (city and country)", value: "Berlin" }]
        )
      end

      it "loads the current labels in one query however many answers there are" do
        custom_field_queries = lambda do
          queries = []
          callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("`custom_fields`") }
          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
            described_class.new(purchase: Purchase.find(purchase.id)).customer(pundit_user:)
          end
          queries
        end

        2.times do |i|
          field = create(:custom_field, seller:, name: "Extra #{i}")
          purchase.purchase_custom_fields << PurchaseCustomField.build_from_custom_field(custom_field: field, value: "v#{i}")
        end

        expect(custom_field_queries.call.size).to eq(1)
      end
    end

    context "purchase has a commission", :vcr do
      let(:commission) { create(:commission) }
      let(:commission_file) { fixture_file_upload("spec/support/fixtures/test.pdf") }
      let!(:purchase_custom_field_text) { create(:purchase_custom_field, purchase: commission.deposit_purchase, name: "What's your pet's name?", value: "Fido") }
      let!(:purchase_custom_field_file) { create(:purchase_custom_field, field_type: CustomField::TYPE_FILE, purchase: commission.deposit_purchase, name: CustomField::FILE_FIELD_NAME, value: nil) }

      before do
        commission.files.attach(commission_file)
        purchase_custom_field_file.files.attach(file_fixture("test.pdf"))
        purchase_custom_field_file.files.attach(file_fixture("smilie.png"))
      end

      it "includes the commission and custom fields" do
        file = commission.files.first
        props = described_class.new(purchase: commission.deposit_purchase).customer(pundit_user:)
        expect(props[:commission]).to eq(
          {
            id: commission.external_id,
            files: [
              {
                id: file.signed_id,
                name: "test",
                size: 8278,
                extension: "PDF",
                key: file.key
              }
            ],
            status: "in_progress",
            files_are_editable: true,
          }
        )
        expect(props[:custom_fields]).to eq(
          [
            {
              type: "text",
              attribute: "What's your pet's name?",
              value: "Fido"
            },
            {
              attribute: "File upload",
              type: "file",
              files: [
                {
                  id: purchase_custom_field_file.files.first.signed_id,
                  name: "test",
                  size: 8278,
                  extension: "PDF",
                  key: purchase_custom_field_file.files.first.key
                },
                {
                  id: purchase_custom_field_file.files.second.signed_id,
                  name: "smilie",
                  size: 100406,
                  extension: "PNG",
                  key: purchase_custom_field_file.files.second.key
                }
              ]
            },
          ]
        )
      end

      it "marks the files as non-editable while the completion charge is still settling" do
        commission.update!(completion_purchase: create(:purchase, link: commission.deposit_purchase.link, seller: commission.deposit_purchase.seller, is_commission_completion_purchase: true))

        props = described_class.new(purchase: commission.deposit_purchase).customer(pundit_user:)

        expect(props[:commission][:status]).to eq("in_progress")
        expect(props[:commission][:files_are_editable]).to be false
      end
    end

    context "commission list price" do
      let(:commission_product) { create(:commission_product) }
      let(:deposit) do
        create(
          :purchase,
          link: commission_product,
          seller: commission_product.user,
          is_commission_deposit_purchase: true,
          price_cents: 500,
          displayed_price_cents: 500
        )
      end
      let!(:commission) { create(:commission, deposit_purchase: deposit) }

      it "uses the deposit amount while the commission has no completion charge" do
        expect(described_class.new(purchase: deposit).customer(pundit_user:)[:price][:cents]).to eq(500)
      end

      it "includes the charged completion amount on the deposit row" do
        completion = create(
          :purchase,
          link: commission_product,
          seller: commission_product.user,
          is_commission_completion_purchase: true,
          price_cents: 500,
          displayed_price_cents: 500
        )
        create(:tip, purchase: deposit, value_cents: 50)
        create(:tip, purchase: completion, value_cents: 50)
        commission.update!(completion_purchase: completion)

        props = described_class.new(purchase: deposit.reload).customer(pundit_user:)

        expect(props[:price][:cents]).to eq(1000)
        expect(props[:price][:cents_before_offer_code]).to eq(1000)
        expect(props[:price][:tip_cents]).to eq(100)
      end

      it "does not include a failed completion charge" do
        completion = create(
          :failed_purchase,
          link: commission_product,
          seller: commission_product.user,
          is_commission_completion_purchase: true,
          price_cents: 500,
          displayed_price_cents: 500
        )
        commission.update!(completion_purchase: completion)

        expect(described_class.new(purchase: deposit.reload).customer(pundit_user:)[:price][:cents]).to eq(500)
      end

      it "does not include an uncharged in-progress completion" do
        completion = create(
          :purchase_in_progress,
          link: commission_product,
          seller: commission_product.user,
          is_commission_completion_purchase: true,
          price_cents: 500,
          displayed_price_cents: 500
        )
        commission.update!(completion_purchase: completion)

        expect(completion).not_to be_pending_buyer_presentment_settlement
        expect(described_class.new(purchase: deposit.reload).customer(pundit_user:)[:price][:cents]).to eq(500)
      end

      it "includes a completion still settling in the buyer's presentment currency" do
        completion = create(
          :purchase_in_progress,
          link: commission_product,
          seller: commission_product.user,
          is_commission_completion_purchase: true,
          price_cents: 500,
          displayed_price_cents: 500,
          flow_of_funds: nil,
          merchant_account: nil
        )
        commission.update!(completion_purchase: completion)

        expect(completion).to be_pending_buyer_presentment_settlement
        expect(described_class.new(purchase: deposit.reload).customer(pundit_user:)[:price][:cents]).to eq(1000)
      end
    end

    context "purchase has an installment plan" do
      let(:installment_plan) { create(:product_installment_plan, number_of_installments: 3, recurrence: "monthly") }
      let(:purchase) { create(:installment_plan_purchase, link: installment_plan.link) }

      it "includes the installment plan" do
        props = described_class.new(purchase:).customer(pundit_user:)

        expect(props[:subscription]).to eq(
          {
            id: purchase.subscription.external_id,
            status: "alive",
            remaining_charges: 2,
            is_installment_plan: true,
          }
        )
        expect(props[:price]).to include(
          recurrence: "monthly",
        )
      end
    end

    context "purchase has a utm link" do
      let(:utm_link) { create(:utm_link) }
      let(:purchase) { create(:purchase, utm_link:) }
      let!(:utm_link_driven_sale) { create(:utm_link_driven_sale, purchase:, utm_link:) }

      it "includes the utm_link" do
        expect(described_class.new(purchase:).customer(pundit_user:)[:utm_link]).to eq(
          {
            title: utm_link.title,
            utm_url: utm_link.utm_url,
            source: utm_link.utm_source,
            medium: utm_link.utm_medium,
            campaign: utm_link.utm_campaign,
            term: utm_link.utm_term,
            content: utm_link.utm_content,
          }
        )
      end
    end

    context "when purchase has no full_name but purchaser has a name" do
      let(:purchaser) { create(:named_user) }
      let(:purchase) { create(:purchase, full_name: nil, purchaser:) }

      it "falls back to the purchaser name" do
        props = described_class.new(purchase:).customer(pundit_user:)
        expect(props[:name]).to eq(purchaser.name)
      end
    end

    context "when purchase has a whitespace-only full_name but purchaser has a name" do
      let(:purchaser) { create(:named_user) }
      let(:purchase) { create(:purchase, full_name: "  ", purchaser:) }

      it "falls back to the purchaser name" do
        props = described_class.new(purchase:).customer(pundit_user:)
        expect(props[:name]).to eq(purchaser.name)
      end
    end

    context "when purchase has no full_name and no purchaser" do
      let(:purchase) { create(:purchase, full_name: nil, purchaser: nil) }

      it "returns an empty string" do
        props = described_class.new(purchase:).customer(pundit_user:)
        expect(props[:name]).to eq("")
      end
    end

    context "purchase has review videos" do
      let(:purchase) { create(:purchase) }
      let(:product_review) { create(:product_review, purchase:) }

      let!(:alive_approved_video) { create(:product_review_video, :approved, product_review:) }
      let!(:alive_pending_video) { create(:product_review_video, :pending_review, product_review:) }
      let!(:soft_deleted_video) { create(:product_review_video, :approved, product_review:, deleted_at: Time.current) }

      it "includes the review videos" do
        props = described_class.new(purchase: purchase.reload).customer(pundit_user:)
        expect(props[:review][:videos]).to contain_exactly(
          ProductReviewVideoPresenter.new(alive_approved_video).props(pundit_user:),
          ProductReviewVideoPresenter.new(alive_pending_video).props(pundit_user:),
        )
      end
    end

    context "when the purchase's review was soft-deleted by a full refund" do
      let(:purchase) { create(:purchase) }
      let!(:product_review) { create(:product_review, purchase:) }

      it "omits the review" do
        purchase.update!(stripe_refunded: true)
        expect(product_review.reload).to be_deleted

        props = described_class.new(purchase: purchase.reload).customer(pundit_user:)
        expect(props[:review]).to be_nil
      end
    end

    context "purchase has downloads" do
      let(:purchase) { create(:purchase) }

      before do
        create(:url_redirect, purchase:, uses: 5)
      end

      it "returns the download count" do
        presenter = described_class.new(purchase: purchase.reload)
        expect(presenter.download_count).to eq(5)
      end
    end

    context "purchase without url_redirect" do
      let(:purchase) { create(:purchase) }

      it "returns 0 for download count" do
        presenter = described_class.new(purchase:)
        expect(presenter.download_count).to eq(0)
      end
    end

    context "purchase for coffee product" do
      let(:coffee_user) { create(:user, :eligible_for_service_products) }
      let(:coffee_product) { create(:product, user: coffee_user, native_type: Link::NATIVE_TYPE_COFFEE) }
      let(:purchase) { create(:purchase, link: coffee_product, seller: coffee_user) }

      before do
        create(:url_redirect, purchase:, uses: 10)
      end

      it "returns nil for download count" do
        presenter = described_class.new(purchase: purchase.reload)
        expect(presenter.download_count).to be_nil
      end
    end

    context "purchase for bundle" do
      let(:bundle) { create(:product, :bundle) }
      let(:purchase) { create(:purchase, link: bundle, is_bundle_purchase: true) }

      before do
        create(:url_redirect, purchase:, uses: 10)
      end

      it "returns nil for download count" do
        presenter = described_class.new(purchase: purchase.reload)
        expect(presenter.download_count).to be_nil
      end

      it "returns the downloads of the bundle's own files when it has a page" do
        create(:product_file, link: bundle)
        Feature.activate_user(:bundle_pages, bundle.user)

        expect(described_class.new(purchase: purchase.reload).download_count).to eq(10)
      end
    end
  end

  describe "#charge" do
    let(:purchase) { create(:physical_purchase, stripe_partially_refunded: true, chargeback_date: Time.current, created_at: 7.months.ago, card_type: CardType::PAYPAL) }

    before do
      purchase.link.update!(price_currency_type: Currency::EUR, price_cents: 100)
      purchase.update_columns(displayed_price_currency_type: "eur")
      allow_any_instance_of(Purchase).to receive(:get_rate).with(:eur).and_return(0.8)
    end

    it "returns the correct props" do
      expect(described_class.new(purchase:).charge).to eq(
        {
          id: purchase.external_id,
          chargedback: true,
          dispute_lost: false,
          created_at: purchase.created_at.iso8601,
          amount_refundable: 80,
          currency_type: "eur",
          is_upgrade_purchase: false,
          partially_refunded: true,
          refunded: false,
          transaction_url_for_seller: nil,
          paypal_refund_expired: true,
        }
      )
    end
  end

  describe "dispute_lost" do
    let(:product) { create(:product, user: seller) }
    let(:purchase) { create(:purchase, link: product, chargeback_date: Time.current) }

    before { Feature.activate_user(described_class::LOST_DISPUTE_PILL_FEATURE, seller) }

    def dispute_lost(sale)
      sale = Purchase.find(sale.id)
      presenter = described_class.new(purchase: sale)
      values = [
        presenter.customer(pundit_user: SellerContext.new(user: seller, seller:)),
        presenter.charge,
        presenter.purchase_history_item,
      ].map { _1[:dispute_lost] }.uniq
      expect(values.size).to eq(1)
      values.first
    end

    it "is true when the dispute on the purchase is lost" do
      create(:dispute, purchase:, state: :lost, lost_at: Time.current)

      expect(dispute_lost(purchase)).to be(true)
      expect(described_class.new(purchase: purchase.reload).charge[:chargedback]).to be(true)
    end

    it "is true when the dispute on the charge of the purchase is lost" do
      charge = create(:charge, seller:)
      charge.purchases << purchase
      create(:dispute_on_charge, charge:, state: :lost, lost_at: Time.current)

      expect(dispute_lost(purchase)).to be(true)
    end

    it "is false when the feature is off for the seller" do
      Feature.deactivate_user(described_class::LOST_DISPUTE_PILL_FEATURE, seller)
      create(:dispute, purchase:, state: :lost, lost_at: Time.current)

      expect(dispute_lost(purchase)).to be(false)
    end

    it "is false while the dispute is undecided" do
      create(:dispute_formalized, purchase:)

      expect(dispute_lost(purchase)).to be(false)
    end

    it "is false when the chargeback has no dispute" do
      expect(dispute_lost(purchase)).to be(false)
    end

    it "is false when a lost dispute was won later" do
      create(:dispute, purchase:, state: :won, lost_at: 1.day.ago, won_at: Time.current)
      purchase.update!(chargeback_reversed: true)

      expect(dispute_lost(purchase)).to be(false)
    end

    it "is false when the sale is fully refunded" do
      create(:dispute, purchase:, state: :lost, lost_at: Time.current)
      purchase.update!(stripe_refunded: true)

      expect(dispute_lost(purchase)).to be(false)
    end

    it "uses the latest dispute when the sale has more than one" do
      create(:dispute, purchase:, state: :lost, lost_at: 1.day.ago)
      create(:dispute_formalized, purchase:)

      expect(dispute_lost(purchase)).to be(false)
    end

    it "uses the dispute of the bundle for a product in the bundle" do
      bundle_purchase = create(:purchase, link: create(:product, :bundle, user: seller), seller:, chargeback_date: Time.current)
      bundle_purchase.create_artifacts_and_send_receipt!
      product_purchase = bundle_purchase.product_purchases.first
      product_purchase.update!(chargeback_date: Time.current)
      create(:dispute, purchase: bundle_purchase, state: :lost, lost_at: Time.current)

      expect(dispute_lost(product_purchase)).to be(true)
    end

    it "uses the dispute of the giver for the copy of the gift receiver" do
      gifter_purchase = create(:purchase, link: product, is_gift_sender_purchase: true, chargeback_date: Time.current)
      gift = create(:gift, link: product, gifter_purchase:)
      receiver_purchase = create(:purchase, link: product, is_gift_receiver_purchase: true, gift_received: gift, chargeback_date: Time.current)
      create(:dispute, purchase: gifter_purchase, state: :lost, lost_at: Time.current)

      expect(dispute_lost(receiver_purchase)).to be(true)
    end
  end

  describe "#purchase_history_item" do
    it "returns the same values as #customer, which draws the row of the open sale" do
      pundit_user = SellerContext.new(user: seller, seller:)
      membership_product = create(:membership_product, user: seller)
      purchases = [
        create(:purchase, link: create(:product, user: seller)),
        create(:refunded_purchase, link: create(:product, user: seller)),
        create(:purchase, link: create(:product, user: seller), chargeback_date: Time.current),
        create(:membership_purchase, link: membership_product),
        create(:installment_plan_purchase, link: create(:product, :with_installment_plan, user: seller)),
      ]

      purchases.each do |purchase|
        presenter = described_class.new(purchase: purchase.reload)
        item = presenter.purchase_history_item

        expect(item.keys).to eq(%i[id product created_at price is_bundle_purchase subscription refunded partially_refunded chargedback dispute_lost])
        expect(presenter.customer(pundit_user:)).to match(hash_including(expected_customer(item)))
      end
    end

    # `customer` has more keys inside product, price and subscription.
    def expected_customer(item)
      item.transform_values { _1.is_a?(Hash) ? hash_including(_1) : _1 }
    end
  end
end
