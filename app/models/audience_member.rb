# frozen_string_literal: true

class AudienceMember < ApplicationRecord
  include AudienceMember::Searchable

  VALID_FILTER_TYPES = %w[customer follower affiliate].freeze
  FILTER_PARAM_KEYS = %i[
    type
    bought_product_ids bought_variant_ids
    not_bought_product_ids not_bought_variant_ids
    paid_more_than_cents paid_less_than_cents
    created_after created_before
    not_purchased_since
    bought_from
    active_customers_only minimum_license_uses
    affiliate_product_ids
    waitlisted_product_ids
    exclude_emails include_emails
  ].freeze

  # The two price bounds are mapped as `long` in Elasticsearch, so a non-numeric value
  # makes the whole range query fail with a 400 (and MySQL silently coerces it to 0, so the
  # two engines disagree). Only an integer bound is kept; anything else drops the filter.
  INTEGER_FILTER_KEYS = %i[paid_more_than_cents paid_less_than_cents].freeze

  belongs_to :seller, class_name: "User"
  after_initialize :assign_default_details_value
  before_validation :compact_details
  before_validation :normalize_email, if: :email?
  validates :email, email_format: true, presence: true
  validate :details_json_has_valid_format
  before_save :assign_derived_columns

  def self.normalize_filter_params(params)
    params = params.slice(*FILTER_PARAM_KEYS)
    INTEGER_FILTER_KEYS.each do |key|
      next unless params.key?(key)
      integer = Integer(params[key].to_s, 10, exception: false)
      integer.nil? ? params.delete(key) : params[key] = integer
    end
    if params.key?(:active_customers_only)
      params[:active_customers_only] = ActiveModel::Type::Boolean.new.cast(params[:active_customers_only])
    end
    params = params.compact_blank
    if params[:type] && !params[:type].in?(VALID_FILTER_TYPES)
      raise ArgumentError, "Invalid type: #{params[:type]}. Must be one of: #{VALID_FILTER_TYPES.join(', ')}"
    end
    params
  end

  # Filters a seller's audience by the given params (see FILTER_PARAM_KEYS).
  #
  # ids: optionally restricts the filter to a known set of audience_members ids. Every
  # subquery the filter builds becomes primary-key-bound, so re-checking a previously
  # resolved member list against the CURRENT filter criteria is cheap even when running
  # the unrestricted filter over the whole audience would be slow. Used by blast retries
  # to revalidate their snapshotted recipient lists.
  #
  # as_of: the audience as it stood then. The row and the purchase, follow or affiliation that
  # qualifies the member must predate it; `refresh!` adds later purchases to an existing row
  # without touching `created_at`, so the row bound alone is not enough.
  #
  # purchase_ids: limits qualifying purchases before selecting the highest matching id,
  # so a stale projection can be rechecked against live purchase eligibility.
  def self.filter(seller_id:, params: {}, with_ids: false, ids: nil, as_of: nil, purchase_ids: nil)
    params = normalize_filter_params(params)
    base_scope = where(seller_id:)
    base_scope = base_scope.where(id: ids) if ids
    base_scope = base_scope.where(created_at: ..as_of) if as_of
    # Removing members never adds one, so an exclusion can live on the base scope: every
    # subquery built below inherits it and the engines cannot disagree about who is out.
    base_scope = base_scope.where.not(email: params[:exclude_emails]) if params[:exclude_emails].present?
    base_scope = base_scope.where(email: params[:include_emails]) if params[:include_emails].present?

    if params[:type]
      types_sql = base_scope.where(params[:type] => true).to_sql
    end

    if params[:bought_product_ids]
      products_relation = base_scope
      json_contains = "JSON_CONTAINS(details->'$.purchases[*].product_id', ?)"
      products_where_sql = ([json_contains] * params[:bought_product_ids].size).join(" OR ")
      products_relation = products_relation.where(products_where_sql, *params[:bought_product_ids])
      products_sql = products_relation.to_sql
    end

    if params[:bought_variant_ids]
      variants_relation = base_scope
      json_contains = "JSON_CONTAINS(details->'$.purchases[*].variant_ids[*]', ?)"
      variants_where_sql = ([json_contains] * params[:bought_variant_ids].size).join(" OR ")
      variants_relation = variants_relation.where(variants_where_sql, *params[:bought_variant_ids])
      variants_sql = variants_relation.to_sql
    end

    bought_products_union_variants_sql = [products_sql, variants_sql].compact.join(" UNION ").presence

    if params[:not_bought_product_ids]
      products_relation = base_scope
      json_contains = "JSON_CONTAINS(details->'$.purchases[*].product_id', ?)"
      products_where_sql = (["(#{json_contains} IS NULL OR #{json_contains} = 0)"] * params[:not_bought_product_ids].size).join(" AND ")
      products_relation = products_relation.where(products_where_sql, *(params[:not_bought_product_ids].zip(params[:not_bought_product_ids]).flatten))
      not_bought_products_sql = products_relation.to_sql
    end

    if params[:not_bought_variant_ids]
      variants_relation = base_scope
      json_contains = "JSON_CONTAINS(details->'$.purchases[*].variant_ids[*]', ?)"
      variants_where_sql = (["(#{json_contains} IS NULL OR #{json_contains} = 0)"] * params[:not_bought_variant_ids].size).join(" AND ")
      variants_relation = variants_relation.where(variants_where_sql, *(params[:not_bought_variant_ids].zip(params[:not_bought_variant_ids]).flatten))
      not_bought_variants_sql = variants_relation.to_sql
    end

    if params[:paid_more_than_cents] || params[:paid_less_than_cents]
      prices_relation = base_scope
      prices_relation = prices_relation.where("max_paid_cents > ?", params[:paid_more_than_cents]) if params[:paid_more_than_cents]
      prices_relation = prices_relation.where("min_paid_cents < ?", params[:paid_less_than_cents]) if params[:paid_less_than_cents]
      prices_sql = prices_relation.to_sql
    end

    if params[:created_after] || params[:created_before]
      created_at_relation = base_scope
      min_created_at_column, max_created_at_column = \
        case params[:type]
        when "customer" then [:min_purchase_created_at, :max_purchase_created_at]
        when "follower" then [:follower_created_at, :follower_created_at]
        when "affiliate" then [:min_affiliate_created_at, :max_affiliate_created_at]
        else [:min_created_at, :max_created_at]
        end
      created_at_relation = created_at_relation.where("#{max_created_at_column} > ?", params[:created_after]) if params[:created_after]
      created_at_relation = created_at_relation.where("#{min_created_at_column} < ?", params[:created_before]) if params[:created_before]
      created_at_sql = created_at_relation.to_sql
    end

    # Keeps never-buyers (NULL max_purchase_created_at). Not part of the per-record JSON_TABLE
    # filter: it constrains the member's whole purchase history, not a single purchase row.
    if params[:not_purchased_since]
      not_purchased_since_sql = base_scope
        .where("max_purchase_created_at IS NULL OR max_purchase_created_at < ?", params[:not_purchased_since])
        .to_sql
    end

    if params[:bought_from]
      country_relation = base_scope.where("JSON_CONTAINS(details->'$.purchases[*].country', ?)", %("#{params[:bought_from]}"))
      country_sql = country_relation.to_sql
    end

    if params[:affiliate_product_ids]
      affiliates_relation = base_scope
      json_contains = "JSON_CONTAINS(details->'$.affiliates[*].product_id', ?)"
      affiliates_where_sql = ([json_contains] * params[:affiliate_product_ids].size).join(" OR ")
      affiliates_relation = affiliates_relation.where(affiliates_where_sql, *params[:affiliate_product_ids])
      affiliates_sql = affiliates_relation.to_sql
    end

    # Reads live `waitlist_entries` rows, which the details JSON does not carry.
    if params[:waitlisted_product_ids]
      waitlisted = Follower.active.joins(:waitlist_entries)
        .where("followers.followed_id = audience_members.seller_id AND followers.email = audience_members.email")
        .where(waitlist_entries: { product_id: params[:waitlisted_product_ids] })
      waitlisted = waitlisted.where(confirmed_at: ..as_of, waitlist_entries: { created_at: ..as_of }) if as_of
      waitlisted_sql = base_scope.where(waitlisted.arel.exists).to_sql
    end

    purchase_detail_filter_present = params.values_at(
      :paid_more_than_cents,
      :paid_less_than_cents,
      :created_after,
      :created_before,
      :bought_from,
      :active_customers_only,
      :minimum_license_uses,
    ).any?
    filter_purchases_when = (
      (params[:bought_product_ids] || params[:bought_variant_ids] || params[:affiliate_product_ids]) \
      && purchase_detail_filter_present)
    filter_purchases_when ||= (params[:paid_more_than_cents] && params[:paid_less_than_cents])
    filter_purchases_when ||= (params[:created_after] && params[:created_before])
    filter_purchases_when ||= params[:active_customers_only] || params[:minimum_license_uses]
    if filter_purchases_when || with_ids || as_of || purchase_ids
      json_filter = base_scope
      json_table = <<~SQL.squish
        JSON_TABLE(details, '$' COLUMNS (
          NESTED PATH '$.follower' COLUMNS (
            follower_id INT PATH '$.id',
            follower_created_at DATETIME PATH '$.created_at'
          ),
          NESTED PATH '$.purchases[*]' COLUMNS (
            purchase_id INT PATH '$.id',
            purchase_product_id INT PATH '$.product_id',
            NESTED PATH '$.variant_ids[*]' COLUMNS (purchase_variant_id INT PATH '$'),
            purchase_price_cents INT PATH '$.price_cents',
            purchase_created_at DATETIME PATH '$.created_at',
            purchase_country CHAR(100) PATH '$.country',
            purchase_subscription_cancelled INT PATH '$.subscription_cancelled'
          ),
          NESTED PATH '$.affiliates[*]' COLUMNS (
            affiliate_id INT PATH '$.id',
            affiliate_product_id INT PATH '$.product_id',
            affiliate_created_at DATETIME PATH '$.created_at'
          )
        ))
      SQL
      json_filter = json_filter.joins("INNER JOIN #{json_table} AS jt")
      json_filter = json_filter.where("jt.purchase_id IN (?)", purchase_ids) if purchase_ids
      # MySQL expands sibling JSON_TABLE paths into disjoint rows. A purchase predicate keeps
      # only purchase rows, and an affiliate-product predicate keeps only affiliate rows; asking
      # one `jt` row to satisfy both made affiliate posts with purchase filters resolve nobody.
      # For affiliate posts, keep purchase predicates on `jt` and read affiliate identity from a
      # second expansion (`affiliate_jt`) that is filtered only by affiliate-specific constraints.
      if params[:type] == "affiliate"
        affiliate_json_table = <<~SQL.squish
          JSON_TABLE(details, '$.affiliates[*]' COLUMNS (
            affiliate_id INT PATH '$.id',
            affiliate_product_id INT PATH '$.product_id',
            affiliate_created_at DATETIME PATH '$.created_at'
          ))
        SQL
        json_filter = json_filter.joins("INNER JOIN #{affiliate_json_table} AS affiliate_jt")
        json_filter = json_filter.where("affiliate_jt.affiliate_product_id IN (?)", params[:affiliate_product_ids]) if params[:affiliate_product_ids]
        json_filter = json_filter.where("affiliate_jt.affiliate_created_at > ?", params[:created_after]) if params[:created_after]
        json_filter = json_filter.where("affiliate_jt.affiliate_created_at < ?", params[:created_before]) if params[:created_before]
      end
      json_filter = json_filter.where("jt.purchase_price_cents > ?", params[:paid_more_than_cents]) if params[:paid_more_than_cents]
      json_filter = json_filter.where("jt.purchase_price_cents < ?", params[:paid_less_than_cents]) if params[:paid_less_than_cents]
      if params[:active_customers_only]
        # Scope to actual purchase rows: a follower/affiliate-only JSON_TABLE row has a
        # NULL purchase_subscription_cancelled, and COALESCE(NULL,0)=0 would otherwise let
        # non-customers leak in. This mirrors the ES nested("purchases") path, which can
        # only ever match purchase docs.
        json_filter = json_filter.where("jt.purchase_id IS NOT NULL AND COALESCE(jt.purchase_subscription_cancelled, 0) = 0")
      end
      if params[:minimum_license_uses]
        # Read the use count from the licenses table rather than from a copy kept inside
        # this row's `details` JSON. Keeping a copy meant every license activation had to
        # rewrite the buyer's audience_members row, and because MySQL takes a row lock for
        # that write, concurrent activations for the same buyer queued behind each other
        # and the license-verification endpoint returned 500s once the lock wait timed out.
        # A license belongs to exactly one purchase, so joining is a direct lookup.
        json_filter = json_filter
          .joins("INNER JOIN licenses ON licenses.purchase_id = jt.purchase_id AND licenses.deleted_at IS NULL")
          .where("licenses.uses >= ?", params[:minimum_license_uses].to_i)
      end
      timestamp_columns = if params[:type] == "customer"
        %w[purchase_created_at]
      elsif params[:type] == "follower"
        if params[:bought_product_ids] || params[:bought_variant_ids]
          %w[follower_created_at purchase_created_at]
        else
          %w[follower_created_at]
        end
      elsif params[:type] == "affiliate"
        []
      else
        %w[purchase_created_at follower_created_at affiliate_created_at]
      end
      if params[:created_after] && timestamp_columns.any?
        where_conditions = timestamp_columns.map { "jt.#{_1} > :date" }.join(" OR ")
        json_filter = json_filter.where(where_conditions, date: params[:created_after])
      end
      if params[:created_before] && timestamp_columns.any?
        where_conditions = timestamp_columns.map { "jt.#{_1} < :date" }.join(" OR ")
        json_filter = json_filter.where(where_conditions, date: params[:created_before])
      end
      if as_of
        # Purchase predicates keep only purchase rows, on which the follower and affiliate
        # timestamps are NULL, so bound the purchase row only once `jt` is narrowed to purchases.
        purchase_predicate = params.values_at(
          :bought_product_ids, :bought_variant_ids, :paid_more_than_cents, :paid_less_than_cents,
          :bought_from, :active_customers_only, :minimum_license_uses
        ).any?
        case params[:type]
        when "customer"
          json_filter = json_filter.where("jt.purchase_created_at <= ?", as_of)
        when "follower"
          # The details JSON stores the follow date; eligibility begins at confirmation.
          json_filter = json_filter
            .joins("INNER JOIN followers ON followers.followed_id = audience_members.seller_id AND followers.email = audience_members.email")
            .where("followers.confirmed_at <= ?", as_of)
          json_filter = json_filter.where("jt.purchase_created_at <= ?", as_of) if purchase_predicate
        when "affiliate"
          json_filter = json_filter.where("affiliate_jt.affiliate_created_at <= ?", as_of)
          json_filter = json_filter.where("jt.purchase_created_at <= ?", as_of) if purchase_predicate
        else
          json_filter = json_filter.where("COALESCE(jt.purchase_created_at, jt.follower_created_at, jt.affiliate_created_at) <= ?", as_of)
        end
      end
      if params[:bought_product_ids] && params[:bought_variant_ids]
        json_filter = json_filter.where("jt.purchase_product_id IN (?) OR jt.purchase_variant_id IN (?)", params[:bought_product_ids], params[:bought_variant_ids])
      else
        json_filter = json_filter.where("jt.purchase_product_id IN (?)", params[:bought_product_ids]) if params[:bought_product_ids]
        json_filter = json_filter.where("jt.purchase_variant_id IN (?)", params[:bought_variant_ids]) if params[:bought_variant_ids]
      end
      if params[:affiliate_product_ids] && params[:type] != "affiliate"
        json_filter = json_filter.where("jt.affiliate_product_id IN (?)", params[:affiliate_product_ids])
      end
      # COLLATE makes this binary-exact like the JSON_CONTAINS country subquery above and the
      # Elasticsearch term query in AudienceMember::Searchable; the connection's default
      # case-insensitive collation would otherwise match country spellings the other two reject.
      json_filter = json_filter.where("jt.purchase_country = ? COLLATE utf8mb4_bin", params[:bought_from]) if params[:bought_from]
      # Joining a JSON_TABLE yields a row for each matching element in the JSON array.
      # Our business logic says that if a user has multiple purchases or affiliates matching the filters,
      # we should only return the most recent one. This is why we use max() and group() below, when we need the ids.
      # We name those columns  (e.g. purchase_id) so the root query can access values from this subquery if necessary.
      # When we don't need the ids, we can just do a distinct (much faster) on all the rows found by the root query.
      if with_ids
        json_filter = json_filter.group(:id)
        # MySQL expands SIBLING nested paths ($.follower and $.purchases[*]) into DISJOINT
        # rows: the follower row has NULL purchase columns and every purchase row has a NULL
        # follower_id. So as soon as a purchase predicate is applied (e.g. a "bought these
        # products" filter), the row carrying the follower id is filtered away and
        # jt.follower_id comes back NULL for everyone — which made follower workflows and
        # blasts that also filter on a bought product resolve no recipient and silently send
        # nothing. When the caller is explicitly asking for followers, read the id out of the
        # details JSON instead; a member has at most one follower, so it is the same value the
        # join would have produced whenever the follower row survives. Other filter types keep
        # reading the join, where a NULL follower_id legitimately means "matched as a buyer or
        # affiliate, not as a follower" and decides which recipient the send uses.
        follower_id_select = if params[:type] == "follower"
          "max(CAST(JSON_UNQUOTE(JSON_EXTRACT(audience_members.details, '$.follower.id')) AS UNSIGNED))"
        else
          "jt.follower_id"
        end
        affiliate_id_select = if params[:type] == "affiliate"
          "max(affiliate_jt.affiliate_id)"
        else
          "max(jt.affiliate_id)"
        end
        json_filter = json_filter.select("audience_members.*, max(jt.purchase_id) AS purchase_id, #{follower_id_select} AS follower_id, #{affiliate_id_select} AS affiliate_id")
        json_filter_sql = json_filter.to_sql
      elsif json_filter.where_clause.present?
        json_filter_sql = json_filter.to_sql
      end
    end

    subqueries = [
      types_sql,
      bought_products_union_variants_sql,
      not_bought_products_sql,
      not_bought_variants_sql,
      prices_sql,
      created_at_sql,
      not_purchased_since_sql,
      country_sql,
      affiliates_sql,
      waitlisted_sql,
      json_filter_sql,
    ].compact
    return base_scope if subqueries.empty?


    relation = from("(#{subqueries.first}) AS audience_members")
    subqueries[1..].each.with_index do |subquery_sql, index|
      relation = relation.joins("INNER JOIN (#{subquery_sql}) AS q#{index} ON audience_members.id = q#{index}.id")
    end

    if json_filter_sql
      json_subquery_index = subqueries[1..].index(json_filter_sql)
      # If the json filter is a subquery, we need to extract the id columns from it and add them to the root query.
      if with_ids && json_subquery_index
        relation = relation.select("audience_members.*, q#{json_subquery_index}.purchase_id AS purchase_id, q#{json_subquery_index}.follower_id AS follower_id, q#{json_subquery_index}.affiliate_id AS affiliate_id")
      elsif !with_ids
        # If we didn't get the rows with ids (that subquery includes a `group by`), they may not be unique.
        relation = relation.distinct
      end
    end

    relation
  end

  # Admin method: refreshes all audience members for a seller.
  # Very slow, only use when absolutely necessary.
  def self.refresh_all!(seller:)
    emails = Set.new
    batch_size = 10_000
    # gather all possible emails (the records will be filtered later)
    seller.sales.select(:id, :email).find_each(batch_size:) { emails << _1.email.downcase }
    seller.followers.alive.select(:id, :email).find_each(batch_size:) { emails << _1.email.downcase }
    seller.direct_affiliates.alive.includes(:affiliate_user).select(:id, :affiliate_user_id).find_each(batch_size:) { emails << _1.affiliate_user.email.downcase }
    # remove members that are no longer members
    seller.audience_members.find_each { emails.member?(_1.email) || _1.destroy! }
    # create or update members
    emails.each { seller.audience_members.find_or_initialize_by(email: _1).refresh! }
    # return final count
    seller.audience_members.count
  end

  # Admin method: refreshes the details of a specific audience member, or deletes record if no longer a member.
  def refresh!
    # with_lock (not bare lock!) so the FOR UPDATE holds through the source reads and
    # save. Bare lock! under autocommit is released at the end of the SELECT.
    persisted? ? with_lock { apply_refresh } : apply_refresh
  end

  private
    def apply_refresh
      self.details = {}
      seller.sales.where(email:).find_each do |purchase|
        self.details["purchases"] ||= []
        self.details["purchases"] << purchase.audience_member_details if purchase.should_be_audience_member?
      end

      follower = seller.followers.find_by(email:)
      self.details["follower"] = follower.audience_member_details if follower&.should_be_audience_member?

      seller.direct_affiliates.includes(:affiliate_user).where(users: { email: }).find_each do |affiliate|
        next unless affiliate.should_be_audience_member?
        self.details["affiliates"] ||= []
        affiliate.product_affiliates.each do |product_affiliate|
          self.details["affiliates"] << affiliate.audience_member_details(product_id: product_affiliate.link_id)
        end
      end

      if valid?
        save!
      elsif persisted?
        destroy!
      end
    end

    def assign_default_details_value
      return if persisted?
      self.details ||= {}
    end

    def compact_details
      # GDPR erasure nulls details in SQL, so a persisted row can load with nil.
      self.details = (details || {}).compact_blank
      self.details.slice("purchases", "affiliates").each { _2.each(&:compact_blank!) }
    end

    def details_json_has_valid_format
      schema_file = Rails.root.join("lib", "json_schemas", "audience_member_details.json").to_s
      JSON::Validator.fully_validate(schema_file, details).each { errors.add(:details, _1) }
    end

    def normalize_email
      self.email = email.strip.downcase
    end

    def assign_derived_columns
      self.customer = details["purchases"].present?
      self.follower = details["follower"].present?
      self.affiliate = details["affiliates"].present?
      self.min_paid_cents, self.max_paid_cents = Array.wrap(details["purchases"]).map { _1["price_cents"] }.compact.minmax
      self.min_purchase_created_at, self.max_purchase_created_at = Array.wrap(details["purchases"]).map { _1["created_at"] }.compact.minmax
      self.follower_created_at = details.dig("follower", "created_at")
      self.min_affiliate_created_at, self.max_affiliate_created_at = Array.wrap(details["affiliates"]).map { _1["created_at"] }.compact.minmax
      self.min_created_at, self.max_created_at = [min_purchase_created_at, max_purchase_created_at, follower_created_at, min_affiliate_created_at, max_affiliate_created_at].compact.minmax
    end
end
