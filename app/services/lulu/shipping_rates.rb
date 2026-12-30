# frozen_string_literal: true

# What Lulu charges to print a book and to mail it, for each place that a buyer can live in. Checkout can't wait for
# Lulu, so these are asked ahead and saved on the edition.
class Lulu::ShippingRates
  # More copies than this in one order are refused. Lulu's cheapest mail stops at a weight, so a heavy book can stop earlier.
  MOST_COPIES = 10

  # Lulu's rate is the same all over a destination, but its tax is not. Seattle and Kodiak have some of the highest
  # rates of theirs.
  ADDRESSES = {
    "US" => { country_code: "US", state_code: "WA", city: "Seattle", postcode: "98101" },
    "US_REMOTE" => { country_code: "US", state_code: "AK", city: "Kodiak", postcode: "99615" },
    "CA" => { country_code: "CA", state_code: "BC", city: "Vancouver", postcode: "V6B 1A1" },
    "GB" => { country_code: "GB", city: "London", postcode: "SW1A 2AA" },
  }.freeze
  COUNTRY_CODES = ADDRESSES.values.pluck(:country_code).uniq.freeze
  # Alaska, Hawaii and the military addresses.
  REMOTE_US_STATES = %w[AK HI AA AE AP].freeze
  # Lulu's cheapest mail to Puerto Rico costs more, and to the others it does not exist.
  US_TERRITORIES = %w[AS FM GU MH MP PR PW VI].freeze

  # The ZIP code decides, not the state field: checkout asks for a new total when the ZIP code changes, but not when the state does.
  def self.destination(country_code, zip_code: nil)
    return unless country_code.in?(COUNTRY_CODES)
    return country_code unless country_code == "US"

    case UsZipCodes.identify_state_code(zip_code)
    when *REMOTE_US_STATES then "US_REMOTE"
    when *US_TERRITORIES then nil
    else "US"
    end
  end

  def initialize(edition, page_count: edition.page_count)
    @edition = edition
    @page_count = page_count
  end

  # A new edition needs one route. A refresh may have to remove the last one.
  def quote(allow_empty: false)
    quotes = ADDRESSES.transform_values do |address|
      quotes_to(address)
    rescue Lulu::Api::InvalidRequest => e
      raise unless e.message.include?("No shipping option found")

      nil
    end.compact
    # Buyers can select the US only when a mainland rate exists.
    quotes.delete("US_REMOTE") unless quotes.key?("US")
    raise Lulu::Api::InvalidRequest, "No shipping option found" if quotes.empty? && !allow_empty

    {
      "cost_cents_by_country" => quotes.transform_values { _1.first.total_without_shipping_cents },
      "shipping_cents_by_destination" => quotes.transform_values { |by_quantity| by_quantity.map { _1.shipping_cents + _1.shipping_tax_cents } },
    }
  end

  private
    attr_reader :edition, :page_count

    # One quote for each quantity from 1, because the rate for more copies is not a fixed amount for each.
    def quotes_to(address)
      (1..MOST_COPIES).each_with_object([]) do |quantity, quotes|
        quotes << Lulu::CostQuoteService.new(product:, pod_package_id: edition.pod_package_id, page_count:, quantity:, api:, **address).perform
      rescue Lulu::Api::InvalidRequest
        raise if quotes.empty?

        break quotes
      end
    end

    def product = edition.base_variant.owning_product

    def api = @_api ||= Lulu::Api.new
end
