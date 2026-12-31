# frozen_string_literal: true

module SearchProducts
  BLACK_FRIDAY_CODE = "BLACKFRIDAY2025"
  ALLOWED_OFFER_CODES = [BLACK_FRIDAY_CODE].freeze

  private
    def search_products(params)
      filetype_options = Link.filetype_options(params)
      filetype_response = Link.search(filetype_options)
      taxonomy_attribute_response = Link.search(Link.taxonomy_attribute_options(params)) if params[:taxonomy_id].present?
      product_options = Link.search_options(params.merge(track_total_hits: true))

      product_response = Link.search(product_options)
      {
        total: product_response.results.total,
        tags_data: product_response.aggregations["tags.keyword"]["buckets"].to_a.map(&:to_h),
        filetypes_data: filetype_response.aggregations["filetypes.keyword"]["buckets"].to_a.map(&:to_h),
        taxonomy_attributes_data: taxonomy_attributes_data(params, taxonomy_attribute_response),
        products: product_response.records
      }
    end

    def taxonomy_attributes_data(params, taxonomy_attribute_response)
      return [] if params[:taxonomy_id].blank? || taxonomy_attribute_response.nil?

      attributes = Taxonomy.find_by(id: params[:taxonomy_id])&.taxonomy_attributes&.select(&:filterable?) || []
      return [] if attributes.empty?

      buckets_by_key = taxonomy_attribute_response.aggregations["taxonomy_attribute_filters"]["buckets"].to_a.index_by { |bucket| bucket["key"] }
      attributes.filter_map do |attribute|
        filters = attribute.filter_options.filter_map do |option|
          token = attribute.filter_token_for(option)
          bucket = buckets_by_key[token]
          { key: token, label: attribute.filter_label_for(option), doc_count: bucket ? bucket["doc_count"] : 0 } if token
        end
        next if filters.empty?

        { name: attribute.name, label: attribute.label, filters: }
      end
    end

    # Value-shape coercions only. Split out from format_search_params! so callers that build
    # their own params hash (ProfileSectionsPresenter reads the raw query string) get the same
    # normalization — search_options coerces these unconditionally (`.to_i`, `.to_f`,
    # `each_with_index`), so an unexpected shape 400s Elasticsearch or raises.
    def normalize_search_param_values!(search_params)
      if search_params[:tags].is_a?(String)
        search_params[:tags] = search_params[:tags].split(",").map { |t| t.tr("-", " ").squish.downcase }
      elsif search_params[:tags].is_a?(ActionController::Parameters) || search_params[:tags].is_a?(Hash)
        search_params[:tags] = search_params[:tags].values.map { |t| t.to_s.tr("-", " ").squish.downcase }
      end

      if search_params[:filetypes].is_a?(String)
        search_params[:filetypes] = search_params[:filetypes].split(",").map { |f| f.squish.downcase }
      end

      if search_params[:taxonomy_attribute_filters].is_a?(String)
        search_params[:taxonomy_attribute_filters] = search_params[:taxonomy_attribute_filters].split(",").map(&:squish)
      elsif search_params[:taxonomy_attribute_filters].is_a?(ActionController::Parameters) || search_params[:taxonomy_attribute_filters].is_a?(Hash)
        search_params[:taxonomy_attribute_filters] = search_params[:taxonomy_attribute_filters].values.filter_map { |filter| scalar_search_value(filter)&.to_s&.squish }
      end

      if search_params[:curated_product_ids].is_a?(String)
        # An empty string is the client encoding of `[]` (Discover pagination without
        # curation) — split yields [], which `.map` at the call site leaves as an empty
        # curation. Same as nil.
        search_params[:curated_product_ids] = search_params[:curated_product_ids].split(",").map(&:strip)
      elsif search_params[:curated_product_ids].is_a?(ActionController::Parameters) || search_params[:curated_product_ids].is_a?(Hash)
        search_params[:curated_product_ids] = search_params[:curated_product_ids].values
      end

      # These reach ES as `terms` clauses (or a curated boost) that reject a nested structure
      # with a 400, or a NoMethodError at the call site. A keyed hash has no list reading, so
      # drop it.
      %i[tags filetypes ids exclude_ids taxonomy_attribute_filters curated_product_ids].each do |key|
        value = search_params[key]
        if value.is_a?(ActionController::Parameters) || value.is_a?(Hash)
          search_params.delete(key)
        elsif value.is_a?(Array)
          search_params[key] = value.filter_map { |element| scalar_search_value(element)&.to_s }
        end
      end

      # `ids` and `exclude_ids` reach Elasticsearch as `terms "_id"`, which rejects a bare
      # scalar (`?exclude_ids=1` arrives as a String and `terms "_id" => "1"` is a parsing
      # error) and rejects an empty string ("Ids can't be empty"). Split a comma-joined
      # value and drop blank entries.
      %i[ids exclude_ids].each do |key|
        value = search_params[key]
        value = value.split(",").map(&:strip) if value.is_a?(String)
        if value.is_a?(Array)
          search_params[key] = value.filter_map { |element| scalar_search_value(element)&.to_s.presence }
        end
      end

      # ES boolean `term` 400s on anything but true/false, so drop a value with no boolean
      # reading.
      %i[is_subscription is_bundle is_call is_alive is_alive_on_profile].each do |key|
        next unless search_params.key?(key)

        value = search_params[key]
        value = value.first if value.is_a?(Array)
        value = { "true" => true, "false" => false }.fetch(value, value) if value.is_a?(String)
        if value == true || value == false
          search_params[key] = value
        else
          search_params.delete(key)
        end
      end

      if search_params[:taxonomy_attribute_filters].is_a?(Array)
        valid_tokens = TaxonomyAttribute.valid_filter_tokens
        # Allowlist before the cap: otherwise 20 junk tokens can push the one real token past
        # the limit and silently widen the result set.
        search_params[:taxonomy_attribute_filters] =
          search_params[:taxonomy_attribute_filters]
            .uniq
            .select { |token| valid_tokens.include?(token) }
            .first(Product::Searchable::MAX_TAXONOMY_ATTRIBUTE_FILTER_TOKENS)
      end

      # search_options coerces each of these unconditionally (`.to_i`, `.to_f`) or hands it to ES
      # as a scalar; a crafted `?query[][]=x` would otherwise 500 a public profile URL.
      # `taxonomy_id` and `user_id` are wrapped into a `terms` list by search_options, so an array
      # there nests the value and 400s the whole query, and a nested hash raises on `.to_i`.
      %i[query rating min_price max_price sort recommended_by from size taxonomy_id user_id min_reviews_count].each do |key|
        search_params[key] = scalar_search_value(search_params[key]) if search_params.key?(key)
      end

      # `taxonomy_id` is a `long` in the products index, and search_options passes the value
      # straight into a `terms` clause. A non-numeric value (including the empty string a
      # section link sends when no category is chosen) makes Elasticsearch reject the whole
      # query with 400 → public 500. Drop it so the search runs unfiltered by category.
      if search_params.key?(:taxonomy_id) && !search_params[:taxonomy_id].to_s.match?(/\A\d+\z/)
        search_params[:taxonomy_id] = nil
      end

      # Discover and product search split this on "/"; `?taxonomy[]=x` would otherwise 500.
      search_params[:taxonomy] = scalar_search_value(search_params[:taxonomy])&.to_s if search_params.key?(:taxonomy)

      search_params[:from] = search_params[:from].to_i if search_params[:from].present?
      # search_options computes MAX_RESULT_WINDOW - size and clamps against it, so an oversized
      # or negative size raises on the range rather than returning nothing.
      search_params[:size] = search_params[:size].to_i.clamp(0, Link::MAX_RESULT_WINDOW) if search_params[:size].present?

      search_params.delete(:search) unless search_params[:search].is_a?(Hash)

      search_params
    end

    # Collapses a crafted nested param to the scalar the search layer expects, or nil when it has
    # no scalar reading. A deeper nesting collapses to nil rather than being unwrapped further.
    def scalar_search_value(value)
      value = value.first if value.is_a?(Array)
      value.is_a?(String) || value.is_a?(Numeric) ? value : nil
    end

    def format_search_params!
      normalize_search_param_values!(params)

      params[:offer_code] = "__no_match__" if params[:offer_code].present? && !offer_codes_search_feature_active?(params)
    end

    def offer_codes_search_feature_active?(params)
      return false if ALLOWED_OFFER_CODES.exclude?(params[:offer_code])

      Feature.active?(:offer_codes_search) || (params[:feature_key].present? && ActiveSupport::SecurityUtils.secure_compare(params[:feature_key].to_s, ENV["SECRET_FEATURE_KEY"].to_s))
    end
end
