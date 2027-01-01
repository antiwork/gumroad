# frozen_string_literal: true

require "spec_helper"

describe Lulu::Address do
  let(:attributes) { { full_name: "Ada Reader", street_address: "1 Main St", city: "Austin", state: "TX", zip_code: "78701", country: "United States" } }

  def address(**changes) = described_class.new(build(:purchase, **attributes, **changes))

  before do
    allow(GlobalConfig).to receive(:get).and_call_original
    allow(GlobalConfig).to receive(:get).with("LULU_PHONE_NUMBER").and_return("+1 555 010 0100")
  end

  it "gives Lulu the buyer's address and our phone number" do
    expect(address.error).to be_nil
    expect(address.to_h).to eq(
      name: "Ada Reader", street1: "1 Main St", city: "Austin", state_code: "TX", postcode: "78701", country_code: "US", phone_number: "+1 555 010 0100"
    )
  end

  it "splits a long street at a space" do
    street = "12345 North Martin Luther King Boulevard, Apt 12"
    long = address(street_address: street)

    expect(long.error).to be_nil
    expect(long.to_h).to include(street1: "12345 North Martin Luther King", street2: "Boulevard, Apt 12")
    expect(address(street_address: "#{"a" * 30} #{"b" * 30}").to_h).to include(street1: "a" * 30, street2: "b" * 30)
    expect(address(street_address: "#{"a" * 30}").to_h).not_to have_key(:street2)
  end

  it "refuses a street or a city that does not fit" do
    ["a" * 31, "#{"a" * 30} #{"b" * 31}", "#{"a" * 20} #{"b" * 20} #{"c" * 20}"].each do |street_address|
      expect(address(street_address:).error).to eq("Your street address is too long for the shipping label. Shorten it to about 50 characters.")
    end
    expect(address(city: "a" * 30).error).to be_nil
    expect(address(city: "a" * 31).error).to eq("Your city name is too long for the shipping label. Shorten it to 30 characters or fewer.")
  end

  it "shortens a long name" do
    expect(address(full_name: "a" * 40).to_h[:name]).to eq("a" * 35)
  end

  it "refuses a state or a province that does not fit the postal code" do
    message = "Your ZIP or postal code does not match your state or province. Please check them."
    canada = { country: "Canada", city: "Toronto" }

    expect(address(state: "CA").error).to eq(message)
    expect(address(**canada, state: "ON", zip_code: "M5V 2T6").error).to be_nil
    expect(address(**canada, state: "ON", zip_code: "m5v 2t6").error).to be_nil
    expect(address(**canada, state: "NU", zip_code: "X0A 0H0").error).to be_nil
    expect(address(**canada, state: "QC", zip_code: "M5V 2T6").error).to eq(message)
    expect(address(**canada, state: "ON", zip_code: nil).error).to eq(message)
  end

  it "distinguishes the Canadian territories that share the first postal letter" do
    expect(address(country: "Canada", state: "NT", zip_code: "X0A 0H0").error).to be_present
    expect(address(country: "Canada", state: "NU", zip_code: "X1A 2N4").error).to be_present
    expect(address(country: "Canada", state: "NT", zip_code: "x1a 2n4").error).to be_nil
  end

  it "sends no state to a country where Lulu needs none" do
    uk = address(country: "United Kingdom", city: "London", state: "London", zip_code: "SW1A 1AA")

    expect(uk.error).to be_nil
    expect(uk.to_h).to include(country_code: "GB", postcode: "SW1A 1AA")
    expect(uk.to_h).not_to have_key(:state_code)
  end
end
