# frozen_string_literal: true

module PeruBankAccount::AccountType
  CHECKING = "checking"
  SAVINGS = "savings"

  def self.all
    [
      CHECKING,
      SAVINGS
    ]
  end
end
