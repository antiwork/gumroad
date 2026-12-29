# frozen_string_literal: true

# The lowest price at which a sale of a printed copy covers what Lulu charges us, whoever buys it and wherever.
# The buyer pays the shipping apart. A share for an affiliate or a collaborator is not in it.
class Lulu::LowestPrice
  # Lulu's print price is the same everywhere, but its tax is not. Seattle has one of the highest rates of the US,
  # and Canada stays below it.
  QUOTE_ADDRESSES = {
    "US" => { country_code: "US", state_code: "WA", city: "Seattle", postcode: "98101" },
    "GB" => { country_code: "GB", city: "London", postcode: "SW1A 2AA" },
  }.freeze

  def self.quote_costs(edition, page_count)
    QUOTE_ADDRESSES.transform_values do |address|
      Lulu::CostQuoteService.new(product: edition.base_variant.owning_product, pod_package_id: edition.pod_package_id, page_count:, quantity: 1, **address)
        .perform.total_without_shipping_cents
    end
  end

  def initialize(edition)
    @edition = edition
  end

  # No price can cover printing if fees consume the entire sale.
  def cents
    return unless edition.cost_cents_by_country

    seller_fee = edition.base_variant.owning_product.user.custom_fee_per_thousand.presence || Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND
    fee_per_thousand = seller_fee + Purchase::PROCESSOR_FEE_PER_THOUSAND
    return if fee_per_thousand >= 1000

    edition.cost_cents_by_country.map { |country, cost_cents| (price_that_leaves(cost_cents, fee_per_thousand) * (1 + vat_rate(country))).ceil }.max
  end

  private
    attr_reader :edition

    def price_that_leaves(cost_cents, fee_per_thousand)
      fixed_fee_cents = Purchase::GUMROAD_FIXED_FEE_CENTS + Purchase::PROCESSOR_FIXED_FEE_CENTS
      [
        Rational(cost_cents * 1000, 1000 - Purchase::GUMROAD_DISCOVER_FEE_PER_THOUSAND),
        Rational((cost_cents + fixed_fee_cents) * 1000, 1000 - fee_per_thousand),
      ].max.ceil
    end

    # VAT is part of the price that a UK buyer sees.
    def vat_rate(country)
      return 0 unless country == "GB"

      ZipTaxRate.alive.where(country:).not_is_seller_responsible.not_is_epublication_rate.first&.combined_rate || 0
    end
end
