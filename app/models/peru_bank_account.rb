# frozen_string_literal: true

class PeruBankAccount < BankAccount
  include PeruBankAccount::AccountType

  BANK_ACCOUNT_TYPE = "PE"

  ACCOUNT_NUMBER_FORMAT_REGEX = /\A[0-9]{20}\z/
  private_constant :ACCOUNT_NUMBER_FORMAT_REGEX

  before_validation :set_default_account_type, on: :create, if: ->(bank_account) { bank_account.account_type.nil? }

  validate :validate_account_number
  validates :account_type, inclusion: { in: AccountType.all }, allow_nil: true

  def bank_account_type
    BANK_ACCOUNT_TYPE
  end

  def country
    Compliance::Countries::PER.alpha2
  end

  def currency
    Currency::PEN
  end

  def account_number_visual
    "******#{account_number_last_four}"
  end

  def to_hash
    {
      account_number: account_number_visual,
      bank_account_type:
    }
  end

  private
    def validate_account_number
      return if ACCOUNT_NUMBER_FORMAT_REGEX.match?(account_number_decrypted)
      errors.add :base, "The account number is invalid."
    end

    def set_default_account_type
      self.account_type = PeruBankAccount::AccountType::CHECKING
    end
end
