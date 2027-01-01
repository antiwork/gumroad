# frozen_string_literal: true

require "spec_helper"

describe Lulu::ShippingRates do
  let(:edition) { create(:lulu_edition, pod_package_id: "0850X1100.FC.STD.CW.060UW444.MXX", page_count: 700) }
  let(:product) { edition.base_variant.owning_product }

  before do
    Feature.activate_user(:printed_editions, product.user)
    Feature.activate_user(:lulu_printing, product.user)
  end

  # A heavy book: Lulu's cheapest mail in the US stops at two copies of it.
  it "asks Lulu for each place and quantity, until the parcel is too heavy", vcr: { match_requests_on: %i[method uri body] } do
    # The sandbox recording predates the switch to a higher-tax Canadian destination.
    vancouver = { country_code: "CA", state_code: "BC", city: "Vancouver", postcode: "V6B 1A1" }
    stub_const("Lulu::ShippingRates::ADDRESSES", described_class::ADDRESSES.merge("CA" => vancouver))
    rates = described_class.new(edition).quote

    expect(rates["shipping_cents_by_destination"]).to match("US" => [be_positive] * 2, "US_REMOTE" => [be_positive] * 2, "CA" => [be_positive] * 10, "GB" => [be_positive] * 10)
    expect(rates["cost_cents_by_country"].keys).to eq(%w[US US_REMOTE CA GB])
    edition.update!(rates)
    expect(Lulu::LowestPrice.new(edition).cents).to be > rates["cost_cents_by_country"].values.max
  end

  describe "with what Lulu answers" do
    let(:api) { instance_double(Lulu::Api) }

    before { allow(Lulu::Api).to receive(:new).and_return(api) }

    def calculation(shipping:, tax:)
      {
        "currency" => "USD",
        "line_item_costs" => [{ "total_cost_excl_tax" => "7.00" }],
        "shipping_cost" => { "total_cost_excl_tax" => shipping, "total_tax" => tax },
        "fulfillment_cost" => { "total_cost_excl_tax" => "0.75" },
        "total_tax" => (BigDecimal(tax) + BigDecimal("0.50")).to_s,
        "total_cost_incl_tax" => (BigDecimal(shipping) + BigDecimal(tax) + BigDecimal("8.25")).to_s,
      }
    end

    it "saves the shipping with its tax, apart from the cost of the print" do
      allow(api).to receive(:cost_calculation).and_return(calculation(shipping: "5.69", tax: "0.60"))

      rates = described_class.new(edition).quote

      expect(rates["shipping_cents_by_destination"]).to eq(%w[US US_REMOTE CA GB].index_with([629] * 10))
      expect(rates["cost_cents_by_country"]).to eq(%w[US US_REMOTE CA GB].index_with(825))
    end

    it "uses Lulu's quote from New Brunswick for the Canadian rate and minimum price" do
      allow(api).to receive(:cost_calculation) do |shipping_address:, **|
        tax = shipping_address[:state_code] == "NB" ? "1.50" : "0.50"
        calculation(shipping: "10.00", tax:)
      end

      edition.update!(interior_status: "passed", cover_status: "passed", **described_class.new(edition).quote)

      expect(edition.shipping_cents_to("CA", quantity: 1)).to eq(1150)
      minimum = Lulu::LowestPrice.new(edition).cents
      edition.shipping_cents_by_destination = edition.shipping_cents_by_destination.except("CA")
      expect(Lulu::LowestPrice.new(edition).cents).to be < minimum
    end

    it "removes a route when Lulu stops offering mail to it" do
      edition.update!(interior_status: "passed", cover_status: "passed", shipping_cents_by_destination: { "CA" => [1200] })
      allow(api).to receive(:cost_calculation) do |shipping_address:, **|
        raise Lulu::Api::InvalidRequest, "No shipping option found for MAIL to CA" if shipping_address[:country_code] == "CA"

        calculation(shipping: "5.69", tax: "0.60")
      end

      initial_rates = described_class.new(edition).quote
      expect(initial_rates.fetch("shipping_cents_by_destination").keys).to match_array(%w[US US_REMOTE GB])

      RefreshLuluShippingRatesJob.new.perform(edition.id)

      expect(edition.reload.shippable_country_codes).to match_array(%w[US GB])
      expect(edition.shipping_cents_to("CA", quantity: 1)).to be_nil
      expect(edition.shipping_cents_to("US", quantity: 1)).to eq(629)
      expect(edition.cost_cents_by_country.keys).to match_array(%w[US US_REMOTE GB])
    end

    it "raises when Lulu refuses one copy" do
      allow(api).to receive(:cost_calculation).and_raise(Lulu::Api::InvalidRequest, "No shipping option found")

      expect { described_class.new(edition).quote }.to raise_error(Lulu::Api::InvalidRequest)
      expect(described_class.new(edition).quote(allow_empty: true)["shipping_cents_by_destination"]).to be_empty
    end

    it "does not turn an unrelated bad request into a parcel limit" do
      allow(api).to receive(:cost_calculation) do |line_items:, **|
        raise Lulu::Api::InvalidRequest, "Invalid request body" if line_items.first[:quantity] == 2

        calculation(shipping: "5.69", tax: "0.60")
      end

      expect { described_class.new(edition).quote(allow_empty: true) }.to raise_error(Lulu::Api::InvalidRequest, "Invalid request body")
    end

    it "raises when Lulu is down, instead of saving fewer quantities" do
      answers = [calculation(shipping: "5.69", tax: "0.60")]
      allow(api).to receive(:cost_calculation) { answers.shift || raise(Lulu::Api::TemporaryError) }

      expect { described_class.new(edition).quote }.to raise_error(Lulu::Api::TemporaryError)
    end
  end
end
