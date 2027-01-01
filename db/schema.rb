# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[7.1].define(version: 2027_01_06_000010) do
  create_table "active_storage_attachments", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "name", limit: 191, null: false
    t.string "record_type", limit: 191, null: false
    t.bigint "record_id", null: false
    t.bigint "blob_id", null: false
    t.datetime "created_at", precision: nil, null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "key", limit: 191, null: false
    t.string "filename", limit: 191, null: false
    t.string "content_type", limit: 191
    t.text "metadata"
    t.bigint "byte_size", null: false
    t.string "checksum", limit: 191
    t.datetime "created_at", precision: nil, null: false
    t.string "service_name", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "admin_action_call_infos", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "controller_name", null: false
    t.string "action_name", null: false
    t.integer "call_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["controller_name", "action_name"], name: "index_admin_action_call_infos_on_controller_name_and_action_name", unique: true
  end

  create_table "admin_api_audit_logs", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "actor_user_id", null: false
    t.bigint "admin_api_token_id", null: false
    t.string "action", null: false
    t.string "target_type"
    t.bigint "target_id"
    t.string "target_external_id"
    t.string "route", null: false
    t.string "http_method", null: false
    t.json "params_snapshot"
    t.string "request_id"
    t.integer "response_status"
    t.string "error_class"
    t.datetime "created_at", null: false
    t.index ["actor_user_id", "created_at"], name: "index_admin_api_audit_logs_on_actor_user_id_and_created_at"
    t.index ["admin_api_token_id", "created_at"], name: "idx_on_admin_api_token_id_created_at_95eabf5e0d"
    t.index ["created_at"], name: "index_admin_api_audit_logs_on_created_at"
    t.index ["target_type", "target_id", "created_at"], name: "idx_on_target_type_target_id_created_at_bc67bbc74b"
  end

  create_table "admin_api_authorization_codes", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "actor_user_id", null: false
    t.bigint "admin_api_token_id"
    t.string "code_hash", limit: 64, null: false
    t.string "code_challenge", null: false
    t.datetime "expires_at", null: false
    t.datetime "used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_user_id", "created_at"], name: "idx_admin_api_auth_codes_actor_created"
    t.index ["admin_api_token_id"], name: "idx_admin_api_auth_codes_token"
    t.index ["code_hash"], name: "idx_admin_api_auth_codes_code_hash", unique: true
    t.index ["expires_at"], name: "idx_admin_api_auth_codes_expires"
  end

  create_table "admin_api_tokens", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "external_id", limit: 21, null: false
    t.bigint "actor_user_id", null: false
    t.string "token_hash", limit: 64, null: false
    t.datetime "last_used_at"
    t.datetime "revoked_at"
    t.datetime "expires_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "scope", limit: 32, default: "admin", null: false
    t.index ["actor_user_id"], name: "index_admin_api_tokens_on_actor_user_id"
    t.index ["expires_at"], name: "index_admin_api_tokens_on_expires_at"
    t.index ["external_id"], name: "index_admin_api_tokens_on_external_id", unique: true
    t.index ["revoked_at"], name: "index_admin_api_tokens_on_revoked_at"
    t.index ["token_hash"], name: "index_admin_api_tokens_on_token_hash", unique: true
  end

  create_table "affiliate_credits", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "oauth_application_id"
    t.integer "basis_points"
    t.integer "amount_cents"
    t.integer "affiliate_user_id"
    t.integer "seller_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "purchase_id"
    t.integer "link_id"
    t.integer "affiliate_credit_success_balance_id"
    t.integer "affiliate_credit_chargeback_balance_id"
    t.integer "affiliate_credit_refund_balance_id"
    t.integer "affiliate_id"
    t.bigint "fee_cents", default: 0, null: false
    t.boolean "is_direct_affiliate_credit", default: false, null: false
    t.index ["affiliate_credit_chargeback_balance_id"], name: "idx_affiliate_credits_on_affiliate_credit_chargeback_balance_id"
    t.index ["affiliate_credit_refund_balance_id"], name: "index_affiliate_credits_on_affiliate_credit_refund_balance_id"
    t.index ["affiliate_credit_success_balance_id"], name: "index_affiliate_credits_on_affiliate_credit_success_balance_id"
    t.index ["affiliate_id"], name: "index_affiliate_credits_on_affiliate_id"
    t.index ["affiliate_user_id", "affiliate_credit_refund_balance_id", "affiliate_credit_chargeback_balance_id", "affiliate_credit_success_balance_id", "amount_cents"], name: "idx_affiliate_credits_on_user_and_balances_and_amount"
    t.index ["affiliate_user_id"], name: "index_affiliate_credits_on_affiliate_user_id"
    t.index ["link_id", "affiliate_id", "affiliate_credit_chargeback_balance_id", "affiliate_credit_refund_balance_id", "amount_cents"], name: "idx_affiliate_credits_on_link_affiliate_balances_amount"
    t.index ["oauth_application_id"], name: "index_affiliate_credits_on_oauth_application_id"
    t.index ["purchase_id"], name: "index_affiliate_credits_on_purchase_id"
    t.index ["seller_id"], name: "index_affiliate_credits_on_seller_id"
  end

  create_table "affiliate_partial_refunds", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "amount_cents", default: 0
    t.integer "purchase_id", null: false
    t.integer "total_credit_cents", default: 0
    t.integer "affiliate_user_id"
    t.integer "seller_id"
    t.integer "affiliate_id"
    t.integer "balance_id"
    t.integer "affiliate_credit_id"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.bigint "fee_cents", default: 0
    t.index ["affiliate_credit_id"], name: "index_affiliate_partial_refunds_on_affiliate_credit_id"
    t.index ["affiliate_id"], name: "index_affiliate_partial_refunds_on_affiliate_id"
    t.index ["affiliate_user_id"], name: "index_affiliate_partial_refunds_on_affiliate_user_id"
    t.index ["balance_id"], name: "index_affiliate_partial_refunds_on_balance_id"
    t.index ["purchase_id"], name: "index_affiliate_partial_refunds_on_purchase_id"
    t.index ["seller_id"], name: "index_affiliate_partial_refunds_on_seller_id"
  end

  create_table "affiliate_requests", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.string "name", limit: 100, null: false
    t.string "email", null: false
    t.text "promotion_text", size: :medium, null: false
    t.string "locale", default: "en", null: false
    t.string "state"
    t.datetime "state_transitioned_at", precision: nil
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "requester_id"
    t.bigint "product_id"
    t.integer "affiliate_basis_points"
    t.index ["requester_id", "product_id"], name: "index_affiliate_requests_on_requester_id_and_product_id"
    t.index ["seller_id"], name: "index_affiliate_requests_on_seller_id"
  end

  create_table "affiliates", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "seller_id"
    t.integer "affiliate_user_id"
    t.integer "affiliate_basis_points"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.datetime "deleted_at", precision: nil
    t.integer "flags", default: 0, null: false
    t.string "destination_url", limit: 2083
    t.string "type", null: false
    t.index ["affiliate_user_id"], name: "index_affiliates_on_affiliate_user_id"
    t.index ["seller_id"], name: "index_affiliates_on_seller_id"
  end

  create_table "affiliates_links", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "affiliate_id"
    t.integer "link_id"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.integer "affiliate_basis_points"
    t.string "destination_url"
    t.bigint "flags", default: 0, null: false
    t.string "workflow_schedule_token"
    t.index ["affiliate_id", "link_id"], name: "index_affiliates_links_on_affiliate_id_and_link_id", unique: true
    t.index ["affiliate_id"], name: "index_affiliates_links_on_affiliate_id"
    t.index ["link_id"], name: "index_affiliates_links_on_link_id"
    t.index ["workflow_schedule_token"], name: "index_affiliates_links_on_workflow_schedule_token"
  end

  create_table "ai_conversations_archived_20261106", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.string "title"
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["seller_id", "deleted_at", "updated_at", "id"], name: "index_ai_conversations_latest_per_seller"
    t.index ["seller_id"], name: "index_ai_conversations_on_seller_id"
  end

  create_table "ai_messages_archived_20261106", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "ai_conversation_id", null: false
    t.string "role", null: false
    t.text "content", size: :medium, null: false
    t.json "metadata"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_conversation_id"], name: "index_ai_messages_on_ai_conversation_id"
  end

  create_table "asset_previews", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "link_id"
    t.string "guid"
    t.text "oembed"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.datetime "deleted_at", precision: nil
    t.integer "position"
    t.string "unsplash_url"
    t.index ["deleted_at"], name: "index_asset_previews_on_deleted_at"
    t.index ["link_id"], name: "index_asset_previews_on_link_id"
  end

  create_table "audience_members", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.string "email", null: false
    t.json "details"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "customer", default: false, null: false
    t.boolean "follower", default: false, null: false
    t.boolean "affiliate", default: false, null: false
    t.integer "min_paid_cents"
    t.integer "max_paid_cents"
    t.datetime "min_created_at", precision: nil
    t.datetime "max_created_at", precision: nil
    t.datetime "min_purchase_created_at", precision: nil
    t.datetime "max_purchase_created_at", precision: nil
    t.datetime "follower_created_at", precision: nil
    t.datetime "min_affiliate_created_at", precision: nil
    t.datetime "max_affiliate_created_at", precision: nil
    t.index ["email"], name: "idx_audience_on_email", length: 191
    t.index ["seller_id", "customer", "follower", "affiliate"], name: "idx_audience_on_seller_and_types"
    t.index ["seller_id", "email"], name: "index_audience_members_on_seller_id_and_email", unique: true
    t.index ["seller_id", "follower_created_at"], name: "idx_audience_on_seller_and_follower_created_at"
    t.index ["seller_id", "min_affiliate_created_at", "max_affiliate_created_at"], name: "idx_audience_on_seller_and_minmax_affiliate_created_at"
    t.index ["seller_id", "min_created_at", "max_created_at"], name: "idx_audience_on_seller_and_minmax_created_at"
    t.index ["seller_id", "min_paid_cents", "max_paid_cents"], name: "idx_audience_on_seller_and_minmax_paid_cents"
    t.index ["seller_id", "min_purchase_created_at", "max_purchase_created_at"], name: "idx_audience_on_seller_and_minmax_purchase_created_at"
    t.index ["seller_id"], name: "idx_audience_on_seller_id"
  end

  create_table "australia_backtax_email_infos", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id"
    t.string "email_name"
    t.datetime "sent_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_australia_backtax_email_infos_on_user_id"
  end

  create_table "backtax_agreements", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "jurisdiction"
    t.string "signature"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "flags", default: 0, null: false
    t.index ["user_id"], name: "index_backtax_agreements_on_user_id"
  end

  create_table "backtax_collections", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "backtax_agreement_id", null: false
    t.integer "amount_cents"
    t.integer "amount_cents_usd"
    t.string "currency"
    t.string "stripe_transfer_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["backtax_agreement_id"], name: "index_backtax_collections_on_backtax_agreement_id"
    t.index ["user_id"], name: "index_backtax_collections_on_user_id"
  end

  create_table "balance_transactions", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.integer "user_id"
    t.integer "merchant_account_id"
    t.integer "balance_id"
    t.integer "purchase_id"
    t.integer "dispute_id"
    t.integer "refund_id"
    t.integer "credit_id"
    t.datetime "occurred_at", precision: nil
    t.string "issued_amount_currency"
    t.integer "issued_amount_gross_cents"
    t.integer "issued_amount_net_cents"
    t.string "holding_amount_currency"
    t.integer "holding_amount_gross_cents"
    t.integer "holding_amount_net_cents"
    t.index ["balance_id"], name: "index_balance_transactions_on_balance_id"
    t.index ["credit_id"], name: "index_balance_transactions_on_credit_id"
    t.index ["dispute_id"], name: "index_balance_transactions_on_dispute_id"
    t.index ["merchant_account_id"], name: "index_balance_transactions_on_merchant_account_id"
    t.index ["purchase_id"], name: "index_balance_transactions_on_purchase_id"
    t.index ["refund_id"], name: "index_balance_transactions_on_refund_id"
    t.index ["user_id"], name: "index_balance_transactions_on_user_id"
  end

  create_table "balances", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "user_id"
    t.date "date"
    t.integer "amount_cents", default: 0
    t.string "state"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "merchant_account_id", default: 1
    t.string "currency", default: "usd"
    t.string "holding_currency", default: "usd"
    t.integer "holding_amount_cents", default: 0
    t.index ["state", "merchant_account_id", "date", "user_id"], name: "index_balances_on_state_merchant_account_date_for_payouts"
    t.index ["state", "user_id", "amount_cents"], name: "index_balances_on_state_user_id_amount_cents"
    t.index ["user_id", "merchant_account_id", "date"], name: "index_on_user_merchant_account_date"
  end

  create_table "bank_accounts", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "user_id"
    t.string "bank_number"
    t.binary "account_number"
    t.string "state"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "account_number_last_four"
    t.string "account_holder_full_name"
    t.datetime "deleted_at", precision: nil
    t.string "type", default: "AchAccount"
    t.string "branch_code"
    t.string "account_type"
    t.string "stripe_bank_account_id"
    t.string "stripe_fingerprint"
    t.string "stripe_connect_account_id"
    t.string "country", limit: 191
    t.integer "credit_card_id"
    t.index ["stripe_fingerprint"], name: "index_bank_accounts_on_stripe_fingerprint"
    t.index ["user_id"], name: "index_ach_accounts_on_user_id"
  end

  create_table "banks", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "routing_number"
    t.string "name"
    t.index ["routing_number"], name: "index_banks_on_routing_number"
  end

  create_table "base_variant_integrations", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "base_variant_id", null: false
    t.bigint "integration_id", null: false
    t.datetime "deleted_at", precision: nil
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["base_variant_id"], name: "index_base_variant_integrations_on_base_variant_id"
    t.index ["integration_id"], name: "index_base_variant_integrations_on_integration_id"
  end

  create_table "base_variants", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "variant_category_id"
    t.integer "price_difference_cents"
    t.string "name"
    t.integer "max_purchase_count"
    t.datetime "deleted_at", precision: nil
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.string "type", default: "Variant"
    t.integer "link_id"
    t.string "custom_sku"
    t.integer "flags", default: 0, null: false
    t.string "description"
    t.integer "position_in_category"
    t.boolean "customizable_price"
    t.date "subscription_price_change_effective_date"
    t.text "subscription_price_change_message", size: :long
    t.integer "duration_in_minutes"
    t.integer "sales_count_for_inventory_cache", default: 0, null: false
    t.index ["link_id"], name: "index_base_variants_on_link_id"
    t.index ["variant_category_id"], name: "index_variants_on_variant_category_id"
  end

  create_table "base_variants_product_files", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "base_variant_id"
    t.integer "product_file_id"
    t.index ["base_variant_id"], name: "index_base_variants_product_files_on_base_variant_id"
    t.index ["product_file_id"], name: "index_base_variants_product_files_on_product_file_id"
  end

  create_table "base_variants_purchases", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "purchase_id"
    t.integer "base_variant_id"
    t.index ["base_variant_id"], name: "index_purchases_variants_on_variant_id"
    t.index ["purchase_id"], name: "index_purchases_variants_on_purchase_id"
  end

  create_table "billing_details", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchaser_id", null: false
    t.string "full_name", null: false
    t.string "business_name"
    t.string "business_id"
    t.string "street_address", null: false
    t.string "city", null: false
    t.string "state"
    t.string "zip_code", null: false
    t.string "country_code", limit: 2, null: false
    t.text "additional_notes"
    t.boolean "auto_email_invoice_enabled", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["purchaser_id"], name: "index_billing_details_on_purchaser_id", unique: true
  end

  create_table "blocked_customer_objects", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.string "object_type", null: false
    t.string "object_value", null: false
    t.string "buyer_email"
    t.datetime "blocked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["buyer_email"], name: "index_blocked_customer_objects_on_buyer_email"
    t.index ["seller_id", "object_type", "object_value"], name: "idx_blocked_customer_objects_on_seller_and_object_type_and_value", unique: true
    t.index ["seller_id"], name: "index_blocked_customer_objects_on_seller_id"
  end

  create_table "bundle_product_purchases", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "bundle_purchase_id", null: false
    t.bigint "product_purchase_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["bundle_purchase_id"], name: "index_bundle_product_purchases_on_bundle_purchase_id"
    t.index ["product_purchase_id"], name: "index_bundle_product_purchases_on_product_purchase_id"
  end

  create_table "bundle_products", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "bundle_id", null: false
    t.bigint "product_id", null: false
    t.bigint "variant_id"
    t.integer "quantity", null: false
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "position"
    t.index ["bundle_id"], name: "index_bundle_products_on_bundle_id"
    t.index ["product_id"], name: "index_bundle_products_on_product_id"
    t.index ["variant_id"], name: "index_bundle_products_on_variant_id"
  end

  create_table "cached_sales_related_products_infos", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.json "counts"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_id"], name: "index_cached_sales_related_products_infos_on_product_id", unique: true
  end

  create_table "call_availabilities", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "call_id", null: false
    t.datetime "start_time"
    t.datetime "end_time"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["call_id"], name: "index_call_availabilities_on_call_id"
  end

  create_table "call_availability_exceptions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "call_id", null: false
    t.date "date", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["call_id", "date"], name: "index_call_availability_exceptions_on_call_id_and_date", unique: true
  end

  create_table "call_availability_rules", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "call_id", null: false
    t.integer "day_of_week", null: false
    t.string "start_time", limit: 5, null: false
    t.string "end_time", limit: 5, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["call_id"], name: "index_call_availability_rules_on_call_id"
  end

  create_table "call_limitation_infos", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "call_id", null: false
    t.integer "minimum_notice_in_minutes"
    t.integer "maximum_calls_per_day"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["call_id"], name: "index_call_limitation_infos_on_call_id"
  end

  create_table "calls", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id"
    t.string "call_url", limit: 1024
    t.datetime "start_time"
    t.datetime "end_time"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "google_calendar_event_id"
    t.index ["purchase_id"], name: "index_calls_on_purchase_id"
  end

  create_table "cart_products", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "cart_id", null: false
    t.bigint "product_id", null: false
    t.bigint "option_id"
    t.bigint "affiliate_id"
    t.bigint "accepted_offer_id"
    t.bigint "price", null: false
    t.integer "quantity", null: false
    t.string "recurrence"
    t.string "recommended_by"
    t.boolean "rent", default: false, null: false
    t.json "url_parameters"
    t.text "referrer", size: :long, null: false
    t.string "recommender_model_name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "deleted_at"
    t.datetime "call_start_time"
    t.json "accepted_offer_details"
    t.boolean "pay_in_installments", default: false, null: false
    t.boolean "renews_after_duration", default: false, null: false
    t.index ["cart_id", "product_id", "deleted_at"], name: "index_cart_products_on_cart_id_and_product_id_and_deleted_at", unique: true
    t.index ["cart_id"], name: "index_cart_products_on_cart_id"
    t.index ["deleted_at", "cart_id"], name: "index_cart_products_on_deleted_at_and_cart_id"
    t.index ["product_id"], name: "index_cart_products_on_product_id"
  end

  create_table "carts", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "order_id"
    t.text "return_url", size: :long
    t.json "discount_codes"
    t.boolean "reject_ppp_discount", default: false, null: false
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "email"
    t.string "browser_guid"
    t.string "ip_address"
    t.index ["browser_guid"], name: "index_carts_on_browser_guid"
    t.index ["created_at"], name: "index_carts_on_created_at"
    t.index ["deleted_at", "updated_at"], name: "index_carts_on_deleted_at_and_updated_at"
    t.index ["email"], name: "index_carts_on_email"
    t.index ["order_id"], name: "index_carts_on_order_id"
    t.index ["updated_at"], name: "index_carts_on_updated_at"
    t.index ["user_id"], name: "index_carts_on_user_id"
  end

  create_table "charge_presentments", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "charge_id", null: false
    t.string "processor", null: false
    t.string "presentment_currency", null: false
    t.bigint "presentment_total_cents", null: false
    t.bigint "presentment_gumroad_amount_cents", null: false
    t.string "stripe_fx_quote_id"
    t.datetime "stripe_fx_quote_expires_at"
    t.decimal "fx_rate", precision: 30, scale: 15
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "rounding_delta_cents", default: 0, null: false
    t.index ["charge_id"], name: "index_charge_presentments_on_charge_id", unique: true
    t.index ["stripe_fx_quote_id"], name: "index_charge_presentments_on_stripe_fx_quote_id"
  end

  create_table "charge_purchases", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "charge_id", null: false
    t.bigint "purchase_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["charge_id"], name: "index_charge_purchases_on_charge_id"
    t.index ["purchase_id"], name: "index_charge_purchases_on_purchase_id"
  end

  create_table "chargeback_ring_signals", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.bigint "purchase_id", null: false
    t.string "decision", null: false
    t.integer "paid_sales"
    t.string "dominant_card_country"
    t.decimal "dominant_share_pct", precision: 5, scale: 2
    t.decimal "hosting_share_pct", precision: 5, scale: 2
    t.integer "distinct_browsers"
    t.string "matched_cidr"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["decision", "created_at"], name: "index_chargeback_ring_signals_on_decision_and_created_at"
    t.index ["purchase_id"], name: "index_chargeback_ring_signals_on_purchase_id"
    t.index ["seller_id", "created_at"], name: "index_chargeback_ring_signals_on_seller_id_and_created_at"
  end

  create_table "charges", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "order_id", null: false
    t.bigint "seller_id", null: false
    t.string "processor"
    t.string "processor_transaction_id"
    t.string "payment_method_fingerprint"
    t.bigint "credit_card_id"
    t.bigint "merchant_account_id"
    t.bigint "amount_cents"
    t.bigint "gumroad_amount_cents"
    t.bigint "processor_fee_cents"
    t.string "processor_fee_currency"
    t.string "paypal_order_id"
    t.string "stripe_payment_intent_id"
    t.string "stripe_setup_intent_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "disputed_at"
    t.datetime "dispute_reversed_at"
    t.bigint "flags", default: 0, null: false
    t.index ["credit_card_id"], name: "index_charges_on_credit_card_id"
    t.index ["merchant_account_id"], name: "index_charges_on_merchant_account_id"
    t.index ["order_id"], name: "index_charges_on_order_id"
    t.index ["paypal_order_id"], name: "index_charges_on_paypal_order_id", unique: true
    t.index ["processor_transaction_id"], name: "index_charges_on_processor_transaction_id", unique: true
    t.index ["seller_id"], name: "index_charges_on_seller_id"
    t.index ["stripe_payment_intent_id"], name: "index_charges_on_stripe_payment_intent_id"
  end

  create_table "checkout_funnel_dailies", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.bigint "product_id", null: false
    t.date "date", null: false
    t.integer "visitors", default: 0, null: false
    t.integer "abandoned", default: 0, null: false
    t.datetime "computed_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_id", "date"], name: "index_checkout_funnel_dailies_on_product_id_and_date", unique: true
    t.index ["seller_id", "date"], name: "index_checkout_funnel_dailies_on_seller_id_and_date"
  end

  create_table "collaborator_invitations", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "collaborator_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["collaborator_id"], name: "index_collaborator_invitations_on_collaborator_id", unique: true
  end

  create_table "comments", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "commentable_id"
    t.string "commentable_type"
    t.bigint "author_id"
    t.string "author_name"
    t.text "content", size: :medium
    t.string "comment_type"
    t.text "json_data", size: :medium
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.datetime "deleted_at", precision: nil
    t.bigint "purchase_id"
    t.string "ancestry"
    t.integer "ancestry_depth", default: 0, null: false
    t.string "idempotency_key"
    t.index ["ancestry"], name: "index_comments_on_ancestry"
    t.index ["comment_type", "commentable_type", "created_at", "commentable_id"], name: "index_comments_on_comment_type_and_created_at"
    t.index ["commentable_id", "commentable_type"], name: "index_comments_on_commentable_id_and_commentable_type"
    t.index ["commentable_type", "commentable_id", "idempotency_key"], name: "index_comments_on_commentable_and_idempotency_key", unique: true
    t.index ["purchase_id"], name: "index_comments_on_purchase_id"
  end

  create_table "commission_files", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "url", limit: 1024
    t.bigint "commission_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["commission_id"], name: "index_commission_files_on_commission_id"
  end

  create_table "commissions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "status"
    t.bigint "deposit_purchase_id"
    t.bigint "completion_purchase_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["completion_purchase_id"], name: "index_commissions_on_completion_purchase_id"
    t.index ["deposit_purchase_id"], name: "index_commissions_on_deposit_purchase_id"
  end

  create_table "communities", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "resource_type", null: false
    t.bigint "resource_id", null: false
    t.bigint "seller_id", null: false
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["deleted_at"], name: "index_communities_on_deleted_at"
    t.index ["resource_type", "resource_id", "seller_id", "deleted_at"], name: "idx_on_resource_type_resource_id_seller_id_deleted__23a67b41cb", unique: true
    t.index ["resource_type", "resource_id"], name: "index_communities_on_resource"
    t.index ["seller_id"], name: "index_communities_on_seller_id"
  end

  create_table "community_chat_messages", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "community_id", null: false
    t.bigint "user_id", null: false
    t.text "content", size: :long, null: false
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["community_id"], name: "index_community_chat_messages_on_community_id"
    t.index ["deleted_at"], name: "index_community_chat_messages_on_deleted_at"
    t.index ["user_id"], name: "index_community_chat_messages_on_user_id"
  end

  create_table "community_chat_recap_runs", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "recap_frequency", null: false
    t.datetime "from_date", null: false
    t.datetime "to_date", null: false
    t.integer "recaps_count", default: 0, null: false
    t.datetime "finished_at"
    t.datetime "notified_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["recap_frequency", "from_date", "to_date"], name: "idx_on_recap_frequency_from_date_to_date_2ed29d569d", unique: true
    t.index ["recap_frequency"], name: "index_community_chat_recap_runs_on_recap_frequency"
  end

  create_table "community_chat_recaps", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "community_chat_recap_run_id", null: false
    t.bigint "community_id"
    t.bigint "seller_id"
    t.integer "summarized_message_count", default: 0, null: false
    t.text "summary", size: :long
    t.string "status", default: "pending", null: false
    t.string "error_message"
    t.integer "input_token_count", default: 0, null: false
    t.integer "output_token_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["community_chat_recap_run_id"], name: "index_community_chat_recaps_on_community_chat_recap_run_id"
    t.index ["community_id"], name: "index_community_chat_recaps_on_community_id"
    t.index ["seller_id"], name: "index_community_chat_recaps_on_seller_id"
    t.index ["status"], name: "index_community_chat_recaps_on_status"
  end

  create_table "community_notification_settings", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "seller_id", null: false
    t.string "recap_frequency"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["recap_frequency"], name: "index_community_notification_settings_on_recap_frequency"
    t.index ["seller_id"], name: "index_community_notification_settings_on_seller_id"
    t.index ["user_id", "seller_id"], name: "index_community_notification_settings_on_user_id_and_seller_id", unique: true
    t.index ["user_id"], name: "index_community_notification_settings_on_user_id"
  end

  create_table "computed_sales_analytics_days", id: :integer, charset: "latin1", force: :cascade do |t|
    t.string "key", limit: 191, null: false
    t.text "data", size: :medium
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["key"], name: "index_computed_sales_analytics_days_on_key", unique: true
  end

  create_table "consumption_events", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "product_file_id"
    t.bigint "url_redirect_id"
    t.bigint "purchase_id"
    t.string "event_type"
    t.string "platform"
    t.integer "flags", default: 0, null: false
    t.text "json_data"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.bigint "link_id"
    t.datetime "consumed_at", precision: nil
    t.integer "media_location_basis_points"
    t.index ["link_id"], name: "index_consumption_events_on_link_id"
    t.index ["product_file_id", "event_type", "created_at", "purchase_id"], name: "index_consumption_events_on_file_type_created_purchase"
    t.index ["purchase_id"], name: "index_consumption_events_on_purchase_id"
  end

  create_table "credit_cards", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "card_type"
    t.integer "expiry_month"
    t.integer "expiry_year"
    t.string "stripe_customer_id"
    t.string "visual"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.string "stripe_fingerprint"
    t.boolean "cvc_check_failed"
    t.string "card_country"
    t.string "stripe_card_id"
    t.string "card_bin"
    t.integer "preorder_id"
    t.string "card_data_handling_mode"
    t.string "charge_processor_id"
    t.string "braintree_customer_id"
    t.string "funding_type", limit: 191
    t.string "paypal_billing_agreement_id", limit: 191
    t.string "processor_payment_method_id"
    t.json "json_data"
    t.string "payment_method_type"
    t.string "stripe_account_id"
    t.datetime "recurring_authorization_verified_at"
    t.string "recurring_authorization_currency"
    t.integer "recurring_authorization_max_amount_cents"
    t.index ["preorder_id"], name: "index_credit_cards_on_preorder_id"
    t.index ["stripe_fingerprint"], name: "index_credit_cards_on_stripe_fingerprint"
  end

  create_table "credits", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "user_id"
    t.integer "amount_cents"
    t.integer "balance_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "crediting_user_id"
    t.integer "chargebacked_purchase_id"
    t.integer "merchant_account_id", default: 1
    t.integer "dispute_id"
    t.integer "returned_payment_id"
    t.integer "refund_id"
    t.integer "financing_paydown_purchase_id"
    t.integer "fee_retention_refund_id"
    t.bigint "backtax_agreement_id"
    t.text "json_data"
    t.text "reason"
    t.bigint "failed_refund_id"
    t.index ["balance_id"], name: "index_credits_on_balance_id"
    t.index ["dispute_id"], name: "index_credits_on_dispute_id"
    t.index ["failed_refund_id"], name: "index_credits_on_failed_refund_id"
    t.index ["user_id", "created_at", "id"], name: "index_credits_on_user_id_and_created_at_and_id"
  end

  create_table "custom_domains", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "user_id"
    t.string "domain"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.datetime "ssl_certificate_issued_at", precision: nil
    t.datetime "deleted_at", precision: nil
    t.string "state", default: "unverified", null: false
    t.integer "failed_verification_attempts_count", default: 0, null: false
    t.bigint "product_id"
    t.boolean "routable"
    t.datetime "routability_checked_at"
    t.index ["domain"], name: "index_custom_domains_on_domain"
    t.index ["product_id"], name: "index_custom_domains_on_product_id"
    t.index ["ssl_certificate_issued_at"], name: "index_custom_domains_on_ssl_certificate_issued_at"
    t.index ["user_id"], name: "index_custom_domains_on_user_id"
  end

  create_table "custom_fields", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "field_type"
    t.string "name"
    t.boolean "required", default: false
    t.boolean "global", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "seller_id", null: false
    t.bigint "flags", default: 0, null: false
    t.index ["seller_id"], name: "index_custom_fields_on_seller_id"
  end

  create_table "custom_fields_products", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "custom_field_id", null: false
    t.bigint "product_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["custom_field_id"], name: "index_custom_fields_products_on_custom_field_id"
    t.index ["product_id"], name: "index_custom_fields_products_on_product_id"
  end

  create_table "dashboard_nav_promotions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "nav_item", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "nav_item"], name: "index_dashboard_nav_promotions_on_user_id_and_nav_item", unique: true
  end

  create_table "devices", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "token", null: false
    t.string "app_version"
    t.string "device_type", default: "ios", null: false
    t.integer "user_id", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "app_type", default: "consumer", null: false
    t.index ["app_type", "user_id"], name: "index_devices_on_app_type_and_user_id"
    t.index ["token", "device_type"], name: "index_devices_on_token_and_device_type", unique: true
    t.index ["user_id"], name: "index_devices_on_user_id"
  end

  create_table "discover_search_suggestions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "discover_search_id"
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["discover_search_id"], name: "index_discover_search_suggestions_on_discover_search_id"
  end

  create_table "discover_searches", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "query"
    t.bigint "taxonomy_id"
    t.bigint "user_id"
    t.string "ip_address"
    t.string "browser_guid"
    t.boolean "autocomplete", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "clicked_resource_type"
    t.bigint "clicked_resource_id"
    t.index ["browser_guid"], name: "index_discover_searches_on_browser_guid"
    t.index ["clicked_resource_type", "clicked_resource_id"], name: "index_discover_searches_on_clicked_resource"
    t.index ["created_at"], name: "index_discover_searches_on_created_at"
    t.index ["ip_address"], name: "index_discover_searches_on_ip_address"
    t.index ["query"], name: "index_discover_searches_on_query"
    t.index ["user_id"], name: "index_discover_searches_on_user_id"
  end

  create_table "dispute_evidences", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "dispute_id", null: false
    t.datetime "purchased_at"
    t.string "customer_purchase_ip"
    t.string "customer_email"
    t.string "customer_name"
    t.string "billing_address"
    t.string "shipping_address"
    t.datetime "shipped_at"
    t.string "shipping_carrier"
    t.string "shipping_tracking_number"
    t.text "uncategorized_text"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "product_description"
    t.text "cancellation_policy_disclosure"
    t.text "refund_policy_disclosure"
    t.text "cancellation_rebuttal"
    t.text "refund_refusal_explanation"
    t.datetime "seller_contacted_at"
    t.datetime "seller_submitted_at"
    t.datetime "resolved_at"
    t.string "resolution", default: "unknown"
    t.string "error_message"
    t.text "access_activity_log"
    t.text "reason_for_winning"
    t.index ["dispute_id"], name: "index_dispute_evidences_on_dispute_id", unique: true
    t.index ["resolved_at"], name: "index_dispute_evidences_on_resolved_at"
  end

  create_table "disputes", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "purchase_id"
    t.string "charge_processor_id"
    t.string "charge_processor_dispute_id"
    t.string "reason"
    t.string "state"
    t.datetime "initiated_at", precision: nil
    t.datetime "closed_at", precision: nil
    t.datetime "formalized_at", precision: nil
    t.datetime "won_at", precision: nil
    t.datetime "lost_at", precision: nil
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.integer "service_charge_id"
    t.bigint "seller_id"
    t.datetime "event_created_at"
    t.bigint "charge_id"
    t.datetime "formalized_side_effects_finished_at"
    t.bigint "processor_amount_cents"
    t.string "processor_currency"
    t.index ["charge_id"], name: "index_disputes_on_charge_id"
    t.index ["event_created_at"], name: "index_disputes_on_event_created_at"
    t.index ["purchase_id"], name: "index_disputes_on_purchase_id"
    t.index ["seller_id", "event_created_at"], name: "index_disputes_on_seller_id_and_event_created_at"
    t.index ["seller_id", "lost_at"], name: "index_disputes_on_seller_id_and_lost_at"
    t.index ["seller_id", "won_at"], name: "index_disputes_on_seller_id_and_won_at"
    t.index ["service_charge_id"], name: "index_disputes_on_service_charge_id"
    t.index ["won_at"], name: "index_disputes_on_won_at"
  end

  create_table "dropbox_files", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "state"
    t.string "dropbox_url", limit: 2000
    t.datetime "expires_at", precision: nil
    t.datetime "deleted_at", precision: nil
    t.integer "user_id"
    t.integer "product_file_id"
    t.integer "link_id"
    t.text "json_data", size: :medium
    t.string "s3_url", limit: 2000
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.index ["link_id"], name: "index_dropbox_files_on_link_id"
    t.index ["product_file_id"], name: "index_dropbox_files_on_product_file_id"
    t.index ["user_id"], name: "index_dropbox_files_on_user_id"
  end

  create_table "email_info_charges", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "email_info_id", null: false
    t.bigint "charge_id", null: false
    t.index ["charge_id"], name: "index_email_info_charges_on_charge_id"
    t.index ["email_info_id"], name: "index_email_info_charges_on_email_info_id"
  end

  create_table "email_infos", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id"
    t.bigint "installment_id"
    t.string "type"
    t.string "email_name"
    t.string "state"
    t.datetime "sent_at", precision: nil
    t.datetime "delivered_at", precision: nil
    t.datetime "opened_at", precision: nil
    t.index ["installment_id", "purchase_id"], name: "index_email_infos_on_installment_id_and_purchase_id"
    t.index ["purchase_id"], name: "index_email_infos_on_purchase_id"
  end

  create_table "events", id: :integer, charset: "latin1", force: :cascade do |t|
    t.integer "visit_id"
    t.string "ip_address"
    t.string "event_name"
    t.integer "user_id"
    t.integer "link_id"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.string "referrer"
    t.string "parent_referrer"
    t.string "language"
    t.string "browser"
    t.boolean "is_mobile", default: false
    t.string "email"
    t.integer "purchase_id"
    t.integer "price_cents"
    t.integer "credit_card_id"
    t.string "card_type"
    t.string "card_visual"
    t.string "purchase_state"
    t.string "billing_zip"
    t.boolean "chargeback", default: false
    t.boolean "refunded", default: false
    t.string "view_url"
    t.string "fingerprint"
    t.string "ip_country"
    t.float "ip_longitude"
    t.float "ip_latitude"
    t.boolean "is_modal"
    t.text "friend_actions"
    t.string "browser_fingerprint"
    t.string "browser_plugins"
    t.string "browser_guid"
    t.string "referrer_domain"
    t.string "ip_state"
    t.string "active_test_path_assignments"
    t.integer "service_charge_id"
    t.index ["browser_guid"], name: "index_events_on_browser_guid"
    t.index ["created_at"], name: "index_events_on_created_at"
    t.index ["event_name", "link_id", "created_at"], name: "index_events_on_event_name_and_link_id"
    t.index ["ip_address"], name: "index_events_on_ip_address"
    t.index ["link_id"], name: "index_events_on_link_id"
    t.index ["purchase_id"], name: "index_events_on_purchase_id"
    t.index ["service_charge_id"], name: "index_events_on_service_charge_id"
    t.index ["user_id"], name: "index_events_on_user_id"
    t.index ["visit_id"], name: "index_events_on_visit_id"
  end

  create_table "failed_refund_exceptions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "refund_id", null: false
    t.string "owner", null: false
    t.string "notification_room", null: false
    t.string "state", default: "pending", null: false
    t.datetime "due_at", null: false
    t.boolean "balance_reversed", default: false, null: false
    t.integer "notification_failures", default: 0, null: false
    t.datetime "notification_sent_at"
    t.datetime "resolved_at"
    t.text "resolution"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["refund_id"], name: "index_failed_refund_exceptions_on_refund_id", unique: true
    t.index ["state", "due_at"], name: "idx_failed_refund_exceptions_on_state_due_at"
    t.index ["state", "notification_sent_at"], name: "idx_failed_refund_exceptions_pending_notification"
  end

  create_table "feature_announcement_campaigns", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "key", limit: 64, null: false
    t.string "subject", null: false
    t.text "body", null: false
    t.string "reply_to", null: false
    t.string "audience", limit: 64, null: false
    t.string "state", limit: 16, null: false
    t.string "content_digest", limit: 64
    t.bigint "approved_by_id"
    t.datetime "approved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_feature_announcement_campaigns_on_key", unique: true
  end

  create_table "feature_announcement_deliveries", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "campaign", limit: 64, null: false
    t.bigint "user_id", null: false
    t.string "email", null: false
    t.string "state", limit: 16, null: false
    t.string "reason", limit: 64
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["campaign", "email"], name: "index_feature_announcement_deliveries_on_campaign_and_email", unique: true
    t.index ["campaign", "state"], name: "index_feature_announcement_deliveries_on_campaign_and_state"
    t.index ["campaign", "user_id"], name: "index_feature_announcement_deliveries_on_campaign_and_user_id", unique: true
  end

  create_table "feature_announcement_newsletter_cutovers", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.string "state", limit: 16, null: false
    t.datetime "cutoff_at", null: false
    t.json "counts"
    t.json "verified_sources"
    t.integer "eligible_count", default: 0, null: false
    t.integer "migrated_count", default: 0, null: false
    t.bigint "cursor_follower_id", default: 0, null: false
    t.string "error"
    t.datetime "retired_at"
    t.json "retirement_coverage"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["seller_id"], name: "index_feature_announcement_newsletter_cutovers_on_seller_id", unique: true
  end

  create_table "feature_announcement_subscriptions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.boolean "subscribed", null: false
    t.integer "version", default: 1, null: false
    t.string "source", limit: 32, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_feature_announcement_subscriptions_on_user_id", unique: true
  end

  create_table "followers", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "followed_id", null: false
    t.string "email"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.integer "follower_user_id"
    t.string "source"
    t.integer "source_product_id"
    t.datetime "confirmed_at", precision: nil
    t.datetime "deleted_at", precision: nil
    t.index ["email", "followed_id"], name: "index_followers_on_email_and_followed_id", unique: true
    t.index ["followed_id", "confirmed_at"], name: "index_followers_on_followed_id_and_confirmed_at"
    t.index ["followed_id", "created_at", "source", "confirmed_at"], name: "index_followers_on_followed_id_and_created_at"
    t.index ["followed_id", "email"], name: "index_follows_on_followed_id_and_email"
    t.index ["follower_user_id", "deleted_at"], name: "index_followers_on_follower_user_id_and_deleted_at"
  end

  create_table "friendly_id_slugs", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "slug", limit: 191, null: false
    t.integer "sluggable_id", null: false
    t.string "sluggable_type", limit: 50
    t.string "scope", limit: 191
    t.datetime "created_at", precision: nil
    t.index ["slug", "sluggable_type", "scope"], name: "index_friendly_id_slugs_on_slug_and_sluggable_type_and_scope", unique: true, length: { slug: 70, scope: 70 }
    t.index ["slug", "sluggable_type"], name: "index_friendly_id_slugs_on_slug_and_sluggable_type", length: { slug: 140 }
    t.index ["sluggable_type", "sluggable_id"], name: "index_friendly_id_slugs_on_sluggable_type_and_sluggable_id"
  end

  create_table "gifts", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "giftee_purchase_id"
    t.bigint "gifter_purchase_id"
    t.bigint "link_id"
    t.string "state"
    t.text "gift_note", size: :long
    t.string "giftee_email"
    t.string "gifter_email"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "flags", default: 0, null: false
    t.index ["giftee_email"], name: "index_gifts_on_giftee_email"
    t.index ["giftee_purchase_id"], name: "index_gifts_on_giftee_purchase_id"
    t.index ["gifter_email"], name: "index_gifts_on_gifter_email"
    t.index ["gifter_purchase_id"], name: "index_gifts_on_gifter_purchase_id"
  end

  create_table "guardians", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "first_name"
    t.string "last_name"
    t.string "email"
    t.string "phone"
    t.date "date_of_birth"
    t.string "street_address"
    t.string "city"
    t.string "state"
    t.string "zip_code"
    t.string "country"
    t.string "country_code"
    t.string "nationality"
    t.binary "individual_tax_id"
    t.string "stripe_person_id"
    t.boolean "stripe_tos_accepted", default: false, null: false
    t.string "stripe_tos_ip"
    t.datetime "stripe_tos_accepted_at"
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["stripe_person_id"], name: "index_guardians_on_stripe_person_id", unique: true
    t.index ["user_id"], name: "index_guardians_on_user_id"
  end

  create_table "gumhead_usage_events", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "model", null: false
    t.bigint "input_tokens", default: 0, null: false
    t.bigint "output_tokens", default: 0, null: false
    t.bigint "cache_creation_input_tokens", default: 0, null: false
    t.bigint "cache_creation_1h_input_tokens", default: 0, null: false
    t.bigint "cache_read_input_tokens", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "created_at"], name: "index_gumhead_usage_events_on_user_id_and_created_at"
  end

  create_table "gumroad_daily_analytics", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.datetime "period_ended_at", null: false
    t.integer "gumroad_price_cents", null: false
    t.integer "gumroad_fee_cents", null: false
    t.integer "creators_with_sales", null: false
    t.integer "gumroad_discover_price_cents", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["period_ended_at"], name: "index_gumroad_daily_analytics_on_period_ended_at"
  end

  create_table "imported_customers", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "email"
    t.datetime "purchase_date", precision: nil
    t.integer "link_id"
    t.integer "importing_user_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.datetime "deleted_at", precision: nil
    t.index ["email"], name: "index_imported_customers_on_email"
    t.index ["importing_user_id"], name: "index_imported_customers_on_importing_user_id"
    t.index ["link_id", "purchase_date"], name: "index_imported_customers_on_link_id_and_purchase_date"
    t.index ["link_id"], name: "index_imported_customers_on_link_id"
  end

  create_table "installment_events", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "event_id"
    t.integer "installment_id"
    t.index ["event_id"], name: "index_installment_events_on_event_id"
    t.index ["installment_id", "event_id"], name: "index_installment_events_on_installment_id_and_event_id", unique: true
  end

  create_table "installment_plan_snapshots", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "payment_option_id", null: false
    t.integer "number_of_installments", null: false
    t.string "recurrence", null: false
    t.integer "total_price_cents", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["payment_option_id"], name: "index_installment_plan_snapshots_on_payment_option_id", unique: true
  end

  create_table "installment_rules", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "installment_id"
    t.integer "delayed_delivery_time"
    t.datetime "to_be_published_at", precision: nil
    t.integer "version", default: 0, null: false
    t.datetime "deleted_at", precision: nil
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.string "time_period"
    t.index ["installment_id"], name: "index_installment_rules_on_installment_id", unique: true
  end

  create_table "installments", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "link_id"
    t.text "message", size: :long
    t.text "url", size: :long
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "name"
    t.datetime "published_at", precision: nil
    t.datetime "deleted_at", precision: nil
    t.integer "flags", default: 0, null: false
    t.integer "seller_id"
    t.string "installment_type"
    t.text "json_data", size: :medium
    t.integer "customer_count"
    t.integer "workflow_id"
    t.string "call_to_action_text", limit: 2083
    t.string "call_to_action_url", limit: 2083
    t.string "cover_image_url"
    t.integer "base_variant_id"
    t.string "slug"
    t.integer "installment_events_count", default: 0
    t.index ["base_variant_id"], name: "index_installments_on_base_variant_id"
    t.index ["created_at"], name: "index_installments_on_created_at"
    t.index ["link_id"], name: "index_installments_on_link_id"
    t.index ["seller_id", "installment_type", "published_at"], name: "index_installments_on_seller_id_and_type_and_published_at"
    t.index ["seller_id", "link_id"], name: "index_installments_on_seller_id_and_link_id"
    t.index ["slug"], name: "index_installments_on_slug", unique: true
    t.index ["workflow_id"], name: "index_installments_on_workflow_id"
  end

  create_table "integrations", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "api_key"
    t.text "json_data"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "flags", default: 0, null: false
    t.string "type"
  end

  create_table "invites", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "sender_id"
    t.string "receiver_email"
    t.integer "receiver_id"
    t.string "invite_state"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["receiver_id"], name: "index_invites_on_receiver_id", unique: true
    t.index ["sender_id"], name: "index_invites_on_sender_id"
  end

  create_table "large_sellers", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "user_id", null: false
    t.integer "sales_count", default: 0, null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["updated_at"], name: "index_large_sellers_on_updated_at"
    t.index ["user_id"], name: "index_large_sellers_on_user_id", unique: true
  end

  create_table "last_read_community_chat_messages", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "community_id", null: false
    t.bigint "community_chat_message_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["community_chat_message_id"], name: "idx_on_community_chat_message_id_f9e10450e2"
    t.index ["community_id"], name: "index_last_read_community_chat_messages_on_community_id"
    t.index ["user_id", "community_id"], name: "idx_on_user_id_community_id_45efa2a41c", unique: true
    t.index ["user_id"], name: "index_last_read_community_chat_messages_on_user_id"
  end

  create_table "later_charge_presentments", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "owner_type", null: false
    t.bigint "owner_id", null: false
    t.string "processor", null: false
    t.string "presentment_currency", null: false
    t.bigint "presentment_price_cents", null: false
    t.decimal "signup_currency_units_per_usd", precision: 30, scale: 15, null: false
    t.datetime "effective_from", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "canonical_price_cents", null: false
    t.index ["owner_type", "owner_id", "effective_from"], name: "index_later_charge_presentments_on_owner_and_effective"
  end

  create_table "legacy_permalinks", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "permalink", null: false
    t.bigint "product_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["permalink"], name: "index_legacy_permalinks_on_permalink", unique: true
    t.index ["product_id"], name: "index_legacy_permalinks_on_product_id"
  end

  create_table "license_devices", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "license_id", null: false
    t.string "device_digest", limit: 64, null: false
    t.string "name", limit: 100
    t.datetime "last_seen_at", null: false
    t.datetime "removed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["license_id", "device_digest"], name: "index_license_devices_on_license_id_and_device_digest", unique: true
  end

  create_table "licenses", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "link_id"
    t.integer "purchase_id"
    t.string "serial"
    t.datetime "trial_expires_at", precision: nil
    t.integer "uses", default: 0
    t.string "json_data"
    t.datetime "deleted_at", precision: nil
    t.integer "flags", default: 0
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "imported_customer_id"
    t.datetime "disabled_at", precision: nil
    t.index ["imported_customer_id"], name: "index_licenses_on_imported_customer_id"
    t.index ["link_id"], name: "index_licenses_on_link_id"
    t.index ["purchase_id"], name: "index_licenses_on_purchase_id"
    t.index ["serial"], name: "index_licenses_on_serial", unique: true
  end

  create_table "lifecycle_email_deliveries", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "kind", limit: 32, null: false
    t.date "sent_on", null: false
    t.datetime "cycle_anchor_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "kind", "created_at"], name: "index_lifecycle_email_deliveries_on_user_kind_created"
    t.index ["user_id", "kind", "sent_on"], name: "index_lifecycle_email_deliveries_on_user_kind_day", unique: true
  end

  create_table "links", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id"
    t.string "name", null: false
    t.string "unique_permalink"
    t.text "preview_url", size: :medium
    t.text "description", size: :medium
    t.integer "purchase_type", default: 0
    t.datetime "created_at", precision: nil
    t.datetime "updated_at"
    t.datetime "purchase_disabled_at", precision: nil
    t.datetime "deleted_at", precision: nil
    t.integer "price_cents"
    t.string "price_currency_type", default: "usd"
    t.boolean "customizable_price"
    t.integer "max_purchase_count"
    t.integer "bad_card_counter", default: 0
    t.boolean "require_shipping", default: false
    t.datetime "last_partner_sync", precision: nil
    t.text "preview_oembed", size: :medium
    t.boolean "showcaseable", default: false
    t.text "custom_receipt", size: :medium
    t.string "custom_filetype"
    t.string "filetype", default: "link"
    t.string "filegroup", default: "url"
    t.bigint "size"
    t.integer "bitrate"
    t.integer "framerate"
    t.integer "pagelength"
    t.integer "duration"
    t.integer "width"
    t.integer "height"
    t.string "custom_permalink"
    t.string "common_color"
    t.integer "suggested_price_cents"
    t.datetime "banned_at", precision: nil
    t.integer "risk_score"
    t.datetime "risk_score_updated_at", precision: nil
    t.boolean "draft", default: false
    t.bigint "flags", default: 0, null: false
    t.integer "subscription_duration"
    t.text "json_data", size: :medium
    t.string "external_mapping_id"
    t.bigint "affiliate_application_id"
    t.integer "rental_price_cents"
    t.integer "duration_in_months"
    t.integer "free_trial_duration_unit"
    t.integer "free_trial_duration_amount"
    t.datetime "content_updated_at", precision: nil
    t.bigint "taxonomy_id"
    t.string "native_type", default: "digital", null: false
    t.integer "discover_fee_per_thousand", default: 100, null: false
    t.string "support_email"
    t.bigint "default_offer_code_id"
    t.integer "sales_count_for_inventory_cache", default: 0, null: false
    t.datetime "first_published_at"
    t.index ["banned_at"], name: "index_links_on_banned_at"
    t.index ["custom_permalink"], name: "index_links_on_custom_permalink", length: 191
    t.index ["default_offer_code_id"], name: "index_links_on_default_offer_code_id"
    t.index ["deleted_at"], name: "index_links_on_deleted_at"
    t.index ["showcaseable"], name: "index_links_on_showcaseable"
    t.index ["taxonomy_id"], name: "index_links_on_taxonomy_id"
    t.index ["unique_permalink"], name: "index_links_on_unique_permalink", length: 191
    t.index ["user_id", "updated_at"], name: "index_links_on_user_id_and_updated_at"
    t.index ["user_id"], name: "index_links_on_user_id"
  end

  create_table "lulu_editions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "base_variant_id", null: false
    t.string "pod_package_id", null: false
    t.string "revision", null: false
    t.datetime "check_started_at"
    t.string "interior_url", limit: 1024
    t.string "interior_md5"
    t.string "interior_validation_id"
    t.string "interior_status"
    t.text "interior_error"
    t.integer "page_count"
    t.string "cover_url", limit: 1024
    t.string "cover_md5"
    t.string "cover_validation_id"
    t.string "cover_status"
    t.text "cover_error"
    t.decimal "cover_width_points", precision: 8, scale: 3
    t.decimal "cover_height_points", precision: 8, scale: 3
    t.json "cost_cents_by_country"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.json "shipping_cents_by_destination"
    t.index ["base_variant_id"], name: "index_lulu_editions_on_base_variant_id", unique: true
  end

  create_table "lulu_print_jobs", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.bigint "base_variant_id", null: false
    t.string "external_id", null: false
    t.string "lulu_id"
    t.string "status", default: "pending", null: false
    t.text "status_message"
    t.integer "quantity", null: false
    t.string "pod_package_id", null: false
    t.string "interior_url", limit: 1024, null: false
    t.string "interior_md5", null: false
    t.string "cover_url", limit: 1024, null: false
    t.string "cover_md5", null: false
    t.string "shipping_level", null: false
    t.integer "quoted_cost_cents", null: false
    t.datetime "submitted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "attempt", default: 1, null: false
    t.string "tracking_url", limit: 2083
    t.integer "returned_cost_cents", default: 0, null: false
    t.index ["external_id"], name: "index_lulu_print_jobs_on_external_id", unique: true
    t.index ["lulu_id"], name: "index_lulu_print_jobs_on_lulu_id", unique: true
    t.index ["purchase_id", "base_variant_id", "attempt"], name: "index_lulu_print_jobs_on_purchase_variant_and_attempt", unique: true
    t.index ["status"], name: "index_lulu_print_jobs_on_status"
    t.index ["submitted_at"], name: "index_lulu_print_jobs_on_submitted_at"
  end

  create_table "marketing_actions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "link_id", null: false
    t.bigint "utm_link_id"
    t.string "channel", null: false
    t.string "status", default: "recommended", null: false
    t.string "idempotency_key", null: false
    t.text "copy"
    t.string "external_post_id"
    t.string "external_url"
    t.string "error_code"
    t.datetime "approved_at"
    t.datetime "queued_at"
    t.datetime "posted_at"
    t.datetime "reconnect_notified_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["idempotency_key"], name: "index_marketing_actions_on_idempotency_key", unique: true
    t.index ["link_id", "channel", "status"], name: "index_marketing_actions_on_link_id_and_channel_and_status"
    t.index ["link_id"], name: "index_marketing_actions_on_link_id"
    t.index ["user_id"], name: "index_marketing_actions_on_user_id"
    t.index ["utm_link_id"], name: "index_marketing_actions_on_utm_link_id"
  end

  create_table "marketing_holdout_assignments", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "prior_sales_bucket", null: false
    t.boolean "marketing_holdout", null: false
    t.datetime "marketing_holdout_assigned_at", null: false
    t.string "program", default: "auto_marketing", null: false
    t.string "gmv_band"
    t.string "dormancy_band"
    t.index ["user_id", "program"], name: "index_marketing_holdout_assignments_on_user_id_and_program", unique: true
  end

  create_table "mcp_event_subscriptions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.json "arguments", null: false
    t.string "callback_url", limit: 2048, null: false
    t.datetime "created_at", null: false
    t.string "event_name", null: false
    t.datetime "expires_at", null: false
    t.string "key_digest", limit: 64, null: false
    t.bigint "oauth_application_id", null: false
    t.string "secret", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["expires_at"], name: "index_mcp_event_subscriptions_on_expires_at"
    t.index ["key_digest"], name: "index_mcp_event_subscriptions_on_key_digest", unique: true
    t.index ["oauth_application_id"], name: "index_mcp_event_subscriptions_on_oauth_application_id"
    t.index ["user_id", "event_name", "expires_at"], name: "index_mcp_event_subscriptions_on_user_id_event_name_expires_at"
  end

  create_table "media_locations", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "product_file_id", null: false
    t.bigint "url_redirect_id", null: false
    t.bigint "purchase_id", null: false
    t.bigint "product_id", null: false
    t.datetime "consumed_at", precision: nil
    t.string "platform"
    t.integer "location", null: false
    t.integer "content_length"
    t.string "unit"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "epub_cfi"
    t.index ["product_file_id"], name: "index_media_locations_on_product_file_id"
    t.index ["product_id", "updated_at"], name: "index_media_locations_on_product_id_and_updated_at"
    t.index ["purchase_id", "product_file_id", "consumed_at"], name: "index_media_locations_on_purchase_id_product_file_id_consumed_at"
    t.index ["purchase_id"], name: "index_media_locations_on_purchase_id"
  end

  create_table "merchant_accounts", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id"
    t.string "acquirer_id"
    t.string "acquirer_merchant_id"
    t.string "charge_processor_id"
    t.string "charge_processor_merchant_id"
    t.text "json_data"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.datetime "deleted_at", precision: nil
    t.datetime "charge_processor_verified_at", precision: nil
    t.string "country", default: "US"
    t.string "currency", default: "usd"
    t.datetime "charge_processor_deleted_at", precision: nil
    t.datetime "charge_processor_alive_at", precision: nil
    t.index ["charge_processor_merchant_id"], name: "index_merchant_accounts_on_charge_processor_merchant_id"
    t.index ["user_id"], name: "index_merchant_accounts_on_user_id"
  end

  create_table "meta_conversions_settings", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "access_token", null: false
    t.datetime "token_rejected_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_meta_conversions_settings_on_user_id", unique: true
  end

  create_table "oauth_access_grants", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "resource_owner_id", null: false
    t.integer "application_id", null: false
    t.string "token", null: false
    t.integer "expires_in", null: false
    t.string "redirect_uri", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "revoked_at", precision: nil
    t.string "scopes", default: "", null: false
    t.string "code_challenge"
    t.string "code_challenge_method"
    t.string "resource"
    t.bigint "team_membership_id"
    t.index ["application_id", "revoked_at"], name: "index_oauth_access_grants_on_application_id_and_revoked_at"
    t.index ["created_at"], name: "index_oauth_access_grants_on_created_at"
    t.index ["resource_owner_id", "application_id"], name: "idx_on_resource_owner_id_application_id_1b7397c458"
    t.index ["token"], name: "index_oauth_access_grants_on_token", unique: true
  end

  create_table "oauth_access_tokens", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "resource_owner_id"
    t.integer "application_id", null: false
    t.string "token", null: false
    t.string "refresh_token"
    t.integer "expires_in"
    t.datetime "revoked_at", precision: nil
    t.datetime "created_at", precision: nil, null: false
    t.string "scopes"
    t.string "resource"
    t.bigint "team_membership_id"
    t.datetime "last_used_at", precision: nil
    t.index ["application_id", "revoked_at"], name: "index_oauth_access_tokens_on_application_id_and_revoked_at"
    t.index ["refresh_token"], name: "index_oauth_access_tokens_on_refresh_token", unique: true
    t.index ["resource_owner_id"], name: "index_oauth_access_tokens_on_resource_owner_id"
    t.index ["team_membership_id"], name: "index_oauth_access_tokens_on_team_membership_id"
    t.index ["token"], name: "index_oauth_access_tokens_on_token", unique: true
  end

  create_table "oauth_applications", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "name", null: false
    t.string "uid", null: false
    t.string "secret", null: false
    t.string "redirect_uri", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "owner_id"
    t.string "owner_type", default: "User"
    t.integer "affiliate_basis_points"
    t.datetime "deleted_at", precision: nil
    t.string "scopes", default: "", null: false
    t.boolean "confidential", default: false, null: false
    t.boolean "device_authorization_enabled", default: false, null: false
    t.boolean "is_first_party_agent_app", default: false, null: false
    t.boolean "mcp_dynamic_client", default: false, null: false
    t.boolean "is_partner", default: false, null: false
    t.index ["owner_id", "owner_type", "is_first_party_agent_app"], name: "index_oauth_applications_on_owner_and_first_party_agent"
    t.index ["owner_id", "owner_type"], name: "index_oauth_applications_on_owner_id_and_owner_type"
    t.index ["uid"], name: "index_oauth_applications_on_uid", unique: true
  end

  create_table "oauth_device_authorizations", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "oauth_application_id", null: false
    t.integer "resource_owner_id"
    t.integer "access_token_id"
    t.string "device_code_digest", null: false
    t.string "user_code_digest", null: false
    t.string "scopes", null: false
    t.string "status", default: "pending", null: false
    t.datetime "expires_at", null: false
    t.datetime "last_polled_at"
    t.integer "poll_count", default: 0, null: false
    t.integer "poll_interval_seconds", default: 5, null: false
    t.datetime "approved_at"
    t.datetime "denied_at"
    t.datetime "consumed_at"
    t.string "created_ip_address"
    t.string "approved_ip_address"
    t.string "denied_ip_address"
    t.string "last_poll_ip_address"
    t.string "created_user_agent"
    t.string "approved_user_agent"
    t.string "denied_user_agent"
    t.string "last_poll_user_agent"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "team_membership_id"
    t.index ["access_token_id"], name: "index_oauth_device_authorizations_on_access_token_id"
    t.index ["device_code_digest"], name: "index_oauth_device_authorizations_on_device_code_digest", unique: true
    t.index ["oauth_application_id"], name: "index_oauth_device_authorizations_on_oauth_application_id"
    t.index ["resource_owner_id"], name: "index_oauth_device_authorizations_on_resource_owner_id"
    t.index ["status", "expires_at"], name: "index_oauth_device_authorizations_on_status_and_expires_at"
    t.index ["user_code_digest"], name: "index_oauth_device_authorizations_on_user_code_digest", unique: true
  end

  create_table "offer_codes", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "link_id"
    t.string "name"
    t.integer "amount_cents"
    t.integer "max_purchase_count"
    t.datetime "deleted_at", precision: nil
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "amount_percentage"
    t.integer "user_id", null: false
    t.string "currency_type"
    t.string "code"
    t.boolean "universal", default: false, null: false
    t.datetime "valid_at", precision: nil
    t.datetime "expires_at", precision: nil
    t.integer "minimum_quantity"
    t.integer "duration_in_months"
    t.integer "minimum_amount_cents"
    t.bigint "flags", default: 0, null: false
    t.boolean "existing_customers_only", default: false, null: false
    t.boolean "new_customers_only", default: false, null: false
    t.json "ownership_duration_tiers"
    t.boolean "auto_apply", default: false, null: false
    t.string "sale_label"
    t.index ["code", "link_id"], name: "index_offer_codes_on_code_and_link_id"
    t.index ["link_id"], name: "index_offer_codes_on_link_id"
    t.index ["name", "link_id"], name: "index_offer_codes_on_name_and_link_id", length: { name: 191 }
    t.index ["universal"], name: "index_offer_codes_on_universal"
    t.index ["user_id"], name: "index_offer_codes_on_user_id"
    t.index ["user_id", "auto_apply", "deleted_at"], name: "index_offer_codes_on_user_id_and_auto_apply_and_deleted_at"
  end

  create_table "offer_codes_excluded_products", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "offer_code_id", null: false
    t.bigint "product_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["offer_code_id", "product_id"], name: "index_offer_codes_excluded_products_on_code_and_product", unique: true
    t.index ["product_id"], name: "index_offer_codes_excluded_products_on_product_id"
  end

  create_table "offer_codes_ownership_products", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "offer_code_id", null: false
    t.bigint "product_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["offer_code_id"], name: "index_offer_codes_ownership_products_on_offer_code_id"
    t.index ["product_id"], name: "index_offer_codes_ownership_products_on_product_id"
  end

  create_table "offer_codes_ownership_variants", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "offer_code_id", null: false
    t.bigint "variant_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["offer_code_id", "variant_id"], name: "index_offer_codes_ownership_variants_on_code_and_variant", unique: true
    t.index ["variant_id"], name: "index_offer_codes_ownership_variants_on_variant_id"
  end

  create_table "offer_codes_products", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "offer_code_id"
    t.bigint "product_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["offer_code_id"], name: "index_offer_codes_products_on_offer_code_id"
    t.index ["product_id"], name: "index_offer_codes_products_on_product_id"
  end

  create_table "offer_codes_variants", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "offer_code_id", null: false
    t.bigint "variant_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["offer_code_id", "variant_id"], name: "index_offer_codes_variants_on_code_and_variant", unique: true
    t.index ["variant_id"], name: "index_offer_codes_variants_on_variant_id"
  end

  create_table "order_purchases", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "order_id", null: false
    t.bigint "purchase_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["order_id"], name: "index_order_purchases_on_order_id"
    t.index ["purchase_id"], name: "index_order_purchases_on_purchase_id"
  end

  create_table "orders", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchaser_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "flags", default: 0, null: false
    t.datetime "review_reminder_scheduled_at"
    t.index ["purchaser_id"], name: "index_orders_on_purchaser_id"
  end

  create_table "pages", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "pageable_type", null: false
    t.bigint "pageable_id", null: false
    t.text "custom_html", size: :long
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "slug"
    t.string "title"
    t.text "content", size: :long
    t.string "seo_title"
    t.text "seo_description"
    t.boolean "article_structured_data_enabled", default: false, null: false
    t.virtual "root_marker", type: :boolean, as: "(case when (`slug` is null) then 1 end)"
    t.index ["pageable_type", "pageable_id", "root_marker"], name: "index_pages_on_pageable_and_root_marker", unique: true
    t.index ["pageable_type", "pageable_id", "slug"], name: "index_pages_on_pageable_and_slug", unique: true
  end

  create_table "partner_sellers", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "oauth_application_id", null: false
    t.bigint "user_id", null: false
    t.string "external_user_id", null: false, collation: "utf8mb4_0900_bin"
    t.datetime "migrated_at"
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["oauth_application_id", "external_user_id"], name: "index_partner_sellers_on_application_and_external_user", unique: true
    t.index ["oauth_application_id", "user_id"], name: "index_partner_sellers_on_application_and_user", unique: true
    t.index ["user_id"], name: "index_partner_sellers_on_user_id"
  end

  create_table "partner_migrations", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "oauth_application_id", null: false
    t.string "external_user_id", null: false, collation: "utf8mb4_0900_bin"
    t.string "public_id", limit: 21, null: false, collation: "utf8mb4_0900_bin"
    t.string "code_digest", null: false
    t.json "products", null: false
    t.json "results"
    t.string "status", default: "pending", null: false
    t.bigint "user_id"
    t.datetime "expires_at", null: false
    t.datetime "claimed_at"
    t.datetime "completed_at"
    t.string "failure_reason"
    t.integer "resumes_count", default: 0, null: false
    t.string "email"
    t.json "profile"
    t.boolean "account_created", default: false, null: false
    t.string "account_setup_token_digest"
    t.string "account_setup_password_digest"
    t.datetime "account_setup_sent_at"
    t.integer "account_setup_emails_count", default: 0, null: false
    t.datetime "notified_at"
    t.string "notification_failed_email"
    t.datetime "failure_notified_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "import_started_at"
    t.integer "part", default: 1, null: false
    t.text "source_api_key"
    t.json "skipped_products"
    t.integer "batch", default: 1, null: false
    t.index ["account_setup_token_digest"], name: "index_partner_migrations_on_account_setup_token_digest", unique: true
    t.index ["code_digest"], name: "index_partner_migrations_on_code_digest", unique: true
    t.index ["notified_at", "completed_at"], name: "index_partner_migrations_on_notified_at_and_completed_at"
    t.index ["oauth_application_id", "external_user_id", "batch", "part"], name: "index_partner_migrations_on_app_external_user_batch_and_part", unique: true
    t.index ["public_id"], name: "index_partner_migrations_on_public_id", unique: true
    t.index ["status", "updated_at"], name: "index_partner_migrations_on_status_and_updated_at"
    t.index ["user_id"], name: "index_partner_migrations_on_user_id"
  end

  create_table "payment_options", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "subscription_id"
    t.integer "price_id"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.datetime "deleted_at", precision: nil
    t.integer "flags", default: 0, null: false
    t.bigint "product_installment_plan_id"
    t.index ["price_id"], name: "index_payment_options_on_price_id"
    t.index ["product_installment_plan_id"], name: "index_payment_options_on_product_installment_plan_id"
    t.index ["subscription_id"], name: "index_payment_options_on_subscription_id"
  end

  create_table "payments", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id"
    t.string "state"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.string "txn_id"
    t.integer "processor_fee_cents"
    t.string "correlation_id"
    t.string "processor"
    t.bigint "amount_cents"
    t.string "payment_address"
    t.date "payout_period_end_date"
    t.bigint "bank_account_id"
    t.integer "amount_cents_in_local_currency"
    t.string "stripe_connect_account_id"
    t.string "stripe_transfer_id"
    t.string "stripe_internal_transfer_id"
    t.string "currency", default: "usd"
    t.integer "flags", default: 0, null: false
    t.text "json_data"
    t.string "failure_reason", limit: 191
    t.string "processor_reversing_payout_id"
    t.index ["stripe_transfer_id"], name: "index_payments_on_stripe_transfer_id"
    t.index ["user_id"], name: "index_payments_on_user_id"
  end

  create_table "payments_balances", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "payment_id"
    t.integer "balance_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["balance_id"], name: "index_payments_balances_on_balance_id"
    t.index ["payment_id"], name: "index_payments_balances_on_payment_id"
  end

  create_table "paypal_payout_fallbacks", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "payment_id", null: false
    t.bigint "blocked_until", null: false
  end

create_table "ping_deliveries", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "attempt", default: 1, null: false
    t.datetime "created_at", null: false
    t.string "error_class"
    t.string "post_url", null: false
    t.bigint "purchase_id"
    t.string "resource_name", null: false
    t.integer "response_code"
    t.bigint "subscription_id"
    t.boolean "succeeded", default: false, null: false
    t.bigint "user_id", null: false
    t.index ["created_at"], name: "index_ping_deliveries_on_created_at"
    t.index ["purchase_id", "created_at"], name: "index_ping_deliveries_on_purchase_id_and_created_at"
    t.index ["user_id", "created_at"], name: "index_ping_deliveries_on_user_id_and_created_at"
  end

  create_table "ping_signing_settings", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "secret", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_ping_signing_settings_on_user_id", unique: true
  end

  create_table "piracy_reports", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "external_id", limit: 21, null: false
    t.bigint "seller_id", null: false
    t.bigint "product_id", null: false
    t.string "source", limit: 16, null: false
    t.string "ticket_url", limit: 1024
    t.string "state", limit: 32, null: false
    t.string "url", limit: 2048, null: false
    t.string "normalized_url_digest", limit: 64, null: false
    t.string "recipient_name"
    t.string "recipient_email"
    t.string "recipient_source_url", limit: 2048
    t.string "screening_verdict", limit: 16
    t.json "screening_checks"
    t.datetime "screened_at"
    t.text "notice_text"
    t.string "notice_digest", limit: 64
    t.datetime "signed_at"
    t.string "signed_by_name"
    t.string "signature_statement_version"
    t.string "signed_ip"
    t.string "reply_token"
    t.datetime "sent_at"
    t.string "sent_message_id"
    t.string "sent_to_email"
    t.string "last_contact_email"
    t.datetime "delivered_at"
    t.datetime "delivery_failed_at"
    t.text "counter_notice_body"
    t.date "counter_notice_received_on"
    t.datetime "counter_notice_forwarded_at"
    t.string "outcome"
    t.text "outcome_reason"
    t.datetime "resolved_at"
    t.datetime "outcome_notified_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["counter_notice_received_on", "seller_id"], name: "idx_on_counter_notice_received_on_seller_id_3ebe3a3950"
    t.index ["external_id"], name: "index_piracy_reports_on_external_id", unique: true
    t.index ["product_id", "normalized_url_digest"], name: "index_piracy_reports_on_product_id_and_normalized_url_digest", unique: true
    t.index ["reply_token"], name: "index_piracy_reports_on_reply_token", unique: true
    t.index ["seller_id", "created_at"], name: "index_piracy_reports_on_seller_id_and_created_at"
    t.index ["state"], name: "index_piracy_reports_on_state"
  end

  create_table "platform_blocks", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "object_type", limit: 50, null: false
    t.string "object_value", limit: 320, null: false
    t.datetime "blocked_at"
    t.datetime "expires_at"
    t.bigint "blocked_by"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["object_type", "object_value"], name: "index_platform_blocks_on_type_and_value", unique: true
    t.index ["object_value"], name: "index_platform_blocks_on_value"
  end

  create_table "post_email_blasts", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "post_id", null: false
    t.bigint "seller_id", null: false
    t.datetime "requested_at"
    t.datetime "started_at"
    t.datetime "first_email_delivered_at"
    t.datetime "last_email_delivered_at"
    t.integer "delivery_count", default: 0
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "completed_at"
    t.string "recipient_filter"
    t.datetime "expired_at"
    t.string "expiry_reason"
    t.index ["post_id", "requested_at"], name: "index_post_email_blasts_on_post_id_and_requested_at"
    t.index ["requested_at"], name: "index_post_email_blasts_on_requested_at"
    t.index ["seller_id", "requested_at"], name: "index_post_email_blasts_on_seller_id_and_requested_at"
  end

  create_table "preorder_links", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "link_id"
    t.string "state"
    t.datetime "release_at", precision: nil
    t.string "url"
    t.string "custom_filetype"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["link_id"], name: "index_preorder_links_on_link_id"
  end

  create_table "preorders", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "preorder_link_id", null: false
    t.integer "seller_id", null: false
    t.integer "purchaser_id"
    t.string "state", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["preorder_link_id"], name: "index_preorders_on_preorder_link_id"
    t.index ["purchaser_id"], name: "index_preorders_on_purchaser_id"
    t.index ["seller_id"], name: "index_preorders_on_seller_id"
  end

  create_table "prices", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "link_id"
    t.integer "price_cents", default: 0, null: false
    t.string "currency", default: "usd"
    t.string "recurrence"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.datetime "deleted_at", precision: nil
    t.integer "flags", default: 0, null: false
    t.integer "variant_id"
    t.integer "suggested_price_cents"
    t.index ["link_id"], name: "index_prices_on_link_id"
    t.index ["variant_id"], name: "index_prices_on_variant_id"
  end

  create_table "processed_stripe_events", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "event_id", null: false
    t.string "event_type"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["event_id"], name: "index_processed_stripe_events_on_event_id", unique: true
  end

  create_table "processor_payment_intents", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.string "intent_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["intent_id"], name: "index_processor_payment_intents_on_intent_id"
    t.index ["purchase_id"], name: "index_processor_payment_intents_on_purchase_id", unique: true
  end

  create_table "product_build_play_sessions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.bigint "product_build_id", null: false
    t.bigint "purchase_id", null: false
    t.datetime "started_at", null: false
    t.datetime "last_heartbeat_at", null: false
    t.bigint "replacement_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_build_id"], name: "index_product_build_play_sessions_on_product_build_id"
    t.index ["product_id", "started_at"], name: "index_product_build_play_sessions_on_product_id_and_started_at"
    t.index ["purchase_id"], name: "index_product_build_play_sessions_on_purchase_id"
  end

  create_table "product_build_saves", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.json "data", null: false
    t.integer "byte_size", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.json "key_versions"
    t.index ["purchase_id"], name: "index_product_build_saves_on_purchase_id", unique: true
  end

  create_table "product_builds", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.string "public_id", limit: 21, null: false
    t.integer "number", null: false
    t.string "status", limit: 16, default: "uploaded", null: false
    t.string "source_url", limit: 1024, null: false
    t.string "storage_key", limit: 1024, null: false
    t.bigint "byte_size", null: false
    t.bigint "product_file_id"
    t.datetime "promoted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "site_unpacked_at"
    t.integer "site_file_count"
    t.bigint "site_byte_size"
    t.text "site_unpack_error"
    t.datetime "demo_selected_at"
    t.index ["product_file_id"], name: "index_product_builds_on_product_file_id"
    t.index ["product_id", "number"], name: "index_product_builds_on_product_id_and_number", unique: true
    t.index ["product_id", "source_url"], name: "index_product_builds_on_product_id_and_source_url", unique: true, length: { source_url: 191 }
    t.index ["product_id", "status"], name: "index_product_builds_on_product_id_and_status"
    t.index ["public_id"], name: "index_product_builds_on_public_id", unique: true
    t.index ["storage_key"], name: "index_product_builds_on_storage_key", length: 191
  end

  create_table "product_cached_values", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.boolean "expired", default: false, null: false
    t.integer "successful_sales_count"
    t.integer "remaining_for_sale_count"
    t.decimal "monthly_recurring_revenue", precision: 10, scale: 2
    t.decimal "revenue_pending", precision: 10, scale: 2
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "total_usd_cents", default: 0
    t.index ["expired"], name: "index_product_cached_values_on_expired"
    t.index ["product_id"], name: "index_product_cached_values_on_product_id"
  end

  create_table "product_file_download_grants", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "url_redirect_id", null: false
    t.bigint "product_file_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["url_redirect_id", "product_file_id"], name: "index_product_file_download_grants_on_redirect_and_file", unique: true
  end

  create_table "product_files", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "link_id"
    t.string "url", limit: 1024
    t.string "filetype"
    t.string "filegroup"
    t.bigint "size"
    t.integer "bitrate"
    t.integer "framerate"
    t.integer "pagelength"
    t.integer "duration"
    t.integer "width"
    t.integer "height"
    t.bigint "flags", default: 0, null: false
    t.text "json_data", size: :long
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "position"
    t.bigint "installment_id"
    t.string "display_name", limit: 1024
    t.datetime "deleted_from_cdn_at"
    t.text "description"
    t.bigint "folder_id"
    t.boolean "stampable_pdf"
    t.string "isbn"
    t.index ["deleted_at"], name: "index_product_files_on_deleted_at"
    t.index ["deleted_from_cdn_at"], name: "index_product_files_on_deleted_from_cdn_at"
    t.index ["installment_id"], name: "index_product_files_on_installment_id"
    t.index ["link_id"], name: "index_product_files_on_link_id"
    t.index ["url"], name: "index_product_files_on_url", length: 768
  end

  create_table "product_files_archives", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.datetime "deleted_at"
    t.bigint "link_id"
    t.bigint "installment_id"
    t.string "product_files_archive_state"
    t.datetime "created_at"
    t.datetime "updated_at"
    t.string "url", limit: 1024
    t.datetime "deleted_from_cdn_at"
    t.bigint "variant_id"
    t.string "digest"
    t.string "folder_id"
    t.datetime "last_downloaded_at"
    t.index ["deleted_at"], name: "index_product_files_archives_on_deleted_at"
    t.index ["deleted_from_cdn_at"], name: "index_product_files_archives_on_deleted_from_cdn_at"
    t.index ["folder_id"], name: "index_product_files_archives_on_folder_id"
    t.index ["installment_id"], name: "index_product_files_archives_on_installment_id"
    t.index ["link_id"], name: "index_product_files_archives_on_link_id"
    t.index ["variant_id"], name: "index_product_files_archives_on_variant_id"
  end

  create_table "product_files_files_archives", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "product_file_id"
    t.integer "product_files_archive_id"
    t.index ["product_files_archive_id"], name: "index_product_files_files_archives_on_product_files_archive_id"
  end

  create_table "product_folders", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "product_id"
    t.string "name", null: false
    t.integer "position"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "deleted_at", precision: nil
    t.index ["product_id"], name: "index_product_folders_on_product_id"
  end

  create_table "product_installment_plans", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "link_id", null: false
    t.integer "number_of_installments", null: false
    t.string "recurrence", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "deleted_at"
    t.index ["deleted_at"], name: "index_product_installment_plans_on_deleted_at"
    t.index ["link_id"], name: "index_product_installment_plans_on_link_id"
  end

  create_table "product_integrations", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.bigint "integration_id", null: false
    t.datetime "deleted_at", precision: nil
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["integration_id"], name: "index_product_integrations_on_integration_id"
    t.index ["product_id"], name: "index_product_integrations_on_product_id"
  end

  create_table "product_permalink_redirects", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.bigint "seller_id", null: false
    t.string "permalink", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_id"], name: "index_product_permalink_redirects_on_product_id"
    t.index ["seller_id", "permalink"], name: "idx_product_permalink_redirects_on_seller_and_permalink", unique: true
  end

  create_table "product_publish_schedules", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.bigint "scheduled_by_id", null: false
    t.datetime "publish_at", null: false
    t.string "status", default: "scheduled", null: false
    t.datetime "claimed_at"
    t.datetime "published_at"
    t.string "failure_message"
    t.datetime "notice_sent_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_id"], name: "index_product_publish_schedules_on_product_id", unique: true
    t.index ["status", "publish_at"], name: "index_product_publish_schedules_on_status_and_publish_at"
  end

  create_table "product_review_responses", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "product_review_id", null: false
    t.text "message"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_review_id"], name: "index_product_review_responses_on_product_review_id"
    t.index ["user_id"], name: "index_product_review_responses_on_user_id"
  end

  create_table "product_review_stats", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "link_id"
    t.integer "reviews_count", default: 0, null: false
    t.float "average_rating", default: 0.0, null: false
    t.integer "ratings_of_one_count", default: 0
    t.integer "ratings_of_two_count", default: 0
    t.integer "ratings_of_three_count", default: 0
    t.integer "ratings_of_four_count", default: 0
    t.integer "ratings_of_five_count", default: 0
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["link_id"], name: "index_product_review_stats_on_link_id", unique: true
  end

  create_table "product_review_videos", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "product_review_id", null: false
    t.string "approval_status", default: "pending_review"
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["deleted_at"], name: "index_product_review_videos_on_deleted_at"
    t.index ["product_review_id"], name: "index_product_review_videos_on_product_review_id"
  end

  create_table "product_reviews", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id"
    t.integer "rating"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "link_id"
    t.text "message"
    t.virtual "has_message", type: :boolean, null: false, as: "if((`message` is null),false,true)", stored: true
    t.datetime "deleted_at"
    t.datetime "seller_notified_at"
    t.boolean "anonymous"
    t.index ["link_id", "has_message", "created_at"], name: "idx_on_link_id_has_message_created_at_2fcf6c0c64"
    t.index ["purchase_id"], name: "index_product_reviews_on_purchase_id", unique: true
  end

  create_table "product_sales_holds", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "external_id", limit: 21, null: false
    t.bigint "product_id", null: false
    t.bigint "held_by_id", null: false
    t.boolean "unpublished_listing", default: false, null: false
    t.datetime "released_at"
    t.bigint "released_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["external_id"], name: "index_product_sales_holds_on_external_id", unique: true
    t.index ["product_id", "released_at"], name: "index_product_sales_holds_on_product_id_and_released_at"
  end

  create_table "product_taggings", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "tag_id"
    t.integer "product_id"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.index ["product_id"], name: "index_product_taggings_on_product_id"
    t.index ["tag_id"], name: "index_product_taggings_on_tag_id"
  end

  create_table "product_variant_deletion_audits", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "actor_user_id", null: false
    t.bigint "product_id", null: false
    t.string "route", null: false
    t.string "intent_source", null: false
    t.json "deleted_variant_external_ids"
    t.json "deleted_variant_category_external_ids"
    t.json "affected_variant_external_ids"
    t.json "confirmed_affected_variant_external_ids"
    t.integer "deleted_variant_count", default: 0, null: false
    t.integer "affected_variant_count", default: 0, null: false
    t.integer "confirmed_affected_variant_count", default: 0, null: false
    t.integer "unconfirmed_affected_variant_count", default: 0, null: false
    t.integer "alive_child_variant_count", default: 0, null: false
    t.string "revision_token"
    t.string "correlation_id", limit: 64
    t.datetime "created_at", null: false
    t.index ["actor_user_id", "created_at"], name: "idx_on_actor_user_id_created_at_0b984cfaae"
    t.index ["intent_source", "created_at"], name: "idx_on_intent_source_created_at_69e15c2c5d"
    t.index ["product_id", "created_at"], name: "idx_on_product_id_created_at_cea2c3e72d"
  end

  create_table "public_files", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id"
    t.string "resource_type", null: false
    t.bigint "resource_id", null: false
    t.string "public_id", null: false
    t.string "display_name", null: false
    t.string "original_file_name", null: false
    t.string "file_type"
    t.string "file_group"
    t.datetime "deleted_at"
    t.datetime "scheduled_for_deletion_at"
    t.text "json_data"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["deleted_at"], name: "index_public_files_on_deleted_at"
    t.index ["file_group"], name: "index_public_files_on_file_group"
    t.index ["file_type"], name: "index_public_files_on_file_type"
    t.index ["public_id"], name: "index_public_files_on_public_id", unique: true
    t.index ["resource_type", "resource_id"], name: "index_public_files_on_resource"
    t.index ["scheduled_for_deletion_at"], name: "index_public_files_on_scheduled_for_deletion_at"
    t.index ["seller_id"], name: "index_public_files_on_seller_id"
  end

  create_table "purchase_custom_field_files", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "url"
    t.bigint "purchase_custom_field_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["purchase_custom_field_id"], name: "index_purchase_custom_field_files_on_purchase_custom_field_id"
  end

  create_table "purchase_custom_fields", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.string "field_type", null: false
    t.string "name", null: false
    t.text "value"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "bundle_product_id"
    t.bigint "custom_field_id"
    t.bigint "flags", default: 0, null: false
    t.index ["custom_field_id"], name: "index_purchase_custom_fields_on_custom_field_id"
    t.index ["purchase_id"], name: "index_purchase_custom_fields_on_purchase_id"
  end

  create_table "purchase_early_fraud_warnings", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id"
    t.string "processor_id", null: false
    t.bigint "dispute_id"
    t.bigint "refund_id"
    t.string "fraud_type", null: false
    t.boolean "actionable", null: false
    t.string "charge_risk_level", null: false
    t.datetime "processor_created_at", null: false
    t.string "resolution", default: "unknown"
    t.datetime "resolved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "resolution_message"
    t.bigint "charge_id"
    t.index ["charge_id"], name: "index_purchase_early_fraud_warnings_on_charge_id", unique: true
    t.index ["processor_id"], name: "index_purchase_early_fraud_warnings_on_processor_id", unique: true
    t.index ["purchase_id"], name: "index_purchase_early_fraud_warnings_on_purchase_id", unique: true
  end

  create_table "purchase_integrations", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.bigint "integration_id", null: false
    t.datetime "deleted_at", precision: nil
    t.string "discord_user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["integration_id"], name: "index_purchase_integrations_on_integration_id"
    t.index ["purchase_id"], name: "index_purchase_integrations_on_purchase_id"
  end

  create_table "purchase_offer_code_discounts", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.bigint "offer_code_id", null: false
    t.integer "offer_code_amount", null: false
    t.boolean "offer_code_is_percent", default: false, null: false
    t.integer "pre_discount_minimum_price_cents", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "duration_in_months"
    t.boolean "once_per_cart", default: false, null: false
    t.integer "pre_discount_displayed_price_cents"
    t.string "once_per_cart_allocation_id"
    t.index ["offer_code_id"], name: "index_purchase_offer_code_discounts_on_offer_code_id"
    t.index ["once_per_cart_allocation_id"], name: "index_poc_discounts_on_once_per_cart_allocation_id"
    t.index ["purchase_id"], name: "index_purchase_offer_code_discounts_on_purchase_id", unique: true
  end

  create_table "purchase_payment_flows", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.string "payment_details_source", null: false
    t.string "payment_details_transport", null: false
    t.string "stripe_payment_method_type", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["payment_details_source"], name: "index_purchase_payment_flows_on_payment_details_source"
    t.index ["purchase_id"], name: "index_purchase_payment_flows_on_purchase_id", unique: true
  end

  create_table "purchase_presentments", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.bigint "charge_presentment_id"
    t.string "processor", null: false
    t.string "presentment_currency", null: false
    t.bigint "presentment_price_cents", null: false
    t.bigint "presentment_tip_cents", default: 0, null: false
    t.bigint "presentment_seller_tax_cents", default: 0, null: false
    t.bigint "presentment_gumroad_tax_cents", default: 0, null: false
    t.bigint "presentment_shipping_cents", default: 0, null: false
    t.bigint "presentment_total_cents", null: false
    t.bigint "presentment_gumroad_amount_cents", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["charge_presentment_id"], name: "index_purchase_presentments_on_charge_presentment_id"
    t.index ["purchase_id"], name: "index_purchase_presentments_on_purchase_id", unique: true
  end

  create_table "purchase_refund_policies", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.string "title", null: false
    t.text "fine_print"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "max_refund_period_in_days"
    t.index ["purchase_id"], name: "index_purchase_refund_policies_on_purchase_id"
  end

  create_table "purchase_refund_requests", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.string "email", null: false
    t.string "reason", null: false
    t.text "message"
    t.datetime "escalated_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["escalated_at", "created_at"], name: "index_purchase_refund_requests_on_escalated_at_and_created_at"
    t.index ["purchase_id"], name: "index_purchase_refund_requests_on_purchase_id", unique: true
  end

  create_table "purchase_sales_tax_infos", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "purchase_id"
    t.string "elected_country_code"
    t.string "card_country_code"
    t.string "ip_country_code"
    t.string "country_code"
    t.string "postal_code"
    t.string "ip_address"
    t.string "business_vat_id", limit: 191
    t.string "state_code"
    t.index ["purchase_id"], name: "index_purchase_sales_tax_infos_on_purchase_id"
  end

  create_table "purchase_taxjar_infos", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.decimal "combined_tax_rate", precision: 8, scale: 7
    t.decimal "county_tax_rate", precision: 8, scale: 7
    t.decimal "city_tax_rate", precision: 8, scale: 7
    t.decimal "state_tax_rate", precision: 8, scale: 7
    t.string "jurisdiction_state"
    t.string "jurisdiction_county"
    t.string "jurisdiction_city"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "gst_tax_rate", precision: 8, scale: 7
    t.decimal "pst_tax_rate", precision: 8, scale: 7
    t.decimal "qst_tax_rate", precision: 8, scale: 7
    t.index ["purchase_id"], name: "index_purchase_taxjar_infos_on_purchase_id"
  end

  create_table "purchase_url_parameters", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.json "params", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["purchase_id"], name: "index_purchase_url_parameters_on_purchase_id", unique: true
  end

  create_table "purchase_wallet_types", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.string "wallet_type", null: false
    t.index ["purchase_id"], name: "index_purchase_wallet_types_on_purchase_id", unique: true
    t.index ["wallet_type"], name: "index_purchase_wallet_types_on_wallet_type"
  end

  create_table "purchases", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.integer "fee_cents"
    t.bigint "link_id"
    t.text "email"
    t.integer "price_cents"
    t.integer "displayed_price_cents"
    t.string "displayed_price_currency_type", default: "usd"
    t.string "rate_converted_to_usd"
    t.string "street_address"
    t.string "city"
    t.string "state"
    t.string "zip_code"
    t.string "country"
    t.string "full_name"
    t.bigint "credit_card_id"
    t.bigint "purchaser_id"
    t.string "purchaser_type", default: "User"
    t.string "session_id"
    t.string "ip_address"
    t.boolean "is_mobile"
    t.boolean "stripe_refunded"
    t.string "stripe_transaction_id"
    t.string "stripe_fingerprint"
    t.string "stripe_card_id"
    t.boolean "can_contact", default: true
    t.string "referrer"
    t.string "stripe_status"
    t.text "variants"
    t.datetime "chargeback_date", precision: nil
    t.boolean "webhook_failed", default: false
    t.boolean "failed", default: false
    t.string "card_type"
    t.string "card_visual"
    t.string "purchase_state"
    t.integer "processor_fee_cents"
    t.datetime "succeeded_at", precision: nil
    t.string "card_country"
    t.string "stripe_error_code"
    t.string "browser_guid"
    t.string "error_code"
    t.string "card_bin"
    t.text "custom_fields"
    t.string "ip_country"
    t.string "ip_state"
    t.bigint "purchase_success_balance_id"
    t.bigint "purchase_chargeback_balance_id"
    t.bigint "purchase_refund_balance_id"
    t.bigint "flags", default: 0, null: false
    t.bigint "offer_code_id"
    t.bigint "subscription_id"
    t.bigint "preorder_id"
    t.integer "card_expiry_month"
    t.integer "card_expiry_year"
    t.integer "tax_cents", default: 0
    t.integer "affiliate_credit_cents", default: 0
    t.string "credit_card_zipcode"
    t.string "json_data", limit: 4096
    t.string "card_data_handling_mode"
    t.string "charge_processor_id"
    t.integer "total_transaction_cents"
    t.integer "gumroad_tax_cents"
    t.bigint "zip_tax_rate_id"
    t.integer "quantity", default: 1, null: false
    t.bigint "merchant_account_id"
    t.integer "shipping_cents", default: 0
    t.bigint "affiliate_id"
    t.string "processor_fee_cents_currency", default: "usd"
    t.boolean "stripe_partially_refunded", default: false
    t.string "paypal_order_id", limit: 191
    t.boolean "rental_expired"
    t.string "processor_payment_intent_id"
    t.string "processor_setup_intent_id"
    t.bigint "price_id"
    t.string "recommended_by"
    t.datetime "deleted_at", precision: nil
    t.index ["affiliate_id", "created_at"], name: "index_purchases_on_affiliate_id_and_created_at"
    t.index ["browser_guid"], name: "index_purchases_on_browser_guid"
    t.index ["card_type", "card_visual", "created_at", "stripe_fingerprint"], name: "index_purchases_on_card_type_visual_date_fingerprint"
    t.index ["card_type", "card_visual", "stripe_fingerprint"], name: "index_purchases_on_card_type_visual_fingerprint"
    t.index ["created_at"], name: "index_purchases_on_created_at"
    t.index ["email"], name: "index_purchases_on_email_long", length: 191
    t.index ["full_name"], name: "index_purchases_on_full_name"
    t.index ["ip_address"], name: "index_purchases_on_ip_address"
    t.index ["link_id", "purchase_state", "created_at"], name: "index_purchases_on_link_id_and_purchase_state_and_created_at"
    t.index ["link_id"], name: "index_purchases_on_link_id"
    t.index ["offer_code_id"], name: "index_purchases_on_offer_code_id"
    t.index ["paypal_order_id"], name: "index_purchases_on_paypal_order_id"
    t.index ["preorder_id"], name: "index_purchases_on_preorder_id"
    t.index ["purchase_chargeback_balance_id"], name: "index_purchase_chargeback_balance_id"
    t.index ["purchase_refund_balance_id"], name: "index_purchase_refund_balance_id"
    t.index ["purchase_state", "created_at"], name: "index_purchases_on_purchase_state_and_created_at"
    t.index ["purchase_success_balance_id"], name: "index_purchase_success_balance_id"
    t.index ["purchaser_id"], name: "index_purchases_on_purchaser_id"
    t.index ["rental_expired"], name: "index_purchases_on_rental_expired"
    t.index ["seller_id", "chargeback_date"], name: "index_purchases_on_seller_id_and_chargeback_date"
    t.index ["seller_id", "purchase_state", "created_at"], name: "index_purchases_on_seller_id_and_purchase_state_and_created_at"
    t.index ["seller_id", "succeeded_at"], name: "index_purchases_on_seller_id_and_succeeded_at"
    t.index ["seller_id"], name: "index_purchases_on_seller_id"
    t.index ["stripe_fingerprint"], name: "index_purchases_on_stripe_fingerprint"
    t.index ["stripe_transaction_id"], name: "index_purchases_on_stripe_transaction_id"
    t.index ["subscription_id"], name: "index_purchases_on_subscription_id"
  end

  create_table "purchasing_power_parity_infos", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.integer "factor"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["purchase_id"], name: "index_purchasing_power_parity_infos_on_purchase_id"
  end

  create_table "recommended_purchase_infos", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.integer "purchase_id"
    t.integer "recommended_link_id"
    t.integer "recommended_by_link_id"
    t.string "recommendation_type"
    t.integer "flags", default: 0, null: false
    t.integer "discover_fee_per_thousand"
    t.string "recommender_model_name"
    t.index ["purchase_id"], name: "index_recommended_purchase_infos_on_purchase_id"
    t.index ["recommended_by_link_id"], name: "index_recommended_purchase_infos_on_recommended_by_link_id"
    t.index ["recommended_link_id"], name: "index_recommended_purchase_infos_on_recommended_link_id"
  end

  create_table "recurring_services", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.integer "user_id"
    t.string "type", limit: 191
    t.integer "price_cents"
    t.integer "recurrence"
    t.datetime "failed_at", precision: nil
    t.datetime "cancelled_at", precision: nil
    t.string "state", limit: 191
    t.string "json_data", limit: 191
    t.index ["user_id"], name: "index_recurring_services_on_user_id"
  end

  create_table "refund_policies", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.bigint "product_id"
    t.string "title"
    t.text "fine_print"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "max_refund_period_in_days"
    t.boolean "refund_approval_required", default: false, null: false
    t.index ["product_id"], name: "index_refund_policies_on_product_id", unique: true
    t.index ["seller_id"], name: "index_refund_policies_on_seller_id"
  end

  create_table "refunds", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "amount_cents", default: 0
    t.bigint "purchase_id"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "refunding_user_id"
    t.integer "creator_tax_cents"
    t.integer "gumroad_tax_cents"
    t.integer "total_transaction_cents"
    t.text "json_data", size: :medium
    t.bigint "link_id"
    t.string "status", limit: 191, default: "succeeded"
    t.string "processor_refund_id", limit: 191
    t.integer "fee_cents"
    t.bigint "flags", default: 0, null: false
    t.bigint "seller_id"
    t.boolean "fee_retention_recoverable", default: false, null: false
    t.index ["created_at"], name: "index_refunds_on_created_at"
    t.index ["fee_retention_recoverable"], name: "index_refunds_on_fee_retention_recoverable"
    t.index ["link_id"], name: "index_refunds_on_link_id"
    t.index ["processor_refund_id"], name: "index_refunds_on_processor_refund_id"
    t.index ["purchase_id"], name: "index_refunds_on_purchase_id"
    t.index ["seller_id", "created_at"], name: "index_refunds_on_seller_id_and_created_at"
  end

  create_table "resource_subscriptions", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "oauth_application_id", null: false
    t.integer "user_id", null: false
    t.string "resource_name", null: false
    t.string "post_url"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.datetime "deleted_at", precision: nil
    t.string "content_type", default: "application/x-www-form-urlencoded"
    t.index ["oauth_application_id"], name: "index_resource_subscriptions_on_oauth_application_id"
    t.index ["user_id"], name: "index_resource_subscriptions_on_user_id"
  end

  create_table "rich_contents", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "entity_id", null: false
    t.string "entity_type", null: false
    t.json "description", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "deleted_at", precision: nil
    t.string "title"
    t.integer "position", default: 0, null: false
    t.string "layout"
    t.index ["entity_id", "entity_type"], name: "index_rich_contents_on_entity_id_and_entity_type"
  end

  create_table "sales_export_chunks", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "export_id", null: false
    t.text "purchase_ids", size: :long
    t.text "custom_fields"
    t.text "purchases_data", size: :long
    t.boolean "processed", default: false, null: false
    t.string "revision"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["export_id"], name: "index_sales_export_chunks_on_export_id"
  end

  create_table "sales_exports", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "recipient_id", null: false
    t.text "query"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["recipient_id"], name: "index_sales_exports_on_recipient_id"
  end

  create_table "sales_related_products_infos", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "smaller_product_id", null: false
    t.bigint "larger_product_id", null: false
    t.integer "sales_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["larger_product_id", "sales_count"], name: "index_larger_product_id_and_sales_count"
    t.index ["smaller_product_id", "larger_product_id"], name: "index_smaller_and_larger_product_ids", unique: true
    t.index ["smaller_product_id", "sales_count"], name: "index_smaller_product_id_and_sales_count"
  end

  create_table "scheduled_payouts", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "action", null: false
    t.integer "delay_days", default: 21, null: false
    t.datetime "scheduled_at", null: false
    t.string "status", default: "pending", null: false
    t.bigint "created_by_id"
    t.datetime "executed_at"
    t.bigint "payout_amount_cents", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "processor"
    t.index ["created_by_id"], name: "index_scheduled_payouts_on_created_by_id"
    t.index ["status", "scheduled_at"], name: "index_scheduled_payouts_on_status_and_scheduled_at"
    t.index ["user_id"], name: "index_scheduled_payouts_on_user_id"
  end

  create_table "self_service_affiliate_products", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.bigint "product_id", null: false
    t.boolean "enabled", default: false, null: false
    t.integer "affiliate_basis_points", null: false
    t.string "destination_url", limit: 2083
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_id"], name: "index_self_service_affiliate_products_on_product_id", unique: true
    t.index ["seller_id"], name: "index_self_service_affiliate_products_on_seller_id"
  end

  create_table "seller_lifecycle_daily", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.datetime "computed_at", null: false
    t.datetime "created_at", null: false
    t.datetime "demand_signal_at"
    t.json "demand_signals"
    t.datetime "last_installment_sent_at"
    t.datetime "last_sale_at"
    t.datetime "last_sign_in_at"
    t.integer "lapsed_buyer_count", default: 0, null: false
    t.bigint "net_gmv_30d_cents", default: 0, null: false
    t.bigint "net_gmv_365d_cents", default: 0, null: false
    t.bigint "net_gmv_90d_cents", default: 0, null: false
    t.bigint "net_gmv_prior_90d_cents", default: 0, null: false
    t.integer "reachable_audience_count", default: 0, null: false
    t.boolean "send_eligible", default: false, null: false
    t.string "state", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["state", "net_gmv_365d_cents"], name: "index_seller_lifecycle_daily_on_state_and_gmv"
    t.index ["user_id"], name: "index_seller_lifecycle_daily_on_user_id", unique: true
  end

  create_table "seller_plan_offers", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "product_id"
    t.string "arm", null: false
    t.integer "price_cents", null: false
    t.string "status", default: "offered", null: false
    t.string "stripe_checkout_session_id"
    t.string "stripe_customer_id"
    t.string "stripe_subscription_id"
    t.datetime "offered_at", null: false
    t.datetime "activated_at"
    t.datetime "canceled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["stripe_subscription_id"], name: "index_seller_plan_offers_on_stripe_subscription_id", unique: true
    t.index ["user_id"], name: "index_seller_plan_offers_on_user_id", unique: true
  end

  create_table "seller_profile_sections", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.string "header"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "flags", default: 0, null: false
    t.json "json_data"
    t.string "type", default: "SellerProfileProductsSection", null: false
    t.bigint "product_id"
    t.index ["product_id"], name: "index_seller_profile_sections_on_product_id"
    t.index ["seller_id"], name: "index_seller_profile_sections_on_seller_id"
  end

  create_table "seller_profiles", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.string "highlight_color"
    t.string "background_color"
    t.string "font"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.json "json_data"
    t.string "border_radius"
    t.string "button_hover"
    t.string "seo_title"
    t.text "seo_description"
    t.string "profile_layout"
    t.index ["seller_id"], name: "index_seller_profiles_on_seller_id"
  end

  create_table "sent_abandoned_cart_emails", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "cart_id", null: false
    t.bigint "installment_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cart_id", "installment_id"], name: "index_sent_abandoned_cart_emails_on_cart_id_and_installment_id", unique: true
    t.index ["installment_id"], name: "index_sent_abandoned_cart_emails_on_installment_id"
  end

  create_table "sent_email_infos", id: :integer, charset: "latin1", force: :cascade do |t|
    t.string "key", limit: 40, null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["created_at"], name: "index_sent_email_infos_on_created_at"
    t.index ["key"], name: "index_sent_email_infos_on_key", unique: true
  end

  create_table "sent_post_emails", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "post_id", null: false
    t.string "email", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_sent_post_emails_on_email"
    t.index ["post_id", "email"], name: "index_sent_post_emails_on_post_id_and_email", unique: true
  end

  create_table "service_charges", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.integer "user_id"
    t.integer "recurring_service_id"
    t.integer "charge_cents"
    t.string "charge_cents_currency", limit: 191, default: "usd"
    t.string "state", limit: 191
    t.datetime "succeeded_at", precision: nil
    t.integer "credit_card_id"
    t.integer "card_expiry_month"
    t.integer "card_expiry_year"
    t.string "card_data_handling_mode", limit: 191
    t.string "card_bin", limit: 191
    t.string "card_type", limit: 191
    t.string "card_country", limit: 191
    t.string "card_zip_code", limit: 191
    t.string "card_visual", limit: 191
    t.string "charge_processor_id", limit: 191
    t.integer "charge_processor_fee_cents"
    t.string "charge_processor_fee_cents_currency", limit: 191, default: "usd"
    t.string "charge_processor_transaction_id", limit: 191
    t.string "charge_processor_fingerprint", limit: 191
    t.string "charge_processor_card_id", limit: 191
    t.string "charge_processor_status", limit: 191
    t.string "charge_processor_error_code", limit: 191
    t.boolean "charge_processor_refunded", default: false, null: false
    t.datetime "chargeback_date", precision: nil
    t.string "json_data", limit: 191
    t.string "error_code", limit: 191
    t.integer "merchant_account_id"
    t.string "browser_guid", limit: 191
    t.string "ip_address", limit: 191
    t.string "ip_country", limit: 191
    t.string "ip_state", limit: 191
    t.string "session_id", limit: 191
    t.integer "flags", default: 0, null: false
    t.string "discount_code", limit: 100
    t.string "processor_payment_intent_id"
    t.index ["card_type", "card_visual", "charge_processor_fingerprint"], name: "index_service_charges_on_card_type_visual_fingerprint"
    t.index ["card_type", "card_visual", "created_at", "charge_processor_fingerprint"], name: "index_service_charges_on_card_type_visual_date_fingerprint"
    t.index ["created_at"], name: "index_service_charges_on_created_at"
    t.index ["recurring_service_id"], name: "index_service_charges_on_recurring_service_id"
    t.index ["user_id"], name: "index_service_charges_on_user_id"
  end

  create_table "shipments", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "purchase_id"
    t.string "ship_state"
    t.datetime "shipped_at", precision: nil
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.string "tracking_number"
    t.string "carrier"
    t.string "tracking_url", limit: 2083
    t.index ["purchase_id"], name: "index_shipments_on_purchase_id"
  end

  create_table "shipping_destinations", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "link_id"
    t.integer "user_id"
    t.string "country_code", null: false
    t.integer "one_item_rate_cents", null: false
    t.integer "multiple_items_rate_cents", null: false
    t.integer "flags", default: 0, null: false
    t.text "json_data", size: :medium
    t.datetime "deleted_at", precision: nil
    t.datetime "created_at"
    t.datetime "updated_at"
    t.index ["link_id"], name: "index_shipping_destinations_on_link_id"
    t.index ["user_id"], name: "index_shipping_destinations_on_user_id"
  end

  create_table "shipping_exclusions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.string "country_code", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_id", "country_code"], name: "index_shipping_exclusions_on_product_id_and_country_code", unique: true
  end

  create_table "signup_events", charset: "latin1", force: :cascade do |t|
    t.integer "visit_id"
    t.string "ip_address"
    t.integer "user_id"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.string "referrer"
    t.string "parent_referrer"
    t.string "language"
    t.string "browser"
    t.boolean "is_mobile", default: false
    t.string "email"
    t.string "view_url"
    t.string "fingerprint"
    t.string "ip_country"
    t.float "ip_longitude"
    t.float "ip_latitude"
    t.boolean "is_modal"
    t.string "browser_fingerprint"
    t.string "browser_plugins"
    t.string "browser_guid"
    t.string "referrer_domain"
    t.string "ip_state"
    t.string "active_test_path_assignments"
    t.string "event_name"
    t.integer "link_id"
    t.integer "purchase_id"
    t.integer "price_cents"
    t.integer "credit_card_id"
    t.string "card_type"
    t.string "card_visual"
    t.boolean "purchase_state", default: false
    t.string "billing_zip"
    t.boolean "chargeback", default: false
    t.boolean "refunded"
    t.index ["browser_guid"], name: "index_events_on_browser_guid"
    t.index ["created_at"], name: "index_events_on_created_at"
    t.index ["ip_address"], name: "index_events_on_ip_address"
    t.index ["user_id"], name: "index_events_on_user_id"
    t.index ["visit_id"], name: "index_events_on_visit_id"
  end

  create_table "skus_variants", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "variant_id"
    t.integer "sku_id"
    t.index ["sku_id"], name: "index_skus_variants_on_sku_id"
    t.index ["variant_id"], name: "index_skus_variants_on_variant_id"
  end

  create_table "social_connect_verifications", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "platform", null: false
    t.string "uid", null: false
    t.string "handle"
    t.datetime "account_created_at"
    t.bigint "follower_count"
    t.bigint "post_count"
    t.datetime "last_posted_at"
    t.datetime "last_verified_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "superseded_at"
    t.string "app_scoped_uid"
    t.index ["app_scoped_uid"], name: "index_social_connect_verifications_on_app_scoped_uid"
    t.index ["platform", "uid"], name: "index_social_connect_verifications_on_platform_and_uid"
    t.index ["user_id", "platform", "uid"], name: "index_scv_on_user_id_platform_and_uid", unique: true
    t.index ["user_id", "platform"], name: "index_social_connect_verifications_on_user_id_and_platform"
  end

  create_table "social_score_shadow_evaluations", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.date "evaluated_on", null: false
    t.string "hold_source", null: false
    t.bigint "unpaid_balance_cents", null: false
    t.integer "score", null: false
    t.boolean "would_have_released", default: false, null: false
    t.json "signals"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["evaluated_on", "would_have_released"], name: "index_sse_on_evaluated_on_and_would_have_released"
    t.index ["user_id", "evaluated_on"], name: "index_sse_on_user_id_and_evaluated_on", unique: true
  end

  create_table "staff_picked_products", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_id"], name: "index_staff_picked_products_on_product_id", unique: true
  end

  create_table "stamped_pdfs", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "url_redirect_id"
    t.bigint "product_file_id"
    t.string "url", limit: 1024
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "deleted_at"
    t.datetime "deleted_from_cdn_at"
    t.index ["created_at"], name: "index_stamped_pdfs_on_created_at"
    t.index ["deleted_at"], name: "index_stamped_pdfs_on_deleted_at"
    t.index ["deleted_from_cdn_at"], name: "index_stamped_pdfs_on_deleted_from_cdn_at"
    t.index ["product_file_id"], name: "index_stamped_pdfs_on_product_file_id"
    t.index ["url"], name: "index_stamped_pdfs_on_url", length: 768
    t.index ["url_redirect_id"], name: "index_stamped_pdfs_on_url_redirect_id"
  end

  create_table "stripe_apple_pay_domains", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "domain", null: false
    t.string "stripe_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["domain"], name: "index_stripe_apple_pay_domains_on_domain", unique: true
    t.index ["user_id"], name: "index_stripe_apple_pay_domains_on_user_id"
  end

  create_table "subscription_events", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "subscription_id", null: false
    t.integer "event_type", null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "seller_id"
    t.index ["seller_id", "occurred_at"], name: "index_subscription_events_on_seller_id_and_occurred_at"
    t.index ["subscription_id"], name: "index_subscription_events_on_subscription_id"
  end

  create_table "subscription_plan_changes", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "subscription_id", null: false
    t.bigint "base_variant_id"
    t.string "recurrence", limit: 191, null: false
    t.integer "perceived_price_cents", null: false
    t.datetime "deleted_at", precision: nil
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "quantity", default: 1, null: false
    t.bigint "flags", default: 0, null: false
    t.date "effective_on"
    t.datetime "notified_subscriber_at"
    t.string "notification_claim_id", limit: 36
    t.datetime "notification_claimed_at"
    t.index ["base_variant_id"], name: "index_subscription_plan_changes_on_base_variant_id"
    t.index ["subscription_id"], name: "index_subscription_plan_changes_on_subscription_id"
  end

  create_table "subscriptions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "link_id"
    t.bigint "user_id"
    t.datetime "cancelled_at"
    t.datetime "failed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "flags", default: 0, null: false
    t.datetime "user_requested_cancellation_at"
    t.integer "charge_occurrence_count"
    t.datetime "ended_at"
    t.bigint "last_payment_option_id"
    t.bigint "credit_card_id"
    t.datetime "deactivated_at"
    t.datetime "free_trial_ends_at"
    t.bigint "seller_id"
    t.string "token"
    t.datetime "token_expires_at"
    t.string "business_vat_id", limit: 191
    t.string "stripe_mandate_id"
    t.index ["cancelled_at"], name: "index_subscriptions_on_cancelled_at"
    t.index ["deactivated_at"], name: "index_subscriptions_on_deactivated_at"
    t.index ["ended_at"], name: "index_subscriptions_on_ended_at"
    t.index ["failed_at"], name: "index_subscriptions_on_failed_at"
    t.index ["link_id", "flags"], name: "index_subscriptions_on_link_id_and_flags"
    t.index ["link_id"], name: "index_subscriptions_on_link_id"
    t.index ["seller_id", "created_at"], name: "index_subscriptions_on_seller_id_and_created_at"
    t.index ["user_id"], name: "index_subscriptions_on_user_id"
  end

  create_table "subtitle_files", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "url", limit: 1024
    t.string "language"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "product_file_id"
    t.datetime "deleted_at"
    t.integer "size"
    t.datetime "deleted_from_cdn_at"
    t.index ["deleted_at"], name: "index_subtitle_files_on_deleted_at"
    t.index ["product_file_id"], name: "index_subtitle_files_on_product_file_id"
    t.index ["url"], name: "index_subtitle_files_on_url", length: 768
  end

  create_table "tags", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "name", limit: 100
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.string "humanized_name", limit: 191
    t.datetime "flagged_at", precision: nil
    t.integer "taggings_count", default: 0, null: false
    t.index ["name", "taggings_count"], name: "index_tags_on_name_and_taggings_count"
  end

  create_table "tax_remittances", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "authority", null: false
    t.string "jurisdiction", null: false
    t.string "period", null: false
    t.string "currency", limit: 3, null: false
    t.bigint "target_amount_cents"
    t.bigint "usd_amount_cents", null: false
    t.string "rail", default: "wise", null: false
    t.string "transfer_id"
    t.string "status", default: "draft", null: false
    t.integer "attempt", default: 1, null: false
    t.datetime "paid_at"
    t.string "qbo_journal_entry_ref"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["authority", "period", "attempt"], name: "index_tax_remittances_on_authority_and_period_and_attempt", unique: true
    t.index ["rail", "transfer_id"], name: "index_tax_remittances_on_rail_and_transfer_id", unique: true
    t.index ["status", "period"], name: "index_tax_remittances_on_status_and_period"
  end

  create_table "taxonomies", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "parent_id"
    t.string "slug", null: false
    t.index "(ifnull(`parent_id`,0)), `slug`", name: "index_taxonomies_on_parent_id_and_slug", unique: true
    t.index ["parent_id"], name: "index_taxonomies_on_parent_id"
  end

  create_table "taxonomy_attributes", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "taxonomy_id", null: false
    t.string "name", null: false
    t.string "label", null: false
    t.string "value_type", null: false
    t.json "values"
    t.integer "position", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["taxonomy_id", "name"], name: "index_taxonomy_attributes_on_taxonomy_id_and_name", unique: true
    t.index ["taxonomy_id"], name: "index_taxonomy_attributes_on_taxonomy_id"
  end

  create_table "taxonomy_hierarchies", id: false, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "ancestor_id", null: false
    t.bigint "descendant_id", null: false
    t.integer "generations", null: false
    t.index ["ancestor_id", "descendant_id", "generations"], name: "taxonomy_anc_desc_idx", unique: true
    t.index ["descendant_id"], name: "taxonomy_desc_idx"
  end

  create_table "taxonomy_stats", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "taxonomy_id", null: false
    t.integer "creators_count", default: 0, null: false
    t.integer "products_count", default: 0, null: false
    t.integer "sales_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "recent_sales_count", default: 0
    t.index ["taxonomy_id"], name: "index_taxonomy_stats_on_taxonomy_id"
  end

  create_table "team_invitations", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.string "email", null: false
    t.string "role", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "expires_at", null: false
    t.datetime "accepted_at"
    t.datetime "deleted_at"
    t.index ["seller_id"], name: "index_team_invitations_on_seller_id"
  end

  create_table "team_memberships", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.bigint "user_id", null: false
    t.string "role", null: false
    t.datetime "last_accessed_at", precision: nil
    t.datetime "deleted_at", precision: nil
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["seller_id"], name: "index_team_memberships_on_seller_id"
    t.index ["user_id"], name: "index_team_memberships_on_user_id"
  end

  create_table "third_party_analytics", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "user_id"
    t.integer "link_id"
    t.text "analytics_code"
    t.datetime "deleted_at", precision: nil
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.string "name"
    t.string "location", default: "receipt"
    t.index ["link_id"], name: "index_third_party_analytics_on_link_id"
    t.index ["user_id"], name: "index_third_party_analytics_on_user_id"
  end

  create_table "thumbnails", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "product_id"
    t.datetime "deleted_at", precision: nil
    t.string "guid"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "unsplash_url"
    t.index ["product_id"], name: "index_thumbnails_on_product_id"
  end

  create_table "tips", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "purchase_id", null: false
    t.integer "value_cents", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "value_usd_cents", default: 0, null: false
    t.index ["purchase_id"], name: "index_tips_on_purchase_id"
  end

  create_table "top_sellers", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "sales_usd", default: 0, null: false
    t.bigint "sales_count", default: 0, null: false
    t.integer "rank", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["rank"], name: "index_top_sellers_on_rank"
    t.index ["user_id"], name: "index_top_sellers_on_user_id", unique: true
  end

  create_table "tos_agreements", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "user_id"
    t.string "ip"
    t.datetime "created_at", precision: nil
    t.index ["user_id"], name: "index_tos_agreements_on_user_id"
  end

  create_table "totp_credentials", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "otp_secret", null: false
    t.datetime "confirmed_at"
    t.text "recovery_codes"
    t.datetime "recovery_codes_generated_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_totp_credentials_on_user_id", unique: true
  end

  create_table "transcoded_videos", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "link_id"
    t.string "original_video_key", limit: 1024
    t.string "transcoded_video_key", limit: 2048
    t.string "job_id"
    t.string "state"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "product_file_id"
    t.integer "flags", default: 0, null: false
    t.datetime "deleted_from_cdn_at", precision: nil
    t.datetime "deleted_at"
    t.datetime "last_accessed_at"
    t.string "streamable_type"
    t.bigint "streamable_id"
    t.index ["deleted_at"], name: "index_transcoded_videos_on_deleted_at"
    t.index ["deleted_from_cdn_at"], name: "index_transcoded_videos_on_deleted_from_cdn_at"
    t.index ["job_id"], name: "index_transcoded_videos_on_job_id"
    t.index ["last_accessed_at"], name: "index_transcoded_videos_on_last_accessed_at"
    t.index ["link_id"], name: "index_transcoded_videos_on_link_id"
    t.index ["original_video_key"], name: "index_transcoded_videos_on_original_video_key", length: 768
    t.index ["product_file_id"], name: "index_transcoded_videos_on_product_file_id"
    t.index ["streamable_type", "streamable_id"], name: "index_transcoded_videos_on_streamable"
    t.index ["transcoded_video_key"], name: "index_transcoded_videos_on_transcoded_video_key", length: 768
  end

  create_table "upsell_purchases", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "upsell_id", null: false
    t.bigint "purchase_id", null: false
    t.bigint "selected_product_id"
    t.bigint "upsell_variant_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["purchase_id"], name: "index_upsell_purchases_on_purchase_id"
    t.index ["selected_product_id"], name: "index_upsell_purchases_on_selected_product_id"
    t.index ["upsell_id"], name: "index_upsell_purchases_on_upsell_id"
    t.index ["upsell_variant_id"], name: "index_upsell_purchases_on_upsell_variant_id"
  end

  create_table "upsell_variants", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "upsell_id", null: false
    t.bigint "selected_variant_id", null: false
    t.bigint "offered_variant_id", null: false
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["offered_variant_id"], name: "index_upsell_variants_on_offered_variant_id"
    t.index ["selected_variant_id"], name: "index_upsell_variants_on_selected_variant_id"
    t.index ["upsell_id"], name: "index_upsell_variants_on_upsell_id"
  end

  create_table "upsells", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.bigint "product_id", null: false
    t.bigint "variant_id"
    t.bigint "offer_code_id"
    t.string "name"
    t.boolean "cross_sell", null: false
    t.string "text"
    t.text "description"
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "universal", default: false, null: false
    t.integer "flags", default: 0, null: false
    t.boolean "paused", default: false, null: false
    t.index ["offer_code_id"], name: "index_upsells_on_offer_code_id"
    t.index ["product_id"], name: "index_upsells_on_offered_product_id"
    t.index ["seller_id"], name: "index_upsells_on_seller_id"
    t.index ["variant_id"], name: "index_upsells_on_offered_variant_id"
  end

  create_table "upsells_selected_products", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "upsell_id", null: false
    t.bigint "selected_product_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["selected_product_id"], name: "index_upsells_selected_products_on_product_id"
    t.index ["upsell_id"], name: "index_upsells_selected_products_on_upsell_id"
  end

  create_table "url_redirects", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "uses", default: 0
    t.datetime "expires_at", precision: nil
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.bigint "purchase_id"
    t.string "token", null: false
    t.bigint "link_id"
    t.integer "flags", default: 0, null: false
    t.bigint "installment_id"
    t.bigint "subscription_id"
    t.bigint "preorder_id"
    t.bigint "imported_customer_id"
    t.datetime "rental_first_viewed_at", precision: nil
    t.index ["imported_customer_id"], name: "index_url_redirects_on_imported_customer_id"
    t.index ["installment_id", "imported_customer_id"], name: "index_url_redirects_on_installment_id_and_imported_customer_id"
    t.index ["installment_id", "purchase_id"], name: "index_url_redirects_on_installment_id_and_purchase_id"
    t.index ["installment_id", "subscription_id"], name: "index_url_redirects_on_installment_id_and_subscription_id"
    t.index ["preorder_id"], name: "index_url_redirects_on_preorder_id"
    t.index ["purchase_id"], name: "index_url_redirects_on_purchase_id"
    t.index ["subscription_id"], name: "index_url_redirects_on_subscription_id"
    t.index ["token"], name: "index_url_redirects_on_token", unique: true
  end

  create_table "user_compliance_info", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "user_id"
    t.string "full_name"
    t.string "street_address"
    t.string "city"
    t.string "state"
    t.string "zip_code"
    t.string "country"
    t.string "telephone_number"
    t.string "vertical"
    t.boolean "is_business"
    t.boolean "has_sold_before"
    t.binary "individual_tax_id"
    t.text "json_data"
    t.integer "flags", default: 0, null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "business_name"
    t.string "business_street_address"
    t.string "business_city"
    t.string "business_state"
    t.string "business_zip_code"
    t.string "business_country"
    t.string "business_type"
    t.binary "business_tax_id"
    t.date "birthday"
    t.datetime "deleted_at", precision: nil
    t.string "dba"
    t.text "verticals"
    t.string "first_name"
    t.string "last_name"
    t.string "stripe_identity_document_id"
    t.bigint "guardian_id"
    t.index ["guardian_id"], name: "index_user_compliance_info_on_guardian_id"
    t.index ["user_id"], name: "index_user_compliance_info_on_user_id"
  end

  create_table "user_compliance_info_requests", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.integer "user_id"
    t.string "field_needed"
    t.datetime "due_at", precision: nil
    t.string "state"
    t.datetime "provided_at", precision: nil
    t.text "json_data"
    t.integer "flags", default: 0, null: false
    t.index ["user_id", "state"], name: "index_user_compliance_info_requests_on_user_id_and_state"
  end

  create_table "user_external_authentications", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "provider", null: false
    t.string "uid", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["provider", "uid"], name: "index_user_external_authentications_on_provider_and_uid", unique: true
    t.index ["user_id"], name: "index_user_external_authentications_on_user_id"
  end

  create_table "user_instagram_identities", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "instagram_user_id", null: false
    t.string "handle"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "encrypted_access_token"
    t.datetime "access_token_expires_at"
    t.string "app_scoped_user_id"
    t.index ["app_scoped_user_id"], name: "index_user_instagram_identities_on_app_scoped_user_id"
    t.index ["instagram_user_id"], name: "index_user_instagram_identities_on_instagram_user_id"
    t.index ["user_id"], name: "index_user_instagram_identities_on_user_id", unique: true
  end

  create_table "user_tax_forms", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.integer "tax_year", null: false
    t.string "tax_form_type", null: false
    t.text "json_data"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "tax_year", "tax_form_type"], name: "index_user_tax_forms_on_user_id_and_tax_year_and_tax_form_type", unique: true
    t.index ["user_id"], name: "index_user_tax_forms_on_user_id"
  end

  create_table "user_tiktok_identities", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "tiktok_open_id", null: false
    t.string "handle"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["tiktok_open_id"], name: "index_user_tiktok_identities_on_tiktok_open_id"
    t.index ["user_id"], name: "index_user_tiktok_identities_on_user_id", unique: true
  end

  create_table "user_youtube_identities", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "channel_id", null: false
    t.string "handle"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["channel_id"], name: "index_user_youtube_identities_on_channel_id"
    t.index ["user_id"], name: "index_user_youtube_identities_on_user_id", unique: true
  end

  create_table "users", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "email", default: ""
    t.string "encrypted_password", limit: 128, default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at", precision: nil
    t.datetime "remember_created_at", precision: nil
    t.integer "sign_in_count", default: 0
    t.datetime "current_sign_in_at", precision: nil
    t.datetime "last_sign_in_at", precision: nil
    t.string "current_sign_in_ip"
    t.string "last_sign_in_ip"
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.string "name"
    t.string "payment_address"
    t.datetime "confirmed_at", precision: nil
    t.string "confirmation_token"
    t.datetime "confirmation_sent_at", precision: nil
    t.string "unconfirmed_email"
    t.string "provider"
    t.string "twitter_user_id"
    t.string "facebook_uid"
    t.datetime "deleted_at", precision: nil
    t.boolean "payment_notification", default: true
    t.string "currency_type", default: "usd"
    t.text "bio", size: :medium
    t.string "username"
    t.bigint "credit_card_id"
    t.string "profile_picture_url"
    t.string "country"
    t.string "state"
    t.string "city"
    t.string "zip_code"
    t.string "street_address"
    t.string "facebook_access_token", limit: 1024
    t.boolean "verified"
    t.boolean "manage_pages", default: false
    t.datetime "banned_at", precision: nil
    t.boolean "weekly_notification", default: true
    t.string "external_id"
    t.string "account_created_ip"
    t.string "twitter_oauth_token"
    t.string "twitter_oauth_secret"
    t.text "notification_endpoint", size: :medium
    t.string "locale", default: "en"
    t.bigint "flags", default: 1, null: false
    t.string "google_analytics_id"
    t.string "timezone", default: "Pacific Time (US & Canada)", null: false
    t.string "user_risk_state"
    t.string "tos_violation_reason"
    t.string "kindle_email"
    t.text "json_data", size: :medium
    t.string "support_email"
    t.string "google_analytics_domains"
    t.string "recommendation_type", null: false
    t.string "facebook_pixel_id", limit: 191
    t.integer "split_payment_by_cents"
    t.datetime "last_active_sessions_invalidated_at", precision: nil
    t.string "otp_secret_key"
    t.string "facebook_meta_tag"
    t.integer "tier_state", default: 0
    t.string "orientation_priority_tag"
    t.string "notification_content_type", default: "application/x-www-form-urlencoded"
    t.string "google_uid"
    t.integer "purchasing_power_parity_limit"
    t.string "twitter_handle"
    t.index ["account_created_ip"], name: "index_users_on_account_created_ip"
    t.index ["confirmation_token"], name: "index_users_on_confirmation_token", length: 191
    t.index ["created_at"], name: "index_users_on_created_at"
    t.index ["current_sign_in_ip"], name: "index_users_on_current_sign_in_ip"
    t.index ["email"], name: "index_users_on_email", length: 191
    t.index ["external_id"], name: "index_users_on_external_id", length: 191
    t.index ["facebook_uid"], name: "index_users_on_facebook_uid", length: 191
    t.index ["google_uid"], name: "index_users_on_google_uid"
    t.index ["last_sign_in_ip"], name: "index_users_on_last_sign_in_ip"
    t.index ["name"], name: "index_users_on_name"
    t.index ["payment_address", "user_risk_state"], name: "index_users_on_payment_address_and_user_risk_state"
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token"
    t.index ["support_email"], name: "index_users_on_support_email"
    t.index ["tos_violation_reason"], name: "index_users_on_tos_violation_reason"
    t.index ["twitter_oauth_token"], name: "index_users_on_twitter_oauth_token"
    t.index ["twitter_user_id"], name: "index_users_on_twitter_user_id", length: 191
    t.index ["unconfirmed_email"], name: "index_users_on_unconfirmed_email", length: 191
    t.index ["user_risk_state"], name: "index_users_on_user_risk_state"
    t.index ["username"], name: "index_users_on_username", length: 191
  end

  create_table "utm_link_driven_sales", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "utm_link_id", null: false
    t.bigint "utm_link_visit_id", null: false
    t.bigint "purchase_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["purchase_id"], name: "index_utm_link_driven_sales_on_purchase_id"
    t.index ["utm_link_id"], name: "index_utm_link_driven_sales_on_utm_link_id"
    t.index ["utm_link_visit_id", "purchase_id"], name: "idx_on_utm_link_visit_id_purchase_id_c31951f65f", unique: true
    t.index ["utm_link_visit_id"], name: "index_utm_link_driven_sales_on_utm_link_visit_id"
  end

  create_table "utm_link_visits", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "utm_link_id", null: false
    t.bigint "user_id"
    t.string "referrer"
    t.string "ip_address", null: false
    t.string "user_agent"
    t.string "browser_guid", null: false
    t.string "country_code"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["browser_guid"], name: "index_utm_link_visits_on_browser_guid"
    t.index ["created_at"], name: "index_utm_link_visits_on_created_at"
    t.index ["user_id"], name: "index_utm_link_visits_on_user_id"
    t.index ["utm_link_id"], name: "index_utm_link_visits_on_utm_link_id"
  end

  create_table "utm_links", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "seller_id", null: false
    t.string "title", null: false
    t.string "target_resource_type", null: false
    t.bigint "target_resource_id"
    t.string "permalink", null: false
    t.string "utm_campaign", limit: 200, null: false
    t.string "utm_medium", limit: 200, null: false
    t.string "utm_source", limit: 200, null: false
    t.string "utm_term", limit: 200
    t.string "utm_content", limit: 200
    t.datetime "first_click_at"
    t.datetime "last_click_at"
    t.integer "total_clicks", default: 0, null: false
    t.integer "unique_clicks", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "deleted_at", precision: nil
    t.datetime "disabled_at", precision: nil
    t.string "ip_address"
    t.string "browser_guid"
    t.virtual "alive_marker", type: :boolean, as: "(case when (`deleted_at` is null) then 1 end)"
    t.index ["deleted_at"], name: "index_utm_links_on_deleted_at"
    t.index ["permalink"], name: "index_utm_links_on_permalink", unique: true
    t.index ["seller_id", "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "target_resource_type", "target_resource_id", "alive_marker"], name: "index_utm_links_on_utm_fields_and_target_resource", unique: true, length: { utm_source: 100, utm_medium: 100, utm_campaign: 100, utm_term: 100, utm_content: 100 }
    t.index ["seller_id"], name: "index_utm_links_on_seller_id"
    t.index ["target_resource_type", "target_resource_id"], name: "index_utm_links_on_target_resource_type_and_target_resource_id"
    t.index ["utm_campaign"], name: "index_utm_links_on_utm_campaign"
  end

  create_table "variant_categories", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.integer "link_id"
    t.datetime "deleted_at", precision: nil
    t.string "title"
    t.integer "flags", default: 0, null: false
    t.index ["link_id"], name: "index_variant_categories_on_link_id"
  end

  create_table "versions", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "item_type", limit: 191, null: false
    t.bigint "item_id", null: false
    t.string "event", limit: 191, null: false
    t.string "whodunnit", limit: 191
    t.text "object", size: :long
    t.datetime "created_at"
    t.string "remote_ip", limit: 191
    t.text "request_path"
    t.string "request_uuid", limit: 191
    t.text "object_changes", size: :long
    t.index ["item_type", "item_id"], name: "index_versions_on_item_type_and_item_id"
  end

  create_table "video_files", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.string "url"
    t.string "filetype"
    t.integer "width"
    t.integer "height"
    t.integer "duration"
    t.integer "bitrate"
    t.integer "framerate"
    t.integer "size"
    t.integer "flags", default: 0
    t.datetime "deleted_at"
    t.datetime "deleted_from_cdn_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["record_type", "record_id"], name: "index_video_files_on_record"
    t.index ["user_id"], name: "index_video_files_on_user_id"
  end

  create_table "waitlist_entries", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "follower_id", null: false
    t.bigint "product_id", null: false
    t.datetime "updated_at", null: false
    t.index ["follower_id", "product_id"], name: "index_waitlist_entries_on_follower_id_and_product_id", unique: true
    t.index ["product_id"], name: "index_waitlist_entries_on_product_id"
  end

  create_table "watched_users", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "created_by_id"
    t.bigint "revenue_threshold_cents", null: false
    t.bigint "revenue_cents", default: 0, null: false
    t.bigint "unpaid_balance_cents", default: 0, null: false
    t.datetime "last_synced_at"
    t.text "notes"
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_watched_users_on_created_by_id"
    t.index ["user_id", "deleted_at"], name: "index_watched_users_on_user_id_and_deleted_at"
  end

  create_table "webauthn_credentials", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "webauthn_id", null: false
    t.string "webauthn_id_sha256", limit: 64, null: false
    t.text "public_key", null: false
    t.bigint "sign_count", default: 0, null: false
    t.string "nickname", null: false
    t.datetime "last_used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_webauthn_credentials_on_user_id"
    t.index ["webauthn_id_sha256"], name: "index_webauthn_credentials_on_webauthn_id_sha256", unique: true
  end

  create_table "wishlist_followers", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "wishlist_id", null: false
    t.bigint "follower_user_id", null: false
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["follower_user_id"], name: "index_wishlist_followers_on_follower_user_id"
    t.index ["wishlist_id"], name: "index_wishlist_followers_on_wishlist_id"
  end

  create_table "wishlist_products", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "wishlist_id", null: false
    t.bigint "product_id", null: false
    t.bigint "variant_id"
    t.string "recurrence"
    t.integer "quantity", null: false
    t.boolean "rent", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "deleted_at"
    t.index ["product_id"], name: "index_wishlist_products_on_product_id"
    t.index ["variant_id"], name: "index_wishlist_products_on_variant_id"
    t.index ["wishlist_id"], name: "index_wishlist_products_on_wishlist_id"
  end

  create_table "wishlists", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "name", null: false
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "followers_last_contacted_at"
    t.text "description"
    t.integer "flags", default: 0, null: false
    t.boolean "recommendable", default: false, null: false
    t.integer "follower_count", default: 0, null: false
    t.integer "recent_follower_count", default: 0, null: false
    t.index ["recommendable", "recent_follower_count"], name: "index_wishlists_on_recommendable_and_recent_follower_count"
    t.index ["user_id"], name: "index_wishlists_on_user_id"
  end

  create_table "workflow_installment_schedule_intents", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "token", null: false
    t.integer "installment_id", null: false
    t.integer "rule_version", null: false
    t.integer "old_delayed_delivery_time"
    t.datetime "cutoff_reference_time", null: false
    t.datetime "expected_published_at"
    t.string "dispatch_token"
    t.datetime "dispatch_expires_at"
    t.string "fanout_token"
    t.datetime "fanout_expires_at"
    t.datetime "processed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["installment_id"], name: "index_workflow_installment_schedule_intents_on_installment_id"
    t.index ["processed_at", "dispatch_expires_at", "fanout_expires_at"], name: "index_workflow_intent_on_pending_dispatch"
    t.index ["token"], name: "index_workflow_installment_schedule_intents_on_token", unique: true
  end

  create_table "workflows", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.string "name", limit: 1024
    t.integer "seller_id"
    t.integer "link_id"
    t.string "workflow_type"
    t.datetime "published_at", precision: nil
    t.datetime "deleted_at", precision: nil
    t.datetime "created_at", precision: nil
    t.datetime "updated_at", precision: nil
    t.integer "base_variant_id"
    t.text "json_data"
    t.datetime "first_published_at", precision: nil
    t.bigint "flags", default: 0, null: false
    t.index ["base_variant_id"], name: "index_workflows_on_base_variant_id"
    t.index ["link_id"], name: "index_workflows_on_link_id"
    t.index ["seller_id"], name: "index_workflows_on_seller_id"
    t.index ["workflow_type", "published_at"], name: "index_workflows_on_workflow_type_and_published_at"
  end

  create_table "yearly_stats", charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.json "analytics_data", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_yearly_stats_on_user_id", unique: true
  end

  create_table "zip_tax_rates", id: :integer, charset: "utf8mb4", collation: "utf8mb4_unicode_ci", force: :cascade do |t|
    t.decimal "combined_rate", precision: 8, scale: 7
    t.decimal "county_rate", precision: 8, scale: 7
    t.decimal "city_rate", precision: 8, scale: 7
    t.string "state"
    t.decimal "state_rate", precision: 8, scale: 7
    t.string "tax_region_code"
    t.string "tax_region_name"
    t.string "zip_code"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.decimal "special_rate", precision: 8, scale: 7
    t.integer "flags", default: 0, null: false
    t.string "country", null: false
    t.integer "user_id"
    t.datetime "deleted_at", precision: nil
    t.text "json_data"
    t.index ["country", "deleted_at", "state"], name: "index_zip_tax_rates_on_country_and_deleted_at_and_state"
    t.index ["user_id"], name: "index_zip_tax_rates_on_user_id"
    t.index ["zip_code"], name: "index_zip_tax_rates_on_zip_code"
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
end
