# frozen_string_literal: true

class SalesTaxCalculation
  attr_reader :price_cents, :tax_cents, :zip_tax_rate, :business_vat_status, :used_taxjar, :gumroad_is_mpf, :taxjar_info, :is_quebec, :removed_tax_cents, :removed_tax_rate

  # When the listed price includes tax, price_cents is that price without the tax. removed_tax_cents
  # is the tax a business with a valid tax ID does not pay, and removed_tax_rate its rate.
  def initialize(price_cents:, tax_cents:, zip_tax_rate:, business_vat_status: nil, used_taxjar: false, gumroad_is_mpf: false, taxjar_info: nil, is_quebec: false, tax_inclusive: false, removed_tax_cents: 0, removed_tax_rate: nil)
    @price_cents = price_cents
    @tax_cents = tax_cents
    @zip_tax_rate = zip_tax_rate
    @business_vat_status = business_vat_status
    @used_taxjar = used_taxjar
    @gumroad_is_mpf = gumroad_is_mpf
    @taxjar_info = taxjar_info
    @is_quebec = is_quebec
    @tax_inclusive = tax_inclusive
    @removed_tax_cents = removed_tax_cents
    @removed_tax_rate = removed_tax_rate
  end

  def self.zero_tax(price_cents)
    SalesTaxCalculation.new(price_cents:,
                            tax_cents: BigDecimal(0),
                            zip_tax_rate: nil)
  end

  def self.zero_business_vat(price_cents, removed_tax_cents: 0, removed_tax_rate: nil)
    SalesTaxCalculation.new(price_cents: price_cents - removed_tax_cents,
                            tax_cents: BigDecimal(0),
                            zip_tax_rate: nil,
                            business_vat_status: :valid,
                            removed_tax_cents:,
                            removed_tax_rate:)
  end

  def included_tax_cents
    @tax_inclusive ? tax_cents : 0
  end

  def included_tax_rate
    zip_tax_rate&.combined_rate if @tax_inclusive
  end

  def listed_price_cents
    price_cents + included_tax_cents + removed_tax_cents
  end

  def to_hash
    {
      price_cents:,
      tax_cents:,
      business_vat_status:,
      has_vat_id_input: has_vat_id_input?
    }
  end

  private
    def has_vat_id_input?
      is_quebec ||
      zip_tax_rate.present? && (
        Compliance::Countries::EU_VAT_APPLICABLE_COUNTRY_CODES.include?(zip_tax_rate.country) ||
        Compliance::Countries::GST_APPLICABLE_COUNTRY_CODES.include?(zip_tax_rate.country) ||
        Compliance::Countries::NORWAY_VAT_APPLICABLE_COUNTRY_CODES.include?(zip_tax_rate.country) ||
        Compliance::Countries::COUNTRIES_THAT_COLLECT_TAX_ON_ALL_PRODUCTS.include?(zip_tax_rate.country) ||
        Compliance::Countries::COUNTRIES_THAT_COLLECT_TAX_ON_DIGITAL_PRODUCTS.include?(zip_tax_rate.country)
      )
    end
end
