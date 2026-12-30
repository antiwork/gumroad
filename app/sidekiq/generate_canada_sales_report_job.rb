# frozen_string_literal: true

class GenerateCanadaSalesReportJob
  include Sidekiq::Job
  include FinanceReportFailureAlert
  include LongRunningJobTracking
  sidekiq_options retry: 5, queue: :default, lock: :until_executed, on_conflict: :log

  def perform(month, year)
    raise ArgumentError, "Invalid month" unless month.in?(1..12)
    raise ArgumentError, "Invalid year" unless year.in?(2014..3200)

    begin
      temp_file = Tempfile.new
      temp_file.write(row_headers.to_csv)

      timeout_seconds = ($redis.get(RedisKey.generate_canada_sales_report_job_max_execution_time_seconds) || 1.hour).to_i
      WithMaxExecutionTime.timeout_queries(seconds: timeout_seconds) do
        starts_at = Date.new(year, month).beginning_of_month.beginning_of_day
        ends_at = Date.new(year, month).end_of_month.end_of_day

        # Canadian sales are a tiny fraction of the month's purchases, but every leg used to
        # walk all of them and resolve the seller's country row by row (a compliance-info
        # query plus up to two GeoIP lookups each) — which is what made this job run for
        # hours. Restricting each leg to a precomputed superset of possibly-Canadian sellers
        # keeps ~99% of rows from ever being loaded. determine_country_name_and_province_name
        # below remains the only gate that decides what is reported, so output is unchanged.
        candidate_seller_ids = canadian_candidate_seller_ids(starts_at, ends_at)

        # Sales leg. not_chargedback_for_tax_reporting keeps, on top of the reversed (won)
        # chargebacks the old scope kept, event-dated chargebacks (see
        # Purchase::Reportable::CHARGEBACK_REPORTING_CUTOVER): their sale stays reported in
        # the purchase's own month while the clawback is reported by the chargeback leg
        # below. Chargebacks lost before the chargeback reporting cutover keep the legacy
        # drop so historical months regenerate as filed.
        Purchase.successful
          .not_fully_refunded_for_tax_reporting
          .not_chargedback_for_tax_reporting
          .where(seller_id: candidate_seller_ids)
          .where.not(stripe_transaction_id: nil)
          .where("purchases.created_at BETWEEN ? AND ?", starts_at, ends_at)
          .find_each do |purchase|
            # There is deliberately NO per-row
            # fully-refunded skip here: the not_fully_refunded_for_tax_reporting scope above is
            # the single gate. Any refunded purchase that reaches this loop either reports
            # gross amounts (post-cutover) or has a post-cutover refund row that needs this
            # sale row to offset — re-skipping it here would understate the period pair.
            next if purchase.chargedback_not_reversed? && !purchase.chargeback_event_dated_for_tax_reporting?

            country_name, province_name = determine_country_name_and_province_name(purchase)
            next unless country_name == Compliance::Countries::CAN.common_name

            temp_file.write(purchase_row(purchase, country_name, province_name).to_csv)
            temp_file.flush
          end

        # Refund leg: refunds issued during the reported month appear as their own negative
        # rows, dated by the refund's date, regardless of when the original purchase happened.
        # The purchase-side filters mirror the sales leg above (minus its date window) so a
        # refund is only reported when its purchase's sale was — or would have been — reported;
        # refunds of event-dated chargebacks ARE reported, since their sale row stays and the
        # chargeback leg claws back only what the refund didn't.
        Refund.for_tax_period_reporting(starts_at, ends_at)
          .joins(:purchase)
          .merge(
            Purchase.successful
              .not_chargedback_for_tax_reporting
              .where(seller_id: candidate_seller_ids)
              .where.not(purchases: { stripe_transaction_id: nil })
          )
          .find_each do |refund|
            purchase = refund.purchase

            country_name, province_name = determine_country_name_and_province_name(purchase)
            next unless country_name == Compliance::Countries::CAN.common_name

            temp_file.write(refund_row(refund, purchase, country_name, province_name).to_csv)
            temp_file.flush
          end

        # Chargeback leg: disputes formalized during the reported month appear as their own
        # negative rows, dated by the dispute event date (purchases.chargeback_date has
        # always held the processor's dispute-formalized timestamp, so no backfill is
        # needed). Amounts are net of the purchase's refunds — money already returned by a
        # refund was relieved by the refund's own reporting path and is not clawed back again.
        Purchase.chargebacks_for_tax_period_reporting(starts_at, ends_at)
          .successful
          .where(seller_id: candidate_seller_ids)
          .where.not(stripe_transaction_id: nil)
          .find_each do |purchase|
            country_name, province_name = determine_country_name_and_province_name(purchase)
            next unless country_name == Compliance::Countries::CAN.common_name

            row = chargeback_row(purchase, purchase.chargeback_date, -1, country_name, province_name)
            next unless row

            temp_file.write(row.to_csv)
            temp_file.flush
          end

        # Chargeback-reversal leg: disputes won during the reported month add their money
        # back as positive rows dated by the Dispute row's won_at (real dispute rows only —
        # reversal dates are never synthesized).
        Purchase.chargeback_reversals_for_tax_period_reporting(starts_at, ends_at)
          .successful
          .where(seller_id: candidate_seller_ids)
          .where.not(stripe_transaction_id: nil)
          .find_each do |purchase|
            won_at = purchase.chargeback_reversal_reporting_date
            next unless won_at&.between?(starts_at, ends_at)

            country_name, province_name = determine_country_name_and_province_name(purchase)
            next unless country_name == Compliance::Countries::CAN.common_name

            row = chargeback_row(purchase, won_at, 1, country_name, province_name)
            next unless row

            temp_file.write(row.to_csv)
            temp_file.flush
          end
      end

      temp_file.rewind

      s3_filename = "canada-sales-fees-report-#{year}-#{month}-#{SecureRandom.hex(4)}.csv"
      s3_report_key = "sales-tax/ca-sales-fees-monthly/#{s3_filename}"
      s3_object = Aws::S3::Resource.new.bucket(REPORTING_S3_BUCKET).object(s3_report_key)
      s3_object.upload_file(temp_file)
      s3_signed_url = s3_object.presigned_url(:get, expires_in: 1.week.to_i).to_s

      InternalNotificationWorker.perform_async(
        "payments",
        "Canada Sales Fees Reporting",
        "Canada #{year}-#{month} sales fees report is ready - #{s3_signed_url}",
        "green",
        { "s3_attachments" => [{ "bucket" => REPORTING_S3_BUCKET, "key" => s3_report_key, "filename" => s3_filename }] }
      )
    ensure
      temp_file.close
    end
  end

  private
    def purchase_row(purchase, country_name, province_name)
      [
        purchase.created_at,
        purchase.external_id,
        purchase.seller.external_id,
        purchase.seller.name_or_username,
        purchase.seller.form_email&.gsub(/.{0,4}@/, '####@'),
        country_name,
        province_name,
        purchase.link.external_id,
        purchase.link.name,
        purchase.link.is_recurring_billing? ? "Subscription" : "Product",
        purchase.link.native_type,
        purchase.ships_physical_good? ? "Physical" : "Digital",
        purchase.ships_physical_good? ? "DTC" : "BS",
        purchase.purchaser&.external_id,
        purchase.purchaser&.name_or_username,
        purchase.email&.gsub(/.{0,4}@/, '####@'),
        purchase.card_visual&.gsub(/.{0,4}@/, '####@'),
        purchase.country.presence || purchase.ip_country,
        buyer_province(purchase),
        purchase.price_cents_for_tax_reporting,
        purchase.fee_cents_for_tax_reporting,
        purchase.was_product_recommended? ? (purchase.price_cents_for_tax_reporting / 10.0).round : 0,
        purchase.tax_cents_for_tax_reporting,
        purchase.gumroad_tax_cents_for_tax_reporting,
        purchase.shipping_cents,
        purchase.total_cents_for_tax_reporting
      ]
    end

    # Same columns as a sale row, with the refund's own date and negated refund amounts, so
    # the refund lands in the month it happened.
    def refund_row(refund, purchase, country_name, province_name)
      refunded_price_cents = refund.amount_cents.to_i

      [
        refund.created_at,
        purchase.external_id,
        purchase.seller.external_id,
        purchase.seller.name_or_username,
        purchase.seller.form_email&.gsub(/.{0,4}@/, '####@'),
        country_name,
        province_name,
        purchase.link.external_id,
        purchase.link.name,
        purchase.link.is_recurring_billing? ? "Subscription" : "Product",
        purchase.link.native_type,
        purchase.ships_physical_good? ? "Physical" : "Digital",
        purchase.ships_physical_good? ? "DTC" : "BS",
        purchase.purchaser&.external_id,
        purchase.purchaser&.name_or_username,
        purchase.email&.gsub(/.{0,4}@/, '####@'),
        purchase.card_visual&.gsub(/.{0,4}@/, '####@'),
        purchase.country.presence || purchase.ip_country,
        buyer_province(purchase),
        -refunded_price_cents,
        -refund.fee_cents.to_i,
        purchase.was_product_recommended? ? -(refunded_price_cents / 10.0).round : 0,
        -refund.creator_tax_cents.to_i,
        -refund.gumroad_tax_cents.to_i,
        0,
        -refund.total_transaction_cents.to_i
      ]
    end

    # A chargeback (sign = -1) or chargeback-reversal (sign = +1) row: same columns as a sale
    # row, dated by the dispute event (or win) and carrying the purchase's amounts net of its
    # refunds (see Purchase::Reportable#price_cents_for_chargeback_reporting), signed.
    def chargeback_row(purchase, event_date, sign, country_name, province_name)
      price_cents = sign * purchase.price_cents_for_chargeback_reporting
      fee_cents = sign * purchase.fee_cents_for_chargeback_reporting
      tax_cents = sign * purchase.tax_cents_for_chargeback_reporting
      gumroad_tax_cents = sign * purchase.gumroad_tax_cents_for_chargeback_reporting
      total_cents = sign * purchase.total_cents_for_chargeback_reporting

      # A purchase fully refunded before its chargeback claws back nothing — every
      # net-of-refunds amount is zero. Skip the spurious all-zero row.
      return if [price_cents, fee_cents, tax_cents, gumroad_tax_cents, total_cents].all?(&:zero?)

      [
        event_date,
        purchase.external_id,
        purchase.seller.external_id,
        purchase.seller.name_or_username,
        purchase.seller.form_email&.gsub(/.{0,4}@/, '####@'),
        country_name,
        province_name,
        purchase.link.external_id,
        purchase.link.name,
        purchase.link.is_recurring_billing? ? "Subscription" : "Product",
        purchase.link.native_type,
        purchase.ships_physical_good? ? "Physical" : "Digital",
        purchase.ships_physical_good? ? "DTC" : "BS",
        purchase.purchaser&.external_id,
        purchase.purchaser&.name_or_username,
        purchase.email&.gsub(/.{0,4}@/, '####@'),
        purchase.card_visual&.gsub(/.{0,4}@/, '####@'),
        purchase.country.presence || purchase.ip_country,
        buyer_province(purchase),
        price_cents,
        fee_cents,
        purchase.was_product_recommended? ? (price_cents / 10.0).round : 0,
        tax_cents,
        gumroad_tax_cents,
        0,
        total_cents
      ]
    end

    def buyer_province(purchase)
      provinces = Compliance::Countries::CAN.subdivisions.values.map(&:code)
      if provinces.include?(purchase.state)
        purchase.state
      else
        provinces.include?(purchase.ip_state) ? purchase.ip_state : "Uncategorized"
      end
    end

    def row_headers
      [
        "Sale time",
        "Sale ID",
        "Seller ID",
        "Seller Name",
        "Seller Email",
        "Seller Country",
        "Seller Province",
        "Product ID",
        "Product Name",
        "Product / Subscription",
        "Product Type",
        "Physical/Digital Product",
        "Direct-To-Customer/Buy-Sell Product",
        "Buyer ID",
        "Buyer Name",
        "Buyer Email",
        "Buyer Card",
        "Buyer Country",
        "Buyer State",
        "Price",
        "Total Gumroad Fee",
        "Gumroad Discover Fee",
        "Creator Sales Tax",
        "Gumroad Sales Tax",
        "Shipping",
        "Total"
      ]
    end

    SELLER_BATCH_SIZE = 10_000

    # Every seller determine_country_name_and_province_name could resolve to Canada, and
    # possibly more — the per-row gate makes the final call, this set only has to never miss.
    # It deliberately ignores the per-row subtleties that could only shrink it (compliance
    # rows are considered regardless of created_at, is_business, or deletion; both country
    # columns are checked on every row), and GeoIP is consulted for every seller whose
    # users.country is blank — the one condition that is necessary for the per-row chain to
    # reach GeoIP at all. Bounded to sellers with activity in the reported window, so the
    # resulting id list stays small enough to inline into the legs' queries.
    def canadian_candidate_seller_ids(starts_at, ends_at)
      candidate_ids = []

      seller_ids_with_reportable_activity(starts_at, ends_at).each_slice(SELLER_BATCH_SIZE) do |seller_ids|
        candidate_ids.concat(
          UserComplianceInfo.where(user_id: seller_ids)
            .where.not("country IS NULL AND business_country IS NULL")
            .pluck(:user_id, :country, :business_country)
            .filter_map { |user_id, country, business_country| user_id if resolves_to_canada?(country) || resolves_to_canada?(business_country) }
        )

        User.where(id: seller_ids).pluck(:id, :country, :account_created_ip).each do |id, country, account_created_ip|
          if country.present?
            candidate_ids << id if resolves_to_canada?(country)
          elsif resolves_to_canada?(GeoIp.lookup(account_created_ip)&.country_name)
            candidate_ids << id
          end
        end
      end

      candidate_ids.uniq
    end

    # Distinct sellers that any of the four legs could report for this window. Each pluck
    # mirrors its leg's cheap, indexable filters only — the expensive per-row conditions
    # stay in the legs themselves.
    def seller_ids_with_reportable_activity(starts_at, ends_at)
      seller_ids = Purchase.successful
        .where.not(stripe_transaction_id: nil)
        .where("purchases.created_at BETWEEN ? AND ?", starts_at, ends_at)
        .distinct.pluck(:seller_id)
      # Through the purchase rather than refunds.seller_id, because that is the column the
      # refund leg filters on.
      seller_ids |= Refund.for_tax_period_reporting(starts_at, ends_at)
        .joins(:purchase).distinct.pluck("purchases.seller_id")
      seller_ids |= Purchase.chargebacks_for_tax_period_reporting(starts_at, ends_at)
        .distinct.pluck(:seller_id)
      seller_ids |= Purchase.chargeback_reversals_for_tax_period_reporting(starts_at, ends_at)
        .distinct.pluck(:seller_id)
      seller_ids.compact
    end

    # Same resolution as the per-row gate (find_by_name matches translated and unofficial
    # country names, not just "Canada"), memoized per distinct stored string.
    def resolves_to_canada?(country_name)
      @resolves_to_canada ||= Hash.new do |cache, name|
        cache[name] = Compliance::Countries.find_by_name(name)&.common_name == Compliance::Countries::CAN.common_name
      end
      @resolves_to_canada[country_name]
    end

    def determine_country_name_and_province_name(purchase)
      user_compliance_info = purchase.seller.user_compliance_infos.where("created_at < ?", purchase.created_at).where.not("country IS NULL AND business_country IS NULL").last rescue nil
      country_name = user_compliance_info&.legal_entity_country.presence
      province_code = user_compliance_info&.legal_entity_state.presence

      unless country_name.present?
        country_name = purchase.seller&.country
        province_code = purchase.seller&.state
      end

      unless country_name.present?
        country_name = GeoIp.lookup(purchase.seller&.account_created_ip)&.country_name
        province_code = GeoIp.lookup(purchase.seller&.account_created_ip)&.region_name
      end

      country_name = Compliance::Countries.find_by_name(country_name)&.common_name || "Uncategorized"
      province_name = Compliance::Countries::CAN.subdivisions.values.find { |subdivision| subdivision.code == province_code  }&.name || "Uncategorized"

      [country_name, province_name]
    end
end
