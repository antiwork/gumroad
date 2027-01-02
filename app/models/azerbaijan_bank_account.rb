# frozen_string_literal: true

class AzerbaijanBankAccount < BankAccount
  BANK_ACCOUNT_TYPE = "AZ"

  BANK_CODE_FORMAT_REGEX = /^\d{6}$/
  private_constant :BANK_CODE_FORMAT_REGEX

  NOT_A_BANK_CODE = "123456"
  private_constant :NOT_A_BANK_CODE

  BRANCH_CODE_FORMAT_REGEX = /^\d{6}$/
  private_constant :BRANCH_CODE_FORMAT_REGEX

  NOT_A_BRANCH_CODE = "234567"
  private_constant :NOT_A_BRANCH_CODE

  # NABZ is the Central Bank of Azerbaijan. Banks publish their own correspondent accounts there next to their
  # codes, and sellers copy those instead of their own IBAN.
  CENTRAL_BANK_IBAN_REGEX = /\AAZ\d{2}NABZ/
  private_constant :CENTRAL_BANK_IBAN_REGEX

  alias_attribute :bank_code, :bank_number

  validate :validate_bank_code
  validate :validate_branch_code
  validate :validate_account_number, if: -> { Rails.env.production? }

  def routing_number
    "#{bank_code}-#{branch_code}"
  end

  def bank_account_type
    BANK_ACCOUNT_TYPE
  end

  def country
    Compliance::Countries::AZE.alpha2
  end

  def currency
    Currency::AZN
  end

  def to_hash
    {
      routing_number:,
      account_number: account_number_visual,
      bank_account_type:
    }
  end

  def third_party_account_number?
    super || compact_account_number.match?(CENTRAL_BANK_IBAN_REGEX)
  end

  private
    def validate_bank_code
      if bank_code.to_s.strip == NOT_A_BANK_CODE
        errors.add :base, "Enter the 6-digit code of your own bank." if new_record? || will_save_change_to_bank_number?
        return
      end

      return if BANK_CODE_FORMAT_REGEX.match?(bank_code)
      errors.add :base, "The bank code is invalid."
    end

    def validate_branch_code
      if branch_code.to_s.strip == NOT_A_BRANCH_CODE
        errors.add :base, "Enter the 6-digit branch code of your own bank branch." if new_record? || will_save_change_to_branch_code?
        return
      end

      return if BRANCH_CODE_FORMAT_REGEX.match?(branch_code)
      errors.add :base, "The branch code is invalid."
    end

    def validate_account_number
      return if Ibandit::IBAN.new(account_number_decrypted).valid?

      errors.add :base, "The account number is invalid."
    end
end
