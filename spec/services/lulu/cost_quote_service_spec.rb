# frozen_string_literal: true

require "spec_helper"

# The body has to match too, so that a cassette cannot answer a request that we no longer send.
describe Lulu::CostQuoteService, vcr: { match_requests_on: %i[method uri body] } do
  let(:product) { create(:product) }
  let(:paperback) { "0600X0900.BW.STD.PB.060UW444.MXX" }
  let(:hardcover) { "0600X0900.BW.STD.CW.060UW444.MXX" }
  let(:arguments) { { product:, pod_package_id: paperback, page_count: 200, quantity: 1, country_code: "US", state_code: "DC", city: "Washington", postcode: "20540" } }

  before do
    Feature.activate_user(:printed_editions, product.user)
    Feature.activate_user(:lulu_printing, product.user)
  end

  it "returns what Lulu charges for a paperback" do
    quote = described_class.new(**arguments).perform

    expect(quote).to have_attributes(print_cents: 699, shipping_cents: 569, fees_cents: 75, tax_cents: 82, total_cents: 1425)
    expect(quote.total_without_shipping_cents).to eq(1425 - 569 - 35)
  end

  it "returns what Lulu charges for several hardcovers to a country without states" do
    quote = described_class.new(**arguments, pod_package_id: hardcover, quantity: 3, country_code: "DE", state_code: nil, city: "Berlin", postcode: "10117").perform

    expect(quote).to have_attributes(print_cents: 4704, shipping_cents: 994, fees_cents: 75, tax_cents: 404, total_cents: 6177)
  end

  it "raises Lulu's reason when it does not print the book" do
    expect { described_class.new(**arguments, page_count: 10).perform }.to raise_error(Lulu::Api::InvalidRequest, /page_count must be in range 32-800/)
  end

  it "raises Lulu's reason when the country is not known" do
    expect { described_class.new(**arguments, country_code: nil).perform }.to raise_error(Lulu::Api::InvalidRequest, /country/)
  end

  describe "when printing with Lulu is off for the product" do
    def expect_no_quote(product)
      expect(described_class.new(**arguments, product:).perform).to be_nil
      expect(a_request(:any, /lulu\.com/)).not_to have_been_made
    end

    it "asks Lulu nothing without the Lulu flag" do
      Feature.deactivate_user(:lulu_printing, product.user)

      expect_no_quote(product)
    end

    it "asks Lulu nothing without the printed editions flag" do
      Feature.deactivate_user(:printed_editions, product.user)

      expect_no_quote(product)
    end

    it "asks Lulu nothing for a product that can have no printed edition" do
      expect_no_quote(create(:membership_product, user: product.user))
    end
  end

  describe "reading the calculation" do
    let(:api) { instance_double(Lulu::Api) }
    let(:calculation) do
      {
        "currency" => "USD",
        "line_item_costs" => [{ "total_cost_excl_tax" => "6.99" }],
        "shipping_cost" => { "total_cost_excl_tax" => "5.69", "total_tax" => "0.34" },
        "fulfillment_cost" => { "total_cost_excl_tax" => "0.75" },
        "total_tax" => "0.82",
        "total_cost_incl_tax" => "14.25",
      }
    end
    let(:quote) { described_class.new(**arguments).perform }

    before { allow(Lulu::Api).to receive(:new).and_return(api) }

    it "asks for the price without the street or the phone number of the buyer" do
      expect(api).to receive(:cost_calculation).with(
        line_items: [{ pod_package_id: paperback, page_count: 200, quantity: 1 }],
        shipping_address: { street1: "Not provided", city: "Washington", state_code: "DC", postcode: "20540", country_code: "US", phone_number: "+1 202 555 0100" },
        shipping_option: "EXPRESS"
      ).and_return(calculation)

      described_class.new(**arguments, shipping_level: "EXPRESS").perform
    end

    describe "when Lulu lists its fees" do
      let(:fees) { [{ "fee_type" => "HANDLING_FEE", "total_cost_excl_tax" => "4.00" }, { "fee_type" => "FULFILLMENT_FEE", "total_cost_excl_tax" => "0.75" }] }

      it "adds them up" do
        allow(api).to receive(:cost_calculation).and_return(calculation.merge("fees" => fees, "total_cost_incl_tax" => "18.25"))

        expect(quote).to have_attributes(fees_cents: 475, total_cents: 1825)
      end

      it "raises when the total leaves one out, as in an example in Lulu's docs" do
        allow(api).to receive(:cost_calculation).and_return(calculation.merge("fees" => fees))

        expect { quote }.to raise_error(Lulu::Api::Error, /do not add up/)
      end
    end

    it "raises when the parts do not add up to the total" do
      [{ "total_cost_incl_tax" => "15.00" }, { "shipping_cost" => nil }, { "line_item_costs" => [] }].each do |change|
        allow(api).to receive(:cost_calculation).and_return(calculation.merge(change))

        expect { described_class.new(**arguments).perform }.to raise_error(Lulu::Api::Error, /do not add up/)
      end
    end

    it "raises when the quote is in another currency" do
      allow(api).to receive(:cost_calculation).and_return(calculation.merge("currency" => "EUR"))

      expect { quote }.to raise_error(Lulu::Api::Error, /not in USD/)
    end

    it "raises when an amount is missing or not a number" do
      [{ "total_tax" => nil }, { "total_cost_incl_tax" => "n/a" }, { "line_item_costs" => [{}] }].each do |change|
        allow(api).to receive(:cost_calculation).and_return(calculation.merge(change))

        expect { described_class.new(**arguments).perform }.to raise_error(Lulu::Api::Error, "Lulu's quote has an amount that we could not read.")
      end
    end
  end
end
