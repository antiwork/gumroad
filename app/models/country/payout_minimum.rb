# frozen_string_literal: true

# The balance a seller needs before we pay them out, by country, as a round amount in the currency
# they are paid in. The local amount is the definition; its USD value is derived when it is needed.
#
# Tiers follow World Bank income groups, with a floor set by what a payout costs us. A bank payout
# has a fixed cost of about $2.25 (Stripe's $2 monthly active account fee plus 25 cents), so below
# about $24 it costs more than our 10% fee on the same money. PayPal takes 2% with no fixed part.
#
# Amounts are in whole units (1_000 is ₹1,000), unlike Country's Stripe table, which is hundredths.
class Country::PayoutMinimum
  include CurrencyHelper

  # About $10. Paid only through PayPal, whose fee is a percentage with no fixed part.
  PAYPAL_ONLY = {
    "BR" => ["brl", 50],
    "CN" => ["usd", 10],
    "GE" => ["usd", 10],
    "HN" => ["usd", 10],
    "IN" => ["inr", 1_000],
    "LS" => ["usd", 10],
    "NI" => ["usd", 10],
    "VE" => ["usd", 10],
  }.freeze

  # About $25. World Bank low and lower-middle income, paid to a bank.
  LOWER_INCOME = {
    "AO" => ["aoa", 25_000],
    "BD" => ["bdt", 3_500],
    "BJ" => ["xof", 15_000],
    "BO" => ["bob", 300],
    "BT" => ["btn", 2_500],
    "CI" => ["xof", 15_000],
    "EG" => ["egp", 1_500],
    "ET" => ["etb", 4_000],
    "GH" => ["ghs", 300],
    "GM" => ["gmd", 2_000],
    "KE" => ["kes", 3_500],
    "KH" => ["khr", 100_000],
    "LA" => ["lak", 600_000],
    "MA" => ["mad", 250],
    "MG" => ["mga", 120_000],
    "MZ" => ["mzn", 2_000],
    "NA" => ["nad", 500],
    "NE" => ["xof", 15_000],
    "NG" => ["ngn", 35_000],
    "PK" => ["pkr", 7_000],
    "RW" => ["rwf", 40_000],
    "SN" => ["xof", 15_000],
    "TN" => ["tnd", 80],
    "TZ" => ["tzs", 70_000],
    "UZ" => ["uzs", 300_000],
  }.freeze

  # About $50. World Bank upper-middle income, paid to a bank.
  UPPER_MIDDLE_INCOME = {
    "AL" => ["all", 4_000],
    "AM" => ["amd", 20_000],
    "AR" => ["ars", 80_000],
    "AZ" => ["azn", 80],
    "BA" => ["bam", 90],
    "BW" => ["bwp", 750],
    "CO" => ["cop", 200_000],
    "DO" => ["dop", 3_000],
    "DZ" => ["dzd", 7_000],
    "EC" => ["usd", 50],
    "GA" => ["xaf", 30_000],
    "GT" => ["gtq", 400],
    "ID" => ["idr", 1_000_000],
    "JM" => ["jmd", 8_000],
    "JO" => ["jod", 35],
    "KZ" => ["kzt", 25_000],
    "LC" => ["xcd", 150],
    "LK" => ["lkr", 15_000],
    "MD" => ["mdl", 1_000],
    "MK" => ["mkd", 3_000],
    "MN" => ["mnt", 200_000],
    "MU" => ["mur", 2_500],
    "MX" => ["mxn", 1_000],
    "MY" => ["myr", 200],
    "PE" => ["pen", 200],
    "PH" => ["php", 3_000],
    "PY" => ["pyg", 300_000],
    "RS" => ["rsd", 5_000],
    "SV" => ["usd", 50],
    "TH" => ["thb", 1_500],
    "TR" => ["try", 2_500],
    "VN" => ["vnd", 1_500_000],
    "ZA" => ["zar", 1_000],
  }.freeze

  # About $100, rounded down so nobody's minimum rises. High income.
  STANDARD = {
    "AE" => ["aed", 350],
    "AG" => ["xcd", 250],
    "AT" => ["eur", 90],
    "AU" => ["aud", 150],
    "BE" => ["eur", 90],
    "BG" => ["eur", 90],
    "BH" => ["bhd", 35],
    "BN" => ["bnd", 125],
    "BS" => ["bsd", 100],
    "CA" => ["cad", 140],
    "CH" => ["chf", 80],
    "CL" => ["clp", 90_000],
    "CR" => ["crc", 40_000],
    "CY" => ["eur", 90],
    "CZ" => ["czk", 2_000],
    "DE" => ["eur", 90],
    "DK" => ["dkk", 650],
    "EE" => ["eur", 90],
    "ES" => ["eur", 90],
    "FI" => ["eur", 90],
    "FR" => ["eur", 90],
    "GB" => ["gbp", 75],
    "GI" => ["gbp", 75],
    "GR" => ["eur", 90],
    "GY" => ["gyd", 20_000],
    "HK" => ["hkd", 750],
    "HR" => ["eur", 90],
    "HU" => ["huf", 30_000],
    "IE" => ["eur", 90],
    "IL" => ["ils", 300],
    "IS" => ["eur", 90],
    "IT" => ["eur", 90],
    "JP" => ["jpy", 15_000],
    "KR" => ["krw", 130_000],
    "KW" => ["kwd", 30],
    "LI" => ["chf", 80],
    "LT" => ["eur", 90],
    "LU" => ["eur", 90],
    "LV" => ["eur", 90],
    "MC" => ["eur", 90],
    "MO" => ["mop", 800],
    "MT" => ["eur", 90],
    "NL" => ["eur", 90],
    "NO" => ["nok", 900],
    "NZ" => ["nzd", 180],
    "OM" => ["omr", 35],
    "PL" => ["pln", 400],
    "PT" => ["eur", 90],
    "QA" => ["qar", 350],
    "RO" => ["ron", 450],
    "SA" => ["sar", 350],
    "SE" => ["sek", 1_000],
    "SG" => ["sgd", 125],
    "SI" => ["eur", 90],
    "SK" => ["eur", 90],
    "SM" => ["eur", 90],
    "TT" => ["ttd", 650],
    "TW" => ["twd", 3_000],
    "UY" => ["uyu", 4_000],
  }.freeze

  AMOUNTS = PAYPAL_ONLY.merge(LOWER_INCOME, UPPER_MIDDLE_INCOME, STANDARD).freeze

  # India is PayPal-only for new accounts, but older accounts kept their bank payouts and those
  # carry the fixed cost.
  BANK_ACCOUNT_AMOUNTS = { "IN" => ["inr", 2_500] }.freeze

  attr_reader :currency, :amount

  def self.for(country, bank_account: false)
    row = (BANK_ACCOUNT_AMOUNTS[country.alpha2_code] if bank_account) || AMOUNTS[country.alpha2_code]
    return if row.nil?

    currency, amount = row
    stripe_amount = (BigDecimal(country.min_cross_border_payout_amount_local_cents.to_i) / 100 if country.payout_currency == currency)
    new(currency, [amount, stripe_amount].compact.max)
  end

  # The help center serves the same article to all sellers, including during a partial rollout.
  def self.show_in_help_center?
    Flipper[:local_payout_minimums].state != :off
  end

  # Rows for the help center: country name, minimum, and the bank minimum where it differs.
  def self.by_country_name
    AMOUNTS.keys.map do |code|
      country = Country.new(code)
      bank_minimum = self.for(country, bank_account: true) if BANK_ACCOUNT_AMOUNTS.key?(code)
      [Compliance::Countries.mapping.fetch(code), self.for(country), bank_minimum]
    end.sort_by(&:first)
  end

  def self.lowest_bank_usd_cents
    bank_rows = AMOUNTS.except(*PAYPAL_ONLY.keys).merge(BANK_ACCOUNT_AMOUNTS)
    [*bank_rows.values.uniq.filter_map { |currency, amount| new(currency, amount).usd_cents }, Payouts::MIN_AMOUNT_CENTS].min
  end

  def initialize(currency, amount)
    @currency = currency
    @amount = amount
  end

  # Recomputed from the current rate on every check. Whole dollars, rounded down, so a small rate
  # move does not flip a seller in or out, and capped so a stronger currency never costs a seller
  # more than the standard minimum. Nil without a usable rate.
  def usd_cents
    rate = BigDecimal(get_rate(currency).to_s)
    return unless rate.positive?

    [(amount / rate).floor * 100, Payouts::MIN_AMOUNT_CENTS].min
  end

  def usd?
    currency == Currency::USD
  end

  # Currencies outside CURRENCY_CHOICES use the ISO code: their registry symbols are often a bare
  # "$" or right-to-left script, which misleads next to a USD amount.
  def formatted
    minor_units = Money.from_amount(amount, currency).cents
    return formatted_amount_in_currency(minor_units, currency) unless CURRENCY_CHOICES.key?(currency)

    MoneyFormatter.format(minor_units, currency, no_cents_if_whole: true)
  end
end
