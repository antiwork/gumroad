# frozen_string_literal: true

class Exports::TaxSummary::Base
  attr_reader :date_in_year

  def initialize(user:, year:)
    @user = user
    @date_in_year = Date.new(year)
  end

  def perform
    payouts_summary
  end

  private
    def payouts_summary
      return { transaction_cents_by_month: {},
               total_transaction_cents: 0,
               transactions_count: 0 } unless @user.sales_for_1099_k(year_range).exists?

      transaction_cents_by_month = Hash.new(0)
      total_transaction_cents = 0
      transactions_count = 0

      (0..11).each do |i|
        month_date = date_in_year + i.months
        sales_scope = sales_scope_for(month_date)
        transaction_cents = sales_scope.sum(:total_transaction_cents)

        transaction_cents_by_month[i] = transaction_cents
        total_transaction_cents += transaction_cents
        transactions_count += sales_scope.count
      end

      { transaction_cents_by_month:,
        total_transaction_cents:,
        transactions_count: }
    end

    # The same sales the 1099-K filing check counts (User::Taxation#sales_for_1099_k), in the
    # seller's own time zone, so the reported gross is the one that made the seller eligible.
    # Ranges are full days: a Date bound would cut off the last day of each month after midnight.
    def sales_scope_for(date)
      @user.sales_for_1099_k(date.in_time_zone(@user.timezone).all_month)
    end

    def year_range
      date_in_year.in_time_zone(@user.timezone).all_year
    end
end
