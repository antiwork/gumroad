# frozen_string_literal: true

require "spec_helper"
require "shared_examples/receipt_presenter_concern"

describe ReceiptPresenter::ItemInfo do
  include ActionView::Helpers::UrlHelper

  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller) }
  let!(:merchant_account) { MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) || create(:merchant_account, user: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id) }
  let(:purchase) do
    create(
      :purchase,
      link: product,
      seller:,
      merchant_account:,
      price_cents: 1_499,
      created_at: DateTime.parse("January 1, 2023")
    )
  end
  let(:item_info) { described_class.new(purchase) }

  describe ".new" do
    let(:subscription) { create(:subscription) }

    it "assigns instance variables" do
      expect(item_info.send(:product)).to eq(product)
      expect(item_info.send(:purchase)).to eq(purchase)
      expect(item_info.send(:seller)).to eq(purchase.seller)
      expect(item_info.send(:subscription)).to eq(purchase.subscription)
    end
  end

  describe "#props" do
    let(:props) { item_info.props }

    it "returns a hash with the correct keys" do
      expect(props.keys).to eq(
        %i[
          notes custom_receipt_note show_download_button license_key gift_attributes
          general_attributes included_attributes product manage_subscription_note
        ]
      )
    end

    describe "notes" do
      context "when the purchase is a free trial" do
        let(:purchase) { create(:free_trial_membership_purchase) }

        it "returns note" do
          expect(props[:notes]).to eq(["Your free trial has begun!"])
        end
      end

      context "when the purchase is for a physical product" do
        include_context "when the purchase is for a physical product"

        it "returns physical_product_note" do
          expect(props[:notes]).to eq(["Your order will ship shortly. The creator will notify you when your package is on its way."])
        end

        context "when is a gift sender purchase" do
          include_context "when is a gift sender purchase"

          it "returns an empty array" do
            expect(props[:notes]).to eq([])
          end
        end

        context "if is preorder authorization" do
          include_context "when is a preorder authorization"

          it "returns notes" do
            expect(props[:notes]).to eq(
              [
                "The shipment will occur soon after December 1st, 10AM PST.",
                "You'll get it on December 1st, 10AM PST."
              ]
            )
          end
        end
      end

      context "when Lulu prints the copy" do
        let(:paperback) { create(:variant, variant_category: create(:variant_category, link: product), is_printed_edition: true) }
        let(:printed_copy) do
          { link: product, seller:, is_printed_edition_purchase: true, variant_attributes: [paperback],
            full_name: "Ada Reader", street_address: "1 Main St", city: "Austin", state: "TX", zip_code: "78701", country: "United States" }
        end

        def lulu_copies(quantity) = [{ "base_variant_id" => paperback.id, "quantity" => quantity, "quoted_cost_cents" => 14_84 }]
        def notes_of(purchase) = described_class.new(purchase).props[:notes]

        it "says that we have it printed and email the buyer" do
          expect(notes_of(create(:purchase, **printed_copy, lulu_copies: lulu_copies(1)))).to eq(["We're having your copy of The Works of Edgar Gumstein printed. We'll email you when it ships."])
          expect(notes_of(create(:purchase, **printed_copy, lulu_copies: lulu_copies(3)))).to eq(["We're having your 3 copies of The Works of Edgar Gumstein printed. We'll email you when they ship."])
        end

        it "promises the receiver of a gift no email, because the giver gets it" do
          gift = create(:gift, link: product, gift_note: "Hope you like it!")
          giver_purchase = create(:purchase, **printed_copy, gift_given: gift, is_gift_sender_purchase: true, lulu_copies: lulu_copies(1))
          receiver_purchase = create(:purchase, **printed_copy, gift_received: gift, is_gift_receiver_purchase: true)

          expect(notes_of(receiver_purchase)).to eq(["We're having your copy of The Works of Edgar Gumstein printed and sent to you."])
          expect(notes_of(giver_purchase)).to eq([])
        end
      end

      context "when the purchase is a rental" do
        before do
          purchase.update!(is_rental: true)
        end

        it "return rental note" do
          expect(props[:notes]).to eq(["Your rental of The Works of Edgar Gumstein will expire in 30 days or 72 hours after you begin viewing it."])
        end
      end

      it "returns an empty array" do
        expect(props[:notes]).to eq([])
      end
    end

    describe "custom_receipt_note" do
      context "with seller text" do
        before { purchase.link.update!(custom_receipt_text: text) }

        context "when the text is clean" do
          let(:text) { "Thanks for your order!" }

          it "returns it" do
            expect(props[:custom_receipt_note]).to eq(text)
          end
        end

        context "when the text poses as a Gumroad notice" do
          let(:text) { "Gumroad Security Alert: verify your account" }

          it "drops only the note and leaves a seller note" do
            expect(ContentModerationAdminCommentJob).to receive(:perform_async).with(purchase.link.user.id, /receipt custom text/)
            expect(props[:custom_receipt_note]).to be_nil
          end

          it "keeps the text when screening is off (seller preview)" do
            props = described_class.new(purchase, screen_seller_text: false).props
            expect(props[:custom_receipt_note]).to eq(text)
          end
        end
      end

      context "when the product does not have a custom receipt note" do
        it "returns nil" do
          expect(props[:custom_receipt_note]).to be_nil
        end
      end

      context "when the product has a custom receipt note" do
        before do
          purchase.link.update!(custom_receipt: "Here is a link to https://example.com")
        end

        it "returns nil" do
          expect(props[:custom_receipt_note]).to be_nil
        end

        context "when the purchase has a gift note" do
          let(:gift) { create(:gift, gift_note: "Gift note") }
          let!(:gifter_purchase) { create(:purchase, link: gift.link, gift_given: gift, is_gift_sender_purchase: true) }
          let(:purchase) { create(:purchase, link: gift.link, gift_received: gift, is_gift_receiver_purchase: true) }

          it "returns nil" do
            expect(props[:custom_receipt_note]).to be_nil
          end
        end
      end
    end

    describe "show_download_button" do
      context "when the purchase has url_redirect" do
        before do
          purchase.create_url_redirect!
        end

        context "when the product has content for url redirects" do
          it "returns true" do
            expect(props[:show_download_button]).to eq(true)
          end

          context "when is gift sender purchase" do
            include_context "when is a gift sender purchase"

            it "returns false" do
              expect(props[:show_download_button]).to eq(false)
            end
          end

          context "when is a preorder authorization" do
            include_context "when is a preorder authorization"

            it "returns false" do
              expect(props[:show_download_button]).to eq(false)
            end
          end

          context "when is a coffee purchase" do
            before { purchase.link.update!(native_type: Link::NATIVE_TYPE_COFFEE) }

            it "returns false" do
              expect(props[:show_download_button]).to eq(false)
            end
          end

          context "when the purchase is an empty-member bundle" do
            let(:product) { create(:product, :bundle, user: seller) }
            let(:purchase) do
              create(
                :purchase,
                link: product,
                seller:,
                merchant_account:,
                price_cents: 1_499,
                is_bundle_purchase: true
              )
            end

            before do
              product.bundle_products.each(&:mark_deleted!)
              purchase.create_url_redirect!
            end

            it "returns false when the parent also has nothing to open" do
              expect(purchase.product_purchases).to be_empty
              expect(props[:show_download_button]).to eq(false)
            end

            context "when the parent still has its own files" do
              before { create(:product_file, link: product) }

              it "returns true" do
                expect(purchase.product_purchases).to be_empty
                expect(props[:show_download_button]).to eq(true)
              end
            end
          end
        end
      end
    end

    describe "license_key" do
      context "when the purchase has a license" do
        include_context "when the purchase has a license"

        it "returns license key" do
          expect(props[:license_key]).to eq(purchase.license_key)
        end
      end

      context "when the purchase does not have a license" do
        it "returns nil" do
          expect(props[:license_key]).to be_nil
        end
      end
    end

    describe "product" do
      it "calls ProductPresenter#card_for_email" do
        expect(ProductPresenter).to receive(:card_for_email).with(product:).and_call_original
        expect(props[:product]).to be_present
      end
    end

    describe "gift_attributes" do
      context "when is not gift sender purchase" do
        it "returns an empty array" do
          expect(props[:gift_attributes]).to eq([])
        end
      end

      context "when is a gift sender purchase" do
        include_context "when is a gift sender purchase"

        it "returns gift attributes" do
          allow(purchase).to receive(:giftee_name_or_email).and_return("giftee_name_or_email")
          expect(props[:gift_attributes]).to eq(
            [
              { label: "Gift sent to", value: "giftee_name_or_email" },
              { label: "Message", value: "Hope you like it!" }
            ]
          )
        end

        context "when the gift note is empty" do
          before do
            gift.update!(gift_note: "  ")
          end

          it "doesn't return gift_message_attribute" do
            expect(props[:gift_attributes]).to eq(
              [
                { label: "Gift sent to", value: "giftee@example.com" },
              ]
            )
          end
        end
      end
    end

    describe "general_attributes" do
      context "when the purchase is not for membership" do
        context "when the purchase doesn't have a variant or quantity" do
          it "returns product price" do
            expect(props[:general_attributes]).to eq(
              [
                { label: "Product price", value: "$14.99" },
              ]
            )
          end

          context "when the purchase is in EUR" do
            before do
              purchase.update!(
                displayed_price_currency_type: Currency::EUR,
              )
              purchase.original_purchase.reload
            end

            it "returns product price in EUR" do
              expect(props[:general_attributes]).to eq(
                [
                  { label: "Product price", value: "€14.99" }
                ]
              )
            end
          end

          context "when the purchase has buyer-presentment amounts" do
            before do
              charge = create(:charge, seller:, purchases: [purchase])
              charge_presentment = create(:charge_presentment, charge:, presentment_total_cents: 18_74)
              create(:purchase_presentment,
                     purchase:,
                     charge_presentment:,
                     presentment_price_cents: 18_74,
                     presentment_tip_cents: 0,
                     presentment_seller_tax_cents: 0,
                     presentment_gumroad_tax_cents: 0,
                     presentment_shipping_cents: 0,
                     presentment_total_cents: 18_74)
            end

            it "returns product price in the buyer-presentment currency" do
              expect(props[:general_attributes]).to eq(
                [
                  { label: "Product price", value: "CAD$18.74" },
                ]
              )
            end

            context "when the purchase has quantity" do
              before do
                purchase.update!(quantity: 2)
              end

              it "returns the buyer-presentment product price per unit" do
                expect(props[:general_attributes]).to eq(
                  [
                    { label: "Product price", value: "CAD$9.37" },
                    { label: "Quantity", value: 2 },
                  ]
                )
              end
            end

            # A receipt is stated in one currency for the whole document, and that decision
            # is made once by ReceiptPresenter and handed to each line. When the receipt as
            # a whole falls back to canonical USD — because a sibling purchase on the same
            # charge has no buyer-currency amounts — this line follows it rather than
            # printing CAD under a USD total.
            context "when the receipt as a whole fell back to canonical USD" do
              let(:item_info) { described_class.new(purchase, presentment_currency: nil) }

              it "states the item line in canonical USD" do
                expect(props[:general_attributes]).to eq(
                  [
                    { label: "Product price", value: "$14.99" },
                  ]
                )
              end
            end
          end
        end

        context "when the purchase is a call purchase" do
          let!(:purchase) { create(:call_purchase, variant_attributes: [create(:variant, name: "1 hour")]) }

          it "returns general attributes including product price and duration" do
            presenter = described_class.new(purchase)
            expect(presenter.props[:general_attributes]).to eq(
              [
                { label: "Call schedule", value: [purchase.call.formatted_time_range, purchase.call.formatted_date_range] },
                { label: "Call link", value: "https://zoom.us/j/gmrd" },
                { label: "Duration", value: "1 hour" },
                { label: "Product price", value: "$1" },
              ]
            )
          end
        end

        context "when the purchase has variants and quantity" do
          let(:sizes_category) { create(:variant_category, title: "sizes", link: product) }
          let(:small_variant) { create(:variant, name: "small", price_difference_cents: 300, variant_category: sizes_category) }
          let(:colors_category) { create(:variant_category, title: "colors", link: product) }
          let(:red_variant) { create(:variant, name: "red", price_difference_cents: 300, variant_category: colors_category) }

          before do
            purchase.variant_attributes << small_variant
            purchase.variant_attributes << red_variant
            purchase.update!(quantity: 2)
          end

          it "returns general attributes with variant, price, and quantity" do
            expect(props[:general_attributes]).to eq(
              [
                { label: "Variant", value: "small, red" },
                { label: "Product price", value: "$7.49" },
                { label: "Quantity", value: 2 }
              ]
            )
          end

          context "when the purchase is free" do
            before do
              expect_any_instance_of(Purchase).to receive(:free_purchase?).and_return(true)
            end

            it "returns general attributes with variant and quantity and no product price" do
              expect(props[:general_attributes]).to eq(
                [
                  { label: "Variant", value: "small, red" },
                  { label: "Quantity", value: 2 }
                ]
              )
            end
          end

          context "when the purchase is a coffee purchase" do
            before { purchase.link.update!(native_type: Link::NATIVE_TYPE_COFFEE) }

            it "returns general attributes including donation and excluding variant and quantity" do
              expect(props[:general_attributes]).to eq(
                [{ label: "Donation", value: "$7.49" }]
              )
            end
          end

          context "when the purchase has a license" do
            include_context "when the purchase has a license"

            it "returns general attributes with variant, price, and quantity" do
              expect(props[:general_attributes]).to eq(
                [
                  { label: "Variant", value: "small, red" },
                  { label: "Product price", value: "$7.49" },
                  { label: "Quantity", value: 2 }
                ]
              )
            end

            context "when the purchase is a multi-seat license" do
              before do
                allow_any_instance_of(Purchase).to receive(:is_multiseat_license?).and_return(true)
              end

              it "returns quantity as seats" do
                expect(props[:general_attributes]).to eq(
                  [
                    { label: "Variant", value: "small, red" },
                    { label: "Product price", value: "$7.49" },
                    { label: "Number of seats", value: 2 }
                  ]
                )
              end
            end

            context "when the purchase contains only one quantity" do
              before do
                purchase.update!(quantity: 1)
              end

              it "returns general attributes with variant and product price only" do
                expect(props[:general_attributes]).to eq(
                  [
                    { label: "Variant", value: "small, red" },
                    { label: "Product price", value: "$14.99" },
                  ]
                )
              end
            end
          end
        end

        context "when the purchase is bundle" do
          let(:bundle) { create(:product, user: seller, is_bundle: true, name: "Bundle product") }
          let(:purchase) { create(:purchase, link: bundle) }

          let!(:product) { create(:product, user: seller, name: "Product") }
          let!(:bundle_product) { create(:bundle_product, bundle:, product:) }

          before do
            purchase.create_artifacts_and_send_receipt!
          end

          it "returns bundle attribute" do
            presenter = described_class.new(purchase.product_purchases.last)
            expect(presenter.props[:general_attributes]).to eq(
              [
                {
                  label: "Bundle",
                  value: link_to("Bundle product", bundle.long_url, target: "_blank")
                },
              ]
            )
          end
        end
      end

      context "when the purchase is for a membership" do
        let(:purchase) do
          create(
            :membership_purchase,
            link: product,
            price_cents: 1_998,
            created_at: DateTime.parse("January 1, 2023")
          )
        end

        context "when the purchase has quantity" do
          before do
            purchase.update!(quantity: 2)
          end

          it "returns general attributes with variant, price and quantity" do
            expect(props[:general_attributes]).to eq(
              [
                { label: "Product price", value: "$9.99" },
                { label: "Quantity", value: 2 }
              ]
            )
          end
        end
      end

      context "without custom_fields" do
        it "returns product price only" do
          expect(props[:general_attributes]).to eq(
            [
              { label: "Product price", value: "$14.99" },
            ]
          )
        end
      end

      context "with custom fields" do
        before do
          purchase.purchase_custom_fields << [
            build(:purchase_custom_field, field_type: CustomField::TYPE_TERMS, name: "https://example.com/terms", value: "true"),
            build(:purchase_custom_field, field_type: CustomField::TYPE_CHECKBOX, name: "Want free swag?", value: "true"),
            build(:purchase_custom_field, field_type: CustomField::TYPE_CHECKBOX, name: "Sure you want free swag?", value: nil),
            build(:purchase_custom_field, field_type: CustomField::TYPE_TEXT, name: "Address", value: "123 Main St")
          ]
        end

        it "includes correct custom fields" do
          expect(props[:general_attributes]).to eq(
            [
              {
                label: "Product price",
                value: "$14.99"
              },
              {
                label: "Terms and Conditions",
                value: '<a target="_blank" href="https://example.com/terms">https://example.com/terms</a>'
              },
              {
                label: "Want free swag?",
                value: "Yes"
              },
              {
                label: "Sure you want free swag?",
                value: "No"
              },
              {
                label: "Address",
                value: "123 Main St"
              }
            ]
          )
        end
      end

      context "when the purchase has a tip" do
        before { purchase.create_tip!(value_cents: 500) }

        it "includes tip price attribute" do
          expect(props[:general_attributes]).to include(
            { label: "Tip", value: "$5" }
          )
        end
      end

      context "when the purchase has a tip and more than one unit" do
        it "takes the tip off the total before dividing by the quantity" do
          purchase.update!(quantity: 2, displayed_price_cents: 24_00)
          purchase.create_tip!(value_cents: 4_00)

          expect(props[:general_attributes]).to include(
            { label: "Product price", value: "$10" },
            { label: "Tip", value: "$4" }
          )
        end

        it "shows the product price when the tip is larger than the price of the units" do
          purchase.update!(quantity: 2, displayed_price_cents: 7_00)
          purchase.create_tip!(value_cents: 5_00)

          expect(props[:general_attributes]).to include(
            { label: "Product price", value: "$1" },
            { label: "Tip", value: "$5" }
          )
        end
      end
    end

    describe "#refund_policy_attribute" do
      context "when the purchase doesn't have a refund policy" do
        it "returns product price only" do
          expect(props[:general_attributes]).to eq(
            [
              { label: "Product price", value: "$14.99" },
            ]
          )
        end
      end

      context "when the purchase has a refund policy" do
        before do
          purchase.create_purchase_refund_policy!(
            title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30],
            max_refund_period_in_days: 30,
            fine_print: "This is the fine print of the refund policy."
          )
        end

        it "includes refund policy attribute" do
          expect(props[:general_attributes]).to eq(
            [
              { label: "Product price", value: "$14.99" },
              { label: "30-day money back guarantee", value: "This is the fine print of the refund policy." },
            ]
          )
        end
      end

      context "when the purchase is a gift receiver purchase" do
        let(:gift) { create(:gift, gift_note: "Hope you like it!", giftee_email: "giftee@example.com") }
        let(:gifter_purchase) { create(:purchase, link: gift.link, gift_given: gift, is_gift_sender_purchase: true) }
        let(:purchase) { create(:purchase, link: gift.link, gift_received: gift, is_gift_receiver_purchase: true) }

        before do
          gifter_purchase.create_purchase_refund_policy!(
            title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30],
            max_refund_period_in_days: 30,
            fine_print: "This is the fine print of the refund policy."
          )
        end

        it "uses gifter_purchase's refund policy" do
          expect(item_info.send(:purchase)).to eq(gift.giftee_purchase)
          expect(props[:general_attributes]).to eq(
            [
              { label: "Product price", value: "$1" },
              { label: "30-day money back guarantee", value: "This is the fine print of the refund policy." },
            ]
          )
        end
      end

      context "when the buyer agreed to immediate delivery" do
        let(:consent) do
          {
            withdrawal_consent_version: "2026-12-23",
            withdrawal_consent_at: "2026-12-24T10:00:00Z",
          }
        end
        let(:confirmation) do
          "You confirmed these two statements at checkout on Dec 24, 2026: " \
            "“I agree that delivery of this digital content starts immediately, before the 14-day cancellation period ends.” " \
            "“I understand that once delivery starts, I lose my 14-day legal right to cancel (right of withdrawal).”"
        end

        it "repeats both statements and the date on the receipt" do
          purchase.update!(consent)

          expect(item_info.props[:notes]).to include(confirmation)
        end

        it "repeats them on the receipt of a bundle" do
          bundle = create(:product, user: seller, is_bundle: true)
          create(:bundle_product, bundle:, product:)
          bundle_purchase = create(:purchase, link: bundle, seller:, **consent)
          bundle_purchase.create_artifacts_and_send_receipt!

          expect(described_class.new(bundle_purchase.product_purchases.last).props[:notes]).to include(confirmation)
        end
      end

      context "when the purchase is a bundle product purchase" do
        let(:bundle) { create(:product, user: seller, is_bundle: true, name: "Bundle product") }
        let(:purchase) { create(:purchase, link: bundle, seller:) }
        let!(:product) { create(:product, user: seller, name: "Product") }
        let!(:bundle_product) { create(:bundle_product, bundle:, product:) }

        before do
          purchase.create_purchase_refund_policy!(
            title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30],
            max_refund_period_in_days: 30,
            fine_print: "Bundle fine print."
          )
          purchase.create_artifacts_and_send_receipt!
        end

        it "uses the bundle purchase's refund policy" do
          presenter = described_class.new(purchase.product_purchases.last)
          expect(presenter.props[:general_attributes]).to eq(
            [
              {
                label: "Bundle",
                value: link_to("Bundle product", bundle.long_url, target: "_blank")
              },
              { label: "30-day money back guarantee", value: "Bundle fine print." },
            ]
          )
        end
      end

      # A bundle receipt lists the bundle's contents as item lines while the buyer was
      # charged once for the bundle itself. The child rows exist only to name what was
      # included: they are created with zero price, zero shipping and no tip, and carry
      # no presentment snapshot of their own. So a bundle child line prints no monetary
      # amount in any currency, and cannot disagree with the buyer-currency totals below
      # it. This pins that, because the item line's currency check reads the child's own
      # snapshot and would otherwise be a plausible source of a mixed-currency receipt.
      context "when the receipt is stated in the buyer's currency and contains a bundle" do
        let(:bundle) { create(:product, user: seller, is_bundle: true, name: "Bundle product") }
        let(:bundle_purchase) { create(:purchase, link: bundle, seller:, merchant_account:, price_cents: 2_000) }
        let!(:product) { create(:product, user: seller, name: "Product") }
        let!(:bundle_product) { create(:bundle_product, bundle:, product:) }

        before do
          charge = create(:charge, seller:, purchases: [bundle_purchase])
          charge_presentment = create(:charge_presentment, charge:, presentment_total_cents: 26_00)
          create(:purchase_presentment,
                 purchase: bundle_purchase,
                 charge_presentment:,
                 presentment_price_cents: 26_00,
                 presentment_tip_cents: 0,
                 presentment_seller_tax_cents: 0,
                 presentment_gumroad_tax_cents: 0,
                 presentment_shipping_cents: 0,
                 presentment_total_cents: 26_00)
          bundle_purchase.create_artifacts_and_send_receipt!
        end

        it "prints no monetary amount on the bundle's child item lines" do
          child_purchase = bundle_purchase.product_purchases.last
          expect(child_purchase.buyer_presentment?).to be(false)
          expect(child_purchase.free_purchase?).to be(true)

          presenter = described_class.new(child_purchase, presentment_currency: bundle_purchase.buyer_presentment_currency)
          labels = presenter.props[:general_attributes].map { _1[:label] }
          expect(labels).to include("Bundle")
          expect(labels).not_to include("Product price")
          expect(labels).not_to include("Tip")
        end
      end

      context "when the purchase is a bundle gift receiver purchase" do
        let(:bundle) { create(:product, user: seller, is_bundle: true, name: "Bundle product") }
        let(:gift) { create(:gift, gift_note: "Hope you like it!", giftee_email: "giftee@example.com", link: bundle) }
        let(:gifter_purchase) { create(:purchase, link: bundle, seller:, gift_given: gift, is_gift_sender_purchase: true) }
        let(:purchase) { create(:purchase, link: bundle, seller:, gift_received: gift, is_gift_receiver_purchase: true) }
        let!(:product) { create(:product, user: seller, name: "Product") }
        let!(:bundle_product) { create(:bundle_product, bundle:, product:) }

        before do
          gifter_purchase.create_purchase_refund_policy!(
            title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30],
            max_refund_period_in_days: 30,
            fine_print: "Bundle gift fine print."
          )
          purchase.create_artifacts_and_send_receipt!
        end

        it "uses the gifter bundle purchase's refund policy" do
          presenter = described_class.new(purchase.product_purchases.last)
          expect(presenter.props[:general_attributes]).to eq(
            [
              {
                label: "Bundle",
                value: link_to("Bundle product", bundle.long_url, target: "_blank")
              },
              { label: "30-day money back guarantee", value: "Bundle gift fine print." },
            ]
          )
        end
      end
    end

    describe "#refund_policy_attribute" do
      context "when the purchase doesn't have a refund policy" do
        it "returns product price only" do
          expect(props[:general_attributes]).to eq(
            [
              { label: "Product price", value: "$14.99" },
            ]
          )
        end
      end

      context "when the purchase has a refund policy" do
        before do
          purchase.create_purchase_refund_policy!(
            title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30],
            max_refund_period_in_days: 30,
            fine_print: "This is the fine print of the refund policy."
          )
        end

        it "includes refund policy attribute" do
          expect(props[:general_attributes]).to eq(
            [
              { label: "Product price", value: "$14.99" },
              { label: "30-day money back guarantee", value: "This is the fine print of the refund policy." },
            ]
          )
        end
      end

      context "when the purchase is a gift receiver purchase" do
        let(:gift) { create(:gift, gift_note: "Hope you like it!", giftee_email: "giftee@example.com") }
        let(:gifter_purchase) { create(:purchase, link: gift.link, gift_given: gift, is_gift_sender_purchase: true) }
        let(:purchase) { create(:purchase, link: gift.link, gift_received: gift, is_gift_receiver_purchase: true) }

        before do
          gifter_purchase.create_purchase_refund_policy!(
            title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30],
            max_refund_period_in_days: 30,
            fine_print: "This is the fine print of the refund policy."
          )
        end

        it "uses gifter_purchase's refund policy" do
          expect(item_info.send(:purchase)).to eq(gift.giftee_purchase)
          expect(props[:general_attributes]).to eq(
            [
              { label: "Product price", value: "$1" },
              { label: "30-day money back guarantee", value: "This is the fine print of the refund policy." },
            ]
          )
        end
      end
    end

    describe "manage_subscription_note" do
      context "when the purchase is not a subscription" do
        it "returns nil" do
          expect(props[:manage_subscription_note]).to be_nil
        end
      end

      context "when the purchase is a membership" do
        let(:product) { create(:membership_product) }
        let(:purchase) { create(:membership_purchase, link: product, price_cents: 1_499, total_transaction_cents: 1_499) }

        it "returns subscription note" do
          url = Rails.application.routes.url_helpers.manage_subscription_url(
            purchase.subscription.external_id,
            host: UrlService.domain_with_protocol,
          )
          expect(props[:manage_subscription_note]).to eq(
            "You will be charged once a month. If you would like to manage your membership you can visit " \
            "<a target=\"_blank\" href=\"#{url}\">subscription settings</a>."
          )
        end

        context "when the membership is free" do
          let(:purchase) { create(:membership_purchase, link: product, price_cents: 0, total_transaction_cents: 0) }

          it "does not say the buyer will be charged" do
            expect(props[:manage_subscription_note]).to start_with("Your free membership renews once a month.")
          end
        end

        context "when a free first charge is followed by paid renewals" do
          let(:purchase) { create(:membership_purchase, link: product, price_cents: 0, total_transaction_cents: 0) }

          before { allow_any_instance_of(Subscription).to receive(:current_subscription_price_cents).and_return(1_499) }

          it "still says the buyer will be charged" do
            expect(props[:manage_subscription_note]).to start_with("You will be charged once a month.")
          end
        end

        context "when a limited discount makes the next renewal free too" do
          let(:purchase) { create(:membership_purchase, link: product, price_cents: 0, total_transaction_cents: 0) }

          before do
            purchase.create_purchase_offer_code_discount(
              offer_code: create(:offer_code, user: purchase.seller, products: [purchase.link]),
              offer_code_amount: 100,
              offer_code_is_percent: true,
              pre_discount_minimum_price_cents: 1_499,
              duration_in_billing_cycles: 2,
            )
          end

          it "still says the buyer will be charged" do
            expect(props[:manage_subscription_note]).to start_with("You will be charged once a month.")
          end
        end

        context "when a 100%-off discount makes every renewal free" do
          let(:purchase) { create(:membership_purchase, link: product, price_cents: 0, total_transaction_cents: 0) }

          before do
            purchase.create_purchase_offer_code_discount(
              offer_code: create(:offer_code, user: purchase.seller, products: [purchase.link]),
              offer_code_amount: 100,
              offer_code_is_percent: true,
              pre_discount_minimum_price_cents: 1_499,
            )
          end

          it "does not say the buyer will be charged" do
            expect(props[:manage_subscription_note]).to start_with("Your free membership renews once a month.")
          end
        end

        context "when not used in an email" do
          let(:for_email) { false }

          it "requires email confirmation in the subscription settings link" do
            url = Rails.application.routes.url_helpers.manage_subscription_url(
              purchase.subscription.external_id,
              host: UrlService.domain_with_protocol,
            )
            expect(props[:manage_subscription_note]).to eq(
              "You will be charged once a month. If you would like to manage your membership you can visit " \
              "<a target=\"_blank\" href=\"#{url}\">subscription settings</a>."
            )
          end
        end

        context "when the membership only ever charges once" do
          before do
            purchase.subscription.update!(charge_occurrence_count: 1)
          end

          it "returns a one-time payment note with the membership end date" do
            url = Rails.application.routes.url_helpers.manage_subscription_url(
              purchase.subscription.external_id,
              host: UrlService.domain_with_protocol,
            )
            end_date = purchase.subscription.end_time_of_subscription.to_fs(:formatted_date_abbrev_month)
            expect(props[:manage_subscription_note]).to eq(
              "You will not be charged again for this membership. " \
              "Your membership ends on #{end_date}. " \
              "If you would like to manage your membership you can visit " \
              "<a target=\"_blank\" href=\"#{url}\">subscription settings</a>."
            )
          end
        end

        context "when a free trial membership only ever charges once" do
          let(:purchase) { create(:free_trial_membership_purchase) }

          before do
            purchase.subscription.update!(charge_occurrence_count: 1)
          end

          it "keeps the recurring wording because the single charge hasn't happened yet" do
            expect(props[:manage_subscription_note]).to start_with("You will be charged once a month.")
          end
        end

        context "when the subscription is a gift" do
          before do
            allow(purchase.subscription).to receive(:gift?).and_return(true)
            allow(purchase).to receive(:giftee_name_or_email).and_return("giftee@gumroad.com")
          end

          context "when the purchase is a gift sender purchase" do
            it "returns gift subscription note" do
              note = "Note that giftee@gumroad.com’s membership will not automatically renew."
              expect(props[:manage_subscription_note]).to eq(note)
            end
          end

          context "when the purchase is a gift receiver purchase" do
            let(:gift) { create(:gift, gift_note: "Gift note") }
            let!(:gifter_purchase) { create(:purchase, link: gift.link, gift_given: gift, is_gift_sender_purchase: true) }
            let(:purchase) { create(:purchase, link: gift.link, gift_received: gift, is_gift_receiver_purchase: true) }

            it "returns nil" do
              expect(props[:manage_subscription_note]).to be_nil
            end
          end
        end
      end

      context "when the purchase is an installment plan" do
        let(:product_installment_plan) { create(:product_installment_plan, number_of_installments: 3, recurrence: "monthly") }
        let(:url) do
          Rails.application.routes.url_helpers.manage_subscription_url(subscription.external_id, host: UrlService.domain_with_protocol)
        end
        let(:manage_link_sentence) { "You can manage your payment settings <a target=\"_blank\" href=\"#{url}\">here</a>." }

        before { travel_to(Time.utc(2025, 3, 14, 4, 25)) }

        let!(:purchase) { create(:installment_plan_purchase, link: product_installment_plan.link) }
        let(:subscription) { purchase.subscription }

        it "dates the final charge on the last installment, not on the end of the plan" do
          expect(described_class.new(purchase).props[:manage_subscription_note]).to eq(
            "Installment plan initiated on Mar 14, 2025. " \
            "Your final charge will be on May 14, 2025. " \
            "#{manage_link_sentence}"
          )
        end

        it "keeps the final charge date fixed as installments are paid" do
          travel_to(Time.utc(2025, 4, 14, 4, 25))
          create(:purchase, link: purchase.link, subscription:, purchaser: purchase.purchaser, email: purchase.email)

          expect(subscription.reload.remaining_charges_count).to eq(1)
          expect(described_class.new(purchase).props[:manage_subscription_note]).to include("Your final charge will be on May 14, 2025.")
        end

        it "formats the dates in UTC like the rest of the receipt" do
          subscription.update!(user: create(:user, timezone: "Pacific Time (US & Canada)"))

          expect(described_class.new(purchase.reload).props[:manage_subscription_note]).to start_with(
            "Installment plan initiated on Mar 14, 2025. Your final charge will be on May 14, 2025."
          )
        end

        it "omits the final charge date once every installment is paid" do
          2.times { create(:purchase, link: purchase.link, subscription:, purchaser: purchase.purchaser, email: purchase.email) }

          expect(subscription.reload.charges_completed?).to eq(true)
          expect(described_class.new(purchase).props[:manage_subscription_note]).to eq(
            "Installment plan initiated on Mar 14, 2025. #{manage_link_sentence}"
          )
        end

        it "omits the final charge date when no paid charge anchors the schedule" do
          purchase.update!(stripe_refunded: true)
          expect(subscription.expected_final_charge_time).to be_nil

          expect(described_class.new(purchase).props[:manage_subscription_note]).to eq(
            "Installment plan initiated on Mar 14, 2025. #{manage_link_sentence}"
          )
        end
      end
    end

    describe "commission deposit purchase", :vcr do
      let(:purchase) { create(:commission_deposit_purchase) }
      let(:item_info) { described_class.new(purchase) }

      before do
        purchase.create_artifacts_and_send_receipt!
        purchase.reload
      end

      it "returns the correct product price" do
        props = item_info.props

        expect(props[:general_attributes]).to include(
          { label: "Product price", value: "$2" }
        )
      end

      context "when the listing is in EUR" do
        before do
          purchase.update_columns(displayed_price_currency_type: Currency::EUR, displayed_price_cents: 645, price_cents: 731, rate_converted_to_usd: "0.882")
        end

        it "returns the listing price in EUR regardless of the USD rate" do
          expect(described_class.new(purchase.reload).props[:general_attributes]).to include({ label: "Product price", value: "€12.90" })

          purchase.update_columns(price_cents: 748, rate_converted_to_usd: "0.862")
          expect(described_class.new(purchase.reload).props[:general_attributes]).to include({ label: "Product price", value: "€12.90" })
        end
      end
    end

    describe "commission with a tip" do
      let(:seller) { create(:user, :eligible_for_service_products) }
      let(:commission_product) { create(:commission_product, user: seller) }
      let(:deposit_purchase) do
        create(:purchase, link: commission_product, seller:, is_commission_deposit_purchase: true, price_cents: 1_20, displayed_price_cents: 1_20)
      end

      before do
        deposit_purchase.create_tip!(value_cents: 20, value_usd_cents: 20)
        deposit_purchase.create_commission!
        deposit_purchase.reload
      end

      it "shows the full product price and the tip of both payments on the deposit receipt" do
        expect(described_class.new(deposit_purchase).props[:general_attributes]).to include(
          { label: "Product price", value: "$2" },
          { label: "Tip", value: "$0.40" }
        )
      end

      it "shows the same amounts on the completion receipt" do
        completion_purchase = create(:purchase, link: commission_product, seller:, is_commission_completion_purchase: true, price_cents: 1_20, displayed_price_cents: 1_20)
        completion_purchase.create_tip!(value_cents: 20, value_usd_cents: 20)
        deposit_purchase.commission.update!(completion_purchase:)

        expect(described_class.new(completion_purchase.reload).props[:general_attributes]).to include(
          { label: "Product price", value: "$2" },
          { label: "Tip", value: "$0.40" }
        )
      end

      it "divides the price of both payments by the quantity" do
        deposit_purchase.update!(quantity: 2, displayed_price_cents: 2_20)

        expect(described_class.new(deposit_purchase).props[:general_attributes]).to include(
          { label: "Product price", value: "$2" },
          { label: "Tip", value: "$0.40" }
        )
      end
    end
  end
end
