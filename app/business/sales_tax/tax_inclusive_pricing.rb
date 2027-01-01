# frozen_string_literal: true

# Whether the price a buyer sees is the price they pay, with the tax inside it, or the tax is added
# at checkout. See "Prices That Include Tax" in docs/taxes.md.
class TaxInclusivePricing
  FEATURE = :tax_inclusive_pricing

  def self.applies_to?(seller:, country_code:)
    Compliance::Countries.listed_price_includes_tax?(country_code) && enabled_for?(seller)
  end

  # The feature flag releases the setting. The seller decides.
  def self.enabled_for?(seller)
    Feature.active?(FEATURE, seller) && seller.tax_inclusive_pricing_enabled?
  end

  # The tax inside an amount that includes it. Rounds the amount without tax, not the tax, so the two
  # always add up.
  def self.tax_cents_in(amount_cents, tax_rate)
    amount_cents - (amount_cents / (1 + tax_rate)).round
  end
end
