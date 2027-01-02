# frozen_string_literal: true

# Our fees in words, built from the constants that billing charges, so a marketing page can't keep quoting an old rate.
module FeesHelper
  def direct_fee
    fee_with_fixed_part(Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND, Purchase::GUMROAD_FIXED_FEE_CENTS)
  end

  def high_volume_fee
    fee_with_fixed_part(User::HIGH_VOLUME_FEE_PER_THOUSAND, Purchase::GUMROAD_FIXED_FEE_CENTS)
  end

  def card_processing_fee
    fee_with_fixed_part(Purchase::PROCESSOR_FEE_PER_THOUSAND, Purchase::PROCESSOR_FIXED_FEE_CENTS)
  end

  def discover_fee
    fee_percentage(Purchase::GUMROAD_DISCOVER_FEE_PER_THOUSAND)
  end

  def high_volume_monthly_threshold
    formatted_dollar_amount(User::HIGH_VOLUME_FEE_THRESHOLD_CENTS)
  end

  def high_volume_yearly_threshold
    formatted_dollar_amount(User::ANNUAL_HIGH_VOLUME_FEE_THRESHOLD_CENTS)
  end

  # The yearly rate is introductory. Pages stop mentioning it when the flag goes off.
  def yearly_high_volume_fee_offered?
    Feature.active?(:annual_high_volume_seller_fee)
  end

  # What a creator keeps from a direct sale paid by card, before sales tax. Rounds as Purchase#calculate_fees does.
  def cents_kept_from_direct_sale(price_cents)
    per_thousand = Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND + Purchase::PROCESSOR_FEE_PER_THOUSAND
    fixed_cents = Purchase::GUMROAD_FIXED_FEE_CENTS + Purchase::PROCESSOR_FIXED_FEE_CENTS
    price_cents - (price_cents * per_thousand / 1000.0).round - fixed_cents
  end

  def kept_from_direct_sale(price_cents)
    formatted_dollar_amount(cents_kept_from_direct_sale(price_cents))
  end

  def cents_kept_from_discover_sale(price_cents)
    price_cents - (price_cents * Purchase::GUMROAD_DISCOVER_FEE_PER_THOUSAND / 1000.0).round
  end

  def kept_from_discover_sale(price_cents)
    formatted_dollar_amount(cents_kept_from_discover_sale(price_cents))
  end

  def fee_percentage(per_thousand)
    number_to_percentage(per_thousand / 10.0, precision: 1, strip_insignificant_zeros: true)
  end

  private
    def fee_with_fixed_part(per_thousand, fixed_cents)
      "#{fee_percentage(per_thousand)} + #{formatted_dollar_amount(fixed_cents)}"
    end
end
