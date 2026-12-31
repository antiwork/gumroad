# frozen_string_literal: true

module IbanBankAccount
  extend ActiveSupport::Concern

  # The payments controller validates the bank account before saving changes to the business country.
  attr_accessor :legal_country_after_save

  SEPA_COUNTRY_CODES = %w[
    AT BE BG CH CY CZ DE DK EE ES FI FR GB GI GR HR
    HU IE IS IT LI LT LU LV MC MT NL NO PL PT RO SE
    SI SK SM
  ].freeze

  def stripe_external_account_country
    cross_border_sepa_payout? ? iban_country_code : country
  end

  def stripe_external_account_currency
    cross_border_sepa_payout? ? Currency::EUR : currency
  end

  def stripe_external_account_routing_number
    cross_border_sepa_payout? ? nil : routing_number&.strip&.upcase
  end

  private
    def iban_country_code
      return if account_number_decrypted.blank?
      Ibandit::IBAN.new(account_number_decrypted).country_code
    end

    def cross_border_sepa_payout?
      iban = iban_country_code
      return false if iban.blank? || iban == country
      SEPA_COUNTRY_CODES.include?(iban)
    end

    def validate_account_number
      iban = Ibandit::IBAN.new(account_number_decrypted)
      # Validate IBAN STRUCTURE (country code, length, characters, format) and the
      # mod-97 CHECK DIGITS, but NOT Ibandit's bundled bank-code registry. The full
      # `iban.valid?` additionally asserts the bank/clearing code exists in Ibandit's
      # pinned `structures.yml` registry, which lags real-world banks: it false-rejects
      # valid IBANs from newer institutions our payout rail (Stripe) accepts fine —
      # e.g. Lunar Bank's Swedish clearing range `9710` (gumroad-private#775), and the
      # same class as the Côte d'Ivoire registry gap (#471). The bank-code existence
      # check is Stripe's job at external-account creation, not our pre-validation.
      unless iban.valid_format? && iban.valid_check_digits?
        errors.add(:base, "The account number is invalid.")
        return
      end
      unless SEPA_COUNTRY_CODES.include?(iban.country_code)
        errors.add(:base, "The account number is invalid.")
        return
      end
      refuse_iban_without_recipient_agreement(iban.country_code)
    end

    # A seller must still be able to delete or replace an old account that Stripe refused.
    def refuse_iban_without_recipient_agreement(iban_country)
      return unless will_save_change_to_account_number?
      return unless Country.new(iban_country).supports_stripe_cross_border_payouts?

      # Stripe fixes the agreement at account creation. Before that, the bank save can survive
      # a failed compliance update, so both the current and proposed countries must qualify.
      account_country = user&.stripe_account&.country.presence
      countries = account_country ? [account_country] : [user&.alive_user_compliance_info&.legal_entity_country_code, legal_country_after_save]
      return if countries.compact_blank.all? { Country.new(_1).supports_stripe_cross_border_payouts? }

      errors.add(:base, "We can't pay out to an IBAN from #{ISO3166::Country[iban_country].common_name} on your account. Enter an IBAN from your own country instead.")
    end
end
