# frozen_string_literal: true

# Collects the SERR seller records for one half-year reporting period.
#
# A seller is reportable when their live compliance record puts the legal entity in Australia and
# they had a paid, successful sale in the period that was not lost to a chargeback (a chargeback
# the seller won is reversed, so that sale still counts). Each seller gets one
# transaction row per quarter with sales, as the ATO asks for quarterly rows inside the
# half-year report.
#
# Amounts are the seller's price (Gumroad's own tax is excluded, since Gumroad is the merchant of
# record for it) minus effective refunds, converted at the AUD-per-USD rate supplied for each
# quarter. Fees are Gumroad's fee on those sales.
class Serr::SellerRecords
  AUSTRALIA = "Australia"
  AUSTRALIA_CODE = "au"
  AUSTRALIA_DIALING_CODE = "61"
  BATCH_SIZE = 1_000

  def initialize(period_start:, aud_per_usd_by_quarter:)
    @period_start = period_start
    @period_end = period_start.advance(months: 6) - 1.day
    @aud_per_usd_by_quarter = aud_per_usd_by_quarter
    missing = quarters.map(&:first) - aud_per_usd_by_quarter.keys
    raise ArgumentError, "Missing AUD-per-USD rate for quarters starting #{missing.join(", ")}" if missing.any?
  end

  # Walks the reportable sellers in user_id order, optionally starting after a cursor and
  # stopping at a count, so a pass that costs hours can be run in chunks. Each chunk resumes
  # after `last_user_id`, the last CANDIDATE id it examined rather than the last seller it
  # yielded: a window of candidates with no sales in the period yields nothing and would
  # otherwise be walked again for ever. Returns false when it stopped at `max_sellers`.
  attr_reader :last_user_id

  def each(after_user_id: nil, max_sellers: nil)
    return enum_for(:each, after_user_id:, max_sellers:) unless block_given?

    yielded = 0
    australian_compliance_infos(after_user_id:).each_slice(BATCH_SIZE) do |infos|
      totals = quarterly_totals(infos.map(&:user_id))
      users = totals.empty? ? {} : User.where(id: totals.keys).index_by(&:id)

      infos.each do |info|
        @last_user_id = info.user_id
        next unless totals.key?(info.user_id)

        yield seller(users.fetch(info.user_id), info, totals[info.user_id])
        yielded += 1
        return false if max_sellers && yielded >= max_sellers
      end
    end
    true
  end

  def quarters
    [0, 3].map do |offset|
      start = @period_start.advance(months: offset)
      [start, start.advance(months: 3) - 1.day]
    end
  end

  private
    # The latest live compliance record per seller, kept only if it is Australian, so a seller who
    # has since moved abroad is not reported off an old record.
    def australian_compliance_infos(after_user_id: nil)
      candidates = UserComplianceInfo.alive
        .where("country = :au OR (is_business = TRUE AND business_country = :au)", au: AUSTRALIA)
        .distinct
      candidates = candidates.where(user_id: (after_user_id + 1)..) if after_user_id
      candidate_user_ids = candidates.order(:user_id).pluck(:user_id)

      # Lazy, so a caller that stops at a count does not load the records of every seller after it.
      candidate_user_ids.each_slice(BATCH_SIZE).lazy.flat_map do |user_ids|
        latest_ids = UserComplianceInfo.alive.where(user_id: user_ids).group(:user_id).maximum(:id).values
        # Sorted back into user_id order: a row's own id says nothing about its seller, and the
        # caller's cursor relies on the walk never going backwards.
        UserComplianceInfo.where(id: latest_ids).sort_by(&:user_id)
          .select { |info| info.legal_entity_country_code&.downcase == AUSTRALIA_CODE }
      end
    end

    def quarterly_totals(user_ids)
      totals = Hash.new { |hash, key| hash[key] = {} }
      quarters.each do |quarter_start, quarter_end|
        # A chargeback the seller won is reversed, so the sale stands and belongs in the quarter it
        # was made in; only a lost chargeback drops it. not_chargedback_for_tax_reporting is the
        # wrong scope here: it keeps a lost chargeback's sale in its own period and pairs it with a
        # separate negative chargeback leg, and this report has no leg to pair it with, so using it
        # would overstate gross.
        sales = Purchase.successful.not_chargedback_or_chargedback_reversed
          .where(seller_id: user_ids, created_at: quarter_start.beginning_of_day..quarter_end.end_of_day)
          .where("purchases.price_cents > 0")
        refunded = Refund.effective.joins(:purchase).merge(sales).group("purchases.seller_id").sum("refunds.amount_cents")
        sales.group(:seller_id).pluck(:seller_id, Arel.sql("SUM(price_cents)"), Arel.sql("SUM(fee_cents)"),
                                      Arel.sql("SUM(CASE WHEN stripe_refunded = 1 THEN 0 ELSE 1 END)")).each do |seller_id, price, fee, count|
          totals[seller_id][quarter_start] = {
            gross_cents: price.to_i - refunded.fetch(seller_id, 0).to_i,
            fee_cents: fee.to_i,
            count: count.to_i,
            quarter_end:
          }
        end
      end
      totals
    end

    def seller(user, info, quarterly)
      individual = !info.is_business?
      Serr::ReportBuilder::Seller.new(
        id: user.external_id,
        individual:,
        first_name: info.first_name,
        last_name: info.last_name,
        birthday: info.birthday,
        organisation_name: info.business_name,
        **tax_ids(info),
        email: user.email,
        phone: phone(individual ? (info.phone.presence || info.telephone_number) : (info.business_phone.presence || info.phone)),
        address: address(info),
        financial_account: financial_account(user),
        transactions: quarterly.sort.map do |quarter_start, total|
          rate = @aud_per_usd_by_quarter.fetch(quarter_start).to_d
          Serr::ReportBuilder::Transaction.new(
            period_start: quarter_start,
            period_end: total[:quarter_end],
            gross_aud: total[:gross_cents].to_d / 100 * rate,
            fees_aud: total[:fee_cents].to_d / 100 * rate,
            activity_count: total[:count]
          )
        end
      )
    end

    # An 11-digit business number is an ABN; anything else (an ACN, a foreign number) goes in as a TIN.
    def tax_ids(info)
      raw = (info.is_business? ? info.business_tax_id : nil).to_s.gsub(/\D/, "")
      return { abn: nil, tin: nil, tin_country_code: nil } if raw.blank?
      return { abn: raw, tin: nil, tin_country_code: nil } if raw.length == 11

      { abn: nil, tin: raw, tin_country_code: info.business_country_code&.downcase }
    end

    def address(info)
      Serr::ReportBuilder::Address.new(
        line1: info.legal_entity_street_address,
        line2: nil,
        locality: info.legal_entity_city,
        state: info.legal_entity_state_code || info.legal_entity_state,
        postcode: info.legal_entity_zip_code,
        country_code: info.legal_entity_country_code&.downcase
      )
    end

    # Australian numbers are split the way the ATO asks: mobiles (04...) in the mobile field,
    # landlines as a two-digit area code plus the local number. Anything else keeps its digits.
    def phone(raw)
      digits = raw.to_s.gsub(/\D/, "")
      return nil if digits.blank?

      national = if digits.start_with?(AUSTRALIA_DIALING_CODE) && digits.length == 11
        "0#{digits[2..]}"
      elsif digits.length == 10 && digits.start_with?("0")
        digits
      elsif digits.length == 9 && !digits.start_with?("0")
        "0#{digits}"
      end

      if national.nil?
        Serr::ReportBuilder::Phone.new(country_code: nil, area_code: nil, landline: nil, mobile: digits.first(16))
      elsif national.start_with?("04")
        Serr::ReportBuilder::Phone.new(country_code: AUSTRALIA_DIALING_CODE, area_code: nil, landline: nil, mobile: national)
      else
        Serr::ReportBuilder::Phone.new(country_code: AUSTRALIA_DIALING_CODE, area_code: national.first(2), landline: national[2..], mobile: nil)
      end
    end

    # The account the seller was last paid to in the period, falling back to the most recent one
    # before it, then to what is on file now.
    def financial_account(user)
      payment = user.payments.where(state: "completed").where("created_at <= ?", @period_end.end_of_day).order(:created_at).last
      if payment&.processor == PayoutProcessorType::PAYPAL && payment.payment_address.present?
        online_account(user, payment.payment_address)
      elsif payment&.stripe_connect_account_id.present?
        online_account(user, payment.stripe_connect_account_id)
      elsif payment&.bank_account
        bank_account(payment.bank_account)
      elsif user.active_bank_account
        bank_account(user.active_bank_account)
      elsif user.payment_address.present?
        online_account(user, user.payment_address)
      end
    end

    def online_account(user, identifier)
      Serr::ReportBuilder::FinancialAccount.new(kind: :online, name: user.name, bank_identifier: nil, account_identifier: identifier)
    end

    def bank_account(account)
      number = account.account_number.to_s.gsub(/[ -]/, "")
      domestic = account.is_a?(AustralianBankAccount) && number.length <= 9 && account.routing_number.to_s.match?(/\A\d{6}\z/)
      Serr::ReportBuilder::FinancialAccount.new(
        kind: domestic ? :domestic : :international,
        name: account.account_holder_full_name,
        bank_identifier: account.routing_number,
        account_identifier: number.presence
      )
    end
end
