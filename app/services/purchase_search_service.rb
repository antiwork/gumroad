# frozen_string_literal: true

class PurchaseSearchService
  # Mirrors the email analyzers' edge_ngram max_gram in Purchase::Searchable: a longer search token
  # matches no indexed term. Raising it there affects only newly created indexes, so a real raise
  # needs its own reindex migration rather than an edit to this constant.
  EMAIL_AUTOCOMPLETE_MAX_GRAM = 20

  DEFAULT_OPTIONS = {
    # There must not be any active filters by default: calling .search without any options should return all purchases.
    # Values - They can be an ActiveRecord object, an id, or an Array of both
    seller: nil,
    purchaser: nil,
    revenue_sharing_user: nil,
    id: nil,
    product: nil,
    exclude_product: nil,
    exclude_purchasers_of_product: nil,
    variant: nil,
    exclude_variant: nil,
    exclude_purchasers_of_variant: nil,
    exclude_purchase: nil,
    any_products_or_variants: nil,
    affiliate_user: nil,
    taxonomy: nil,
    # Booleans
    exclude_non_original_subscription_purchases: false,
    exclude_deactivated_subscriptions: false,
    exclude_cancelled_or_pending_cancellation_subscriptions: false,
    exclude_refunded: false,
    exclude_refunded_except_subscriptions: false,
    exclude_unreversed_chargedback: false,
    exclude_cant_contact: false,
    exclude_giftees: false,
    exclude_gifters: false,
    exclude_non_successful_preorder_authorizations: false,
    exclude_bundle_product_purchases: false,
    exclude_commission_completion_purchases: false,
    exclude_deleted_by_buyer: false,
    exclude_additional_contributions: false,
    exclude_access_revoked: false,
    for_library: false,
    # Ranges
    price_greater_than: nil, # Integer, compared to price_cents
    price_less_than: nil, # Integer, compared to price_cents
    license_uses_greater_than_or_equal_to: nil, # Integer, compared to license_uses
    subscription_ids: nil, # Array of subscription ids; an empty array matches nothing
    created_after: nil, # Time or valid datetime string
    created_on_or_after: nil, # Time or valid datetime string
    created_before: nil, # Time or valid datetime string
    created_on_or_before: nil, # Time or valid datetime string
    # Others
    country: nil,
    email: nil,
    state: nil,
    archived: nil, # Boolean
    recommended: nil, # Boolean
    # Fulltext search
    seller_query: nil, # String
    buyer_query: nil, # String
    # Native ES params
    # Most useful defaults to have when using this service in console
    from: 0,
    size: 5,
    sort: nil, # usually: [ { created_at: :desc }, { id: :desc } ],
    _source: false,
    aggs: {},
    track_total_hits: nil,
  }

  attr_accessor :body

  # A purchase credits a collaborator (`affiliate_credit_*`) and, on a collab purchase that also
  # credits a direct affiliate, that affiliate (`direct_affiliate_credit_*`).
  # A filter that matches either credit's user matches both on such a purchase, so money read out of
  # the result has to be scoped to the credit whose affiliate user was asked for.
  AFFILIATE_CREDIT_PREFIXES = %w[affiliate_credit direct_affiliate_credit].freeze

  AFFILIATE_CREDIT_MEASURES = %w[
    amount_cents
    fee_cents
    amount_partially_refunded_cents
    fee_partially_refunded_cents
  ].freeze

  # One aggregation per credit and measure, counting only the credits whose affiliate user is
  # `user_id`. Read them with `own_affiliate_credit_cents`.
  def self.affiliate_credit_aggs_for_user(user_id)
    AFFILIATE_CREDIT_PREFIXES.flat_map do |prefix|
      AFFILIATE_CREDIT_MEASURES.map do |measure|
        [:"#{prefix}_#{measure}_own", {
          filter: { term: { "#{prefix}_affiliate_user_id" => user_id } },
          aggs: { total: { sum: { field: "#{prefix}_#{measure}" } } },
        }]
      end
    end.to_h
  end

  # One measure summed over the credits `affiliate_credit_aggs_for_user` scoped to a user: a purchase
  # pays that user through one of them, never both.
  def self.own_affiliate_credit_cents(aggregations, measure)
    AFFILIATE_CREDIT_PREFIXES.sum do |prefix|
      aggregations.public_send(:"#{prefix}_#{measure}_own").total.value.to_i
    end
  end

  def initialize(options = {})
    @options = DEFAULT_OPTIONS.merge(options)
    # A term can arrive as an array or nested query (`?query[]=x`, `?query[a]=x`), which has no
    # term to match on; only a scalar is one.
    seller_query = @options[:seller_query]
    @options[:seller_query] = seller_query.is_a?(String) ? seller_query : nil
    apply_for_library
    build_body
  end

  def process
    response = Purchase.search(@body)
    return response if @options[:seller_query].blank? || seller_query_matched?(response)

    tokens = long_query_tokens
    return response if tokens.empty? || @fulltext_clause_index.nil?

    Purchase.search(fallback_body(tokens))
  end

  def query = @body[:query]

  def self.search(options = {})
    new(options).process
  end

  private
    def apply_for_library
      return unless @options[:for_library]
      @options.merge!(
        state: Purchase::ALL_SUCCESS_STATES,
        exclude_additional_contributions: true,
        exclude_non_original_subscription_purchases: true,
        exclude_deactivated_subscriptions: true,
        exclude_gifters: true,
        exclude_refunded_except_subscriptions: true,
        exclude_unreversed_chargedback: true,
        exclude_bundle_product_purchases: true,
        exclude_commission_completion_purchases: true,
        exclude_access_revoked: true,
        exclude_deleted_by_buyer: true,
      )
    end

    def build_body
      @body = { query: { bool: Hash.new { |hash, key| hash[key] = [] } } }
      ### Filters
      # Objects and ids
      build_body_seller
      build_body_purchaser
      build_body_id
      build_body_product
      build_body_buyer_search
      build_body_exclude_product
      build_body_exclude_purchasers_of_product
      build_body_variant
      build_body_exclude_variant
      build_body_exclude_purchasers_of_variant
      build_body_exclude_purchase
      build_body_any_products_or_variants
      build_body_affiliate_user
      build_body_revenue_sharing_user
      build_body_taxonomy
      # Booleans
      build_body_exclude_refunded
      build_body_exclude_refunded_except_subscriptions
      build_body_exclude_unreversed_chargedback
      build_body_exclude_non_original_subscription_purchases
      build_body_exclude_not_charged_non_free_trial_purchases
      build_body_exclude_deactivated_subscriptions
      build_body_exclude_cancelled_or_pending_cancellation_subscriptions
      build_body_exclude_cant_contact
      build_body_exclude_giftees
      build_body_exclude_gifters
      build_body_exclude_non_successful_preorder_authorizations
      build_body_exclude_bundle_product_purchases
      build_body_exclude_commission_completion_purchases
      build_body_exclude_deleted_by_buyer
      build_body_exclude_additional_contributions
      build_body_exclude_access_revoked
      # Ranges
      build_body_price_greater_than
      build_body_price_less_than
      build_body_license_uses_greater_than_or_equal_to
      build_body_subscription_ids
      build_body_created_after
      build_body_created_on_or_after
      build_body_created_before
      build_body_created_on_or_before
      # Others
      build_body_country
      build_body_email
      build_body_state
      build_body_archived
      build_body_recommended
      ### Fulltext search
      build_body_fulltext_search
      build_body_native_params
    end

    def build_body_seller
      return if @options[:seller].blank?
      ids = Array.wrap(@options[:seller]).map do |seller|
        seller.is_a?(User) ? seller.id : seller
      end
      @body[:query][:bool][:filter] << { terms: { "seller_id" => ids } }
    end

    def build_body_purchaser
      return if @options[:purchaser].blank?
      ids = Array.wrap(@options[:purchaser]).map do |purchaser|
        purchaser.is_a?(User) ? purchaser.id : purchaser
      end
      @body[:query][:bool][:filter] << { terms: { "purchaser_id" => ids } }
    end

    def build_body_id
      return if @options[:id].blank?
      @body[:query][:bool][:filter] << { terms: { "id" => Array.wrap(@options[:id]) } }
    end

    def build_body_product
      return if @options[:product].blank?
      ids = Array.wrap(@options[:product]).map do |product|
        product.is_a?(Link) ? product.id : product
      end
      @body[:query][:bool][:filter] << { terms: { "product_id" => ids } }
    end

    def build_body_exclude_product
      Array.wrap(@options[:exclude_product]).each do |product|
        product_id = product.is_a?(Link) ? product.id : product
        @body[:query][:bool][:must_not] << { term: { "product_id" => product_id } }
      end
    end

    def build_body_exclude_purchasers_of_product
      Array.wrap(@options[:exclude_purchasers_of_product]).each do |product|
        product_id = product.is_a?(Link) ? product.id : product
        @body[:query][:bool][:must_not] << {
          term: { "product_ids_from_same_seller_purchased_by_purchaser" => product_id }
        }
      end
    end

    def build_body_variant
      return if @options[:variant].blank?
      variant_ids = Array.wrap(@options[:variant]).map do |variant|
        variant.is_a?(BaseVariant) ? variant.id : variant
      end
      @body[:query][:bool][:filter] << { terms: { "variant_ids" => variant_ids } }
    end

    def build_body_exclude_variant
      Array.wrap(@options[:exclude_variant]).each do |variant|
        variant_id = variant.is_a?(BaseVariant) ? variant.id : variant
        @body[:query][:bool][:must_not] << { term: { "variant_ids" => variant_id } }
      end
    end

    def build_body_exclude_purchasers_of_variant
      Array.wrap(@options[:exclude_purchasers_of_variant]).each do |variant|
        variant_id = variant.is_a?(BaseVariant) ? variant.id : variant
        @body[:query][:bool][:must_not] << {
          term: { "variant_ids_from_same_seller_purchased_by_purchaser" => variant_id }
        }
      end
    end

    def build_body_exclude_purchase
      Array.wrap(@options[:exclude_purchase]).each do |purchase|
        purchase_id = purchase.is_a?(Purchase) ? purchase.id : purchase
        @body[:query][:bool][:must_not] << { term: { "id" => purchase_id } }
      end
    end

    def build_body_any_products_or_variants
      return if @options[:any_products_or_variants].blank?
      should = []
      if @options[:any_products_or_variants][:products].present?
        product_ids = Array.wrap(@options[:any_products_or_variants][:products]).map do |product|
          product.is_a?(Link) ? product.id : product
        end
        should << { terms: { "product_id" => product_ids } }
      end
      if @options[:any_products_or_variants][:variants].present?
        variant_ids = Array.wrap(@options[:any_products_or_variants][:variants]).map do |variant|
          variant.is_a?(BaseVariant) ? variant.id : variant
        end
        should << { terms: { "variant_ids" => variant_ids } }
      end
      return if should.empty?
      @body[:query][:bool][:filter] << { bool: { minimum_should_match: 1, should: } }
    end

    def build_body_affiliate_user
      return if @options[:affiliate_user].blank?
      ids = Array.wrap(@options[:affiliate_user]).map do |affiliate_user|
        affiliate_user.is_a?(User) ? affiliate_user.id : affiliate_user
      end
      # Either credit can make this user an affiliate of the purchase: on a collab purchase a direct
      # affiliate is credited beside the collaborator. Reading money out of the result needs
      # `affiliate_credit_aggs_for_user`, which scopes each credit.
      @body[:query][:bool][:filter] << {
        bool: {
          minimum_should_match: 1,
          should: [
            { terms: { "affiliate_credit_affiliate_user_id" => ids } },
            { terms: { "direct_affiliate_credit_affiliate_user_id" => ids } },
          ],
        }
      }
    end

    def build_body_revenue_sharing_user
      return if @options[:revenue_sharing_user].blank?
      ids = Array.wrap(@options[:revenue_sharing_user]).map do |user|
        user.is_a?(User) ? user.id : user
      end
      should = [
        { terms: { "affiliate_credit_affiliate_user_id" => ids } },
        { terms: { "direct_affiliate_credit_affiliate_user_id" => ids } },
        { terms: { "seller_id" => ids } },
      ]
      @body[:query][:bool][:filter] << { bool: { minimum_should_match: 1, should: } }
    end

    def build_body_taxonomy
      return if @options[:taxonomy].blank?
      ids = Array.wrap(@options[:taxonomy]).map do |taxonomy|
        taxonomy.is_a?(Taxonomy) ? taxonomy.id : taxonomy
      end
      @body[:query][:bool][:filter] << { terms: { "taxonomy_id" => ids } }
    end

    def build_body_exclude_refunded
      return unless @options[:exclude_refunded]
      @body[:query][:bool][:filter] << { term: { "stripe_refunded" => false } }
    end

    def build_body_exclude_refunded_except_subscriptions
      return unless @options[:exclude_refunded_except_subscriptions]
      @body[:query][:bool][:filter] << { term: { "not_refunded_except_subscriptions" => true } }
    end

    def build_body_exclude_unreversed_chargedback
      return unless @options[:exclude_unreversed_chargedback]
      @body[:query][:bool][:filter] << { term: { "not_chargedback_or_chargedback_reversed" => true } }
    end

    def build_body_exclude_non_original_subscription_purchases
      return unless @options[:exclude_non_original_subscription_purchases]
      @body[:query][:bool][:filter] << { term: { "not_subscription_or_original_subscription_purchase" => true } }
    end

    def build_body_exclude_not_charged_non_free_trial_purchases
      return unless @options[:exclude_not_charged_non_free_trial_purchases]
      @body[:query][:bool][:must_not] << {
        bool: {
          must: [
            { term: { "purchase_state" => "not_charged" } },
            bool: { must_not: [{ term: { "selected_flags" => "is_free_trial_purchase" } }] }
          ]
        }
      }
    end

    def build_body_exclude_deactivated_subscriptions
      return unless @options[:exclude_deactivated_subscriptions]
      @body[:query][:bool][:must_not] << { exists: { field: "subscription_deactivated_at" } }
    end

    def build_body_exclude_cancelled_or_pending_cancellation_subscriptions
      return unless @options[:exclude_cancelled_or_pending_cancellation_subscriptions]
      @body[:query][:bool][:must_not] << { exists: { field: "subscription_cancelled_at" } }
    end

    def build_body_exclude_cant_contact
      return unless @options[:exclude_cant_contact]
      @body[:query][:bool][:filter] << { term: { "can_contact" => true } }
    end

    def build_body_exclude_giftees
      return unless @options[:exclude_giftees]
      @body[:query][:bool][:must_not] << { term: { "selected_flags" => "is_gift_receiver_purchase" } }
    end

    def build_body_exclude_gifters
      return unless @options[:exclude_gifters]
      @body[:query][:bool][:must_not] << { term: { "selected_flags" => "is_gift_sender_purchase" } }
    end

    def build_body_exclude_non_successful_preorder_authorizations
      return unless @options[:exclude_non_successful_preorder_authorizations]
      @body[:query][:bool][:filter] << { term: { "successful_authorization_or_without_preorder" => true } }
    end

    def build_body_exclude_bundle_product_purchases
      return unless @options[:exclude_bundle_product_purchases]
      @body[:query][:bool][:must_not] << { term: { "selected_flags" => "is_bundle_product_purchase" } }
    end

    def build_body_exclude_commission_completion_purchases
      return unless @options[:exclude_commission_completion_purchases]
      @body[:query][:bool][:must_not] << { term: { "selected_flags" => "is_commission_completion_purchase" } }
    end

    def build_body_exclude_deleted_by_buyer
      return unless @options[:exclude_deleted_by_buyer]
      @body[:query][:bool][:must_not] << { term: { "selected_flags" => "is_deleted_by_buyer" } }
    end

    def build_body_exclude_additional_contributions
      return unless @options[:exclude_additional_contributions]
      @body[:query][:bool][:must_not] << { term: { "selected_flags" => "is_additional_contribution" } }
    end

    def build_body_exclude_access_revoked
      return unless @options[:exclude_access_revoked]
      @body[:query][:bool][:must_not] << { term: { "selected_flags" => "is_access_revoked" } }
    end

    def build_body_price_greater_than
      return unless @options[:price_greater_than]
      @body[:query][:bool][:must] << { range: { "price_cents" => { gt: @options[:price_greater_than] } } }
    end

    def build_body_price_less_than
      return unless @options[:price_less_than]
      @body[:query][:bool][:must] << { range: { "price_cents" => { lt: @options[:price_less_than] } } }
    end

    def build_body_license_uses_greater_than_or_equal_to
      return if @options[:license_uses_greater_than_or_equal_to].nil?
      @body[:query][:bool][:must] << { range: { "license_uses" => { gte: @options[:license_uses_greater_than_or_equal_to] } } }
    end

    def build_body_subscription_ids
      return if @options[:subscription_ids].nil?
      @body[:query][:bool][:filter] << { terms: { "subscription_id" => @options[:subscription_ids] } }
    end

    def build_body_created_after
      return unless @options[:created_after]
      @body[:query][:bool][:must] << { range: { "created_at" => { gt: @options[:created_after].iso8601 } } }
    end

    def build_body_created_on_or_after
      return unless @options[:created_on_or_after]
      @body[:query][:bool][:must] << { range: { "created_at" => { gte: @options[:created_on_or_after].iso8601 } } }
    end

    def build_body_created_before
      return unless @options[:created_before]
      @body[:query][:bool][:must] << { range: { "created_at" => { lt: @options[:created_before].iso8601 } } }
    end

    def build_body_created_on_or_before
      return unless @options[:created_on_or_before]
      @body[:query][:bool][:must] << { range: { "created_at" => { lte: @options[:created_on_or_before].iso8601 } } }
    end

    def build_body_country
      return unless @options[:country]
      @body[:query][:bool][:filter] << {
        terms: {
          "country_or_ip_country" => Array.wrap(@options[:country])
        }
      }
    end

    def build_body_email
      return unless @options[:email]
      @body[:query][:bool][:filter] << { term: { "email.raw" => @options[:email].downcase } }
    end

    def build_body_state
      return unless @options[:state]
      @body[:query][:bool][:filter] << {
        terms: {
          "purchase_state" => Array.wrap(@options[:state])
        }
      }
    end

    def build_body_archived
      return if @options[:archived].nil?
      must = @options[:archived] ? :must : :must_not
      @body[:query][:bool][must] << { term: { "selected_flags" => "is_archived" } }
    end

    def build_body_recommended
      return if @options[:recommended].nil?
      must = @options[:recommended] ? :must : :must_not
      @body[:query][:bool][must] << { term: { "selected_flags" => "was_product_recommended" } }
    end

    def build_body_fulltext_search
      return if @options[:seller_query].blank?
      query_string = @options[:seller_query].strip.downcase

      shoulds = []
      all_words_query = query_string.match(/\A"(.*)"\z/).try(:[], 1)
      if all_words_query
        shoulds << {
          multi_match: {
            query: all_words_query,
            fields: ["full_name"],
            operator: "and",
          }
        }
      else
        shoulds << {
          multi_match: {
            query: query_string,
            fields: ["email", "email_domain", "full_name", "subscription_current_email", "subscription_current_email_domain"]
          }
        }
        if query_string.include?("@")
          shoulds << { term: { "email.raw" => query_string } }
          shoulds << { term: { "subscription_current_email.raw" => query_string } }
          shoulds << { term: { "paypal_email.raw" => query_string } }
        end
        if query_string.match?(/\A[a-f0-9]{8}-[a-f0-9]{8}-[a-f0-9]{8}-[a-f0-9]{8}\z/)
          shoulds << { term: { "license_serial" => query_string.upcase } }
        end
      end

      @fulltext_clause_index = @body[:query][:bool][:must].length
      @body[:query][:bool][:must] << {
        bool: {
          minimum_should_match: 1,
          should: shoulds,
        }
      }
    end

    # A token past the gram window matches no indexed term, so "buyer@domain" found nobody even
    # though the full address did.
    def long_query_tokens
      @options[:seller_query].to_s.strip.downcase.split.select { |token| token.length > EMAIL_AUTOCOMPLETE_MAX_GRAM }
    end

    # A nil total means the caller passed track_total_hits: false, so the response cannot say
    # whether the query matched. The fallback below widens a result set that reached nothing,
    # and widening one that cannot be read is worse than leaving the caller's results alone.
    def seller_query_matched?(response)
      total = response.results.total
      total.nil? || total.positive?
    end

    # Added only after the query above matched nothing, so a raw prefix cannot put an address that
    # merely starts with the typed text next to the exact buyer it extends ("…@victoria.com" would
    # otherwise also return "…@victoria.com.au").
    def fallback_body(tokens)
      body = @body.deep_dup
      shoulds = body[:query][:bool][:must][@fulltext_clause_index][:bool][:should]
      tokens.each do |token|
        shoulds << { prefix: { "email.raw" => token } }
        shoulds << { prefix: { "subscription_current_email.raw" => token } }
        shoulds << { prefix: { "paypal_email.raw" => token } }
      end
      body
    end

    def build_body_buyer_search
      return if @options[:buyer_query].blank?
      query_string = @options[:buyer_query].strip.downcase

      body[:query][:bool][:must] << {
        multi_match: {
          query: query_string,
          fields: ["product_name", "product_description", "seller_name"]
        }
      }
    end

    def build_body_native_params
      [
        :from,
        :size,
        :sort,
        :_source,
        :aggs,
        :track_total_hits,
      ].each do |option_name|
        next if @options[option_name].nil?
        @body[option_name] = @options[option_name]
      end
    end
end
