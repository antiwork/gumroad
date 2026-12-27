# frozen_string_literal: true

require "spec_helper"

describe DisputeEvidence::GenerateUncategorizedTextService, :vcr do
  let(:product) do
    create(
      :physical_product,
      name: "Sample product title at purchase time"
    )
  end

  let(:disputed_purchase) do
    create(
      :disputed_purchase,
      # Shipments only exist for orders that needed delivery (gumroad-private#1665), and the
      # shipping-tracking rows below are the point of this spec. A physical product also makes
      # the address fields required on the purchase.
      link: product,
      street_address: "123 Sample St",
      city: "San Francisco",
      state: "CA",
      country: "United States",
      zip_code: "12343",
      email: "customer@example.com",
      full_name: "Joe Doe",
      ip_state: "California",
      ip_country: "United States",
      credit_card_zipcode: "12345",
      stripe_fingerprint: "sample_fingerprint",
    )
  end

  let!(:other_undisputed_purchase) do
    create(
      :purchase,
      created_at: Date.parse("2023-12-31"),
      total_transaction_cents: 1299,
      email: "other_email@example.com",
      full_name: "John Doe",
      ip_state: "Oregon",
      ip_country: "United States",
      credit_card_zipcode: "99999",
      ip_address: "1.1.1.1",
      stripe_fingerprint: "sample_fingerprint",
    )
  end

  let(:uncategorized_text) { described_class.perform(disputed_purchase) }

  describe ".perform" do
    it "returns customer location, billing postal code, and previous purchases information" do
      expected_uncategorized_text = <<~TEXT.strip_heredoc.rstrip
        Device location: California, United States
        Billing postal code: 12345

        Previous undisputed purchase on Gumroad:
        2023-12-31 00:00:00 UTC, $12.99, John Doe, other_email@example.com, Billing postal code: 99999, Device location: 1.1.1.1, Oregon, United States
      TEXT
      expect(uncategorized_text).to eq(expected_uncategorized_text)
    end

    context "when the other purchase has a different fingerprint" do
      before do
        other_undisputed_purchase.update!(stripe_fingerprint: "other_fintgerprint")
      end

      it "does not include previous purchases information" do
        expected_uncategorized_text = <<~TEXT.strip_heredoc.rstrip
          Device location: California, United States
          Billing postal code: 12345
        TEXT
        expect(uncategorized_text).to eq(expected_uncategorized_text)
      end
    end

    it "lists no previous purchases when a PayPal purchase has no fingerprint to match" do
      other_undisputed_purchase.update!(stripe_fingerprint: nil, paypal_order_id: "sample_order_1")
      disputed_purchase = create(:purchase, stripe_fingerprint: nil, paypal_order_id: "sample_order_2")

      expect(described_class.perform(disputed_purchase)).to_not include("Previous undisputed")
    end

    # The seller reads this evidence in their own account.
    { "PayPal" => :merchant_account_paypal, "Stripe" => :merchant_account_stripe_connect }.each do |processor, merchant_account_factory|
      it "lists only the same seller's sales when the purchase was paid into the seller's own #{processor} account" do
        disputed_purchase = create(:physical_purchase, link: product, stripe_fingerprint: "sample_fingerprint",
                                                       merchant_account: create(merchant_account_factory, user: product.user))
        create(:purchase, link: create(:product, user: product.user), email: "same_seller@example.com", stripe_fingerprint: "sample_fingerprint")

        text = described_class.perform(disputed_purchase)
        expect(text).to include("Previous undisputed purchase on Gumroad:", "same_seller@example.com")
        expect(text).to_not include("other_email@example.com")
      end
    end

    it "lists other sellers' sales when the purchase was paid into a Stripe account that Gumroad manages for the seller" do
      disputed_purchase = create(:physical_purchase, link: product, stripe_fingerprint: "sample_fingerprint",
                                                     merchant_account: create(:merchant_account, user: product.user))

      expect(described_class.perform(disputed_purchase)).to include("other_email@example.com")
    end

    context "when the purchase was shipped with a tracking URL" do
      before do
        other_undisputed_purchase.update!(stripe_fingerprint: "other_fintgerprint")
        create(:shipment, purchase: disputed_purchase, tracking_url: "https://track.aftership.com/9400111899223197428490")
      end

      # The structured shipping fields only take a URL attributable to a known carrier, so an
      # unattributable one would otherwise be dropped from the single submission entirely.
      it "includes the tracking URL" do
        expected_uncategorized_text = <<~TEXT.strip_heredoc.rstrip
          Device location: California, United States
          Billing postal code: 12345
          Seller-provided shipment tracking URL: https://track.aftership.com/9400111899223197428490
        TEXT
        expect(uncategorized_text).to eq(expected_uncategorized_text)
      end
    end

    context "when the tracking URL is not one we can vouch for" do
      let(:shipment) { create(:shipment, purchase: disputed_purchase) }

      before { other_undisputed_purchase.update!(stripe_fingerprint: "other_fintgerprint") }

      # No controller validates this param, so the seam where the seller's text joins evidence
      # Stripe reads as ours has to hold on its own.
      it "omits a value carrying anything but a plain http(s) URL" do
        [
          # A newline would make the second line read as one of Gumroad's own evidence rows.
          "https://tools.usps.com/go/TrackConfirmAction?qtc_tLabels1=94001\nThe buyer confirmed delivery by phone.",
          "javascript:alert(1)",
          "file:///etc/passwd",
          "not a url at all",
          "https://user:secret@tools.usps.com/track",
          "https://tools.usps.com/go/TrackConfirmAction?qtc_tLabels1=#{"9" * 500}",
        ].each do |url|
          shipment.update_column(:tracking_url, url)
          expect(described_class.perform(disputed_purchase.reload)).to_not(include("shipment tracking URL"), "expected #{url.inspect} to be omitted")
        end
      end

      it "keeps a URL that only needed surrounding whitespace removed" do
        shipment.update_column(:tracking_url, "  https://track.aftership.com/94001  ")

        expect(described_class.perform(disputed_purchase.reload))
          .to include("Seller-provided shipment tracking URL: https://track.aftership.com/94001")
      end

      it "omits, rather than raising on, a value that is not valid UTF-8" do
        # Set in memory, NOT through the column: the utf8mb4 column drops the invalid byte on write,
        # so a saved-then-reloaded value is always valid and could never reach the guard. An unsaved
        # record is the only way the byte survives to `strip`, which raises
        # `Encoding::CompatibilityError` before any guard below it runs.
        shipment.tracking_url = "https://track.aftership.com/94001\xFF".dup.force_encoding("UTF-8")
        expect(shipment.tracking_url.valid_encoding?).to be(false)
        allow(disputed_purchase).to receive(:shipment).and_return(shipment)

        text = nil
        expect { text = described_class.perform(disputed_purchase) }.to_not raise_error
        expect(text).to include("Billing postal code: 12345")
        expect(text).to_not include("shipment tracking URL")
      end
    end

    context "when the purchase has no shipment" do
      before { other_undisputed_purchase.update!(stripe_fingerprint: "other_fintgerprint") }

      it "omits the tracking row" do
        expect(uncategorized_text).to_not include("shipment tracking URL")
        expect(uncategorized_text).to include("Billing postal code: 12345")
      end
    end

    # A shipment row predating Shipment's create-time gate can still hang off a digital purchase,
    # and its URL would be shipping evidence in a digital-product dispute.
    context "when the product never required shipping" do
      before do
        other_undisputed_purchase.update!(stripe_fingerprint: "other_fintgerprint")
        create(:shipment, purchase: disputed_purchase, tracking_url: "https://track.aftership.com/94001")
        product.update_columns(flags: 0, require_shipping: false)
      end

      it "omits the tracking row even though a shipment exists" do
        expect(disputed_purchase.reload.shipment).to be_present
        expect(uncategorized_text).to_not include("shipment tracking URL")
        expect(uncategorized_text).to include("Billing postal code: 12345")
      end
    end

    # The gate reads the product as at checkout, so a seller disabling shipping later cannot
    # erase the tracking URL for an order that genuinely shipped.
    context "when the seller disables shipping after the order shipped", :versioning do
      # Created ahead of the purchase so the product's own create-version cannot round into the
      # second after `purchase.created_at` and shadow the checkout-time reification.
      let(:product) do
        travel_to 1.hour.ago do
          create(:physical_product, name: "Sample product title at purchase time")
        end
      end

      before do
        other_undisputed_purchase.update!(stripe_fingerprint: "other_fintgerprint")
        create(:shipment, purchase: disputed_purchase, tracking_url: "https://track.aftership.com/94001")
        travel_to 1.hour.from_now do
          product.update!(is_physical: false, require_shipping: false)
        end
      end

      it "keeps the tracking row" do
        expect(uncategorized_text)
          .to include("Seller-provided shipment tracking URL: https://track.aftership.com/94001")
      end
    end
  end
end
