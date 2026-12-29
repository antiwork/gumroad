# frozen_string_literal: true

describe InvoicePresenter::OrderInfo do
  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller) }
  # The purchase factory attaches Gumroad's own Stripe merchant account, and a paid
  # purchase fails validation without one, so make sure it exists.
  let!(:merchant_account) do
    MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
      create(:merchant_account, user: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id)
  end
  let(:purchase) do
    create(
      :purchase,
      email: "customer@example.com",
      link: product,
      seller:,
      merchant_account:,
      price_cents: 14_99,
      created_at: DateTime.parse("January 1, 2023")
    )
  end
  let(:address_fields) do
    {
      full_name: "Customer Name",
      street_address: "1234 Main St",
      city: "City",
      state: "State",
      zip_code: "12345",
      country: "United States"
    }
  end
  let(:additional_notes) { "Here is the note!\nIt has multiple lines." }
  let(:business_vat_id) { "VAT12345" }
  let!(:purchase_sales_tax_info) do
    purchase.create_purchase_sales_tax_info!(
      country_code: Compliance::Countries::USA.alpha2
    )
  end
  let(:presenter) { described_class.new(chargeable, address_fields:, additional_notes:, business_vat_id:) }

  RSpec.shared_examples "chargeable" do
    describe "#heading" do
      context "when is not direct to australian customer" do
        it "returns Invoice" do
          expect(presenter.heading).to eq("Invoice")
        end
      end

      context "when is direct to australian customer" do
        it "returns Receipt" do
          allow(chargeable).to receive(:is_direct_to_australian_customer?).and_return(true)
          expect(presenter.heading).to eq("Receipt")
        end
      end
    end

    describe "#pdf_attributes" do
      before do
        purchase.update!(was_purchase_taxable: true, tax_cents: 100)
      end

      it "returns an Array of attributes" do
        expect(presenter.pdf_attributes).to eq(
          [
            {
              label: "Date",
              value: "Jan 1, 2023",
            },
            {
              label: "Order number",
              value: purchase.external_id_numeric.to_s,
            },
            {
              label: "To",
              value: "Customer Name<br>1234 Main St<br>City, State, 12345<br>United States"
            },
            {
              label: "Additional notes",
              value: "<p>Here is the note!\n<br />It has multiple lines.</p>",
            },
            {
              label: "VAT ID",
              value: "VAT12345",
            },
            {
              label: nil,
              value: "Reverse Charge - You are required to account for the VAT",
            },
            {
              label: "Email",
              value: "customer@example.com",
            },
            {
              label: "Item purchased",
              value: nil,
            },
            {
              label: "The Works of Edgar Gumstein",
              value: "$14.99",
            },
            {
              label: "Sales tax (included)",
              value: "$1",
            },
            {
              label: "Payment Total",
              value: "$14.99",
            },
            {
              label: "Payment method",
              value: "VISA *4062",
            }
          ]
        )
      end

      context "when the purchase is fully refunded" do
        before do
          purchase.update!(stripe_refunded: true)
          create(:refund, purchase:, amount_cents: purchase.price_cents, gumroad_tax_cents: 0, created_at: DateTime.parse("February 1, 2023"))
        end

        it "shows a zero payment total" do
          expect(presenter.pdf_attributes).to include(
            {
              label: "Payment Total",
              value: "$0",
            }
          )
        end

        it "shows the refund status" do
          expect(presenter.pdf_attributes).to include(
            {
              label: "Refund status",
              value: "Fully refunded on Feb 1, 2023",
            }
          )
        end
      end

      context "when the purchase is partially refunded" do
        before do
          purchase.update!(stripe_partially_refunded: true)
          create(:refund, purchase:, amount_cents: 5_00, gumroad_tax_cents: 0, created_at: DateTime.parse("February 1, 2023"))
        end

        it "shows the refund status" do
          expect(presenter.pdf_attributes).to include(
            {
              label: "Refund status",
              value: "Partially refunded on Feb 1, 2023",
            }
          )
        end
      end

      context "when the purchase is not refunded" do
        it "omits the refund status" do
          expect(presenter.pdf_attributes.map { _1[:label] }).not_to include("Refund status")
        end
      end

      context "when country is Australia" do
        before do
          purchase.update!(gumroad_tax_cents: 100, was_purchase_taxable: true)
          purchase_sales_tax_info.update!(country_code: Compliance::Countries::AUS.alpha2)
        end

        it "returns correct business VAT ID label" do
          expect(presenter.pdf_attributes).to include(
            {
              label: "ABN ID",
              value: "VAT12345",
            }
          )
        end
      end

      context "when country is Singapore" do
        before do
          purchase.update!(gumroad_tax_cents: 100, was_purchase_taxable: true)
          purchase_sales_tax_info.update!(country_code: Compliance::Countries::SGP.alpha2)
        end

        it "returns correct business VAT ID label" do
          expect(presenter.pdf_attributes).to include(
            {
              label: "GST ID",
              value: "VAT12345",
            }
          )
        end
      end

      context "when broader country support keeps the submitted business id without refunding tax" do
        let(:business_vat_id) { "DE123456789" }
        let(:presenter) do
          described_class.new(
            chargeable,
            address_fields:,
            additional_notes:,
            business_vat_id:,
            business_vat_id_country_code: "DE",
            show_reverse_charge_note: false
          )
        end

        before do
          purchase.update!(gumroad_tax_cents: 100, was_purchase_taxable: true)
          purchase_sales_tax_info.update!(country_code: Compliance::Countries::AUS.alpha2)
        end

        it "uses the submitted country label and omits the reverse charge note" do
          expect(presenter.pdf_attributes).to include(
            {
              label: "VAT ID",
              value: "DE123456789",
            }
          )
          expect(presenter.pdf_attributes).not_to include(
            {
              label: nil,
              value: "Reverse Charge - You are required to account for the GST",
            }
          )
        end
      end

      context "when business_name is provided" do
        let(:presenter) { described_class.new(chargeable, address_fields:, additional_notes:, business_vat_id:, business_name: "Acme Corp") }

        it "inserts the business name in the To block after the full name" do
          expect(presenter.pdf_attributes).to include(
            {
              label: "To",
              value: "Customer Name<br>Acme Corp<br>1234 Main St<br>City, State, 12345<br>United States"
            }
          )
        end
      end

      context "when business_name is blank" do
        let(:presenter) { described_class.new(chargeable, address_fields:, additional_notes:, business_vat_id:, business_name: "  ") }

        it "omits the business name from the To block" do
          expect(presenter.pdf_attributes).to include(
            {
              label: "To",
              value: "Customer Name<br>1234 Main St<br>City, State, 12345<br>United States"
            }
          )
        end
      end
    end

    describe "#form_attributes" do
      # Keyword arguments are not passed for the form page
      let(:presenter) { described_class.new(chargeable, address_fields: nil, additional_notes: nil, business_vat_id: nil) }

      it "returns an Array of attributes" do
        expect(presenter.form_attributes).to eq(
          [
            {
              label: "Email",
              value: "customer@example.com",
            },
            {
              label: "Item purchased",
              value: nil,
            },
            {
              label: "The Works of Edgar Gumstein",
              value: "$14.99",
            },
            {
              label: "Payment Total",
              value: "$14.99",
            },
            {
              label: "Payment method",
              value: "VISA *4062",
            }
          ]
        )
      end

      context "with business_vat_id already provided" do
        before do
          purchase.update!(gumroad_tax_cents: 100, was_purchase_taxable: true)
          purchase_sales_tax_info.update!(business_vat_id:)
        end

        it "includes VAT ID attributes" do
          expect(presenter.form_attributes).to include(
            {
              label: "VAT ID",
              value: business_vat_id
            }
          )
          expect(presenter.form_attributes).to include(
            {
              label: nil,
              value: "Reverse Charge - You are required to account for the VAT"
            }
          )
        end
      end
    end
  end

  describe "for Purchase" do
    let(:chargeable) { purchase }

    it_behaves_like "chargeable"

    context "when the listed price includes the tax" do
      before do
        purchase.update!(
          was_priced_tax_inclusive: true,
          was_purchase_taxable: true,
          zip_tax_rate: create(:zip_tax_rate, country: "DE", state: nil, zip_code: nil, combined_rate: 0.2, is_seller_responsible: false),
          displayed_price_cents: 10_00,
          price_cents: 8_33,
          gumroad_tax_cents: 1_67,
          total_transaction_cents: 10_00
        )
      end

      it "states the listed price, the tax inside it and a total equal to the listed price" do
        expect(presenter.pdf_attributes).to include(
          { label: product.name, value: "$10" },
          { label: "VAT (20%, included)", value: "$1.67" },
          { label: "Payment Total", value: "$10" }
        )
      end

      it "takes the tax out of the price after it was refunded to a business" do
        create(:refund, purchase:, amount_cents: 0, gumroad_tax_cents: 1_67, total_transaction_cents: 1_67)
        purchase.reload

        expect(presenter.pdf_attributes).to include(
          { label: product.name, value: "$8.33" },
          { label: "VAT (20%, included)", value: "$0" },
          { label: "Payment Total", value: "$8.33" }
        )
      end
    end

    context "when the purchase was charged in the buyer's own currency" do
      let(:charge) { create(:charge, seller:, purchases: [purchase]) }
      let(:charge_presentment) { create(:charge_presentment, charge:, presentment_total_cents: 24_98) }
      let!(:purchase_presentment) do
        create(:purchase_presentment,
               purchase:,
               charge_presentment:,
               presentment_currency: Currency::EUR,
               presentment_price_cents: 21_80,
               presentment_tip_cents: 0,
               presentment_seller_tax_cents: 0,
               presentment_gumroad_tax_cents: 3_18,
               presentment_shipping_cents: 0,
               presentment_total_cents: 24_98)
      end

      before do
        purchase.update!(
          was_purchase_taxable: true,
          gumroad_tax_cents: 254,
          displayed_price_cents: 17_44,
          price_cents: 17_44,
          total_transaction_cents: 17_44 + 254
        )
      end

      it "states the tax line and the payment total in the buyer's currency" do
        expect(presenter.pdf_attributes).to include(
          { label: "Sales tax (included)", value: "€3.18" },
          { label: "Payment Total", value: "€24.98" }
        )
      end

      context "when the VAT was refunded on its own" do
        before do
          create(:refund,
                 purchase:,
                 amount_cents: 0,
                 gumroad_tax_cents: 254,
                 total_transaction_cents: 254,
                 presentment_currency: Currency::EUR,
                 presentment_amount_cents: 3_18,
                 presentment_gumroad_tax_cents: 3_18)
        end

        it "zeroes the tax line and reduces the buyer-currency payment total by the refunded tax" do
          # Single-purchase invoices keep the tax row and show it at zero (the same way
          # canonical USD invoices do once their tax is refunded), so the buyer can see
          # the tax came back rather than the row silently disappearing.
          expect(presenter.pdf_attributes).to include(
            { label: "Sales tax (included)", value: "€0" },
            { label: "Payment Total", value: "€21.80" }
          )
        end
      end

      context "when a refund carries no buyer-currency snapshot" do
        before do
          create(:refund,
                 purchase:,
                 amount_cents: 0,
                 gumroad_tax_cents: 254,
                 total_transaction_cents: 254)
        end

        it "falls back to canonical USD amounts rather than print an unverifiable buyer-currency figure" do
          expect(presenter.pdf_attributes).to include(
            { label: "Payment Total", value: "$17.44" }
          )
          expect(presenter.pdf_attributes).not_to include(hash_including(value: "€24.98"))
        end
      end
    end
  end

  describe "for Charge" do
    let(:charge) { create(:charge, purchases: [purchase]) }
    let!(:order) { charge.order }
    let(:chargeable) { charge }

    before do
      order.purchases << purchase
      order.update!(created_at: DateTime.parse("January 1, 2023"))
    end

    it_behaves_like "chargeable"

    context "when a free purchase shares the charge with a buyer-currency purchase" do
      let(:free_purchase) do
        create(
          :free_purchase,
          email: "customer@example.com",
          link: create(:product, name: "Free product", user: seller, price_cents: 0),
          seller:
        )
      end

      before do
        charge.purchases << free_purchase
        order.purchases << free_purchase
        charge_presentment = create(:charge_presentment, charge:, presentment_total_cents: 21_80)
        create(:purchase_presentment,
               purchase:,
               charge_presentment:,
               presentment_currency: Currency::EUR,
               presentment_price_cents: 21_80,
               presentment_tip_cents: 0,
               presentment_seller_tax_cents: 0,
               presentment_gumroad_tax_cents: 0,
               presentment_shipping_cents: 0,
               presentment_total_cents: 21_80)
      end

      # A free line moved no money and has no presentment row, so it must not force
      # the invoice's payment total back to USD under buyer-currency line items.
      it "keeps the payment total in the buyer's currency" do
        expect(presenter.pdf_attributes).to include(
          { label: "Payment Total", value: "€21.80" }
        )
      end
    end

    context "when the charge has a second purchase" do
      let(:second_purchase) do
        create(
          :purchase,
          email: "customer@example.com",
          link: create(:product, name: "Second Product", user: seller),
          seller:,
          displayed_price_cents: 9_99,
          was_purchase_taxable: true,
          tax_cents: 60,
          created_at: DateTime.parse("January 1, 2023")
        )
      end
      before do
        purchase.update!(was_purchase_taxable: true, tax_cents: 100)
        charge.purchases << second_purchase
        order.purchases << second_purchase
      end

      it "sums the tax" do
        expect(presenter.pdf_attributes).to include(
          {
            label: "Sales tax (included)",
            value: "$1.60",
          }
        )
      end

      it "includes second purchase product" do
        expect(presenter.pdf_attributes).to include(
          {
            label: "Second Product",
            value: "$9.99",
          }
        )
      end

      context "with Gumroad tax", :vcr do
        let(:zip_tax_rate) { create(:zip_tax_rate, combined_rate: 0.20, is_seller_responsible: false) }
        let(:valid_bussiness_vat_id) { "51824753556" }
        let(:purchase) { create(:purchase_in_progress, zip_tax_rate:, chargeable: create(:chargeable)) }
        let(:second_purchase) { create(:purchase_in_progress, zip_tax_rate:, chargeable: create(:chargeable)) }
        let(:purchase_sales_tax_info) { PurchaseSalesTaxInfo.new(country_code: Compliance::Countries::AUS.alpha2) }
        let(:presenter) { described_class.new(chargeable, address_fields:, additional_notes:, business_vat_id: valid_bussiness_vat_id) }

        before do
          purchase.process!
          purchase.mark_successful!
          purchase.update!(
            gumroad_tax_cents: 50,
            purchase_sales_tax_info:
          )

          second_purchase.process!
          second_purchase.mark_successful!
          second_purchase.update!(
            gumroad_tax_cents: 100,
            purchase_sales_tax_info:
          )
        end

        context "when the tax was not refunded" do
          it "includes the tax" do
            expect(presenter.pdf_attributes).to include(
              {
                label: "Sales tax (included)",
                value: "$1.50",
              }
            )
          end
        end

        context "when the tax was refunded" do
          before do
            purchase.refund_gumroad_taxes!(refunding_user_id: 1, business_vat_id: valid_bussiness_vat_id)
            second_purchase.refund_gumroad_taxes!(refunding_user_id: 1, business_vat_id: valid_bussiness_vat_id)
          end

          it "subtracts the refunded amounts" do
            expect(presenter.pdf_attributes).not_to include(label: "Sales tax (included)")
          end
        end
      end
    end
  end
end
