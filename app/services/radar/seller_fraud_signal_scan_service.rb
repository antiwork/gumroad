# frozen_string_literal: true

# Aggregates fraud signals per seller, which nothing did before: an early fraud warning refunds its
# own purchase and blocks that buyer individually, and Radar::SellerRiskStatsService has only ever
# been read by the admin panel. This scans and reports; suspending, blocking or holding a payout
# stays a human decision.
class Radar::SellerFraudSignalScanService
  # The window Radar::SellerRiskStatsService measures, and the same span for the signals and for the
  # sales they are a share of — a share over mismatched windows moves for reasons unrelated to the
  # seller.
  LOOKBACK_PERIOD = 90.days

  # A share means nothing below a real sales base: two disputes on five sales is 40% and is only a
  # small shop having a bad month.
  MIN_SUCCESSFUL_SALES = 25

  # Provisional: low enough to report a seller on the way up rather than once the damage is done. It
  # has to be replayed against known-bad accounts before it decides anything automatically.
  FRAUD_SIGNAL_SHARE_THRESHOLD = 0.25

  # Bounds the one expensive step. Sellers that appear in a dispute or an early fraud warning are a
  # rare set, so this only stops a pathological window from becoming an unbounded IN list.
  MAX_CANDIDATES = 5_000

  def self.call
    new.call
  end

  # => { sellers: [{ seller_id:, email:, created_at:, successful_sales:, disputes:,
  #                  fraudulent_disputes:, efws:, signals:, share: }], truncated: }
  def call
    window = LOOKBACK_PERIOD.ago

    signals = signal_counts(window)

    candidate_ids = signals.keys
    truncated = candidate_ids.size > MAX_CANDIDATES
    candidate_ids = candidate_ids.first(MAX_CANDIDATES)

    sales = successful_sales_counts(candidate_ids, window)

    sellers = candidate_ids.filter_map do |seller_id|
      successful_sales = sales.fetch(seller_id, 0)
      next if successful_sales < MIN_SUCCESSFUL_SALES

      seen = signals.fetch(seller_id)
      total_disputes = seen[:disputes].values.sum
      total_signals = total_disputes + seen[:efws]
      share = total_signals.to_f / successful_sales
      next if share < FRAUD_SIGNAL_SHARE_THRESHOLD

      {
        seller_id:,
        successful_sales:,
        disputes: total_disputes,
        fraudulent_disputes: seen[:disputes].fetch(Dispute::REASON_FRAUDULENT, 0) +
          seen[:disputes].fetch(Dispute::REASON_UNRECOGNIZED, 0),
        efws: seen[:efws],
        signals: total_signals,
        share: share.round(4),
      }
    end

    sellers.sort_by! { |seller| [-seller[:share], -seller[:signals], seller[:seller_id]] }
    identities = seller_identities(sellers.map { |seller| seller[:seller_id] })

    {
      sellers: sellers.map { |seller| seller.merge(identities.fetch(seller[:seller_id], {})) },
      truncated:,
    }
  end

  private
    # The numerator, counted once per incident and only over the sales the denominator counted.
    #
    # Window: a signal counts only when the sale it hangs off is inside the lookback. A dispute filed
    # last week against a purchase from two years ago used to land in the numerator while the
    # denominator had never counted that purchase, and a charge-linked signal was not windowed at
    # all, since the charge carries no created_at of its own — it folds onto the in-window purchases
    # of that charge and drops when there are none.
    #
    # Dedup: EarlyFraudWarning::UpdateService sets `dispute` on the warning, so summing the dispute
    # and warning counts names one incident twice. Keying the dedup on the sale rather than on
    # `dispute_id` also catches the warning that shares a sale with a counted dispute but was never
    # linked. Both numbers stay in the output, so a reviewer still sees a sale that drew two signals.
    def signal_counts(window)
      disputes = dispute_rows(window)
      warnings = warning_rows(window)
      counted = in_window_sales(disputes, warnings, window)

      ledgers = {}

      disputes.each do |row|
        sale = sale_for(row, counted)
        next if sale.nil?

        ledger = (ledgers[sale[:seller_id]] ||= { disputes: Hash.new(0), efws: 0, sale_keys: Set.new })
        ledger[:disputes][row[:reason]] += 1
        ledger[:sale_keys].merge(sale[:sale_keys])
      end

      warnings.each do |row|
        sale = sale_for(row, counted)
        next if sale.nil?

        ledger = (ledgers[sale[:seller_id]] ||= { disputes: Hash.new(0), efws: 0, sale_keys: Set.new })
        next if sale[:sale_keys].any? { |key| ledger[:sale_keys].include?(key) }

        ledger[:efws] += 1
        ledger[:sale_keys].merge(sale[:sale_keys])
      end

      ledgers
    end

    # The seller a signal belongs to and the keys that identify the sale, or nil when the denominator
    # counted no sale for it. A charge-linked signal carries the charge and each of its in-window
    # purchases, so a checkout that drew both a dispute and a warning is one sale.
    def sale_for(row, counted)
      if row[:purchase_id]
        purchase = counted[:purchases][row[:purchase_id]]
        return nil if purchase.nil?

        { seller_id: purchase[:seller_id], sale_keys: ["purchase:#{row[:purchase_id]}"] }
      elsif row[:charge_id]
        purchases = counted[:charges][row[:charge_id]]
        return nil if purchases.blank?

        {
          seller_id: purchases.first[:seller_id],
          sale_keys: ["charge:#{row[:charge_id]}", *purchases.map { |purchase| "purchase:#{purchase[:id]}" }],
        }
      end
    end

    # One seller can carry several dispute reasons, and only the fraudulent ones matter as a fraud
    # signal — so the counts come back keyed by both and the split is reported rather than lost.
    def dispute_rows(window)
      Dispute.excluding_paypal_processor
             .where.not(state: "won")
             .where.not(seller_id: nil)
             .where("disputes.created_at >= ?", window)
             .pluck(:reason, :purchase_id, :charge_id)
             .map { |reason, purchase_id, charge_id| { reason:, purchase_id:, charge_id: } }
    end

    # An early fraud warning hangs off exactly one purchase or one charge (the model validates the
    # XOR); both shapes are read because a charge-linked warning belongs to a multi-item checkout the
    # purchase join cannot see.
    def warning_rows(window)
      EarlyFraudWarning.where("purchase_early_fraud_warnings.created_at >= ?", window)
                       .pluck(:purchase_id, :charge_id)
                       .map { |purchase_id, charge_id| { purchase_id:, charge_id: } }
    end

    # The sales the numerator may name, read only for the purchases and charges that a signal names
    # and through the same predicate the denominator counts.
    def in_window_sales(disputes, warnings, window)
      rows = disputes + warnings
      purchase_ids = rows.filter_map { |row| row[:purchase_id] }.uniq
      charge_ids = rows.filter_map { |row| row[:charge_id] }.uniq
      counted = in_window_purchases(window)

      charges =
        if charge_ids.empty?
          {}
        else
          counted.joins(:charge_purchase)
                 .where(charge_purchases: { charge_id: charge_ids })
                 .pluck("charge_purchases.charge_id", "purchases.id", "purchases.seller_id")
                 .group_by(&:first)
                 .transform_values { |matches| matches.map { |_, id, seller_id| { id:, seller_id: } } }
        end

      {
        purchases: purchase_ids.empty? ? {} : counted.where(id: purchase_ids).pluck(:id, :seller_id).to_h do |id, seller_id|
          [id, { id:, seller_id: }]
        end,
        charges:,
      }
    end

    def in_window_purchases(window)
      Purchase.successful
              .excluding_paypal_processor
              .where("purchases.created_at >= ?", window)
    end

    def successful_sales_counts(seller_ids, window)
      return {} if seller_ids.empty?

      in_window_purchases(window)
        .where(seller_id: seller_ids)
        .group(:seller_id)
        .count
    end

    def seller_identities(seller_ids)
      return {} if seller_ids.empty?

      User.where(id: seller_ids).pluck(:id, :email, :created_at).to_h do |id, email, created_at|
        [id, { email:, created_at: }]
      end
    end
end
