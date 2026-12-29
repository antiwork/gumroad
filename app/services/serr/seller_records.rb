# frozen_string_literal: true

# Collects the SERR seller records for one half-year reporting period.
#
# Who is reported (Taxation Administration (Reporting Exemptions for EDP Operators) Determination
# 2025 and its Explanatory Statement):
#
# - Every sale of a seller who was in Australia during the period, by any indicator: a compliance
#   record live in the period with an Australian address (personal or business), an Australian bank
#   account live in the period, or a Stripe account in Australia live in the period. The records
#   of the period count, not only today's, so a seller who has since moved abroad is still reported.
#   A seller with no compliance record in the period is judged on the first one they gave after it.
# - For periods that start before 1 July 2025 only, a foreign seller's sales to buyers in Australia
#   (and none of their other sales). The exemption for supplies where the platform is the supplier
#   under GST Act s 84-55 applies only to periods starting on or after that date.
# - Except substantial suppliers: sellers whose sales through Gumroad in the period, GST included,
#   reach A$1,000,000, pro-rated for a seller whose first sale falls inside the period. Listed
#   entities and government bodies are exempt too, but nothing in our data marks them.
#
# A sale counts when it is paid, successful and was not lost to a chargeback (a chargeback the
# seller won is reversed, so that sale still counts). Each seller gets one transaction row per
# quarter with sales, as the ATO asks for quarterly rows inside the half-year report.
#
# Gross is GST-inclusive: the seller's price plus the Australian GST Gumroad collected on the sale,
# minus effective refunds and the GST part of them. That GST is also reported on its own. Other
# countries' taxes are not GST and stay out. Fees are Gumroad's fee on those sales. Amounts are
# converted at the AUD-per-USD rate supplied for each quarter.
#
# `residents_only: true` keeps only the sellers of the first rule, those in Australia by an
# indicator. It is for callers that write to the sellers as Australian sellers; the report itself
# never sets it.
class Serr::SellerRecords
  AUSTRALIA = "Australia"
  AUSTRALIA_CODE = "au"
  AUSTRALIA_DIALING_CODE = "61"
  BATCH_SIZE = 1_000
  # Determination 2025 s 7(3), Explanatory Statement paragraph 12.
  FOREIGN_SALES_EXEMPT_FROM = Date.new(2025, 7, 1)
  SUBSTANTIAL_SUPPLIER_AUD = BigDecimal("1000000")
  # The buyer's country, with the same precedence the tax remittance uses.
  BUYER_COUNTRY_SQL = "COALESCE(NULLIF(purchases.country, ''), purchases.ip_country)"

  def initialize(period_start:, aud_per_usd_by_quarter:, residents_only: false)
    @period_start = period_start
    @residents_only = residents_only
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
    candidate_user_ids(after_user_id:).each_slice(BATCH_SIZE) do |user_ids|
      reportable = reportable_totals(user_ids)
      infos = reportable.empty? ? {} : compliance_infos(reportable.keys)
      users = reportable.empty? ? {} : User.where(id: reportable.keys).index_by(&:id)

      user_ids.each do |user_id|
        @last_user_id = user_id
        next unless reportable.key?(user_id)

        yield seller(users.fetch(user_id), infos[user_id], reportable[user_id])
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

  def foreign_sales_reportable?
    @period_start < FOREIGN_SALES_EXEMPT_FROM
  end

  private
    def foreign_sellers_included?
      foreign_sales_reportable? && !@residents_only
    end

    def candidate_user_ids(after_user_id: nil)
      ids = resident_user_ids.to_a
      ids |= australian_buyer_seller_ids if foreign_sellers_included?
      ids = ids.select { |id| id > after_user_id } if after_user_id
      ids.sort
    end

    # Sellers with any Australian indicator on a record live at some point in the period. A seller
    # who sold before giving any compliance record is judged on the first one they gave.
    def resident_user_ids
      @resident_user_ids ||= Set.new(
        live_in_period(australian_compliance_infos).distinct.pluck(:user_id) +
        first_compliance_info_after_period_user_ids +
        live_in_period(AustralianBankAccount).distinct.pluck(:user_id) +
        live_in_period(MerchantAccount).where(country: AUSTRALIA_CODE.upcase).where.not(user_id: nil).distinct.pluck(:user_id)
      )
    end

    def australian_compliance_infos
      UserComplianceInfo.where("user_compliance_info.country = :au OR user_compliance_info.business_country = :au", au: AUSTRALIA)
    end

    def first_compliance_info_after_period_user_ids
      after_period = australian_compliance_infos.where("user_compliance_info.created_at > ?", @period_end.end_of_day)
      after_period.distinct.pluck(:user_id).each_slice(BATCH_SIZE).flat_map do |user_ids|
        first_ids = UserComplianceInfo.where(user_id: user_ids).group(:user_id).minimum(:id).values
        after_period.where(id: first_ids).pluck(:user_id)
      end
    end

    # One scan of the period's sales, so it is kept for the next chunk walked by this instance.
    def australian_buyer_seller_ids
      @australian_buyer_seller_ids ||= sales(@period_start, @period_end).where("#{BUYER_COUNTRY_SQL} = ?", AUSTRALIA).distinct.pluck(:seller_id)
    end

    def live_in_period(model)
      table = model.table_name
      model.where("#{table}.created_at <= ?", @period_end.end_of_day)
        .where("#{table}.deleted_at IS NULL OR #{table}.deleted_at >= ?", @period_start.beginning_of_day)
    end

    # A reminder can lead to a new revision after the reporting period. Keep the period's
    # record and use the current one to fill blanks only for the same Australian individual.
    def compliance_infos(user_ids)
      ids = live_in_period(UserComplianceInfo).where(user_id: user_ids).group(:user_id).maximum(:id)
      infos = UserComplianceInfo.where(id: ids.values).index_by(&:user_id)
      missing = user_ids - infos.keys
      revised = infos.values.select { |info| info.deleted_at && info.is_individual? && info.country == AUSTRALIA }
      return infos if missing.empty? && revised.empty?

      current_ids = UserComplianceInfo.alive.where(user_id: missing + revised.map(&:user_id)).group(:user_id).maximum(:id)
      current = UserComplianceInfo.where(id: current_ids.values).index_by(&:user_id)
      infos.merge(current) { |_, original, latest| complete_personal_details(original, latest) }
    end

    def complete_personal_details(original, latest)
      return original unless latest.is_individual? && latest.country == AUSTRALIA && latest.created_at > @period_end.end_of_day
      return original unless %i[first_name last_name birthday].all? { |field| original[field].blank? || original[field] == latest[field] }

      info = original.dup
      info.first_name = latest.first_name if info.first_name.blank?
      info.last_name = latest.last_name if info.last_name.blank?
      info.birthday ||= latest.birthday
      info.phone = latest.phone.presence || latest.telephone_number if info.phone.blank? && info.telephone_number.blank?

      # Never assemble an address from two different places.
      address_fields = %i[street_address city state zip_code]
      if (info.street_address.blank? || info.city.blank?) && address_fields.all? { |field| info[field].blank? || info[field] == latest[field] }
        address_fields.each { |field| info[field] = latest[field] }
      end
      info
    end

    # A chargeback the seller won is reversed, so the sale stands and belongs in the quarter it was
    # made in; only a lost chargeback drops it. not_chargedback_for_tax_reporting is the wrong scope
    # here: it keeps a lost chargeback's sale in its own period and pairs it with a separate
    # negative chargeback leg, and this report has no leg to pair it with, so using it would
    # overstate gross.
    def sales(from, to)
      Purchase.successful.not_chargedback_or_chargedback_reversed
        .where(created_at: from.beginning_of_day..to.end_of_day)
        .where("purchases.price_cents > 0")
    end

    # { user_id => { quarter_start => totals } } for the sellers to report, with each seller's
    # totals limited to the sales that are reportable for them.
    def reportable_totals(user_ids)
      residents = resident_user_ids
      reportable = {}
      quarterly_totals(user_ids).each do |user_id, by_quarter|
        resident = residents.include?(user_id)
        next unless resident || foreign_sellers_included?
        next if substantial_supplier?(user_id, by_quarter)

        scope = resident ? :all : :australian_buyers
        quarterly = by_quarter.filter_map do |quarter_start, total|
          [quarter_start, total[scope].merge(quarter_end: total[:quarter_end])] if total[scope][:sales].positive?
        end.to_h
        reportable[user_id] = quarterly if quarterly.any?
      end
      reportable
    end

    def quarterly_totals(user_ids)
      totals = Hash.new { |hash, key| hash[key] = {} }
      australian_buyer = "#{BUYER_COUNTRY_SQL} = #{ActiveRecord::Base.connection.quote(AUSTRALIA)}"
      kept = "NOT (purchases.stripe_refunded <=> 1)"
      quarters.each do |quarter_start, quarter_end|
        quarter_sales = sales(quarter_start, quarter_end).where(seller_id: user_ids)
        refunded = Refund.effective.joins(:purchase).merge(quarter_sales).group("purchases.seller_id")
          .pluck("purchases.seller_id",
                 Arel.sql("SUM(refunds.amount_cents)"),
                 Arel.sql("SUM(CASE WHEN #{australian_buyer} THEN refunds.amount_cents ELSE 0 END)"),
                 Arel.sql("SUM(CASE WHEN #{australian_buyer} THEN COALESCE(refunds.gumroad_tax_cents, 0) ELSE 0 END)"))
          .to_h { |seller_id, *amounts| [seller_id, amounts.map(&:to_i)] }

        quarter_sales.group(:seller_id).pluck(
          :seller_id,
          Arel.sql("COUNT(*)"), Arel.sql("SUM(purchases.price_cents)"), Arel.sql("SUM(purchases.fee_cents)"),
          Arel.sql("SUM(CASE WHEN #{kept} THEN 1 ELSE 0 END)"),
          Arel.sql("SUM(CASE WHEN #{australian_buyer} THEN 1 ELSE 0 END)"),
          Arel.sql("SUM(CASE WHEN #{australian_buyer} THEN purchases.price_cents ELSE 0 END)"),
          Arel.sql("SUM(CASE WHEN #{australian_buyer} THEN purchases.fee_cents ELSE 0 END)"),
          Arel.sql("SUM(CASE WHEN #{australian_buyer} AND #{kept} THEN 1 ELSE 0 END)"),
          Arel.sql("SUM(CASE WHEN #{australian_buyer} THEN COALESCE(purchases.gumroad_tax_cents, 0) ELSE 0 END)")
        ).each do |seller_id, sales, price, fee, count, au_sales, au_price, au_fee, au_count, gst|
          refund, au_refund, refund_gst = refunded.fetch(seller_id, [0, 0, 0])
          gst_cents = gst.to_i - refund_gst
          totals[seller_id][quarter_start] = {
            quarter_end:,
            all: { sales: sales.to_i, gross_cents: price.to_i + gst_cents - refund, gst_cents:, fee_cents: fee.to_i, count: count.to_i },
            australian_buyers: { sales: au_sales.to_i, gross_cents: au_price.to_i + gst_cents - au_refund, gst_cents:, fee_cents: au_fee.to_i, count: au_count.to_i },
          }
        end
      end
      totals
    end

    # Sales through Gumroad in the period, GST included, of at least A$1,000,000, or a pro-rated
    # share of it for a seller whose first sale falls inside the period. All of the seller's sales
    # count towards it, also for a foreign seller who is reported only for sales to Australia.
    def substantial_supplier?(user_id, by_quarter)
      total_aud = by_quarter.sum { |quarter_start, total| aud(total[:all][:gross_cents], quarter_start) }
      period_days = (@period_end - @period_start).to_i + 1
      return false if total_aud < SUBSTANTIAL_SUPPLIER_AUD / period_days

      first_sale_on = Purchase.successful.where(seller_id: user_id).minimum(:created_at)&.to_date
      days = first_sale_on && first_sale_on > @period_start ? (@period_end - first_sale_on).to_i + 1 : period_days
      total_aud >= SUBSTANTIAL_SUPPLIER_AUD * days / period_days
    end

    def aud(cents, quarter_start)
      cents.to_d / 100 * @aud_per_usd_by_quarter.fetch(quarter_start).to_d
    end

    # A seller reported only for sales to buyers in Australia may have no compliance record; an
    # empty one leaves their record incomplete, and the builder lists what is missing.
    def seller(user, info, quarterly)
      info ||= UserComplianceInfo.new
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
          Serr::ReportBuilder::Transaction.new(
            period_start: quarter_start,
            period_end: total[:quarter_end],
            gross_aud: aud(total[:gross_cents], quarter_start),
            gst_aud: aud(total[:gst_cents], quarter_start),
            fees_aud: aud(total[:fee_cents], quarter_start),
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
    # before it, then to what is on file now, then to their own connected Stripe account live in the
    # period. A sale on a connected account pays the seller at once and Gumroad makes no payout for
    # it, so such a sale after the last payout means the connected account was paid last.
    def financial_account(user)
      payment = user.payments.where(state: "completed").where("created_at <= ?", @period_end.end_of_day).order(:created_at).last
      direct_sale = last_direct_sale(user)
      if direct_sale && (payment.nil? || direct_sale.created_at > payment.created_at)
        online_account(user, direct_sale.merchant_account.charge_processor_merchant_id)
      elsif payment&.processor == PayoutProcessorType::PAYPAL && payment.payment_address.present?
        online_account(user, payment.payment_address)
      elsif payment && paid_to_bank?(user, payment)
        bank_account(payment.bank_account)
      elsif payment&.stripe_connect_account_id.present?
        online_account(user, payment.stripe_connect_account_id)
      elsif user.active_bank_account
        bank_account(user.active_bank_account)
      elsif user.payment_address.present?
        online_account(user, user.payment_address)
      elsif (connected_account_id = connected_stripe_account_id(user))
        online_account(user, connected_account_id)
      end
    end

    # Every Stripe payout names a Stripe account. Unless it is the seller's own connected account,
    # Gumroad manages it and the money goes on to the bank account of the payout. A debit card has
    # only a masked number, which identifies no account.
    def paid_to_bank?(user, payment)
      return false if payment.bank_account.nil? || payment.bank_account.is_a?(CardBankAccount)

      !user.merchant_accounts.stripe_connect.exists?(charge_processor_merchant_id: payment.stripe_connect_account_id)
    end

    def last_direct_sale(user)
      connected_account_ids = user.merchant_accounts.stripe_connect.ids
      return if connected_account_ids.empty?

      Purchase.successful.where(seller_id: user.id, merchant_account_id: connected_account_ids).where("purchases.price_cents > 0")
              .where("purchases.created_at <= ?", @period_end.end_of_day).order(:created_at).last
    end

    def connected_stripe_account_id(user)
      live_in_period(user.merchant_accounts.stripe_connect).order(:created_at, :id).last&.charge_processor_merchant_id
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
