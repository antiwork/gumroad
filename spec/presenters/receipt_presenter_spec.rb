# frozen_string_literal: true

require "spec_helper"
require "shared_examples/receipt_presenter_concern"

describe ReceiptPresenter do
  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller) }
  let(:purchase) do
    create(
      :purchase,
      link: product,
      seller:,
      price_cents: 1_499,
      created_at: DateTime.parse("January 1, 2023")
    )
  end

  let(:presenter) { described_class.new(chargeable, for_email: true) }

  describe "For Purchase" do
    let(:chargeable) { purchase }

    describe "#charge_info" do
      it "returns a ChargeInfo object" do
        expect(presenter.charge_info).to be_a(ReceiptPresenter::ChargeInfo)
        expect(presenter.charge_info.send(:chargeable)).to eq(chargeable)
      end
    end

    describe "#payment_info" do
      it "returns a PaymentInfo object" do
        expect(presenter.payment_info).to be_a(ReceiptPresenter::PaymentInfo)
        expect(presenter.payment_info.send(:chargeable)).to eq(chargeable)
      end

      it "includes sales tax breakdown for Canada", :vcr do
        product = create(:product, price_cents: 200_00, native_type: "digital")

        purchase1 = create(:purchase_in_progress, link: product, was_product_recommended: true, recommended_by: "search", country: "Canada", state: "AB", ip_country: "Canada")
        purchase2 = create(:purchase_in_progress, link: product, was_product_recommended: true, recommended_by: "search", country: "Canada", state: "BC", ip_country: "Canada")
        purchase3 = create(:purchase_in_progress, link: product, was_product_recommended: true, recommended_by: "search", country: "Canada", state: "QC", ip_country: "Canada")

        Purchase.in_progress.find_each do |purchase|
          purchase.chargeable = create(:chargeable)
          purchase.process!
          purchase.update_balance_and_mark_successful!
        end

        presenter = described_class.new(purchase1.reload, for_email: true)
        expect(presenter.payment_info.today_payment_attributes).to include({ label: "GST/HST", value: "$10" })
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "PST"))
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "QST"))
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "Sales tax"))

        presenter = described_class.new(purchase2.reload, for_email: true)
        expect(presenter.payment_info.today_payment_attributes).to include({ label: "GST/HST", value: "$10" })
        expect(presenter.payment_info.today_payment_attributes).to include({ label: "PST", value: "$14" })
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "QST"))
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "Sales tax"))

        presenter = described_class.new(purchase3.reload, for_email: true)
        expect(presenter.payment_info.today_payment_attributes).to include({ label: "GST/HST", value: "$10" })
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "PST"))
        expect(presenter.payment_info.today_payment_attributes).to include({ label: "QST", value: "$19.95" })
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "Sales tax"))
      end
    end

    describe "#shipping_info" do
      it "returns a ShippingInfo object" do
        expect(presenter.shipping_info).to be_a(ReceiptPresenter::ShippingInfo)
        expect(presenter.shipping_info.send(:chargeable)).to eq(chargeable)
      end
    end

    describe "#items_infos" do
      it "returns an array" do
        expect(ReceiptPresenter::ItemInfo).to receive(:new).with(chargeable, presentment_currency: anything, screen_seller_text: true, included_purchases: []).and_call_original
        purchases = presenter.items_infos
        expect(purchases.size).to eq(1)
        expect(purchases.first).to be_a(ReceiptPresenter::ItemInfo)
      end
    end

    describe "#recommended_products_info" do
      it "returns a RecommendedProductsInfo object" do
        expect(presenter.recommended_products_info).to be_a(ReceiptPresenter::RecommendedProductsInfo)
        expect(presenter.recommended_products_info.send(:chargeable)).to eq(chargeable)
      end
    end

    describe "#mail_subject" do
      it "returns mail subject" do
        expect(presenter.mail_subject).to eq("You bought The Works of Edgar Gumstein!")
      end
    end

    describe "#items_infos for a bundle shown as one item" do
      let(:bundle) do
        create(:product, :bundle, user: seller, combined_receipt_enabled: true, custom_receipt_text: "Welcome to the bundle", custom_view_content_button_text: "Start here")
      end
      let(:purchase) { create(:purchase, link: bundle, seller:) }
      let(:items) { presenter.items_infos.map(&:props) }

      before do
        Feature.activate_user(:bundle_combined_receipt, seller)
        bundle.bundle_products.each { _1.product.update!(custom_receipt_text: "Message of one product") }
      end

      it "shows the bundle's own message and button once, and lists its products" do
        purchase.create_artifacts_and_send_receipt!

        expect(items.size).to eq(1)
        expect(items.first[:product][:name]).to eq("Bundle")
        expect(items.first[:show_download_button]).to eq(true)
        expect(items.first[:custom_receipt_note]).to include("Welcome to the bundle")
        expect(items.first[:included_attributes]).to eq([{ label: "Bundle Product 1" }, { label: "Bundle Product 2" }])
        expect(items.to_s).not_to include("Message of one product")
      end

      it "keeps the variant, the quantity and the license key of each product" do
        licensed = create(:product_with_digital_versions, user: seller, name: "Licensed", is_licensed: true, quantity_enabled: true)
        create(:bundle_product, bundle:, product: licensed, variant: licensed.alive_variants.first, quantity: 2, position: 5)
        purchase.create_artifacts_and_send_receipt!
        license_key = purchase.product_purchases.find_by(link: licensed).license_key
        expect(license_key).to be_present

        expect(items.first[:included_attributes].drop(2)).to eq(
          [
            { label: "Licensed" },
            { label: "Variant", value: "Untitled 1" },
            { label: "Quantity", value: 2 },
            { label: "License key", value: license_key },
          ]
        )
      end

      it "prints a note shared by several products once" do
        purchase.create_artifacts_and_send_receipt!
        bundle.bundle_products.each { _1.product.update!(require_shipping: true, is_physical: true) }

        expect(items.first[:notes]).to eq(["Your order will ship shortly. The creator will notify you when your package is on its way."])
      end

      it "tells apart the book that Lulu prints and the one that the seller sends" do
        printed_books = bundle.bundle_products.map do |bundle_product|
          create(:variant, variant_category: create(:variant_category, link: bundle_product.product), is_printed_edition: true).tap { bundle_product.update!(variant: _1) }
        end
        purchase.update!(is_printed_edition_purchase: true, printed_bundle_variant_ids: printed_books.map(&:id), lulu_copies: [{ "base_variant_id" => printed_books.first.id, "quantity" => 1 }])
        purchase.create_artifacts_and_send_receipt!

        expect(items.first[:notes]).to eq(
          [
            "We're having your copy of Bundle Product 1 printed. We'll email you when it ships.",
            "Your order will ship shortly. The creator will notify you when your package is on its way."
          ]
        )
      end

      it "prints the refund policy once" do
        purchase.create_purchase_refund_policy!(title: "30-day money back guarantee", max_refund_period_in_days: 30, fine_print: "Fine print")
        purchase.create_artifacts_and_send_receipt!

        expect(items.to_s.scan("30-day money back guarantee").size).to eq(1)
      end

      it "prints the statements the buyer confirmed at checkout once" do
        purchase.update!(withdrawal_consent_version: "2026-12-23", withdrawal_consent_at: "2026-12-24T10:00:00Z")
        purchase.create_artifacts_and_send_receipt!

        expect(items.first[:notes]).to contain_exactly(a_string_starting_with("You confirmed these two statements at checkout on Dec 24, 2026"))

        bundle.update!(combined_receipt_enabled: false)
        separate_items = described_class.new(Purchase.find(purchase.id), for_email: true).items_infos.map(&:props)
        expect(separate_items.map { _1[:notes].size }).to eq([1, 1])
      end

      it "shows one item per product when the setting or the feature is off" do
        purchase.create_artifacts_and_send_receipt!
        separate = ["Bundle Product 1", "Bundle Product 2"]

        bundle.update!(combined_receipt_enabled: false)
        expect(described_class.new(purchase.reload, for_email: true).items_infos.map { _1.props[:product][:name] }).to eq(separate)

        bundle.update!(combined_receipt_enabled: true)
        Feature.deactivate_user(:bundle_combined_receipt, seller)
        expect(described_class.new(purchase.reload, for_email: true).items_infos.map { _1.props[:product][:name] }).to eq(separate)
      end

      it "starts with an item for the bundle when it has a page with its own files" do
        bundle.update!(combined_receipt_enabled: false)
        create(:product_file, link: bundle)
        Feature.activate_user(:bundle_pages, seller)
        purchase.create_artifacts_and_send_receipt!

        expect(items.map { _1[:product][:name] }).to eq(["Bundle", "Bundle Product 1", "Bundle Product 2"])
        expect(items.first[:show_download_button]).to eq(true)
        expect(items.first[:custom_receipt_note]).to include("Welcome to the bundle")
      end

      it "shows one item per product when the bundle purchase has no download page to link to" do
        purchase.create_artifacts_and_send_receipt!
        purchase.url_redirect.destroy!

        expect(described_class.new(purchase.reload, for_email: true).items_infos.map { _1.props[:product][:name] }).to eq(["Bundle Product 1", "Bundle Product 2"])
      end

      it "keeps the line of the original content for a buyer from before the product became a bundle" do
        purchase.create_artifacts_and_send_receipt!
        bundle.bundle_products.update_all(created_at: 1.hour.from_now)

        items_infos = described_class.new(Purchase.find(purchase.id), for_email: true).items_infos
        expect(items_infos.map { _1.props[:product][:name] }).to eq(["Bundle", "Bundle Product 1", "Bundle Product 2"])
      end

      it "shows the gift receiver one item with a button" do
        gift = create(:gift, gift_note: "Enjoy!", giftee_email: "giftee@example.com", link: bundle)
        create(:purchase, link: bundle, seller:, gift_given: gift, is_gift_sender_purchase: true)
        receiver_purchase = create(:purchase, link: bundle, seller:, gift_received: gift, is_gift_receiver_purchase: true)
        receiver_purchase.create_artifacts_and_send_receipt!

        receiver_items = described_class.new(receiver_purchase, for_email: true).items_infos.map(&:props)
        expect(receiver_items.map { _1[:product][:name] }).to eq(["Bundle"])
        expect(receiver_items.first[:show_download_button]).to eq(true)
        expect(receiver_items.first[:included_attributes].pluck(:label)).to eq(["Bundle Product 1", "Bundle Product 2"])
      end

      it "leaves the other products of the order in place" do
        purchase.create_artifacts_and_send_receipt!
        other = create(:purchase, link: product, seller:)
        other.create_artifacts_and_send_receipt!
        charge = create(:charge, purchases: [purchase, other], seller:)

        expect(described_class.new(charge, for_email: true).items_infos.map { _1.props[:product][:name] }).to eq(["Bundle", product.name])
      end
    end

    describe "#footer_info" do
      it "returns a FooterInfo object" do
        expect(presenter.footer_info).to be_a(ReceiptPresenter::FooterInfo)
        expect(presenter.footer_info.send(:chargeable)).to eq(chargeable)
      end
    end
  end

  describe "For Charge" do
    let(:charge) { create(:charge, purchases: [purchase]) }
    let(:chargeable) { charge }

    describe "#charge_info" do
      it "returns a ChargeInfo object" do
        expect(presenter.charge_info).to be_a(ReceiptPresenter::ChargeInfo)
        expect(presenter.charge_info.send(:chargeable)).to eq(chargeable)
      end
    end

    describe "#payment_info" do
      it "returns a PaymentInfo object" do
        expect(presenter.payment_info).to be_a(ReceiptPresenter::PaymentInfo)
        expect(presenter.payment_info.send(:chargeable)).to eq(chargeable)
      end

      it "includes sales tax breakdown for Canada", :vcr do
        product = create(:product, price_cents: 200_00, native_type: "digital")

        purchase1 = create(:purchase_in_progress, link: product, was_product_recommended: true, recommended_by: "search", country: "Canada", state: "AB", ip_country: "Canada")
        charge1 = create(:charge)
        charge1.purchases << purchase1
        purchase2 = create(:purchase_in_progress, link: product, was_product_recommended: true, recommended_by: "search", country: "Canada", state: "BC", ip_country: "Canada")
        charge2 = create(:charge)
        charge2.purchases << purchase2
        purchase3 = create(:purchase_in_progress, link: product, was_product_recommended: true, recommended_by: "search", country: "Canada", state: "QC", ip_country: "Canada")
        charge3 = create(:charge)
        charge3.purchases << purchase3
        order = create(:order)
        order.charges << [charge1, charge2, charge3]
        order.purchases << [purchase1, purchase2, purchase3]

        Purchase.in_progress.find_each do |purchase|
          purchase.chargeable = create(:chargeable)
          purchase.process!
          purchase.update_balance_and_mark_successful!
        end

        presenter = described_class.new(charge1.reload, for_email: true)
        expect(presenter.payment_info.today_payment_attributes).to include({ label: "GST/HST", value: "$10" })
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "PST"))
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "QST"))
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "Sales tax"))

        presenter = described_class.new(charge2.reload, for_email: true)
        expect(presenter.payment_info.today_payment_attributes).to include({ label: "GST/HST", value: "$10" })
        expect(presenter.payment_info.today_payment_attributes).to include({ label: "PST", value: "$14" })
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "QST"))
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "Sales tax"))

        presenter = described_class.new(charge3.reload, for_email: true)
        expect(presenter.payment_info.today_payment_attributes).to include({ label: "GST/HST", value: "$10" })
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "PST"))
        expect(presenter.payment_info.today_payment_attributes).to include({ label: "QST", value: "$19.95" })
        expect(presenter.payment_info.today_payment_attributes).not_to include(hash_including(label: "Sales tax"))
      end
    end

    describe "#shipping_info" do
      it "returns a ShippingInfo object" do
        expect(presenter.shipping_info).to be_a(ReceiptPresenter::ShippingInfo)
        expect(presenter.shipping_info.send(:chargeable)).to eq(chargeable)
      end
    end

    describe "#items_infos" do
      it "returns an array" do
        expect(ReceiptPresenter::ItemInfo).to receive(:new).with(purchase, presentment_currency: anything, screen_seller_text: true, included_purchases: []).and_call_original
        purchases = presenter.items_infos
        expect(purchases.size).to eq(1)
        expect(purchases.first).to be_a(ReceiptPresenter::ItemInfo)
      end
    end

    describe "#recommended_products_info" do
      it "returns a RecommendedProductsInfo object" do
        expect(presenter.recommended_products_info).to be_a(ReceiptPresenter::RecommendedProductsInfo)
        expect(presenter.recommended_products_info.send(:chargeable)).to eq(chargeable)
      end
    end

    describe "#mail_subject" do
      it "returns mail subject" do
        expect(presenter.mail_subject).to eq("You bought The Works of Edgar Gumstein!")
      end
    end

    describe "#footer_info" do
      it "returns a FooterInfo object" do
        expect(presenter.footer_info).to be_a(ReceiptPresenter::FooterInfo)
        expect(presenter.footer_info.send(:chargeable)).to eq(chargeable)
      end
    end

    describe "#giftee_manage_subscription" do
      it "returns a GifteeManageSubscription object" do
        expect(presenter.giftee_manage_subscription).to be_a(ReceiptPresenter::GifteeManageSubscription)
        expect(presenter.giftee_manage_subscription.send(:chargeable)).to eq(chargeable)
      end
    end

    describe "#presentment_currency" do
      let(:purchase_two) { create(:purchase, link: product, seller:, price_cents: 999) }
      let(:purchase_three) { create(:purchase, link: product, seller:, price_cents: 499) }
      let(:charge) { create(:charge, purchases: [purchase, purchase_two, purchase_three]) }

      # Whether a receipt can be stated in the buyer's currency depends on every purchase's
      # refunds, so asking the question is not free. It is answered once for the document
      # and handed to every section, including each item line — otherwise a three-item
      # receipt would read all three purchases' refunds once per section plus once per line.
      it "asks each purchase once, no matter how many sections and item lines are rendered" do
        purchases = [purchase, purchase_two, purchase_three]
        allow(charge).to receive(:successful_purchases).and_return(purchases)
        allow(charge).to receive(:unbundled_purchases).and_return(purchases)
        asked = Hash.new(0)
        purchases.each do |purchase_on_charge|
          allow(purchase_on_charge).to receive(:document_presentment_display?).and_wrap_original do |original|
            asked[purchase_on_charge.id] += 1
            original.call
          end
        end

        presenter.charge_info.formatted_total_transaction_amount
        presenter.payment_info.today_payment_attributes
        presenter.items_infos.each(&:props)

        expect(asked.values.sum).to be_positive
        expect(asked.values).to all(be <= 1)
      end
    end
  end
end
