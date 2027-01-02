# frozen_string_literal: true

class GdprBuyerErasureService
  ANONYMIZED_EMAIL_DOMAIN = GdprDataErasureService::ANONYMIZED_EMAIL_DOMAIN
  ANONYMIZED_NAME = GdprDataErasureService::ANONYMIZED_NAME
  ANONYMIZED_VALUE = GdprDataErasureService::ANONYMIZED_VALUE
  SENT_POST_EMAIL_BATCH_SIZE = 1_000
  # The three steps that key on the guest's browser GUID. They run before the purchases step nulls the
  # column they read, so they are also the three a rerun cannot rebuild from the row on its own.
  GUID_STEPS = %i[checkout_page_views discover_searches utm_link_visits].freeze
  # Where a run that could not finish those steps leaves its GUIDs for the next run.
  BROWSER_GUID_SNAPSHOT_KEY = Purchase::GDPR_BROWSER_GUIDS_KEY

  # Errors raised when a statement contends for a row lock or exceeds the
  # configured statement timeout. On very old guest purchases the erasure can
  # contend with other long-running writers on broadly-shared tables (events,
  # purchases). We treat these as non-critical and skip the affected step
  # rather than failing the whole erasure (see #perform!).
  TIMEOUT_ERRORS = [
    ActiveRecord::LockWaitTimeout,
    ActiveRecord::StatementTimeout,
    ActiveRecord::QueryCanceled,
  ].freeze

  attr_reader :email, :performed_by, :counts, :skipped

  def initialize(email, performed_by:)
    @email = email.to_s.strip.downcase
    @performed_by = performed_by
    @counts = Hash.new(0)
    @skipped = []
  end

  def perform!
    raise ArgumentError, "Email is required" if email.blank?

    if (user = User.find_by(email: email))
      raise ArgumentError, "This email belongs to user ##{user.id}. Use GdprDataErasureService for account holders."
    end

    registered_purchase_count = Purchase.where(email: email).where.not(purchaser_id: nil).count
    if registered_purchase_count > 0
      raise ArgumentError, "This email is associated with #{registered_purchase_count} purchase(s) belonging to registered users. Erase those account holders with GdprDataErasureService first."
    end

    @anonymized_email = generate_anonymized_email

    # Match the anonymized email too, so a re-run after a partial failure can
    # still rebuild @purchase_ids: anonymize_purchases! rewrites the buyer's
    # purchase email to @anonymized_email (deterministic), and the downstream
    # steps that key off purchase ids (events, charges, custom fields) would
    # otherwise have no way to locate those purchases on a second run.
    purchases = Purchase.where(purchaser_id: nil, email: [email, @anonymized_email])
    @purchase_ids = purchases.pluck(:id)
    @credit_card_ids = purchases.where.not(credit_card_id: nil).distinct.pluck(:credit_card_id)
    @browser_guids = browser_guids_for(purchases)
    @seller_ids = purchases.distinct.pluck(:seller_id)

    # Best-effort, per-step erasure. We intentionally do NOT wrap these in a
    # single transaction: a lock-wait timeout on one broadly-contended table
    # (e.g. events) would otherwise roll back every other table too, leaving
    # the buyer's PII fully intact — the failure mode reported in #438. Each
    # step runs and commits independently; if a step times out we record it as
    # skipped and move on. The erasure does its best across everything it can
    # lock, and the admin sees which (if any) tables were deferred.
    {
      # First: these find the buyer by the browser GUIDs on the purchases, and anonymize_purchases!
      # nulls them. The search delete raises when the index is down, so a rerun after that failure
      # has to still find the GUIDs, which it only does while the purchases are untouched.
      checkout_page_views: -> { erase_checkout_page_views! },
      discover_searches: -> { anonymize_discover_searches! },
      utm_link_visits: -> { anonymize_utm_link_visits! },
      purchases: -> { anonymize_purchases! },
      purchase_versions: -> { redact_purchase_versions! },
      events: -> { anonymize_events! },
      audience_members: -> { anonymize_audience_members! },
      followers: -> { anonymize_followers! },
      carts: -> { anonymize_carts! },
      gifts: -> { anonymize_gifts! },
      imported_customers: -> { anonymize_imported_customers! },
      sent_post_emails: -> { anonymize_sent_post_emails! },
      blocked_customer_objects: -> { anonymize_blocked_customer_objects! },
      signup_events: -> { anonymize_signup_events! },
      charges: -> { anonymize_charges! },
      dispute_evidences: -> { anonymize_dispute_evidences! },
      purchase_custom_fields: -> { anonymize_purchase_custom_fields! },
      license_devices: -> { delete_license_devices! },
      credit_cards: -> { anonymize_credit_cards! },
    }.each do |step_name, step|
      run_step(step_name, &step)
    end

    clear_browser_guid_snapshot!
    @lulu_cleanup = LuluPrintJob.external_cleanup_for(@purchase_ids)
    log_erasure!

    { success: true, email: email, anonymized_to: @anonymized_email, counts: counts, skipped: skipped, external_cleanup_needed: [@lulu_cleanup].compact }
  rescue ArgumentError
    raise
  rescue => e
    Rails.logger.error("GDPR buyer erasure failed for #{@anonymized_email || '[no anonymized email yet]'}: #{e.message}")
    raise
  end

  private
    # Runs a single anonymization step, silencing lock-wait/statement timeouts
    # so one contended table can't abort the rest of the erasure. Non-timeout
    # errors still propagate (they indicate a real bug, not contention).
    def run_step(step_name)
      yield
    rescue *TIMEOUT_ERRORS => e
      skipped << step_name
      Rails.logger.warn("GDPR buyer erasure: step '#{step_name}' timed out for #{@anonymized_email} and was skipped (non-critical): #{e.class}")
    end

    def audience_records
      @audience_records ||= GdprAudienceRecordsAnonymizer.new(email:, anonymized_email: @anonymized_email)
    end

    def generate_anonymized_email
      digest = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, email)[0..15]
      "buyer-#{digest}@#{ANONYMIZED_EMAIL_DOMAIN}"
    end

    # The GUIDs to erase by: the column values still on these rows, plus any an earlier run saved in
    # json_data before nulling that column (#5454, and the same shape as the account path's own
    # snapshot). A GUID that also appears on another buyer's purchase is dropped, as before: it is a
    # device cookie and those rows are not this erasure's to touch.
    def browser_guids_for(purchases)
      rows = purchases.pluck(:browser_guid, :json_data)
      saved = rows.flat_map { |(_guid, json_data)| json_data.is_a?(Hash) ? Array(json_data[BROWSER_GUID_SNAPSHOT_KEY]) : [] }
      candidate = (rows.map(&:first) + saved).compact_blank.uniq
      if candidate.empty?
        record_unretryable_snapshot if rows.any? { |(_guid, json_data)| json_data.is_a?(Hash) && json_data.key?(BROWSER_GUID_SNAPSHOT_KEY) }
        return []
      end

      # A gift recipient's purchase holds the giver's cookie, so it says nothing about the recipient's device.
      shared = Purchase.not_is_gift_receiver_purchase.where(browser_guid: candidate).where.not(id: @purchase_ids).distinct.pluck(:browser_guid)
      candidate - shared
    end

    # A row that carries the retry key but no GUID in it is the one case worth reporting: an earlier run
    # said these steps were still owed and the copy it left is unusable, so this run cannot do the work
    # and must not read as a clean erasure (#5454 item 2).
    #
    # The undetectable case is the one this method cannot fix: a run from before the copy existed
    # nulled the GUIDs and left nothing behind, and that state is identical to a completed erasure.
    def record_unretryable_snapshot
      @browser_guid_snapshot_unusable = true
      skipped << :browser_guid_snapshot
      Rails.logger.warn(
        "GDPR buyer erasure: a browser GUID retry copy for #{@anonymized_email} holds no usable GUID, " \
        "so the checkout page view, discover search and UTM visit steps cannot be retried from it."
      )
    end

    def anonymize_purchases!
      # This statement nulls the column the GUID steps read, so if one of them timed out the only way a
      # rerun can find those GUIDs is a copy saved now. Written here rather than before the steps so a
      # run that needs no retry path writes nothing extra.
      persist_browser_guid_snapshot! if skipped.intersect?(GUID_STEPS)
      counts[:purchases] = Purchase.where(id: @purchase_ids).update_all(purchase_pii)
    end

    # A GUID step reads the browser_guid column and anonymize_purchases! nulls it, so a rerun could
    # only find the GUIDs again from a copy. Same shape as the account path's own snapshot: written
    # before that nulling statement, dropped once every GUID step has finished.
    #
    # The copy does outlive a run killed outright between the two calls, which is the price of being
    # able to retry at all; a GUID is a device cookie and the next run that completes drops it. The
    # key's presence is itself the marker that steps are owed, so no separate flag can go stale.
    def persist_browser_guid_snapshot!
      return if @browser_guids.empty?

      saved = []
      Purchase.transaction do
        @purchase_ids.each do |purchase_id|
          purchase = Purchase.lock.find_by(id: purchase_id)
          next unless purchase

          json_data = purchase.json_data
          guids = guids_that_fit(json_data)
          # nil means not even an empty copy fits this row: writing one would truncate json_data into
          # JSON nothing can parse, and still not carry the GUIDs. Other rows may still hold the copy.
          next if guids.nil?

          merged = json_data.merge(BROWSER_GUID_SNAPSHOT_KEY => guids)
          purchase.update_columns(json_data: merged) unless merged == json_data
          saved |= guids
        end
      end
      record_incomplete_snapshot!(@browser_guids - saved)
    rescue *TIMEOUT_ERRORS => e
      # Contention on the purchases table must not cost the buyer the rest of their erasure (#438).
      # Recorded as a skip because the retry copy is now missing: if a GUID step also times out, the
      # rerun has no way back to these GUIDs and someone has to know that.
      skipped << :browser_guid_snapshot
      Rails.logger.warn("GDPR buyer erasure: could not save the browser GUID retry copy for #{@anonymized_email} (#{e.class})")
    end

    # Drops the copy once every GUID step has finished, so a completed erasure keeps no GUID it no
    # longer needs. A skipped step keeps it for the run that retries.
    def clear_browser_guid_snapshot!
      return if skipped.intersect?(GUID_STEPS)
      # An unusable copy is kept, not dropped: it is the only thing that tells a later run this buyer's
      # GUID steps were never retried, and dropping it would make the next run read as a clean erasure.
      return if @browser_guid_snapshot_unusable

      Purchase.transaction do
        @purchase_ids.each do |purchase_id|
          purchase = Purchase.lock.find_by(id: purchase_id)
          next unless purchase&.json_data&.key?(BROWSER_GUID_SNAPSHOT_KEY)

          purchase.update_columns(json_data: purchase.json_data.except(BROWSER_GUID_SNAPSHOT_KEY).presence)
        end
      end
    rescue *TIMEOUT_ERRORS => e
      # All the GUID steps finished, so this only leaves the retry copy behind: the next run sees the
      # key, re-runs those three steps as a harmless no-op, and drops it then. Not a skip, because
      # nothing about the erasure is unfinished.
      Rails.logger.warn("GDPR buyer erasure: could not drop the browser GUID retry copy for #{@anonymized_email} (#{e.class})")
    end

    # json_data is a column MySQL truncates on rather than raising, and update_columns skips the
    # over-length guard a save runs, so a value that does not fit would leave JSON nothing can parse.
    # Keep the GUIDs that fit beside the row's other keys; nil means the copy does not fit this row at
    # all, not even empty, so the row must be left alone.
    def guids_that_fit(existing_json_data)
      limit = json_data_length_limit
      return if json_length(existing_json_data, []) > limit

      kept = @browser_guids.dup
      kept.pop while kept.any? && json_length(existing_json_data, kept) > limit
      kept
    end

    def json_length(existing_json_data, guids)
      JSON.generate(existing_json_data.merge(BROWSER_GUID_SNAPSHOT_KEY => guids)).length
    end

    # Read off the column rather than hard-coded: a widening migration would otherwise leave this
    # guard behind, the failure ensure_json_data_fits_column's own comment describes for a cached limit.
    def json_data_length_limit
      Purchase.columns_hash["json_data"].limit
    end

    # A copy that holds some of the GUIDs keeps the retry path alive for those, but the ones it could
    # not hold are unreachable for ever: a rerun rebuilds its GUIDs from the copy alone, the column
    # having been nulled by the run that wrote it. Recorded as a skip, with the count carried into the
    # seller note log_erasure! writes, so a person reads how many were lost instead of only a log line.
    # Warned once per run: a buyer with many purchase rows would otherwise repeat it per row.
    def record_incomplete_snapshot!(dropped_guids)
      return if dropped_guids.empty?

      @browser_guid_snapshot_dropped = dropped_guids.size
      skipped << :browser_guid_snapshot
      Rails.logger.warn(
        "GDPR buyer erasure: kept #{@browser_guids.size - dropped_guids.size} of #{@browser_guids.size} browser GUIDs for " \
        "#{@anonymized_email} in the retry snapshot; the rest fit in no row of json_data and a rerun cannot reach them."
      )
    end

    # Its own step: a rerun finds the purchases again through @anonymized_email, so a timeout here
    # does not lose them.
    def redact_purchase_versions!
      counts[:purchase_versions] = GdprVersionRedactor.redact!(item_type: "Purchase", item_ids: @purchase_ids, attributes: purchase_pii.keys)
    end

    def purchase_pii
      {
        email: @anonymized_email,
        full_name: ANONYMIZED_NAME,
        street_address: nil,
        city: nil,
        state: nil,
        zip_code: nil,
        country: nil,
        ip_address: nil,
        ip_country: nil,
        ip_state: nil,
        browser_guid: nil,
        stripe_fingerprint: nil,
        stripe_card_id: nil,
        card_type: nil,
        card_visual: nil,
        card_bin: nil,
        card_country: nil,
        card_expiry_month: nil,
        card_expiry_year: nil,
        credit_card_zipcode: nil,
        session_id: nil,
        referrer: nil,
        custom_fields: nil,
      }
    end

    def anonymize_events!
      return if @purchase_ids.empty?

      counts[:events] = Event.where(purchase_id: @purchase_ids).update_all(
        email: nil,
        ip_address: nil,
        ip_country: nil,
        ip_state: nil,
        billing_zip: nil,
        card_type: nil,
        card_visual: nil,
        fingerprint: nil,
        browser_fingerprint: nil,
        browser_plugins: nil,
        browser_guid: nil,
      )
    end

    def anonymize_audience_members!
      counts[:audience_members] = audience_records.anonymize_audience_members!
    ensure
      # These steps are not in a transaction, so a delete that already ran must reach the index
      # even when a later statement in the step times out.
      audience_records.enqueue_search_index_jobs!
    end

    def anonymize_followers!
      counts[:followers] = audience_records.anonymize_followers!
    end

    def anonymize_carts!
      counts[:carts] = Cart.where(email: email).update_all(
        email: @anonymized_email,
        ip_address: nil,
        browser_guid: nil,
      )
    end

    def anonymize_gifts!
      gift_counts = GdprGiftAnonymizer.new(email:, anonymized_email: @anonymized_email, purchase_ids: @purchase_ids, purchase_pii:).anonymize!
      counts.merge!(gift_counts.slice(:gifts_as_giftee, :gifts_as_gifter, :gift_purchases))
      counts[:purchase_versions] += gift_counts[:versions]
    end

    def anonymize_imported_customers!
      counts[:imported_customers] = audience_records.anonymize_imported_customers!
    end

    def anonymize_sent_post_emails!
      counts[:sent_post_emails] = SentPostEmail.ids_for_email(email, rewritten_to: @anonymized_email).each_slice(SENT_POST_EMAIL_BATCH_SIZE).sum do |ids|
        rows = SentPostEmail.where(id: ids, email:).pluck(:id, :post_id)
        taken_post_ids = SentPostEmail.where(post_id: rows.map(&:second), email: @anonymized_email).pluck(:post_id).to_set
        conflicting_rows, kept_rows = rows.partition { taken_post_ids.include?(_2) }
        SentPostEmail.where(id: conflicting_rows.map(&:first)).delete_all if conflicting_rows.any?
        SentPostEmail.where(id: kept_rows.map(&:first)).update_all(email: @anonymized_email)
      end
    end

    def anonymize_blocked_customer_objects!
      email_object_type = BlockedCustomerObject::SUPPORTED_OBJECT_TYPES[:email]

      conflict_seller_ids = BlockedCustomerObject.where(object_type: email_object_type, object_value: @anonymized_email).pluck(:seller_id)
      if conflict_seller_ids.any?
        BlockedCustomerObject.where(object_type: email_object_type, object_value: email, seller_id: conflict_seller_ids).delete_all
      end

      affected_ids = BlockedCustomerObject.where(buyer_email: email)
                                          .or(BlockedCustomerObject.where(object_type: email_object_type, object_value: email))
                                          .distinct
                                          .pluck(:id)

      BlockedCustomerObject.where(id: affected_ids, buyer_email: email).update_all(buyer_email: @anonymized_email)
      BlockedCustomerObject.where(id: affected_ids, object_type: email_object_type, object_value: email).update_all(object_value: @anonymized_email)

      counts[:blocked_customer_objects] = affected_ids.size
    end

    def anonymize_signup_events!
      counts[:signup_events] = SignupEvent.where(email: email).update_all(
        email: nil,
        ip_address: nil,
        ip_country: nil,
        ip_state: nil,
        billing_zip: nil,
        card_type: nil,
        card_visual: nil,
        fingerprint: nil,
        browser_fingerprint: nil,
        browser_plugins: nil,
        browser_guid: nil,
      )
    end

    def anonymize_charges!
      return if @purchase_ids.empty?

      charge_ids = ChargePurchase.where(purchase_id: @purchase_ids).distinct.pluck(:charge_id)
      return if charge_ids.empty?

      shared_charge_ids = ChargePurchase
        .where(charge_id: charge_ids)
        .where.not(purchase_id: @purchase_ids)
        .distinct
        .pluck(:charge_id)
      exclusive_charge_ids = charge_ids - shared_charge_ids
      return if exclusive_charge_ids.empty?

      counts[:charges] = Charge.where(id: exclusive_charge_ids).update_all(
        payment_method_fingerprint: nil,
      )
    end

    def anonymize_dispute_evidences!
      counts[:dispute_evidences] = DisputeEvidence.where(customer_email: email).update_all(
        customer_email: nil,
        customer_name: nil,
        customer_purchase_ip: nil,
        billing_address: nil,
        shipping_address: nil,
      )
    end

    def anonymize_purchase_custom_fields!
      return if @purchase_ids.empty?

      counts[:purchase_custom_fields] = PurchaseCustomField.where(purchase_id: @purchase_ids).update_all(
        value: ANONYMIZED_VALUE,
      )
    end

    def delete_license_devices!
      # The imported customer step can finish before a timeout rolls back this step.
      counts[:license_devices] = LicenseDevice.erase_for_buyer!(purchase_ids: @purchase_ids, imported_customer_emails: [email, @anonymized_email])
    end

    def anonymize_credit_cards!
      return if @credit_card_ids.empty?

      user_owned_ids = User.where(credit_card_id: @credit_card_ids).pluck(:credit_card_id)
      shared_with_other_buyers_ids = Purchase
        .where(credit_card_id: @credit_card_ids)
        .where.not(id: @purchase_ids)
        .distinct
        .pluck(:credit_card_id)
      guest_card_ids = @credit_card_ids - user_owned_ids - shared_with_other_buyers_ids
      return if guest_card_ids.empty?

      counts[:credit_cards] = CreditCard.where(id: guest_card_ids).update_all(
        card_type: ANONYMIZED_VALUE,
        visual: ANONYMIZED_VALUE,
        card_bin: nil,
        card_country: nil,
        expiry_month: nil,
        expiry_year: nil,
        stripe_fingerprint: nil,
        stripe_card_id: nil,
        stripe_customer_id: nil,
        braintree_customer_id: nil,
        paypal_billing_agreement_id: nil,
        processor_payment_method_id: nil,
        payment_method_type: nil,
        stripe_account_id: nil,
        recurring_authorization_verified_at: nil,
        recurring_authorization_currency: nil,
        recurring_authorization_max_amount_cents: nil,
        funding_type: nil,
        json_data: nil,
      )
    end

    def anonymize_discover_searches!
      return if @browser_guids.empty?

      counts[:discover_searches] = DiscoverSearch.where(browser_guid: @browser_guids).update_all(
        ip_address: nil,
        browser_guid: nil,
      )
    end

    def erase_checkout_page_views!
      return if @browser_guids.empty?

      counts[:checkout_page_views] = CheckoutPageView.erase!(browser_guids: @browser_guids)
    end

    def anonymize_utm_link_visits!
      return if @browser_guids.empty?

      counts[:utm_link_visits] = UtmLinkVisit.where(browser_guid: @browser_guids).update_all(
        ip_address: ANONYMIZED_VALUE,
        browser_guid: ANONYMIZED_VALUE,
        user_agent: nil,
      )
    end

    def log_erasure!
      # Two different skips reach this note, so they are stated apart: a timed-out table may still hold
      # data, while a lost GUID copy means the search-holdings steps cannot be retried from this record.
      notes = []
      table_skips = skipped - [:browser_guid_snapshot]
      if table_skips.any?
        notes << "#{table_skips.size} table(s) were skipped due to lock-wait timeouts and may retain data: #{table_skips.join(', ')}."
      end
      if skipped.include?(:browser_guid_snapshot)
        notes << if @browser_guid_snapshot_dropped
          "#{@browser_guid_snapshot_dropped} of the guest's #{@browser_guids.size} browser GUIDs could not be kept in " \
          "the retry copy, because no purchase's json_data had room for them, so the checkout page view, discover " \
          "search and UTM visit steps cannot be re-run for those from this record."
        else
          "The guest's browser GUID could not be kept or could not be read back for a retry, " \
          "so the checkout page view, discover search and UTM visit steps cannot be re-run from this record."
        end
      end
      notes << "External cleanup required: #{@lulu_cleanup}." if @lulu_cleanup
      extra_note = notes.any? ? " #{notes.join(' ')}" : ""

      @seller_ids.each do |seller_id|
        seller = User.find_by(id: seller_id)
        next unless seller

        seller.comments.create!(
          author_id: performed_by.id,
          author_name: performed_by.name || performed_by.email,
          comment_type: Comment::COMMENT_TYPE_NOTE,
          content: "GDPR buyer erasure performed for a guest buyer. " \
                   "Buyer PII anonymized across #{counts.values.sum} records.#{extra_note} " \
                   "Performed by #{performed_by.email}."
        )
      rescue => e
        Rails.logger.error("GDPR buyer erasure log failed for #{@anonymized_email} on seller #{seller_id}: #{e.message}")
      end
    rescue => e
      Rails.logger.error("GDPR buyer erasure log_erasure! unexpected failure for #{@anonymized_email}: #{e.message}")
    end
end
