# frozen_string_literal: true

# Whether the price a buyer sees is the price they pay, with the tax inside it, or the tax is added
# at checkout. See "Prices That Include Tax" in docs/taxes.md.
class TaxInclusivePricing
  FEATURE = :tax_inclusive_pricing

  def self.applies_to?(seller:, country_code:)
    Compliance::Countries.listed_price_includes_tax?(country_code) && Feature.active?(FEATURE, seller)
  end
end
