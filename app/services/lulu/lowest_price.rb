# frozen_string_literal: true

# The lowest price at which a sale of a printed copy covers what Lulu charges us, whoever buys it and wherever, and
# still leaves the seller a few cents. The buyer pays the shipping apart, at what it costs us. But our fees are taken from
# the shipping too, so the price has to cover that part. A share for an affiliate or a collaborator is not in it.
class Lulu::LowestPrice
  def initialize(edition)
    @edition = edition
  end

  # No price can cover printing if fees consume the entire sale.
  def cents
    return unless edition.cost_cents_by_country && edition.shipping_cents_by_destination

    seller_fee = seller.custom_fee_per_thousand.presence || Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND
    fee_per_thousand = seller_fee + Purchase::PROCESSOR_FEE_PER_THOUSAND
    return if fee_per_thousand >= 1000

    # One copy has the most shipping and fixed fees for each copy, so its price covers more copies too.
    edition.shipping_cents_by_destination.map do |destination, (shipping_cents)|
      cents_to_leave = edition.cost_cents_by_country.fetch(destination) + Purchase::LOWEST_PRICE_PAYMENT_CENTS
      (price_that_leaves(cents_to_leave, shipping_cents, fee_per_thousand) * (1 + vat_rate(destination))).ceil
    end.max
  end

  private
    attr_reader :edition

    def seller = edition.base_variant.owning_product.user

    def price_that_leaves(cents, shipping_cents, fee_per_thousand)
      fixed_fee_cents = Purchase::GUMROAD_FIXED_FEE_CENTS + Purchase::PROCESSOR_FIXED_FEE_CENTS
      [
        Rational(cents * 1000 + shipping_cents * Purchase::GUMROAD_DISCOVER_FEE_PER_THOUSAND, 1000 - Purchase::GUMROAD_DISCOVER_FEE_PER_THOUSAND),
        Rational((cents + fixed_fee_cents) * 1000 + shipping_cents * fee_per_thousand, 1000 - fee_per_thousand),
      ].max.ceil
    end

    # The seller can choose prices that include tax. Then a UK buyer's VAT comes out of the price.
    def vat_rate(country)
      return 0 unless country == "GB" && TaxInclusivePricing.applies_to?(seller:, country_code: country)

      ZipTaxRate.alive.where(country:).not_is_seller_responsible.not_is_epublication_rate.first&.combined_rate || 0
    end
end
