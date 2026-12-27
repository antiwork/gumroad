# frozen_string_literal: true

require "spec_helper"

describe DisputeEvidence::CreateFromDisputeService, :vcr, :versioning do
  let(:product) do
    travel_to 1.hour.ago do
      create(
        :physical_product,
        name: "Sample product title at purchase time"
      )
    end
  end

  let(:variant) { create(:variant, name: "Platinum", variant_category: create(:variant_category, link: product)) }

  let!(:disputed_purchase) do
    create(
      :disputed_purchase,
      email: "customer@example.com",
      full_name: "John Example",
      street_address: "123 Sample St",
      city: "San Francisco",
      state: "CA",
      country: "United States",
      zip_code: "12343",
      ip_state: "California",
      ip_country: "United States",
      credit_card_zipcode: "1234",
      link: product,
      url_redirect: create(:url_redirect),
      quantity: 2,
      variant_attributes: [variant]
    )
  end

  let!(:shipment) do
    create(
      :shipment,
      carrier: "UPS",
      tracking_number: "123456",
      purchase: disputed_purchase,
      ship_state: "shipped",
      shipped_at: DateTime.parse("2023-02-10 14:55:32")
    )
  end

  let!(:sample_image) { File.read(Rails.root.join("spec", "support", "fixtures", "test-small.jpg")) }

  before do
    create(:dispute_formalized, purchase: disputed_purchase)

    travel_to 1.hour.from_now do
      product.update!(
        name: "New product title",
        description: "New product description"
      )
    end
  end

  it "creates a dispute evidence" do
    allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform).with(disputed_purchase).and_return(sample_image)
    allow(DisputeEvidence::GenerateUncategorizedTextService).to(
      receive(:perform).with(disputed_purchase).and_return("Sample uncategorized text")
    )
    allow(DisputeEvidence::GenerateAccessActivityLogsService).to(
      receive(:perform).with(disputed_purchase, other_purchases: []).and_return("Sample activity logs")
    )
    dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

    expect(dispute_evidence.dispute).to eq(disputed_purchase.dispute)
    expect(dispute_evidence.purchased_at).to eq(disputed_purchase.created_at)
    expect(dispute_evidence.customer_purchase_ip).to eq(disputed_purchase.ip_address)
    expect(dispute_evidence.customer_email).to eq(disputed_purchase.email)
    expect(dispute_evidence.customer_name).to eq(disputed_purchase.full_name)
    # The card's own billing address never reaches us as structured data (gumroad-private#1665).
    expect(dispute_evidence.billing_address).to be_nil
    expect(dispute_evidence.shipping_address).to eq("123 Sample St, San Francisco, CA, 12343, United States")
    expect(dispute_evidence.shipped_at).to eq(shipment.shipped_at)
    expect(dispute_evidence.shipping_carrier).to eq("UPS")
    expect(dispute_evidence.shipping_tracking_number).to eq(shipment.tracking_number)

    expected_product_description = \
      "Product name: Sample product title at purchase time\n" +
      "Product as seen when purchased: #{Rails.application.routes.url_helpers.purchase_product_url(disputed_purchase.external_id, host: DOMAIN, protocol: PROTOCOL)}\n" +
      "Product type: physical product\n" +
      "Product variant: Platinum\n" +
      "Quantity purchased: 2\n" +
      "Receipt: #{Rails.application.routes.url_helpers.receipt_purchase_url(disputed_purchase.external_id, email: disputed_purchase.email, host: DOMAIN, protocol: PROTOCOL)}\n" +
      "Live product: #{disputed_purchase.link.long_url}"
    expect(dispute_evidence.product_description).to eq(expected_product_description)
    expect(dispute_evidence.uncategorized_text).to eq("Sample uncategorized text")
    expect(dispute_evidence.receipt_image).to be_attached
    expect(dispute_evidence.refund_policy_image).not_to be_attached
    expect(dispute_evidence.refund_policy_disclosure).to be_nil
    expect(dispute_evidence.cancellation_policy_image).not_to be_attached
    expect(dispute_evidence.cancellation_policy_disclosure).to be_nil
    expect(dispute_evidence.access_activity_log).to eq("Sample activity logs")
  end

  context "when the shipment carries only a tracking URL" do
    # No production path writes shipments.carrier or shipments.tracking_number — the dashboard and
    # both API endpoints set tracking_url and nothing else — so this, not the fixture above, is the
    # shape every real physical-goods dispute is built from.
    before do
      shipment.update!(carrier: nil, tracking_number: nil, tracking_url:)
      allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform).with(disputed_purchase).and_return(sample_image)
    end

    context "and the URL is a known carrier's tracking form" do
      let(:tracking_url) { "#{Shipment::CARRIER_TRACKING_URL_MAPPING["USPS"]}9400111899223197428490" }

      it "submits the carrier and number recovered from it" do
        dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

        expect(dispute_evidence.shipping_carrier).to eq("USPS")
        expect(dispute_evidence.shipping_tracking_number).to eq("9400111899223197428490")
      end
    end

    context "and the URL is not attributable to a carrier" do
      let(:tracking_url) { "https://track.aftership.com/9400111899223197428490" }

      it "leaves the structured fields empty rather than guessing" do
        dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

        expect(dispute_evidence.shipping_carrier).to be_nil
        expect(dispute_evidence.shipping_tracking_number).to be_nil
      end
    end
  end

  # A legacy row can carry a carrier with no number alongside a later seller-supplied URL from a
  # different carrier. Per-field fallback would submit that mismatched pair as one-shot evidence.
  context "when the shipment carries a stale carrier and a different carrier's URL" do
    before do
      shipment.update!(carrier: "FedEx", tracking_number: nil,
                       tracking_url: "#{Shipment::CARRIER_TRACKING_URL_MAPPING["USPS"]}9400111899223197428490")
      allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform).with(disputed_purchase).and_return(sample_image)
    end

    it "submits the pair recovered from the URL, not the stale carrier" do
      dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

      expect(dispute_evidence.shipping_carrier).to eq("USPS")
      expect(dispute_evidence.shipping_tracking_number).to eq("9400111899223197428490")
    end
  end

  context "when dispute is on a combined charge" do
    let(:purchase) do
      create(
        :purchase,
        total_transaction_cents: 20_00,
        chargeback_date: Date.today,
        email: "customer@example.com",
        full_name: "John Example",
        street_address: "123 Sample St",
        city: "San Francisco",
        state: "CA",
        country: "United States",
        zip_code: "12343",
        ip_state: "California",
        ip_country: "United States",
        credit_card_zipcode: "1234",
        link: product,
        url_redirect: create(:url_redirect),
        quantity: 2,
        variant_attributes: [variant]
      )
    end

    let(:charge) do
      charge = create(:charge)
      charge.purchases << create(:purchase, total_transaction_cents: 10_00, email: "customer@example.com")
      charge.purchases << purchase
      charge.purchases << create(:purchase, total_transaction_cents: 5_00, email: "customer@example.com")
      charge
    end

    let(:shipment) do
      create(
        :shipment,
        carrier: "UPS",
        tracking_number: "123456",
        purchase:,
        ship_state: "shipped",
        shipped_at: DateTime.parse("2023-02-10 14:55:32")
      )
    end

    let(:dispute) { create(:dispute_on_charge, charge:) }

    before do
      expect(charge.purchase_for_dispute_evidence).to eq purchase

      allow(DisputeEvidence::GenerateUncategorizedTextService).to(
        receive(:perform).with(purchase).and_return("Sample uncategorized text")
      )
      allow(DisputeEvidence::GenerateAccessActivityLogsService).to(
        receive(:perform).with(purchase, other_purchases: anything).and_return("Sample activity logs")
      )
      allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform).with(purchase).and_return(sample_image)
    end

    it "creates a dispute evidence" do
      dispute_evidence = DisputeEvidence.create_from_dispute!(dispute)

      expect(dispute_evidence.dispute).to eq(charge.dispute)
      expect(dispute_evidence.purchased_at).to eq(purchase.created_at)
      expect(dispute_evidence.customer_purchase_ip).to eq(purchase.ip_address)
      expect(dispute_evidence.customer_email).to eq(purchase.email)
      expect(dispute_evidence.customer_name).to eq(purchase.full_name)
      # The card's own billing address never reaches us as structured data (gumroad-private#1665).
      expect(dispute_evidence.billing_address).to be_nil
      expect(dispute_evidence.shipping_address).to eq("123 Sample St, San Francisco, CA, 12343, United States")
      expect(dispute_evidence.shipped_at).to eq(shipment.shipped_at)
      expect(dispute_evidence.shipping_carrier).to eq("UPS")
      expect(dispute_evidence.shipping_tracking_number).to eq(shipment.tracking_number)

      other_purchases = charge.purchases.reject { _1.id == purchase.id }
      product_description = \
      "Product name: Sample product title at purchase time\n" +
          "Product as seen when purchased: #{Rails.application.routes.url_helpers.purchase_product_url(purchase.external_id, host: DOMAIN, protocol: PROTOCOL)}\n" +
          "Product type: physical product\n" +
          "Product variant: Platinum\n" +
          "Quantity purchased: 2\n" +
          "Receipt: #{Rails.application.routes.url_helpers.receipt_purchase_url(purchase.external_id, email: purchase.email, host: DOMAIN, protocol: PROTOCOL)}\n" +
          "Live product: #{purchase.link.long_url}\n" +
          "\n" +
          "This charge also covers 2 other items:\n" +
          "Product name: #{other_purchases[0].link.name}\n" +
          "Product name: #{other_purchases[1].link.name}"
      expect(dispute_evidence.product_description).to eq(product_description)

      expect(dispute_evidence.uncategorized_text).to eq("Sample uncategorized text")

      expect(dispute_evidence.receipt_image).to be_attached
      expect(dispute_evidence.refund_policy_image).not_to be_attached
      expect(dispute_evidence.refund_policy_disclosure).to be_nil
      expect(dispute_evidence.cancellation_policy_image).not_to be_attached
      expect(dispute_evidence.cancellation_policy_disclosure).to be_nil
      expect(dispute_evidence.access_activity_log).to eq("Sample activity logs")
    end
  end

  context "when the purchase has a refund policy" do
    let(:url) do
      Rails.application.routes.url_helpers.purchase_product_url(
        disputed_purchase.external_id,
        host: DOMAIN,
        protocol: PROTOCOL,
        anchor: nil,
      )
    end
    let(:sample_image) { File.read(Rails.root.join("spec", "support", "fixtures", "test-small.jpg")) }

    before do
      disputed_purchase.create_purchase_refund_policy!(
        title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30],
        max_refund_period_in_days: 30,
        fine_print: "This is the fine print."
      )

      allow(DisputeEvidence::GenerateRefundPolicyImageService)
        .to receive(:perform).with(url:, mobile_purchase: false, open_fine_print_modal: false, max_size_allowed: anything)
        .and_return sample_image
      allow(DisputeEvidence::GenerateUncategorizedTextService).to(
        receive(:perform).with(disputed_purchase).and_return("Sample uncategorized text")
      )
      allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform).with(disputed_purchase).and_return(sample_image)
    end

    it "attaches refund policy image" do
      dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

      expect(dispute_evidence.refund_policy_image).to be_attached
    end

    context "when the refund policy image is too big" do
      before do
        allow(DisputeEvidence::GenerateRefundPolicyImageService).to receive(:perform).and_raise(DisputeEvidence::GenerateRefundPolicyImageService::ImageTooLargeError)
      end

      it "doesn't attach refund policy image" do
        dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

        expect(dispute_evidence.refund_policy_image).not_to be_attached
      end
    end

    context "when the refund policy image generation raises an unexpected error" do
      let(:js_error) do
        Selenium::WebDriver::Error::JavascriptError.new("javascript error: Cannot read properties of null (reading 'parentElement')")
      end

      before do
        allow(DisputeEvidence::GenerateRefundPolicyImageService).to receive(:perform).and_raise(js_error)
      end

      it "still creates the dispute evidence without the refund policy image" do
        expect(ErrorNotifier).to receive(:notify).with(js_error, context: hash_including(purchase_id: disputed_purchase.id))

        dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

        expect(dispute_evidence).to be_persisted
        expect(dispute_evidence.refund_policy_image).not_to be_attached
        expect(dispute_evidence.receipt_image).to be_attached
      end
    end

    context "when there is a view event before the purchase" do
      let!(:event) do
        disputed_purchase.events.create!(
          event_name: Event::NAME_PRODUCT_REFUND_POLICY_FINE_PRINT_VIEW,
          link_id: disputed_purchase.link_id,
          browser_guid: disputed_purchase.browser_guid,
          created_at: disputed_purchase.created_at - 1.second
        )
      end
      let(:url) do
        Rails.application.routes.url_helpers.purchase_product_url(
          disputed_purchase.external_id,
          host: DOMAIN,
          protocol: PROTOCOL,
          anchor: "refund-policy"
        )
      end
      let(:open_fine_print_modal) { true }

      before do
        allow(DisputeEvidence::GenerateRefundPolicyImageService)
          .to receive(:perform).with(url:, mobile_purchase: false, open_fine_print_modal:, max_size_allowed: anything)
          .and_return sample_image
      end

      it "generates refund policy disclosure" do
        dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

        expect(dispute_evidence.refund_policy_disclosure).to eq(
        "The refund policy modal has been viewed by the customer 1 time before the purchase was made at #{disputed_purchase.created_at}.\n" \
        "Timestamp information of the view: #{event.created_at}\n\n" \
        "Internal browser GUID for reference: #{disputed_purchase.browser_guid}"
        )
      end

      { "PayPal" => :merchant_account_paypal, "Stripe" => :merchant_account_stripe_connect }.each do |processor, merchant_account_factory|
        context "when the purchase was paid into the seller's own #{processor} account" do
          let(:disputed_purchase) do
            create(:physical_purchase, link: product, variant_attributes: [variant],
                                       merchant_account: create(merchant_account_factory, user: product.user))
          end

          it "leaves out the browser GUID, which the seller could read there" do
            dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

            expect(dispute_evidence.refund_policy_disclosure).to eq(
              "The refund policy modal has been viewed by the customer 1 time before the purchase was made at #{disputed_purchase.created_at}.\n" \
              "Timestamp information of the view: #{event.created_at}"
            )
          end
        end
      end
    end
  end

  context "#find_refund_policy_fine_print_view_events" do
    let(:service_instance) { described_class.new(disputed_purchase.dispute) }
    let(:events) { service_instance.send(:find_refund_policy_fine_print_view_events, disputed_purchase) }

    before do
      allow(DisputeEvidence::GenerateUncategorizedTextService).to(
        receive(:perform).with(disputed_purchase).and_return("Sample uncategorized text")
      )
      allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform).with(disputed_purchase).and_return(sample_image)
    end

    context "when there are no events" do
      it "returns empty array" do
        expect(events.count).to eq(0)
      end
    end

    context "when there is one eligible event" do
      let!(:event) do
        disputed_purchase.events.create!(
          event_name: Event::NAME_PRODUCT_REFUND_POLICY_FINE_PRINT_VIEW,
          link_id: disputed_purchase.link_id,
          browser_guid: disputed_purchase.browser_guid,
          created_at: disputed_purchase.created_at - 1.second
        )
      end

      it "returns an array with the event" do
        expect(events).to eq([event])
      end
    end

    context "when the event belongs to a different product" do
      let(:another_purchase) { create(:purchase) }
      let!(:event) do
        another_purchase.events.create!(
          event_name: Event::NAME_PRODUCT_REFUND_POLICY_FINE_PRINT_VIEW,
          link_id: another_purchase.link_id,
          browser_guid: another_purchase.browser_guid,
          created_at: another_purchase.created_at + 1.second
        )
      end

      it "doesn't include the event" do
        expect(events.count).to eq(0)
      end
    end

    context "when the event has a different browser guid" do
      let!(:event) do
        disputed_purchase.events.create!(
          event_name: Event::NAME_PRODUCT_REFUND_POLICY_FINE_PRINT_VIEW,
          link_id: disputed_purchase.link_id,
          browser_guid: "other_guid",
          created_at: disputed_purchase.created_at - 1.second
        )
      end

      it "doesn't include the event" do
        expect(events.count).to eq(0)
      end
    end

    context "when the view event is done after the purchase" do
      let!(:event) do
        disputed_purchase.events.create!(
          event_name: Event::NAME_PRODUCT_REFUND_POLICY_FINE_PRINT_VIEW,
          link_id: disputed_purchase.link_id,
          browser_guid: disputed_purchase.browser_guid,
          created_at: disputed_purchase.created_at + 1.second
        )
      end

      it "doesn't include the event" do
        expect(events.count).to eq(0)
      end
    end
  end

  describe "#mobile_purchase?" do
    let(:service_instance) { described_class.new(disputed_purchase.dispute) }

    context "when purchase.is_mobile is false" do
      before { disputed_purchase.update!(is_mobile: false) }

      it "returns false" do
        expect(service_instance.send(:mobile_purchase?)).to eq(false)
      end
    end

    context "when purchase.is_mobile is empty" do
      before { disputed_purchase.update!(is_mobile: "") }

      it "returns false" do
        expect(service_instance.send(:mobile_purchase?)).to eq(false)
      end
    end

    context "when purchase.is_mobile is 1" do
      before { disputed_purchase.update!(is_mobile: 1) }

      it "returns true" do
        expect(service_instance.send(:mobile_purchase?)).to eq(true)
      end
    end
  end

  # gumroad-private#1665: the evidence submitted to the card network must describe the transaction
  # as it happened, not the seller's current view of it.
  describe "provenance of the submitted buyer details" do
    before do
      allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform).and_return(sample_image)
      allow(DisputeEvidence::GenerateUncategorizedTextService).to receive(:perform).and_return("text")
      allow(DisputeEvidence::GenerateAccessActivityLogsService).to receive(:perform).and_return("logs")
    end

    it "submits the buyer identity and address as at checkout, not the seller's later edits" do
      travel_to 1.hour.from_now do
        disputed_purchase.update!(
          email: "seller-changed@example.com",
          full_name: "Edited Name",
          street_address: "999 Edited Ave",
          city: "Edited City",
          state: "NY",
          zip_code: "99999"
        )
      end

      dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

      expect(dispute_evidence.customer_email).to eq("customer@example.com")
      expect(dispute_evidence.customer_name).to eq("John Example")
      expect(dispute_evidence.shipping_address).to eq("123 Sample St, San Francisco, CA, 12343, United States")
    end

    it "falls back to the live purchase when nothing edited it after checkout" do
      # The `create` version is not a later edit: `version_at` selects the first version created
      # strictly AFTER the timestamp, and this one shares the purchase's own `created_at`.
      expect(disputed_purchase.versions.map(&:event)).to eq(["create"])

      dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

      expect(dispute_evidence.customer_email).to eq(disputed_purchase.email)
      expect(dispute_evidence.customer_name).to eq(disputed_purchase.full_name)
      expect(dispute_evidence.shipping_address).to eq("123 Sample St, San Francisco, CA, 12343, United States")
    end

    it "never submits a shipping address in the billing_address slot" do
      dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

      expect(dispute_evidence.billing_address).to be_nil
      expect(dispute_evidence.shipping_address).to be_present
    end

    context "when a shipment sits on a product that never required shipping" do
      # Reachable in production: `Shipment` gated creation only from #1665 onward, so legacy rows
      # hang off digital purchases. The product is digital at checkout, so the shipment must not
      # count — `save!(validate: false)` is how such a row exists at all.
      let(:product) do
        travel_to 1.hour.ago do
          create(:product, name: "Sample product title at purchase time")
        end
      end

      let!(:shipment) do
        build(
          :shipment,
          carrier: "UPS",
          tracking_number: "123456",
          purchase: disputed_purchase,
          ship_state: "shipped",
          shipped_at: DateTime.parse("2023-02-10 14:55:32")
        ).tap { _1.save!(validate: false) }
      end

      it "omits all shipping evidence" do
        dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

        expect(dispute_evidence.shipping_address).to be_nil
        expect(dispute_evidence.shipped_at).to be_nil
        expect(dispute_evidence.shipping_carrier).to be_nil
        expect(dispute_evidence.shipping_tracking_number).to be_nil
      end
    end

    context "when the seller disables shipping after the order shipped" do
      before do
        travel_to 2.hours.from_now do
          disputed_purchase.link.update!(is_physical: false, require_shipping: false)
        end
      end

      it "keeps the shipping evidence as at checkout" do
        dispute_evidence = DisputeEvidence.create_from_dispute!(disputed_purchase.dispute)

        expect(dispute_evidence.shipping_address).to eq("123 Sample St, San Francisco, CA, 12343, United States")
        expect(dispute_evidence.shipped_at).to eq(shipment.shipped_at)
        expect(dispute_evidence.shipping_carrier).to eq("UPS")
        expect(dispute_evidence.shipping_tracking_number).to eq("123456")
      end
    end
  end

  describe "structured shipping slots on a combined charge" do
    let(:digital_product) { create(:product, name: "Digital headliner") }
    let(:physical_product) { create(:physical_product, name: "Shipped sibling") }

    # The representative: highest amount, so purchase_for_dispute_evidence picks it, and digital,
    # so it has no shipment at all.
    let(:representative) do
      create(:purchase, total_transaction_cents: 100_00, link: digital_product, email: "customer@example.com")
    end

    let(:shipped_sibling) do
      create(
        :purchase,
        total_transaction_cents: 10_00,
        link: physical_product,
        email: "customer@example.com",
        full_name: "John Example",
        street_address: "500 Sibling Way",
        city: "Oakland",
        state: "CA",
        zip_code: "94607",
        country: "United States"
      )
    end

    let!(:sibling_shipment) do
      create(
        :shipment,
        carrier: "UPS",
        tracking_number: "1Z999AA10123456784",
        purchase: shipped_sibling,
        ship_state: "shipped",
        shipped_at: DateTime.parse("2023-02-10 14:55:32")
      )
    end

    let(:charge) do
      charge = create(:charge)
      charge.purchases << shipped_sibling
      charge.purchases << representative
      charge
    end

    let(:dispute) { create(:dispute_on_charge, charge:) }

    before do
      expect(charge.purchase_for_dispute_evidence).to eq representative
      allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform).and_return(sample_image)
      allow(DisputeEvidence::GenerateUncategorizedTextService).to receive(:perform).and_return("text")
      allow(DisputeEvidence::GenerateAccessActivityLogsService).to receive(:perform).and_return("logs")
    end

    it "fills all four slots from the sibling that shipped, not the unshipped representative" do
      dispute_evidence = DisputeEvidence.create_from_dispute!(dispute)

      expect(dispute_evidence.shipped_at).to eq(sibling_shipment.shipped_at)
      expect(dispute_evidence.shipping_carrier).to eq("UPS")
      expect(dispute_evidence.shipping_tracking_number).to eq("1Z999AA10123456784")
      expect(dispute_evidence.shipping_address).to eq("500 Sibling Way, Oakland, CA, 94607, United States")
    end

    context "when the representative itself shipped" do
      let(:representative) do
        create(
          :purchase,
          total_transaction_cents: 100_00,
          link: create(:physical_product, name: "Shipped headliner"),
          email: "customer@example.com",
          full_name: "John Example",
          street_address: "1 Representative Rd",
          city: "Berkeley",
          state: "CA",
          zip_code: "94702",
          country: "United States"
        )
      end

      let!(:representative_shipment) do
        create(
          :shipment,
          carrier: "FedEx",
          tracking_number: "123456789012",
          purchase: representative,
          ship_state: "shipped",
          shipped_at: DateTime.parse("2023-03-01 09:00:00")
        )
      end

      it "keeps the representative's shipment rather than preferring a sibling" do
        dispute_evidence = DisputeEvidence.create_from_dispute!(dispute)

        expect(dispute_evidence.shipping_carrier).to eq("FedEx")
        expect(dispute_evidence.shipping_tracking_number).to eq("123456789012")
        expect(dispute_evidence.shipped_at).to eq(representative_shipment.shipped_at)
        expect(dispute_evidence.shipping_address).to eq("1 Representative Rd, Berkeley, CA, 94702, United States")
      end
    end

    context "when no constituent shipped" do
      let!(:sibling_shipment) { nil }
      let(:shipped_sibling) { create(:purchase, total_transaction_cents: 10_00, link: digital_product, email: "customer@example.com") }

      it "leaves every slot empty" do
        dispute_evidence = DisputeEvidence.create_from_dispute!(dispute)

        expect(dispute_evidence.shipping_address).to be_nil
        expect(dispute_evidence.shipped_at).to be_nil
        expect(dispute_evidence.shipping_carrier).to be_nil
        expect(dispute_evidence.shipping_tracking_number).to be_nil
      end
    end

    # 110 of the 122 disputed charges holding a shipment select a row the seller created and never
    # marked shipped, which in production carries no carrier and no tracking either. Filling the
    # address slot off it asserts delivery to the network with nothing behind it.
    context "when the only shipment is still pending" do
      let!(:sibling_shipment) do
        create(
          :shipment,
          carrier: nil,
          tracking_number: nil,
          purchase: shipped_sibling,
          ship_state: "not_shipped",
          shipped_at: nil
        )
      end

      it "leaves every slot empty rather than claiming an unsubstantiated delivery" do
        dispute_evidence = DisputeEvidence.create_from_dispute!(dispute)

        expect(dispute_evidence.shipping_address).to be_nil
        expect(dispute_evidence.shipped_at).to be_nil
        expect(dispute_evidence.shipping_carrier).to be_nil
        expect(dispute_evidence.shipping_tracking_number).to be_nil
      end
    end

    context "when a pending sibling is ordered before one that shipped" do
      # The outer sibling_shipment is a let!, so shipped_sibling always exists before anything
      # defined here. Both sibling purchases are therefore built in one hook, in the order the case
      # needs: the pending row has to sort first for presence-only selection to have preferred it.
      let(:pending_sibling) { siblings.first }
      let(:shipped_sibling) { siblings.last }

      let(:siblings) do
        pending = create(
          :purchase,
          total_transaction_cents: 5_00,
          link: create(:physical_product, name: "Pending sibling"),
          email: "customer@example.com",
          full_name: "John Example",
          street_address: "1 Pending Pl",
          city: "Fresno",
          state: "CA",
          zip_code: "93701",
          country: "United States"
        )
        shipped = create(
          :purchase,
          total_transaction_cents: 10_00,
          link: physical_product,
          email: "customer@example.com",
          full_name: "John Example",
          street_address: "500 Sibling Way",
          city: "Oakland",
          state: "CA",
          zip_code: "94607",
          country: "United States"
        )
        [pending, shipped]
      end

      let!(:pending_shipment) do
        create(:shipment, carrier: "USPS", tracking_number: "9400100000000000000000",
                          purchase: pending_sibling, ship_state: "not_shipped", shipped_at: nil)
      end

      let(:charge) do
        charge = create(:charge)
        charge.purchases << pending_sibling
        charge.purchases << shipped_sibling
        charge.purchases << representative
        charge
      end

      it "skips the pending row and submits the sibling that actually shipped" do
        # Without this the case is vacuous: the pending row has to sort first for the old
        # presence-only selection to have preferred it.
        expect(pending_sibling.id).to be < shipped_sibling.id

        dispute_evidence = DisputeEvidence.create_from_dispute!(dispute)

        expect(dispute_evidence.shipped_at).to eq(sibling_shipment.shipped_at)
        expect(dispute_evidence.shipping_carrier).to eq("UPS")
        expect(dispute_evidence.shipping_tracking_number).to eq("1Z999AA10123456784")
        expect(dispute_evidence.shipping_address).to eq("500 Sibling Way, Oakland, CA, 94607, United States")
      end
    end
  end

  describe "gift orders" do
    let(:gift) { create(:gift) }
    let(:gifter_purchase) { create(:purchase, link: create(:product), gift_given: gift, is_gift_sender_purchase: true) }
    let(:dispute) { create(:dispute_on_charge, charge: create(:charge, purchases: [gifter_purchase])) }

    before do
      create(:purchase, link: gifter_purchase.link, gift_received: gift, is_gift_receiver_purchase: true)
      allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform).and_return(nil)
    end

    it "includes the giftee purchase in the access activity log" do
      giftee_purchase = gift.reload.giftee_purchase
      expect(DisputeEvidence::GenerateAccessActivityLogsService).to receive(:perform)
        .with(gifter_purchase, other_purchases: [giftee_purchase]).and_return("log")

      expect(DisputeEvidence.create_from_dispute!(dispute).access_activity_log).to eq("log")
    end

    it "includes the giftee purchases of every disputed purchase in a combined charge" do
      senders = 2.times.map do |i|
        sender = create(:purchase, link: create(:product), gift_given: create(:gift), is_gift_sender_purchase: true)
        receiver = create(:purchase, link: sender.link, gift_received: sender.gift_given, is_gift_receiver_purchase: true)
        create(:consumption_event, purchase: receiver, ip_address: "9.9.9.#{i}")
        sender
      end
      combined_dispute = create(:dispute_on_charge, charge: create(:charge, purchases: senders))

      log = DisputeEvidence.create_from_dispute!(combined_dispute).access_activity_log

      expect(log).to include("9.9.9.0", "9.9.9.1")
    end

    it "logs the recipient's first view of a gifted rental",
       vcr: { cassette_name: "DisputeEvidence_CreateFromDisputeService/gift_orders/includes_the_giftee_purchase_in_the_access_activity_log" } do
      gifter_purchase.link.update!(name: "Gifted Rental")
      giftee_purchase = gift.reload.giftee_purchase
      giftee_purchase.create_url_redirect!
      giftee_purchase.url_redirect.update!(rental_first_viewed_at: DateTime.parse("2024-05-09"))

      log = DisputeEvidence.create_from_dispute!(dispute).access_activity_log

      expect(log).to include("The rented content (\"Gifted Rental\") was first viewed at 2024-05-09 00:00:00 UTC.")
    end
  end
end
