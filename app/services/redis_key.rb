# frozen_string_literal: true

class RedisKey
  class << self
    def total_made = "homepage:total_made"
    def number_of_creators = "company_page:number_of_creators"
    def prev_week_payout_usd = "homepage:prev_week_payout_usd"
    def balance_stats_sales_caching_threshold = "balance_stats:sales_caching_threshold"
    def balance_stats_users_excluded_from_caching = "balance_stats:users_excluded_from_caching"
    def balance_stats_scheduler_minutes_between_jobs = "balance_stats_scheduler:minutes_between_jobs"
    def elasticsearch_indexer_worker_ignore_404_errors_on_indices = "elasticsearch_indexer_worker:ignore_404_errors_on_indices"
    def product_presenter_existing_product_files_limit = "product_presenter:existing_product_files_limit"
    def seller_analytics_cache_version = "seller_analytics:cache_version"
    def cf_cache_invalidated_extensions_and_cache_keys = "cf_cache_invalidated_extensions_and_cache_keys"
    def user_ids_with_payment_requirements_key = "user_ids_with_payment_requirements_key"
    def card_testing_product_watch_minutes = "card_testing_product_watch_minutes"
    def card_testing_product_max_failed_purchases_count = "card_testing_product_max_failed_purchases_count"
    def card_testing_product_block_hours = "card_testing_product_block_hours"
    def card_testing_max_number_of_failed_purchases_in_a_row = "card_testing_max_number_of_failed_purchases_in_a_row"
    def card_testing_failed_purchases_in_a_row_watch_days = "card_testing_failed_purchases_in_a_row_watch_days"
    def followers_import_limit = "followers_import:limit"
    def force_product_id_timestamp = "force_product_id_timestamp"
    def api_v2_sales_deprecated_pagination_query_timeout = "api_v2_sales_deprecated_pagination_query_timeout"
    def api_v2_sales_page_key_query_timeout = "api_v2_sales_page_key_query_timeout"
    def mcp_protocol_requests(date) = "mcp:protocol_requests:#{date.to_date.iso8601}"
    def mcp_tool_calls(date) = "mcp:tool_calls:#{date.to_date.iso8601}"
    def free_purchases_watch_hours = "free_purchases_watch_hours"
    def max_allowed_free_purchases_of_same_product = "max_allowed_free_purchases_of_same_product"
    def auto_topup_negative_destination_balance_last_amount(merchant_account_id) = "auto_topup_negative_destination_balance:#{merchant_account_id}:last_amount_cents"
    def pdf_stamping_summary(seller_id, run_id) = "pdf_stamping_summary:#{seller_id}:#{run_id}"
    def ai_request_throttle(user_id) = "ai_request_throttle:#{user_id}"
    def team_invitation_send_throttle(seller_id) = "team_invitation_send_throttle:#{seller_id}"
    def library_transfer(token) = "library_transfer:offer:#{token}"
    def library_transfer_pending(sender_id) = "library_transfer:pending:#{sender_id}"
    def library_transfer_daily_count(sender_id, date) = "library_transfer:daily_count:#{sender_id}:#{date}"
    def team_invitation_burst_reported(seller_id) = "team_invitation_burst_reported:#{seller_id}"
    def stripe_live_business_type_reconcile_throttle(user_id) = "stripe_live_business_type_reconcile_throttle:#{user_id}"
    def fraudulent_free_purchases_block_hours = "fraudulent_free_purchases_block_hours"
    def recaptcha_score_threshold(surface) = "recaptcha_score_threshold:#{surface}"
    def recaptcha_challenge_offer(offer) = "recaptcha_challenge_offer:#{offer}"
    def checkout_recaptcha_pass(token) = "checkout_recaptcha_pass:#{token}"
    def sales_related_products_internal_limit = "sales_related_products_internal_limit"
    def recommended_products_associated_product_ids_limit = "recommended_products_associated_product_ids_limit"
    def blast_recipients_slice_size = "blast:recipients_slice_size"
    def grouped_receipt_send_claim(email, digest) = "grouped_receipt_send_claim:#{Digest::SHA256.hexdigest(email.to_s.downcase)}:#{digest}"
    def receipt_resend_seller_window(seller_id) = "receipt_resend:seller:#{seller_id}"
    def abandoned_cart_reminder_claim(installment_id, email) = "abandoned_cart_reminder_claim:#{installment_id}:#{Digest::SHA256.hexdigest(email.to_s.downcase)}"
    def blast_sent_emails(blast_id) = "blast:#{blast_id}:sent_emails"
    def blast_skipped_emails(blast_id) = "blast:#{blast_id}:skipped_emails"
    def blast_audience_snapshot(blast_id) = "blast:#{blast_id}:audience_snapshot"
    def blast_non_opener_emails(blast_id) = "blast:#{blast_id}:non_opener_emails"
    def blast_resend_emails(blast_id) = "blast:#{blast_id}:resend_emails"
    def relaunch_followup_fired(installment_id, kind) = "relaunch_followup:#{kind}:#{installment_id}"
    def blast_pending_recipients(blast_id) = "blast:#{blast_id}:pending_recipients"
    def blast_quota_deferred_until(blast_id) = "blast:#{blast_id}:quota_deferred_until"
    def blast_quota_admitted(blast_id) = "blast:#{blast_id}:quota_admitted"
    def queued_blast_slices = "blast:queued_slices"
    def finished_blast_slices = "blast:finished_slices"
    def blast_active_slice_partition(blast_id) = "blast:#{blast_id}:active_slice_partition"
    def blast_slice_partition_chunks(blast_id, partition_key) = "blast:#{blast_id}:slice_partition:#{partition_key}:chunks"
    def blast_slice_claim(blast_id, partition_key, chunk_index) = "blast:#{blast_id}:slice_claim:#{partition_key}:#{chunk_index}"
    def blast_slice_partition_mutation_lock(blast_id) = "blast:#{blast_id}:slice_partition_mutation_lock"

    def blast_done_slices(blast_id, partition_key = nil)
      key = "blast:#{blast_id}:done_slices"
      partition_key.present? ? "#{key}:#{partition_key}" : key
    end

    def blast_child_split_threshold = "blast:child_split_threshold"
    def blast_child_slice_size = "blast:child_slice_size"
    def stalled_blast_auto_resumed(blast_id) = "blast:#{blast_id}:auto_resumed"
    def stalled_blast_completion_resumed(blast_id) = "blast:#{blast_id}:completion_resumed"
    def workflow_installment_rule_version(installment_id) = "workflow_installment_rule:#{installment_id}:version"
    def workflow_installment_rule_pending_token(installment_id) = "workflow_installment_rule:#{installment_id}:pending_token"
    def audience_member_load_max_execution_time_seconds = "audience_member_load:max_execution_time_seconds"
    def behavior_decision_max_execution_time_seconds = "behavior_decision:max_execution_time_seconds"
    def impersonated_user(admin_user_id) = "impersonated_user_by_admin_#{admin_user_id}"
    def undeliverable_ping_subscription_notified(resource_subscription_id, reason) = "undeliverable_ping_subscription:#{resource_subscription_id}:#{reason}"
    def undeliverable_ping_subscription_enqueued(resource_subscription_id, reason) = "undeliverable_ping_subscription_enqueued:#{resource_subscription_id}:#{reason}"
    def failed_ping_delivery_notified(user_id, post_url) = "failed_ping_delivery:#{user_id}:#{Digest::SHA256.hexdigest(post_url)}"
    def failed_ping_delivery_enqueued(user_id, post_url) = "failed_ping_delivery_enqueued:#{user_id}:#{Digest::SHA256.hexdigest(post_url)}"
    def gumroad_day_date = "gumroad_day_date"
    def update_cached_srpis_job_delay_hours = "update_cached_srpis_job_delay_hours"
    def tip_options = "tip_options"
    def default_tip_option = "default_tip_option"
    def create_canada_monthly_sales_report_job_max_execution_time_seconds = "create_canada_monthly_sales_report_job:max_execution_time_seconds"
    def generate_sales_report_job_max_execution_time_seconds = "generate_sales_report_job:max_execution_time_seconds"
    def generate_canada_sales_report_job_max_execution_time_seconds = "generate_canada_sales_report_job:max_execution_time_seconds"
    def create_vat_report_job_max_execution_time_seconds = "create_vat_report_job:max_execution_time_seconds"
    def transcoded_videos_recentness_limit_in_months = "transcoded_videos_recentness_limit_in_months"
    def generate_fees_by_creator_location_job_max_execution_time_seconds = "generate_fees_by_creator_location_job:max_execution_time_seconds"
    def create_global_sales_tax_summary_report_job_max_execution_time_seconds = "create_global_sales_tax_summary_report_job:max_execution_time_seconds"
    def ytd_sales_report_emails = "reports:ytd_sales_report_emails"
    def failed_seller_purchases_watch_minutes = "failed_seller_purchases_watch_minutes"
    def max_seller_failed_purchases_price_cents = "max_seller_failed_purchases_price_cents"
    def seller_age_threshold_days = "seller_age_threshold_days"
    def watched_price_point_sets = "risk:watched_price_point_sets"
    def watched_price_point_check(seller_id) = "risk:watched_price_point_check:#{seller_id}"
    def sales_report_jobs = "sales_report_jobs"
    def acme_challenge(token) = "acme_challenge:#{token}"
    # Not Rails.cache: its namespace changes on every deploy, which reset this back-off.
    def ssl_certificate_order_backoff(domain) = "ssl_certificate_order_backoff:#{domain}"
    def paypal_topup_needed = "paypal:topup_needed"
    # Set (with a TTL) by each weekly payout batch job while it runs, so the
    # deploy pipeline can ask "is a payout batch in flight right now?" instead
    # of freezing deploys on a fixed clock window. See HealthcheckController#payouts.
    def payout_batch_in_flight = "payouts:batch_in_flight"
    # Same idea for the non-payout jobs a deploy must not interrupt (long report
    # builds and the like, which restart from zero when their worker is recycled).
    # See LongRunningJobTracking and HealthcheckController#long_running_jobs.
    def long_running_jobs_in_flight = "deploy:long_running_jobs_in_flight"
    def stripe_balance_topup_needed = "stripe:balance_topup_needed"
    def min_successful_purchases_in_last_10_minutes = "healthcheck:min_successful_purchases_in_last_10_minutes"
    def buyer_currency_wallet_presentment_zero_alerted_at = "buyer_currency_wallet_presentment_zero:alerted_at"
    def email_router_fallback(user_id) = "email_router_fallback:#{user_id}"
    def mobile_minimum_version = "mobile:minimum_version"
    def mobile_minimum_update_created_at = "mobile:minimum_update_created_at"
    def gmail_abuse_normalized_emails = "gmail_abuse:normalized_emails"
    def paypal_payout_balance_short = "payouts:paypal_balance_short"
    # Marks that RequeueTransientlyFailedPayoutsJob has already reported this seller as having
    # exhausted its requeue attempts for this payout period. Once requeueing stops the seller's
    # failure count stops growing, so without this the daily run would re-alert on the same
    # seller for the rest of the period.
    def transient_payout_requeue_exhaustion_reported(user_id, payout_period_end_date) = "payouts:transient_requeue_exhaustion_reported:#{payout_period_end_date}:#{user_id}"
    # Marks that the seller was told this purchase's receipt has no evidence of reaching the buyer.
    # Permanent, so the nightly sweep reports each buyer once. See UndeliveredReceiptNotifier.
    def undelivered_receipt_notified(purchase_id) = "undelivered_receipt_notified:#{purchase_id}"
    # The buyer's user agent and the checkout host, held for the Meta conversion sender.
    def meta_conversions_purchase_context(purchase_id) = "meta_conversions:purchase_context:#{purchase_id}"
    # High-water mark for AlertSellersOfUndeliveredReceiptsJob: the last email_infos id it judged.
    def undelivered_receipt_sweep_cursor = "undelivered_receipt_sweep:cursor"
    def stale_block_sweep_cursor = "stale_block_sweep:cursor"
    # How far RecoverStrandedBuyersJob has rotated a SPECIFIC oversized-bucket page (bucket_id,
    # cycle) so a run that hits RUN_BUDGET partway through doesn't restart that page at the same
    # buyer next occurrence. Keyed per page, not per bucket: a bucket's several pages are all
    # reached in turn, and a cursor shared across them would accumulate identically regardless of
    # which page ran, so on same-sized pages it always lands back on the same prefix.
    def recover_stranded_buyers_page_cursor(page_key) = "recover_stranded_buyers:page_cursor:#{page_key.join(":")}"
    # High-water mark for RepairOrderChargeOutcomesJob's backlog pass: the last orders id it walked.
    def order_charge_outcome_repair_cursor = "order_charge_outcome_repair:cursor"
    # Fixed at lap start so the walk keeps making forward progress even while new failing orders
    # keep arriving above it. See RepairOrderChargeOutcomesJob.
    def order_charge_outcome_repair_lap_ceiling = "order_charge_outcome_repair:lap_ceiling"
    # High-water mark for RepairOrderChargeOutcomesJob's recent pass: the last purchases id it walked.
    def order_charge_outcome_repair_recent_mark = "order_charge_outcome_repair:recent_mark"
    # High-water mark for AlertOnStripeDobDriftJob: the last merchant_accounts id it compared.
    def stripe_dob_drift_sweep_cursor = "stripe_dob_drift_sweep:cursor"
    def closed_seller_connect_sweep_cursor = "closed_seller_connect_sweep:cursor"
    # Purchases whose notice was claimed but never transmitted. The cursor is already past their
    # email_infos rows, so this set is the only thing that brings them back.
    def undelivered_receipt_pending_retry = "undelivered_receipt_sweep:pending_retry"
    # Claims the seller notification for a review so the message-less delayed render and the
    # blank→present immediate send can't both deliver when the buyer's text lands mid-flight. Held
    # only for the length of one render; `product_reviews.seller_notified_at` is what records that
    # the seller was told. See ContactingCreatorMailer#review_submitted.
    def product_review_seller_notified(review_id) = "product_review_seller_notified:#{review_id}"
    def workflow_seller_fanout_lock(seller_id) = "workflow_seller_fanout_lock:#{seller_id}"
    # One sitemap generation at a time: SitemapGenerator::Sitemap keeps its output path on
    # the class, so two runs in one process write into each other's path. See SitemapService.
    def sitemap_generation_lock = "sitemap_generation_lock"
    # One Merchant Center feed run at a time; see MerchantCenterFeedRun.
    def merchant_center_feed_lock = "merchant_center_feed_lock"
    # Units the current feed run has finished, so a retry resumes after them.
    def merchant_center_feed_progress = "merchant_center_feed_progress"
    # Highest id-range shard to publish. Unset means the legacy file only.
    def merchant_center_feed_max_shard = "merchant_center_feed_max_shard"
    def workflow_seller_fanout_lock_ttl_seconds = "workflow_seller_fanout_lock_ttl_seconds"
    def workflow_seller_fanout_retry_seconds = "workflow_seller_fanout_retry_seconds"
    def workflow_immediate_fanout_threshold = "workflow_immediate_fanout_threshold"
    def workflow_immediate_enqueue_per_second = "workflow_immediate_enqueue_per_second"
    def workflow_immediate_fanout_max_spread_seconds = "workflow_immediate_fanout_max_spread_seconds"
    def seller_large_blast_threshold = "seller_large_blast_threshold"
    def seller_large_blast_deferral_window_start_seconds = "seller_large_blast_deferral_window_start_seconds"
    def seller_large_blast_deferral_window_length_seconds = "seller_large_blast_deferral_window_length_seconds"
    def seller_large_blast_quota(seller_id, day) = "seller_large_blast_quota:#{seller_id}:#{day}"
    def seller_large_workflow_quota(seller_id, day) = "seller_large_workflow_quota:#{seller_id}:#{day}"
    # LIST of JSON {i: installment_id, p: purchase_id, t: epoch} pending an email_infos delivered UPDATE.
    def email_info_delivered_buffer = "email_info:delivered_buffer"
    def email_info_delivered_inflight = "email_info:delivered_inflight"
    def email_info_delivered_flush_lock = "email_info:delivered_flush_lock"
    # Buffered installment.customer_count increments. Midnight Resend callback
    # waves (and blast sends) used to UPDATE the same row per event/batch.
    def installment_delivered_delta(installment_id) = "installment:#{installment_id}:delivered_delta"
    def installment_delivered_delta_ids = "installment:delivered_delta_ids"
    # Buffered post_email_blasts delivery counters, a HASH per blast:
    # {c: count, f: earliest delivery, l: latest delivery}, stamps in microseconds.
    # One provider batch used to be one UPDATE of the same row; a 488k-recipient blast wrote it
    # ~4,900 times and held the primary at its IOPS ceiling (gumroad-private#5607).
    def blast_delivery_delta(blast_id) = "blast:#{blast_id}:delivery_delta"
    def blast_delivery_delta_ids = "blast:delivery_delta_ids"
    # Set by a blast's first delivery, so later ones buffer instead of updating the row.
    def blast_delivery_started(blast_id) = "blast:#{blast_id}:delivery_started"
    def membership_confirmation_emails(subscription_id) = "membership_confirmation_emails:#{subscription_id}"
    def bundle_skipped_purchases(bundle_id) = "bundle:#{bundle_id}:skipped_purchases"
    def api_change_alert_events(user_id) = "api_change_alert:#{user_id}:events"
    def api_change_alert_scheduled(user_id) = "api_change_alert:#{user_id}:scheduled"
    def api_change_alert_last_sent(user_id) = "api_change_alert:#{user_id}:last_sent"
    # HASH of "<source index uuid>/<target index uuid>/<shard>" => number of the last change copied.
    def search_migration_checkpoints = "search_migration:checkpoints"
    def search_migration_parallel_copies = "search_migration:parallel_copies"
    def search_migration_writes_on = "search_migration:writes_on"
    def search_migration_copies_from = "search_migration:copies_from"
    def indexnow_seller_submission(id) = "indexnow:seller_submission:#{id}"
    def indexnow_submitted(id) = "indexnow:submitted:#{id}"
    def indexnow_rate_limited(host) = "indexnow:rate_limited:#{host}"
    def indexnow_quota_exhausted = "indexnow:quota_exhausted"
  end
end
