# frozen_string_literal: true

module Product::Searchable
  extend ActiveSupport::Concern

  MAX_NUMBER_OF_TAGS = 9
  # Not a hard bound: the 5-tags-per-product limit is editor-only enforcement, so a huge
  # catalogue can still silently truncate here. Discover keeps the small cap - it spans
  # every seller.
  MAX_NUMBER_OF_PROFILE_TAGS = 200
  RECOMMENDED_PRODUCTS_PER_PAGE = 9
  MAX_NUMBER_OF_FILETYPES = 8
  MAX_NUMBER_OF_TAXONOMY_ATTRIBUTE_FILTERS = 100
  # Unlike tags/filetypes, which collapse into one `terms` clause however many values arrive, each
  # distinct attribute prefix here emits its own `must`. Cap the request side or an anonymous
  # Discover URL can name thousands of prefixes and build a bool query per request.
  MAX_TAXONOMY_ATTRIBUTE_FILTER_TOKENS = 20
  MAX_OFFER_CODES_IN_INDEX = 300
  MAX_PRICE_FILTER_CENTS = 10_000_000_000 # $100,000,000 — upper bound for ES long-typed price range filters
  PRICE_FILTER_MAX_LENGTH = 64
  PRICE_FILTER_PATTERN = /\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)\z/

  ATTRIBUTE_TO_SEARCH_FIELDS_MAP = {
    "name" => ["name", "rated_as_adult"],
    "description" => ["description", "rated_as_adult"],
    "price_cents" => ["price_cents", "available_price_cents"],
    "purchase_disabled_at" => ["is_recommendable", "is_alive_on_profile", "is_alive"],
    "deleted_at" => ["is_recommendable", "is_alive_on_profile", "is_alive"],
    "banned_at" => ["is_recommendable", "is_alive_on_profile", "is_alive"],
    "max_purchase_count" => ["is_recommendable"],
    "taxonomy_id" => ["taxonomy_id", "taxonomy_attribute_filters", "is_recommendable"],
    "content_updated_at" => "content_updated_at",
    "archived" => ["is_recommendable", "is_alive_on_profile"],
    "is_in_preorder_state" => "is_preorder",
    "display_product_reviews" => ["display_product_reviews", "is_recommendable"],
    "is_adult" => "rated_as_adult",
    "native_type" => ["is_call", "native_type"],
    # A bundle-to-digital conversion only flips this flags bit, so without it the index keeps
    # is_bundle: true and the product is filtered out of every bundle selector.
    "is_bundle" => "is_bundle",
    "price_currency_type" => "price_currency_type",
    "customizable_price" => "customizable_price",
  }.freeze
  private_constant :ATTRIBUTE_TO_SEARCH_FIELDS_MAP

  SEARCH_FIELDS = Set.new(%w[
    user_id
    is_physical
    tags
    creator_name
    sales_volume
    created_at
    average_rating
    reviews_count
    is_subscription
    is_bundle
    filetypes
    price_cents
    available_price_cents
    updated_at
    creator_external_id
    content_updated_at
    total_fee_cents
    past_year_fee_cents
    staff_picked_at
    offer_codes
    taxonomy_attribute_filters
  ] + ATTRIBUTE_TO_SEARCH_FIELDS_MAP.values.flatten)

  MAX_PARTIAL_SEARCH_RESULTS = 5
  MAX_RESULT_WINDOW = 10_000
  PAGE_LAYOUT_WEIGHT_STEP = 1_000_000
  DEFAULT_SALES_VOLUME_RECENTNESS = 3.months
  HOT_AND_NEW_PRODUCT_RECENTNESS = 90.days
  TOP_CREATORS_SIZE = 6
  MAX_TOP_CREATORS_SIZE = 50

  included do
    include Elasticsearch::Model
    include AfterCommitEverywhere

    index_name "products#{ENV.fetch("ES_INDEX_SUFFIX", "")}"

    # These settings only apply outside production: local dev, CI, branch apps,
    # and staging, which create the index from this block (see
    # DevTools.delete_all_indices_and_reindex_all and the branch-app initializer).
    # In production the app is blocked from recreating indices, so the live
    # `products` index (`products_v3`) is created operationally with 5 shards and
    # 1 replica; this block never touches it. On the single-node clusters the
    # non-production environments use, 1 shard / 0 replicas is correct — a replica
    # has no second node to land on and would just leave the index yellow.
    settings number_of_shards: 1, number_of_replicas: 0, analysis: {
      filter: {
        edge_ngram_filter: {
          type: "edge_ngram",
          min_gram: "2",
          max_gram: "20",
        }
      },
      analyzer: {
        edge_ngram_analyzer: {
          type: "custom",
          tokenizer: "standard",
          filter: ["lowercase", "edge_ngram_filter"]
        }
      }
    } do
      mapping dynamic: :strict do
        # https://www.elastic.co/guide/en/elasticsearch/reference/current/analysis-edgengram-tokenizer.html
        indexes :name,
                type: :text,
                fields: {
                  ngrams: { type: :text,
                            analyzer: "edge_ngram_analyzer",
                            search_analyzer: "standard" }
                }
        indexes :description, type: :text
        # https://www.elastic.co/guide/en/elasticsearch/reference/master/dynamic-field-mapping.html
        # The subfields are defined by default as a dynamic incurred field
        # We are being explicit about its definition here
        indexes :tags, type: :text do
          indexes :keyword, type: :keyword
        end
        indexes :filetypes, type: :text do
          indexes :keyword, type: :keyword
        end
        indexes :user_id, type: :long
        indexes :taxonomy_id, type: :long
        indexes :sales_volume, type: :long
        indexes :created_at, type: :date
        indexes :alive_on_profile, type: :text do # unused
          indexes :keyword, type: :keyword, ignore_above: 256
        end
        indexes :average_rating, type: :float
        indexes :categories, type: :text do # unused
          indexes :keyword, type: :keyword, ignore_above: 256
        end
        indexes :content_updated_at, type: :date
        indexes :creator_external_id, type: :text do
          indexes :keyword, type: :keyword, ignore_above: 256
        end
        indexes :creator_name, type: :text do
          indexes :keyword, type: :keyword, ignore_above: 256
        end
        indexes :display_product_reviews, type: :boolean
        indexes :is_adult, type: :boolean
        indexes :is_physical, type: :boolean
        indexes :is_preorder, type: :boolean
        indexes :is_subscription, type: :boolean
        indexes :is_bundle, type: :boolean
        indexes :is_recommendable, type: :boolean
        indexes :is_alive_on_profile, type: :boolean
        indexes :is_call, type: :boolean
        indexes :is_alive, type: :boolean
        indexes :native_type, type: :keyword
        indexes :customizable_price, type: :boolean
        indexes :price_cents, type: :long
        indexes :available_price_cents, type: :long
        indexes :price_currency_type, type: :keyword
        indexes :recommendable, type: :text do # unused
          indexes :keyword, type: :keyword, ignore_above: 256
        end
        indexes :rated_as_adult, type: :boolean
        indexes :reviews_count, type: :long
        indexes :sales_count, type: :long
        indexes :updated_at, type: :date
        indexes :total_fee_cents, type: :long
        indexes :past_year_fee_cents, type: :long
        indexes :staff_picked_at, type: :date
        indexes :offer_codes, type: :text do
          indexes :code, type: :keyword, ignore_above: 256
        end
        indexes :taxonomy_attribute_filters, type: :keyword
      end

      after_create :enqueue_search_index!
      before_update :update_search_index_for_changed_fields
    end
  end

  class_methods do
    def search_options(params)
      # Locals, not method calls inside the DSL block: `size` there is the DSL's own setter.
      # Cast the flag: raw request params arrive as strings, and "false" is truthy in Ruby while
      # the `term` filter below coerces it to false, so the tag lane would disagree with the hits.
      # The flag alone is not enough to pick the wide lane anyway — it is spoofable on /discover
      # and /products/search; `user_id` is what bounds the vocabulary, via `terms user_id:` below.
      is_alive_on_profile = ActiveModel::Type::Boolean.new.cast(params[:is_alive_on_profile])
      tags_aggregation_size = params[:user_id].present? && is_alive_on_profile ? MAX_NUMBER_OF_PROFILE_TAGS : MAX_NUMBER_OF_TAGS
      min_price_cents = price_filter_cents(params[:min_price], rounding: :ceil) if params[:min_price].present?
      max_price_cents = price_filter_cents(params[:max_price], rounding: :floor) if params[:max_price].present?
      # Integer only: public search endpoints pass request params (strings, arrays) straight through,
      # so only server-side callers can change the size.
      top_creators_size = params[:top_creators_size].is_a?(Integer) ? params[:top_creators_size].clamp(1, MAX_TOP_CREATORS_SIZE) : TOP_CREATORS_SIZE
      search_options = Elasticsearch::DSL::Search.search do
        size params.fetch(:size, RECOMMENDED_PRODUCTS_PER_PAGE).to_i
        from (params[:from].to_i - 1).clamp(0, MAX_RESULT_WINDOW - size)
        _source false
        if params[:track_total_hits]
          track_total_hits params[:track_total_hits]
        end

        query do
          bool do
            if params[:query].present?
              must do
                simple_query_string do
                  query params[:query]
                  fields %i[name creator_name description tags]
                  default_operator :and
                end
              end
            end

            if params[:user_id]
              must do
                terms user_id: Array.wrap(params[:user_id]).map(&:to_i)
              end
            else
              must do
                term is_recommendable: true
              end
              unless params[:include_rated_as_adult]
                must do
                  term rated_as_adult: false
                end
              end
            end

            if !params[:is_alive_on_profile].nil?
              must do
                term is_alive_on_profile: params[:is_alive_on_profile]
              end
            end

            if params[:ids].present?
              must do
                terms "_id" => Array(params[:ids])
              end
            elsif params[:section].is_a? SellerProfileSection
              must do
                terms "_id" => params[:section].shown_products
              end
            end

            if params[:exclude_ids].present?
              must_not do
                terms "_id" => params[:exclude_ids]
              end
            end

            if params[:taxonomy_id]
              taxonomy_ids = if params[:include_taxonomy_descendants]
                Taxonomy.find(params[:taxonomy_id]).self_and_descendants.pluck(:id)
              else
                [params[:taxonomy_id]]
              end

              must do
                terms taxonomy_id: taxonomy_ids
              end
            end

            if params[:tags]
              # A tag name can carry a hyphen, and Discover/profile URLs spell spaces as hyphens, so
              # the two spellings are indistinguishable once normalized. `tags.keyword` keeps the
              # spelling the tag was saved with, so query both — `terms` ORs them.
              tag_terms = Array.wrap(params[:tags]).flat_map { |tag| [tag.to_s, tag.to_s.tr(" ", "-")] }.uniq
              must do
                terms "tags.keyword" => tag_terms
              end
            end

            if params[:filetypes]
              must do
                terms "filetypes.keyword" => Array.wrap(params[:filetypes])
              end
            end

            # Tokens are `<attribute name>:<value>` with no taxonomy identity, so two taxonomies
            # can share a token; requiring taxonomy_id here keeps the filter scoped to the one
            # it was rendered for.
            if params[:taxonomy_attribute_filters] && params[:taxonomy_id]
              Array.wrap(params[:taxonomy_attribute_filters])
                .group_by { |token| token.to_s.split(":", 2).first }
                .each_value do |tokens|
                  must do
                    terms taxonomy_attribute_filters: tokens
                  end
                end
            end

            if min_price_cents || max_price_cents
              filter do
                range :available_price_cents do
                  gte min_price_cents if min_price_cents
                  lte max_price_cents if max_price_cents
                end
              end
            end

            if params[:rating]
              filter do
                range :average_rating do
                  gte params[:rating].to_i if params[:rating].to_i > 0
                end
              end
              must do
                term display_product_reviews: "true"
              end
            end

            if params[:min_reviews_count]
              filter do
                range :reviews_count do
                  gte params[:min_reviews_count].to_i
                end
              end
            end

            if params[:sort] == ProductSortKey::HOT_AND_NEW
              filter do
                range :created_at do
                  gte HOT_AND_NEW_PRODUCT_RECENTNESS.ago
                end
              end
            end

            if params[:staff_picked]
              filter do
                exists field: "staff_picked_at"
              end
            end

            if !params[:is_subscription].nil?
              must do
                term is_subscription: params[:is_subscription]
              end
            end

            if !params[:is_bundle].nil?
              must do
                term is_bundle: params[:is_bundle]
              end
            end

            if params.key?(:is_call)
              must do
                term is_call: params[:is_call]
              end
            end

            if params.key?(:is_alive)
              must do
                term is_alive: params[:is_alive]
              end
            end

            if params[:offer_code].present?
              must do
                term "offer_codes.code" => params[:offer_code]
              end
            end
          end
        end

        sort do
          case params[:sort]
          when ProductSortKey::FEATURED, nil
            by :total_fee_cents, order: "desc"
            by :sales_volume, order: "desc"
          when ProductSortKey::BEST_SELLERS
            by :past_year_fee_cents, order: "desc"
          when ProductSortKey::CURATED
            by :_score, order: "desc"
            by :past_year_fee_cents, order: "desc"
          when ProductSortKey::HOT_AND_NEW
            by :sales_volume, order: "desc"
          when ProductSortKey::NEWEST           then by :created_at,     order: "desc"
          when ProductSortKey::AVAILABLE_PRICE_DESCENDING, ProductSortKey::PRICE_DESCENDING then by :available_price_cents,    order: "desc", mode: "min"
          when ProductSortKey::AVAILABLE_PRICE_ASCENDING, ProductSortKey::PRICE_ASCENDING  then by :available_price_cents,    order: "asc", mode: "min"
          when ProductSortKey::IS_RECOMMENDABLE_DESCENDING then by :is_recommendable,    order: "desc"
          when ProductSortKey::IS_RECOMMENDABLE_ASCENDING  then by :is_recommendable,    order: "asc"
          when ProductSortKey::REVENUE_ASCENDING   then by :sales_volume,    order: "asc"
          when ProductSortKey::REVENUE_DESCENDING  then by :sales_volume,    order: "desc"
          when ProductSortKey::MOST_REVIEWED    then by :reviews_count,  order: "desc"
          when ProductSortKey::HIGHEST_RATED
            by :average_rating, order: "desc"
            by :reviews_count, order: "desc"
          when ProductSortKey::RECENTLY_UPDATED
            by :content_updated_at, order: "desc"
          when ProductSortKey::STAFF_PICKED
            by :staff_picked_at, order: "desc"
          end

          # In the event of a tie, sort by newest. Don't sort purchases, since they're already sorted.
          unless (params[:section] || params[:ids].present?) && params[:sort] == ProductSortKey::PAGE_LAYOUT
            by :created_at, order: "desc"
            # Products created in the same second still tie, and each copy of a shard returns ties in
            # its own order, so the next page could repeat one product and skip another. `_seq_no` is
            # the same on every copy. Sorting by `_id` would load every product id into heap.
            by :_seq_no, order: "desc"
          end
        end

        aggregation "tags.keyword" do
          terms do
            field "tags.keyword"
            size tags_aggregation_size
          end
        end

        if params[:include_top_creators]
          aggregation "top_creators" do
            terms do
              field "user_id"
              size top_creators_size
              order sales_volume_sum: :desc

              aggregation "sales_volume_sum" do
                sum field: "sales_volume"
              end
            end
          end
        end
      end

      search_options = search_options.to_hash
      # Only a Hash is a well-formed ES clause; a bare `?search=foo` from a caller that reads raw
      # query parameters would 400 the whole query. Matches format_search_params!'s own predicate.
      search_options[:query][:bool][:must] << params[:search] if params[:search].is_a?(Hash)

      if (params[:ids].present? || params[:section].is_a?(SellerProfileSection)) && params[:sort] == ProductSortKey::PAGE_LAYOUT
        order_by_page_layout!(search_options, Array(params[:ids] || params[:section].shown_products))
      end

      if params[:curated_product_ids].present? && params[:sort] == ProductSortKey::CURATED
        search_options[:query] = id_ordered_query(search_options[:query], params[:curated_product_ids])
      end

      search_options
    end

    # Id ordering used to be one `should` term per id. Elasticsearch caps a bool query at
    # `indices.query.bool.max_clause_count` clauses (20000 in production), so a profile section
    # with more shown products than that answered 400 `too_many_clauses` on every page layout
    # render. `function_score` filters are not counted against that cap; summing weights keeps
    # the ids in the requested order by score. A doc matching no filter gets the default weight 1,
    # so the weights start at 2 (n - i + 1): a hits' base score plus its weight is always above
    # any doc the id filters did not match, and the list order is never broken by a tie.
    def id_ordered_query(query, product_ids, weight_step: 1)
      {
        function_score: {
          query:,
          functions: product_ids.each_with_index.map { |id, i| { filter: { term: { _id: { value: id } } }, weight: (product_ids.size - i + 1) * weight_step } },
          score_mode: "sum",
          boost_mode: "sum",
        }
      }
    end
    private :id_ordered_query

    # One `function_score` filter per shown product costs CPU on every shard for each of them: a
    # section with thousands held every search node busy for seconds. So find the ids of the
    # requested page with a plain filter first, and order only those.
    def order_by_page_layout!(search_options, product_ids)
      from = search_options[:from]
      size = search_options[:size]
      return if product_ids.empty? || size <= 0

      page_ids = page_layout_page_ids(search_options[:query], product_ids.map(&:to_i).uniq, from:, size:)
      return if page_ids.empty?

      # The weights outweigh any text score, so the page stays on top and in layout order. `total`
      # and the aggregations still cover every match.
      search_options[:query] = id_ordered_query(search_options[:query], page_ids, weight_step: PAGE_LAYOUT_WEIGHT_STEP)
      search_options[:from] = 0
      search_options[:size] = page_ids.size
    end
    private :order_by_page_layout!

    def page_layout_page_ids(query, product_ids, from:, size:)
      matching = []
      product_ids.each_slice(MAX_RESULT_WINDOW) do |ids|
        response = __elasticsearch__.search(
          query: { bool: { filter: [query, { terms: { _id: ids } }] } },
          _source: false,
          size: ids.size,
          sort: ["_doc"]
        )
        found = response.response["hits"]["hits"].to_set { _1["_id"].to_i }
        matching.concat(ids.select { found.include?(_1) })
        break if matching.size >= from + size
      end
      matching[from, size].to_a
    end
    private :page_layout_page_ids

    def price_filter_cents(value, rounding:)
      value = value.to_s
      return if value.length > PRICE_FILTER_MAX_LENGTH || !value.match?(PRICE_FILTER_PATTERN)

      (BigDecimal(value) * 100).public_send(rounding).clamp(0, MAX_PRICE_FILTER_CENTS)
    end
    private :price_filter_cents

    def filetype_options(params)
      filetype_search_options = search_options(params.except(:filetypes, :sort))
      Elasticsearch::DSL::Search.search do
        query filetype_search_options[:query]

        aggregation "filetypes.keyword" do
          terms do
            field "filetypes.keyword"
            size MAX_NUMBER_OF_FILETYPES
          end
        end
      end
    end

    def taxonomy_attribute_options(params)
      taxonomy_attribute_search_options = search_options(params.except(:taxonomy_attribute_filters, :sort))
      Elasticsearch::DSL::Search.search do
        query taxonomy_attribute_search_options[:query]

        aggregation "taxonomy_attribute_filters" do
          terms do
            field "taxonomy_attribute_filters"
            size MAX_NUMBER_OF_TAXONOMY_ATTRIBUTE_FILTERS
          end
        end
      end
    end

    def partial_search_options(params)
      Elasticsearch::DSL::Search.search do
        size MAX_PARTIAL_SEARCH_RESULTS
        query do
          bool do
            must do
              simple_query_string do
                query params[:query]
                fields %i[name name.ngrams]
                default_operator :and
              end
            end
            must do
              term is_recommendable: true
            end
            unless params[:include_rated_as_adult]
              must do
                term rated_as_adult: false
              end
            end
          end
        end

        sort do
          by :sales_volume, order: "desc"
          by :created_at, order: "desc"
        end
      end
    end
  end

  def as_indexed_json(options = {})
    options.merge(
      build_search_update(SEARCH_FIELDS)
    ).as_json
  end

  def build_search_update(attribute_names)
    attribute_names.each_with_object({}) do |attribute_name, attributes|
      Array.wrap(attribute_name).each do |attr_name|
        attributes[attr_name] = build_search_property(attr_name)
      end
    end
  end

  def enqueue_search_index!
    after_commit do
      ProductIndexingService.perform(
        product: self.class.find(id),
        action: "index",
        on_failure: :async
      )
    end
  end

  def enqueue_index_update_for(changed_search_fields)
    after_commit do
      ProductIndexingService.perform(
        product: self.class.find(id),
        action: "update",
        attributes_to_update: changed_search_fields,
        on_failure: :async
      )
    end
  end

  private
    def build_search_property(attribute_key)
      case attribute_key
      when "name"              then name
      when "description"       then description
      when "tags"              then tags.pluck(:name)
      when "creator_name"      then user.name || user.username
      when "sales_volume"      then total_usd_cents(created_after: DEFAULT_SALES_VOLUME_RECENTNESS.ago)
      when "is_recommendable"  then recommendable?
      when "rated_as_adult"    then rated_as_adult?
      when "created_at"        then created_at
      when "average_rating"    then average_rating
      when "reviews_count"     then reviews_count
      when "price_cents"       then price_cents
      when "available_price_cents" then discover_price_cents
      when "is_physical"       then is_physical
      when "is_subscription"   then is_recurring_billing
      when "is_bundle"         then is_bundle
      when "is_preorder"       then is_in_preorder_state
      when "filetypes"         then product_files.alive.pluck(:filetype).uniq
      when "user_id"           then user_id
      when "taxonomy_id"       then taxonomy_id
      when "is_alive_on_profile"  then (alive? && !archived?)
      when "is_alive"            then alive?
      when "is_call"             then native_type == Link::NATIVE_TYPE_CALL
      when "native_type"         then native_type
      when "customizable_price"  then customizable_price?
      when "price_currency_type" then price_currency_type
      when "display_product_reviews" then display_product_reviews?
      when "updated_at"        then updated_at
      when "creator_external_id" then user.external_id
      when "content_updated_at" then content_updated_at
      when "total_fee_cents" then total_fee_cents(created_after: DEFAULT_SALES_VOLUME_RECENTNESS.ago)
      when "past_year_fee_cents" then total_fee_cents(created_after: 1.year.ago)
      when "staff_picked_at" then staff_picked_at
      when "offer_codes" then product_and_universal_offer_codes.last(MAX_OFFER_CODES_IN_INDEX).map(&:code)
      when "taxonomy_attribute_filters" then taxonomy_attribute_filter_tokens
      else
        raise "Error building search properties. #{attribute_key} is not a valid property"
      end
    end

    def update_search_index_for_changed_fields
      changed_search_fields = ATTRIBUTE_TO_SEARCH_FIELDS_MAP.flat_map do |key, fields|
        send(:"#{key}_changed?") ? fields : []
      end
      return if changed_search_fields.empty?

      enqueue_index_update_for(changed_search_fields)
    end
end
