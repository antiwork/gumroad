# frozen_string_literal: true

# Clears active platform blocks standing in front of buyers with settled payment history, keyed on
# the BLOCKS rather than on recent checkout failures (gumroad-private#1746).
#
# AlertOnBlockedEstablishedBuyersJob keys on recent failures, so it only sees buyers who tried
# lately. A block is not retryable, so a buyer refused once may never generate another failure row
# and stays outside that job's reach no matter how long the block stands. Keying on the blocks is
# what reaches them.
#
# Auto-clears a block when the buyer clears the clean-history gate AND the email is not linked to a
# suspended account — Sahil, gumroad-private#1746: "Auto clear if not linked to suspended accounts
# i.e fraud." Anything linked to a suspension is held and reported for a human instead.
class AlertOnStaleBlocksHoldingEstablishedBuyersJob
  include Sidekiq::Job
  sidekiq_options retry: 2, queue: :low

  # Only `email` blocks. Their object_value IS the buyer's identity, so history joins to the block
  # directly. The other types cannot be resolved from a block alone: a browser_guid or card
  # fingerprint names a device rather than a person, and an email_domain covers everyone on that
  # domain, so "the buyer behind this block" is not a question those rows can answer on their own.
  # Browser and card rows are cleared only as siblings of a cleared email block (#burst_siblings).
  BLOCK_TYPE = PlatformBlock::TYPES[:email]

  # The account-side veto: a suspension is a decision about this person, independent of whether
  # the block row itself carries `blocked_by`. Same states User.not_suspended excludes, so this
  # cannot drift from what the rest of the app calls "suspended".
  SUSPENDED_RISK_STATES = %w[suspended_for_fraud suspended_for_tos_violation].freeze

  # Report at most this many. The alert exists to be read.
  MAX_REPORTED = 25

  # The bound on the work: how many blocks get their buyer's history counted per run. Everything past
  # it is unscanned in THIS run, and the report says so rather than presenting its count as the total.
  # The candidate backlog is far larger than one run can judge, so successive runs resume from a
  # saved cursor and wrap rather than re-reporting the same page forever. The budget is sized so a
  # full pass takes weeks rather than months.
  MAX_CANDIDATES_SCANNED = 20_000

  CURSOR_SEPARATOR = "|"

  # Blocks are counted in batches to keep each grouped query's IN list bounded.
  HISTORY_COUNT_BATCH = 500

  # Purchase#block_buyer! writes the browser and card rows in the same synchronous burst as the email
  # row. Clearing only the email leaves the buyer refused on the card or device, and no other job
  # clears those once the buyer stops retrying. IP rows are left alone: they are shared and expire.
  SIBLING_TYPES = [PlatformBlock::TYPES[:browser_guid], PlatformBlock::TYPES[:charge_processor_fingerprint]].freeze
  SIBLING_BURST_WINDOW = 2.minutes

  # A shared address can carry thousands of purchases; past this many distinct values the rest stay
  # blocked rather than turning one clear into an unbounded lookup.
  MAX_SIBLING_VALUES = 200
  SUBSCRIPTION_CARD_LOOKUP_LIMIT = 20
  RENEWAL_DECLINE_WORK_LIMIT = SUBSCRIPTION_CARD_LOOKUP_LIMIT * 5
  # Indian-card renewals can stay in progress for 26 hours before the failure webhook writes the block.
  RENEWAL_DECLINE_LOOKBACK = 2.days

  def perform
    scan = scan_for_stale_blocks
    # Truncation with nothing qualifying still has to go out: it means the scan bound, not the
    # platform, decided the report was empty.
    return if scan[:cleared].empty? && scan[:held].empty? && !scan[:truncated]

    InternalNotificationWorker.perform_async("risk", "Stale blocks holding established buyers", message_for(scan))
  end

  private
    # Clears every active block standing in front of a buyer with settled history whose email is not
    # linked to a suspended account, and reports the rest. `truncated` means the candidate window was
    # cut short, so the counts are floors.
    def scan_for_stale_blocks
      cursor = current_cursor
      candidates = candidate_blocks(cursor)

      # Exhausted the backlog: wrap to the beginning so the sweep is a loop rather than a dead end.
      if candidates.empty? && cursor
        clear_cursor
        candidates = candidate_blocks(nil)
      end

      truncated = candidates.size > MAX_CANDIDATES_SCANNED
      candidates = candidates.first(MAX_CANDIDATES_SCANNED)
      # Read before judging: clearing a block nils its blocked_at, so the last row may no longer
      # carry the position it was fetched at by the time the cursor is saved.
      next_cursor = [candidates.last.blocked_at, candidates.last.id] if candidates.any?

      cleared = []
      held = []
      candidates.each_slice(HISTORY_COUNT_BATCH) do |batch|
        emails = batch.map { |block| block.object_value.downcase }

        settled = settled_purchase_counts(emails)
        next if settled.empty?

        settled = reject_disputed(settled)
        next if settled.empty?

        suspended = linked_to_suspended_account(settled.keys)

        batch.each do |block|
          email = block.object_value.downcase
          count = settled[email]
          next if count.nil?

          entry = { email: block.object_value, settled_purchases: count, blocked_at: block.blocked_at }

          if suspended.include?(email)
            held << entry
          else
            # Re-checked here, immediately before the write, rather than trusting the batch's
            # snapshot — a concurrent admin block, a newly-suspended account, or a chargeback
            # recorded after the batch queries ran would otherwise get cleared by a decision that
            # was already stale by the time it reached this line.
            block.reload
            still_active = block.blocked_at.present? && (block.expires_at.nil? || block.expires_at > Time.current)
            if still_active && block.blocked_by.nil? && !newly_disputed_or_suspended?(email)
              window = burst_window(block)
              siblings, sibling_truncated = burst_siblings(email, window)
              if siblings.nil?
                held << entry.merge(reason: :sibling_lookup_truncated)
                next
              end
              clear_burst(block, window, siblings, entry, cleared, held, clear_email: !sibling_truncated)
            else
              held << entry.merge(reason: :changed_since_scan)
            end
          end
        end
      end

      # Advance past what this run judged. Only reached if every batch's history-count and dispute
      # queries completed without raising — an exception mid-page propagates before this line, so
      # Sidekiq's retry re-reads the same unmoved cursor and re-scans the failed page instead of
      # skipping past it.
      save_cursor(*next_cursor) if next_cursor

      { cleared: report_order(cleared), held: report_order(held), truncated: }
    end

    # Active email blocks nobody is named on, one over the candidate budget so that exhausting it is
    # distinguishable from a table holding exactly that many.
    #
    # Ordered by age, oldest `blocked_at` first, with id as the tiebreak (gumroad-private#5766). The
    # oldest unattended block is the one least likely to still be justified, and a buyer who stopped
    # retrying sends no other signal, so the sweep has to reach those rows first rather than after
    # every newer row with a lower id. (`blocked_at, id`) is also the keyset the cursor resumes from.
    # PlatformBlock.add! rewrites blocked_at on re-block, which can only move a row later in this
    # order: a re-blocked row is fresh, so judging it later in the pass is correct, and no row can
    # move back behind the cursor and be skipped.
    #
    # `blocked_by: nil` keeps this to unattended rows. A named block is a decision about this buyer,
    # not a rule that outlived itself. Not airtight — PlatformBlock.add! overwrites blocked_by on
    # every re-block, so a human's row a rule later re-triggered arrives here as unattended, which is
    # why the account-suspension veto below is a second, independent check rather than trusting this
    # column alone.
    def candidate_blocks(cursor)
      scope = PlatformBlock.active
                           .where(object_type: BLOCK_TYPE, blocked_by: nil)
                           .where.not(object_value: nil)
      if cursor
        blocked_at, id = cursor
        scope = scope.where(
          "platform_blocks.blocked_at > :blocked_at OR (platform_blocks.blocked_at = :blocked_at AND platform_blocks.id > :id)",
          blocked_at:, id:
        )
      end
      scope.order(blocked_at: :asc, id: :asc).limit(MAX_CANDIDATES_SCANNED + 1).to_a
    end

    # Where this run starts: the (blocked_at, id) of the last block the previous run judged, or nil
    # to start from the oldest block. A value that does not parse — including the bare id the cursor
    # held while the sweep was ordered by id — starts from the oldest block, which is where a sweep
    # ordered by age should begin anyway.
    def current_cursor
      raw = $redis.get(RedisKey.stale_block_sweep_cursor)
      return if raw.blank?

      blocked_at, id = raw.split(CURSOR_SEPARATOR, 2)
      return if id.blank? || !id.match?(/\A\d+\z/)

      [Time.iso8601(blocked_at), id.to_i]
    rescue ArgumentError
      nil
    rescue => e
      # A lost cursor re-reports the first page, which is noisy but not wrong. Losing the run is worse.
      ErrorNotifier.notify(e)
      nil
    end

    def save_cursor(blocked_at, id)
      $redis.set(RedisKey.stale_block_sweep_cursor, [blocked_at.utc.iso8601(6), id].join(CURSOR_SEPARATOR))
    rescue => e
      ErrorNotifier.notify(e)
    end

    def clear_cursor
      $redis.del(RedisKey.stale_block_sweep_cursor)
    rescue => e
      ErrorNotifier.notify(e)
    end

    # blocked_at, not created_at: PlatformBlock.add! reuses the row, so created_at is first sighting.
    def burst_window(block)
      (block.blocked_at - SIBLING_BURST_WINDOW)..(block.blocked_at + SIBLING_BURST_WINDOW)
    end

    # Siblings are only reachable through this email row. If the email is held, roll the sibling
    # writes back so a later sweep can still find them.
    def clear_burst(block, window, siblings, entry, cleared, held, clear_email:)
      cleared_siblings = 0
      email_held = false
      PlatformBlock.transaction(requires_new: true) do
        browsers, cards = siblings.partition { |sibling| sibling.object_type == PlatformBlock::TYPES[:browser_guid] }
        browsers.each(&:lock!)
        block.lock!
        cards.each(&:lock!)
        unless unattended_in_window?(block, window)
          email_held = true
          next
        end

        siblings.each do |sibling|
          next unless unattended_in_window?(sibling, window)

          sibling.unblock!
          cleared_siblings += 1
        end

        block.lock!
        if unattended_in_window?(block, window) && clear_email
          block.unblock!
        elsif unattended_in_window?(block, window)
          email_held = true
        else
          email_held = true
          raise ActiveRecord::Rollback
        end
      end

      if email_held && clear_email
        held << entry.merge(reason: :changed_since_scan)
      elsif email_held
        held << entry.merge(reason: :sibling_lookup_truncated, siblings: cleared_siblings)
      else
        cleared << entry.merge(siblings: cleared_siblings)
      end
    end

    # Sibling values are blocks in this burst that the buyer successfully used. A long purchase
    # history must not hold the email when the burst itself is small. A truncated burst clears the
    # page it could check and keeps the email, so the next sweep continues.
    def burst_siblings(email, window)
      @decline_scan_incomplete = false
      purchases = Purchase.successful.where(email:)
      guids = clearable_browser_guids(purchases, window)
      stripe_fingerprints, other_visuals = owned_card_values(purchases, window)
      browser_truncated = guids.size > MAX_SIBLING_VALUES
      card_truncated = truncated_sibling_list?(stripe_fingerprints, other_visuals)
      guids = guids.first(MAX_SIBLING_VALUES)
      stripe_fingerprints = stripe_fingerprints.first(MAX_SIBLING_VALUES)
      other_visuals = other_visuals.first(MAX_SIBLING_VALUES)

      values = {
        PlatformBlock::TYPES[:browser_guid] => guids,
        PlatformBlock::TYPES[:charge_processor_fingerprint] => (stripe_fingerprints + other_visuals).uniq,
      }
      siblings = SIBLING_TYPES.flat_map do |object_type|
        next [] if values[object_type].empty?

        PlatformBlock.active.where(object_type:, object_value: values[object_type], blocked_by: nil, blocked_at: window).to_a
      end
      browser_guids = siblings.filter_map { |sibling| sibling.object_value if sibling.object_type == PlatformBlock::TYPES[:browser_guid] }
      return [nil, true] if recent_velocity_still_fires?(email, browser_guids) || protected_browser_velocity?(email, purchases, window)

      siblings = siblings.reject { |sibling| velocity_protected_browser?(sibling) || fraud_rule_still_wants_card?(sibling, stripe_values: stripe_fingerprints) }
      # An unfinished fraud scan must keep the email. Clearing it would leave the card with no later retry.
      return [nil, true] if @decline_scan_incomplete
      # An unseen browser can still trip the 7-day rule. Clear only browsers until that list fits.
      siblings = siblings.select { |sibling| sibling.object_type == PlatformBlock::TYPES[:browser_guid] } if browser_truncated
      [siblings, browser_truncated || card_truncated]
    end

    # All-time protected browsers stay blocked, but they must not fill the page. Otherwise every
    # later sweep sees the same cap and never reaches a sibling it could clear.
    def clearable_browser_guids(purchases, window)
      blocked = burst_block_values(PlatformBlock::TYPES[:browser_guid], window)
      owned = purchases.where(browser_guid: blocked).where.not(browser_guid: [nil, ""])
      owned.where.not(browser_guid: all_time_protected_scope(purchases, window))
           .distinct.limit(MAX_SIBLING_VALUES + 1).pluck(:browser_guid)
    end

    def all_time_protected_scope(purchases, window)
      blocked = burst_block_values(PlatformBlock::TYPES[:browser_guid], window)
      guid_scope = purchases.where(browser_guid: blocked).where.not(browser_guid: [nil, ""]).select(:browser_guid)
      threshold = Purchase::Blockable::MAX_NUMBER_OF_FAILED_FINGERPRINTS
      Purchase.countable_card_testing_failures
              .where(browser_guid: guid_scope)
              .group(:browser_guid)
              .having("COUNT(DISTINCT #{card_identity_sql}) >= ?", threshold)
              .select(:browser_guid)
    end

    def protected_browser_velocity?(email, purchases, window)
      recent_velocity_still_fires?(email, all_time_protected_scope(purchases, window))
    end

    def burst_block_values(object_type, window)
      PlatformBlock.active.where(object_type:, blocked_by: nil, blocked_at: window).select(:object_value)
    end

    def owned_card_values(purchases, window)
      # Same split as Purchase#charge_processor_fingerprint: a Stripe masked visual is not a block key.
      blocked = PlatformBlock.active.where(
        object_type: PlatformBlock::TYPES[:charge_processor_fingerprint],
        blocked_by: nil,
        blocked_at: window
      ).select(:object_value)
      stripe_id = StripeChargeProcessor.charge_processor_id
      stripe_fingerprints = purchases.where(stripe_fingerprint: blocked).where.not(stripe_fingerprint: [nil, ""]).distinct.limit(MAX_SIBLING_VALUES + 1).pluck(:stripe_fingerprint)
      other_visuals = purchases.where("charge_processor_id IS NULL OR charge_processor_id != ?", stripe_id)
                               .where(card_visual: blocked)
                               .where.not(card_visual: [nil, ""])
                               .distinct.limit(MAX_SIBLING_VALUES + 1)
                               .pluck(:card_visual)
      [stripe_fingerprints, other_visuals]
    end

    def truncated_sibling_list?(*lists)
      lists.any? { |list| list.size > MAX_SIBLING_VALUES }
    end

    # A renewal can block the charged card when the failed row's fingerprint differs. Other
    # processors are keyed by visual, one card type per lookup.
    def fraud_rule_still_wants_card?(sibling, stripe_values:)
      return false unless sibling.object_type == PlatformBlock::TYPES[:charge_processor_fingerprint]

      value = sibling.object_value
      return false if value.blank?

      if stripe_values.include?(value)
        return true if subscription_card_fraud_decline?(value, sibling)

        decline = stripe_fraud_decline(value)
        return !decline.buyer_has_clean_payment_history? if decline

        return false
      end

      other_processor_fraud_still_wants?(value)
    end

    def stripe_fraud_decline(value)
      Purchase.failed
              .where(charge_processor_id: StripeChargeProcessor.charge_processor_id, stripe_fingerprint: value)
              .where(fraud_decline_sql, codes: PurchaseErrorCode::AUTO_BLOCK_ERROR_CODES)
              .limit(1)
              .first
    end

    # add! rewrites blocked_at and leaves created_at. One created_at range covers the span, so a
    # long gap can still finish and clear. A window cap would hold that email forever, because
    # these timestamps do not move. credit_card_id has no index and must not drive the lookup.
    def subscription_card_fraud_decline?(value, block)
      return false if block.blocked_at.blank?

      card_ids = CreditCard.where(stripe_fingerprint: value).select(:id)
      renewal_decline_still_blocks?(card_ids, decline_span(block), value, { checked: 0 })
    end

    def decline_span(block)
      return decline_window(block.blocked_at) if block.created_at.blank?

      earlier, later = [block.created_at, block.blocked_at].minmax
      (earlier - RENEWAL_DECLINE_LOOKBACK)..(later + Onetime::ClearMistakenBuyerBlocks::BLOCK_CREATION_WINDOW)
    end

    def decline_window(time)
      (time - RENEWAL_DECLINE_LOOKBACK)..(time + Onetime::ClearMistakenBuyerBlocks::BLOCK_CREATION_WINDOW)
    end

    def renewal_decline_still_blocks?(card_ids, window, value, budget)
      scope = Purchase.failed
                      .where(created_at: window, credit_card_id: card_ids)
                      .where.not(subscription_id: nil)
                      .where(fraud_decline_sql, codes: PurchaseErrorCode::AUTO_BLOCK_ERROR_CODES)
                      .where(charged_on_subscription_sql)
      last = nil
      loop do
        batch_scope = scope
        if last
          batch_scope = batch_scope.where(
            "purchases.created_at > ? OR (purchases.created_at = ? AND purchases.id > ?)",
            last.created_at, last.created_at, last.id
          )
        end
        batch = batch_scope.order(:created_at, :id).limit(SUBSCRIPTION_CARD_LOOKUP_LIMIT).to_a
        return false if batch.empty?
        return true if batch.any? { |purchase| renewal_still_blocks_card?(purchase, value) }

        budget[:checked] += batch.size
        return false if batch.size < SUBSCRIPTION_CARD_LOOKUP_LIMIT
        if budget[:checked] >= RENEWAL_DECLINE_WORK_LIMIT || batch.last.created_at.nil?
          @decline_scan_incomplete = true
          return true
        end

        last = batch.last
      end
    end

    def charged_on_subscription_sql
      <<~SQL.squish
        EXISTS (
          SELECT 1 FROM purchases charged
          WHERE charged.subscription_id = purchases.subscription_id
            AND charged.credit_card_id = purchases.credit_card_id
            AND charged.id != purchases.id
            AND charged.purchase_state = 'successful'
            AND charged.price_cents != 0
        )
      SQL
    end

    def renewal_still_blocks_card?(purchase, value)
      purchase.is_recurring_subscription_charge &&
        purchase.send(:subscription_card_fingerprint) == value &&
        !purchase.buyer_has_clean_payment_history?
    end

    def other_processor_fraud_still_wants?(value)
      stripe_id = StripeChargeProcessor.charge_processor_id
      known_types = fraud_lookup_card_types
      return true if visual_fraud_still_wants?(value, stripe_id, card_types: known_types)
      return true if visual_fraud_still_wants?(value, stripe_id, card_types: [nil])

      visual_fraud_still_wants?(value, stripe_id, excluded_card_types: known_types)
    end

    def visual_fraud_still_wants?(value, stripe_id, card_types: nil, excluded_card_types: nil)
      scope = Purchase.failed
                      .where(card_visual: value)
                      .where("charge_processor_id IS NULL OR charge_processor_id != ?", stripe_id)
                      .where(fraud_decline_sql, codes: PurchaseErrorCode::AUTO_BLOCK_ERROR_CODES)
      scope = scope.where(card_type: card_types) if card_types
      scope = scope.where.not(card_type: excluded_card_types) if excluded_card_types
      declines = scope.order(:created_at, :id).limit(SUBSCRIPTION_CARD_LOOKUP_LIMIT)
      last = nil
      checked = 0
      loop do
        batch_scope = declines
        if last
          batch_scope = batch_scope.where(
            "purchases.created_at > ? OR (purchases.created_at = ? AND purchases.id > ?)",
            last.created_at, last.created_at, last.id
          )
        end
        batch = batch_scope.limit(SUBSCRIPTION_CARD_LOOKUP_LIMIT).to_a
        return false if batch.empty?
        return true if batch.any? { |purchase| purchase.charge_processor_fingerprint == value && !purchase.buyer_has_clean_payment_history? }

        checked += batch.size
        return false if batch.size < SUBSCRIPTION_CARD_LOOKUP_LIMIT
        if checked >= RENEWAL_DECLINE_WORK_LIMIT || batch.last.created_at.nil?
          @decline_scan_incomplete = true
          return true
        end

        last = batch.last
      end
    end

    def fraud_lookup_card_types
      CardType.constants(false).filter_map do |name|
        value = CardType.const_get(name)
        value if value.is_a?(String)
      end
    end

    def fraud_decline_sql
      "stripe_error_code IN (:codes) OR (stripe_error_code IS NULL AND error_code IN (:codes))"
    end

    def unattended_in_window?(sibling, window)
      sibling.blocked_by.nil? && sibling.blocked_at.present? && window.cover?(sibling.blocked_at) &&
        (sibling.expires_at.nil? || sibling.expires_at > Time.current)
    end

    # The writer unions this email with one browser from the burst, not every browser on an old purchase.
    def recent_velocity_still_fires?(email, guids)
      window = (Purchase::Blockable::CARD_TESTING_WATCH_PERIOD.ago..)
      failures = Purchase.countable_card_testing_failures.where(created_at: window)
      threshold = Purchase::Blockable::MAX_NUMBER_OF_FAILED_FINGERPRINTS
      email_cards = card_identities(failures.where(email:), threshold)
      return true if email_cards.size >= threshold
      return false if guids.is_a?(Array) && guids.compact_blank.empty?

      guid_adds_enough_cards?(failures, guids, email_cards, threshold - email_cards.size)
    end

    def guid_adds_enough_cards?(failures, guids, email_cards, needed)
      identity = card_identity_sql
      scope = failures.where(browser_guid: guids)
      scope = scope.where("#{identity} NOT IN (?)", email_cards) if email_cards.any?
      scope.group(:browser_guid).having("COUNT(DISTINCT #{identity}) >= ?", needed).pick(:browser_guid).present?
    end

    def card_identities(relation, limit)
      relation.distinct.limit(limit).pluck(Arel.sql(card_identity_sql))
    end

    # Same card identity as Purchase.distinct_card_count.
    def card_identity_sql
      paypal_id = ActiveRecord::Base.connection.quote(PaypalChargeProcessor.charge_processor_id)
      <<~SQL.squish
        CASE WHEN charge_processor_id = #{paypal_id}
             THEN CONCAT('wallet:', COALESCE(NULLIF(card_visual, ''), CONCAT('token:', stripe_fingerprint)))
             ELSE CONCAT('card:', stripe_fingerprint)
        END
      SQL
    end

    def velocity_protected_browser?(sibling)
      return false unless sibling.object_type == PlatformBlock::TYPES[:browser_guid]

      failures = Purchase.countable_card_testing_failures.where(browser_guid: sibling.object_value)
      Purchase.distinct_card_count(failures) >= Purchase::Blockable::MAX_NUMBER_OF_FAILED_FINGERPRINTS
    end

    # Downcased email => settled non-free purchase count, using the same constants and veto scopes as
    # Purchase::Blockable#buyer_has_clean_payment_history?: purchases old enough for a cardholder to
    # have disputed them, none refunded, none charged back.
    #
    # ⚠️ It is NOT the same predicate. The real gate returns false on a blank stripe_fingerprint and
    # counts history on the CARD; this counts on the EMAIL, because a block value is an address and
    # there is no card in hand to key on. So this is deliberately WIDER: three settled PayPal
    # purchases, or three on three different one-use cards, clear here and would not clear there.
    # Email is also a weaker identity than a card — a line here can pair one person's block with
    # another's history. That is exactly why the account-suspension check below re-derives from the
    # purchases and the User row rather than trusting this grouping alone.
    #
    # Keyed on the downcased address for the same reason DecliningPlatformBlocks does it: the column
    # collates ci, so a mixed-case legacy row comes back under an arbitrary member's casing and would
    # not join to a lowercase block value.
    def settled_purchase_counts(emails)
      Purchase.successful.non_free.not_fully_refunded.not_chargedback_or_chargedback_reversed
              .where(created_at: ..Purchase::Blockable::MIN_PURCHASE_AGE_FOR_CLEAN_HISTORY.ago)
              .where(email: emails)
              .group(:email)
              .count
              .transform_keys(&:downcase)
              .select { |_, count| count >= Purchase::Blockable::MIN_SUCCESSFUL_PURCHASES_FOR_CLEAN_HISTORY }
    end

    # Drops buyers carrying an unreversed chargeback on ANY purchase, which the counts above only
    # excluded from the total: a buyer with three clean purchases and a fourth charged back would
    # otherwise read as established, and a chargeback is exactly what a block is for.
    def reject_disputed(settled)
      # The exact complement of the not_chargedback_or_chargedback_reversed scope the counts above
      # use, so the numerator and the veto cannot disagree about what a live dispute is.
      disputed = Purchase.where(email: settled.keys)
                         .where.not(chargeback_date: nil)
                         .where("purchases.flags & :bit = 0", bit: Purchase.flag_mapping["flags"][:chargeback_reversed])
                         .distinct
                         .pluck(:email)
                         .map(&:downcase)
                         .to_set

      settled.reject { |email, _| disputed.include?(email) }
    end

    # Downcased emails whose account side is linked to a suspension — either the email IS a
    # suspended account's own login email, or it appears as a purchaser/typed-in address on a
    # purchase whose account is suspended. Both directions matter: a suspended seller checking out
    # as a buyer under their own account, and a suspended account's owner typing that address into a
    # guest checkout, are both "linked to a suspended account" in Sahil's sense, and neither is
    # caught by the other query alone.
    def linked_to_suspended_account(emails)
      by_login = User.where(email: emails).where(user_risk_state: SUSPENDED_RISK_STATES)
                     .pluck(:email).map(&:downcase).to_set

      by_purchaser = Purchase.where(email: emails).where.not(purchaser_id: nil)
                            .joins(:purchaser).merge(User.where(user_risk_state: SUSPENDED_RISK_STATES))
                            .distinct.pluck(:email).map(&:downcase).to_set

      by_login | by_purchaser
    end

    # The batch-level `reject_disputed` and `linked_to_suspended_account` queries ran once, before
    # this row's write. A chargeback recorded, or an account suspended, in the gap between that
    # query and this `unblock!` would otherwise slip through unnoticed — re-deriving both from a
    # single email, right at the write, is what closes that gap rather than trusting a snapshot the
    # rest of the batch already moved past.
    def newly_disputed_or_suspended?(email)
      reject_disputed({ email => 1 }).empty? || linked_to_suspended_account([email]).any?
    end

    def message_for(scan)
      cleared = scan[:cleared]
      held = scan[:held]
      lines = cleared.first(MAX_REPORTED).map { |entry| line_for(entry, cleared: true) }
      held_lines = held.first(MAX_REPORTED - lines.size).map { |entry| line_for(entry, cleared: false) }
      omitted = (cleared.size - lines.size) + (held.size - held_lines.size)

      [
        headline(cleared.size, held.size, scan[:truncated]),
        (scan[:truncated] ? "The scan stopped at #{MAX_CANDIDATES_SCANNED} active blocks, so this is a floor — the backlog is larger than the count above." : nil),
        "",
        *lines,
        *held_lines,
        (omitted.positive? ? "…and #{omitted} more." : nil),
        "",
        "Cleared lines were unblocked automatically: settled history, no unreversed chargeback, " \
          "and the email is not linked to a suspended account (Sahil, gumroad-private#1746). Held " \
          "lines qualified on history but are linked to a suspended account, changed underneath " \
          "this run, or the sibling lookup was truncated, so they were left blocked for a human to judge — remember `unblock_buyer!` " \
          "clears the buyer's whole identifier set rather than one row (see gumroad-private#1746).",
      ].compact.join("\n")
    end

    # Oldest block first. Age is what makes a line worth reading here: unlike the failure-keyed
    # report there is no attempt recency to rank by, and the buyer stuck since 2021 is the one whose
    # block is least likely to still be justified.
    def report_order(entries)
      entries.sort_by { |entry| [entry[:blocked_at].to_i, -entry[:settled_purchases]] }
    end

    def line_for(entry, cleared:)
      verb = cleared ? "cleared" : hold_reason(entry[:reason])
      verb += " with #{entry[:siblings]} card/browser block#{"s" if entry[:siblings] != 1} from the same burst" if cleared && entry[:siblings].to_i.positive?
      "• #{entry[:email]} — #{entry[:settled_purchases]} settled purchases, #{verb}, " \
        "blocked by email since #{entry[:blocked_at].to_date}"
    end

    def hold_reason(reason)
      case reason
      when :sibling_lookup_truncated
        "held — sibling lookup was truncated"
      when :changed_since_scan
        "held — changed underneath this run"
      else
        "held — linked to a suspended account"
      end
    end

    def headline(cleared_count, held_count, truncated)
      if cleared_count.zero? && held_count.zero?
        return "No active email block on the scanned page stands in front of an established buyer, but the scan was truncated, so this is not evidence that none do." if truncated

        return "No active email block on the scanned page stands in front of an established buyer."
      end

      prefix = truncated ? "At least " : ""
      "#{prefix}#{cleared_count} active email block#{"s" if cleared_count != 1} holding a buyer with " \
        "#{Purchase::Blockable::MIN_SUCCESSFUL_PURCHASES_FOR_CLEAN_HISTORY}+ settled purchases " \
        "#{cleared_count == 1 ? "was" : "were"} cleared; #{held_count} more #{held_count == 1 ? "was" : "were"} held for review."
    end
end
