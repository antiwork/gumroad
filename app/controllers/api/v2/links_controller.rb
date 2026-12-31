# frozen_string_literal: true

class Api::V2::LinksController < Api::V2::BaseController
  BASE_PRODUCT_ASSOCIATIONS = [
    :preorder_link, :tags, :taxonomy,
    { display_asset_previews: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } } },
    { bundle_products: [:product, :variant] },
  ].freeze

  INDEX_PRODUCT_ASSOCIATIONS = (BASE_PRODUCT_ASSOCIATIONS + [
    :alive_prices,
    :global_checkout_custom_fields,
    :product_checkout_custom_fields,
    :ordered_alive_product_files,
    :skus_alive,
    { thumbnail: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } } },
    # Tier/default_tier prices live on the same Variant rows as variant_categories_alive;
    # preload once here so membership index stays at 2 prices queries (product + variants).
    { variant_categories_alive: [{ alive_variants: [:alive_prices] }] },
  ]).freeze

  RESULTS_PER_PAGE = 10
  # Product-level refund policies accept the account-level periods plus "inherit",
  # which disables the product override and falls back to the account default.
  PRODUCT_REFUND_PERIOD_ALLOWED_VALUES = (["inherit"] + Api::V2::RefundPoliciesController::REFUND_PERIOD_ALLOWED_VALUES).freeze
  MISSING_BUY_AFFORDANCE_WARNING = "The custom landing page does not include a buy element, so buyers may not be able to purchase this product. " \
                                   'Add an element with data-gumroad-action="buy" or post a gumroad:checkout message.'

  SHOW_PRODUCT_ASSOCIATIONS = (BASE_PRODUCT_ASSOCIATIONS + [
    :page,
    :product_refund_policy,
    :ordered_alive_product_files,
    :seller_profile_sections,
    :alive_rich_contents,
    { variant_categories_alive: [{ alive_variants: :alive_rich_contents }] },
  ]).freeze

  COMPS_EXAMPLES_COUNT = 5
  COMPS_PRICE_PERCENTS = [25, 50, 75].freeze
  UPLOADED_FILE_CHECK_CONCURRENCY = 8

  before_action(only: [:show, :index, :custom_html, :comps]) { doorkeeper_authorize!(*Doorkeeper.configuration.public_api_read_scopes.concat([:view_public])) }
  before_action(only: [:create, :update, :disable, :enable, :destroy, :preview_custom_html, :edit_custom_html, :update_sections]) { doorkeeper_authorize! :edit_products }
  before_action :reject_unsupported_upload_fields, only: [:update, :create]
  before_action :resolve_category_param, only: [:update, :create]
  before_action :validate_price_param, only: [:create, :update]
  before_action :set_link_id_to_id, only: [:show, :update, :disable, :enable, :destroy, :preview_custom_html, :custom_html, :edit_custom_html, :update_sections]
  before_action :fetch_product, only: [:show, :update, :disable, :enable, :destroy, :preview_custom_html, :custom_html, :edit_custom_html, :update_sections]
  before_action :ensure_custom_html_pages_enabled, only: [:custom_html, :edit_custom_html]

  def index
    products = current_resource_owner.products.visible.includes(
      *INDEX_PRODUCT_ASSOCIATIONS
    ).order(created_at: :desc, id: :desc)

    if params[:page_key].present?
      begin
        last_record_created_at, last_record_id = decode_page_key(params[:page_key])
      rescue ArgumentError
        return error_400("Invalid page_key.")
      end
      products = products.where("(created_at < ?) OR (created_at = ? AND id < ?)", last_record_created_at, last_record_created_at, last_record_id)
    end

    paginated_products = products.limit(RESULTS_PER_PAGE + 1).to_a
    has_next_page = paginated_products.size > RESULTS_PER_PAGE
    paginated_products = paginated_products.first(RESULTS_PER_PAGE)

    as_json_options = {
      api_scopes: doorkeeper_token.scopes,
      slim: true,
      preloaded_ppp_factors: PurchasingPowerParityService.new.get_all_countries_factors(current_resource_owner),
      preloaded_categories_by_taxonomy_id: Discover::TaxonomyPresenter.new.categories_by_id_for_api
    }

    products_as_json = paginated_products.as_json(as_json_options)
    additional_response = has_next_page ? pagination_info(paginated_products.last) : {}

    render json: { success: true, products: products_as_json }.merge(additional_response)
  end

  def create
    native_type = params[:native_type].presence || Link::NATIVE_TYPE_DIGITAL

    unsupported_types = Link::LEGACY_TYPES + [Link::NATIVE_TYPE_PHYSICAL]
    if unsupported_types.include?(native_type)
      return render_response(false, message: "The product type '#{native_type}' is not supported for creation.")
    end

    if params[:subscription_duration].present?
      if !Link.subscription_durations.key?(params[:subscription_duration])
        return render_response(false, message: "Invalid subscription duration '#{params[:subscription_duration]}'. Valid values: #{Link.subscription_durations.keys.join(', ')}.")
      end
      if native_type != Link::NATIVE_TYPE_MEMBERSHIP
        return render_response(false, message: "subscription_duration is only valid for membership products.")
      end
    end

    # Only an absent key falls back to the seller's default: a supplied-but-blank currency is an
    # invalid explicit value and has to reach validation, same as the update path.
    supplied_currency = params.key?(:price_currency_type)
    currency = supplied_currency ? normalize_price_currency_type(params[:price_currency_type]) : current_resource_owner.currency_type
    if !CURRENCY_CHOICES.key?(currency)
      # Echo what the caller sent, not the normalized form — telling someone who typed "ZZZ"
      # that 'zzz' is unsupported reads like a different error than the one they caused.
      return render_response(false, message: "'#{supplied_currency ? params[:price_currency_type] : currency}' is not a supported currency.")
    end

    if params.key?(:tags)
      if !params[:tags].is_a?(Array) || params[:tags].any? { |t| !t.respond_to?(:to_str) }
        return render_response(false, message: "tags must be an array of strings.")
      end
    end

    if (additional_details_error = additional_details_param_error)
      return render_response(false, message: additional_details_error)
    end

    if (refund_policy_error = validate_product_refund_policy_params)
      return render_response(false, message: refund_policy_error)
    end

    if params.key?(:rich_content)
      if !params[:rich_content].is_a?(Array) || params[:rich_content].any? { |p| !p.respond_to?(:key?) }
        return render_response(false, message: "rich_content must be an array of content page objects.")
      end
      params[:rich_content].each do |p|
        desc = p[:description]
        next if desc.blank?
        if !desc.respond_to?(:key?) && !desc.is_a?(Array)
          return render_response(false, message: "Each rich_content page description must be a JSON object or array.")
        end
        content_nodes = if desc.respond_to?(:key?)
          if desc[:content].present? && !desc[:content].is_a?(Array)
            return render_response(false, message: "rich_content description content must be an array.")
          end
          desc[:content]
        else
          desc
        end
        if content_nodes.is_a?(Array) && content_nodes.any? { |n| !n.respond_to?(:key?) }
          return render_response(false, message: "Each rich_content content node must be a JSON object.")
        end
      end
    end

    if params.key?(:files)
      if !params[:files].is_a?(Array) || params[:files].any? { |f| !f.respond_to?(:key?) }
        return render_response(false, message: "files must be an array of file objects.")
      end
      error = validate_file_urls(params[:files])
      return render_response(false, message: error) if error
      storage_status = uploaded_file_storage_status(params[:files])
      return render_uploaded_file_error(storage_status) if storage_status
    end

    is_recurring_billing = native_type == Link::NATIVE_TYPE_MEMBERSHIP
    is_bundle = native_type == Link::NATIVE_TYPE_BUNDLE

    @product = current_resource_owner.links.build(create_permitted_params)
    @product.native_type = native_type
    @product.subscription_duration = params[:subscription_duration] if is_recurring_billing && params[:subscription_duration].present?
    @product.is_recurring_billing = is_recurring_billing
    @product.is_bundle = is_bundle
    @product.price_cents = params[:price] if params.key?(:price)
    @product.price_currency_type = currency
    @product.draft = true
    @product.purchase_disabled_at = Time.current
    @product.display_product_reviews = true
    @product.is_tiered_membership = is_recurring_billing
    @product.should_show_all_posts = @product.is_tiered_membership
    @product.should_include_last_post = true if Product::NativeTypeTemplates::PRODUCT_TYPES_THAT_INCLUDE_LAST_POST.include?(native_type)
    @product.taxonomy = Taxonomy.find_by(slug: "other") if params[:taxonomy_id].blank?
    @product.json_data["custom_button_text_option"] = "donate_prompt" if native_type == Link::NATIVE_TYPE_COFFEE

    if params[:custom_summary].present?
      @product.json_data["custom_summary"] = params[:custom_summary]
    end

    if params.key?(:additional_details)
      @product.json_data["custom_attributes"] = normalized_additional_details(additional_details_rows)
    end

    @product.created_via_cli = true if request_from_cli?

    ActiveRecord::Base.transaction do
      @product.save!
      # additional_details replaces the whole list, so the template's seeded rows must not run
      # over it: an ebook created through the API keeps the rows the caller sent, and an explicit
      # empty list stays empty.
      @product.set_template_properties_if_needed(skip_default_attributes: params.key?(:additional_details))

      if params.key?(:description)
        @product.description = SaveContentUpsellsService.new(seller: @product.user, content: @product.description, old_content: nil).from_html
        @product.save!
      end

      @product.save_tags!(params[:tags]) if params.key?(:tags)

      apply_product_refund_policy! if params.key?(:refund_period) || params.key?(:refund_fine_print)

      if params.key?(:files)
        rich_content_params = extract_rich_content_params
        file_params = ActionController::Parameters.new(files: params[:files]).permit(files: [:id, :url, :display_name, :extension, :position, :stream_only, :description])
        SaveFilesService.perform(@product, file_params, rich_content_params)
        @product.save!
      end

      if params.key?(:rich_content)
        permitted_rich_content = params[:rich_content].map do |p|
          page = { id: p[:id], title: p[:title] }
          page[:layout] = p[:layout] if p.key?(:layout)
          page[:description] = p[:description] if p[:description].respond_to?(:key?) || p[:description].is_a?(Array)
          page.with_indifferent_access
        end
        process_rich_content(@product, permitted_rich_content)
        Product::SavePostPurchaseCustomFieldsService.new(@product).perform
        @product.recompute_is_licensed!
        @product.is_multiseat_license = false if !@product.is_licensed
        @product.save!
      end

      @product.invalidate_stale_product_files_archives! if params.key?(:files)
    end

    additional_info = {}
    if !create_as_draft?
      # Outside the create transaction: publish! takes its own row lock and schedules after_commit work.
      warning = publish_created_product
      additional_info[:warning] = warning if warning
    end

    success_with_object(:product, @product.reload, additional_info)
  rescue ActiveRecord::RecordNotSaved, ActiveRecord::RecordInvalid => e
    if e.respond_to?(:record) && e.record != @product
      render_response(false, message: e.record.errors.full_messages.to_sentence)
    else
      error_with_creating_object(:product, @product)
    end
  rescue Link::LinkInvalid
    error_with_creating_object(:product, @product)
  rescue ActiveModel::RangeError
    render_response(false, message: "One or more numeric values are out of range.")
  end

  def show
    ActiveRecord::Associations::Preloader.new(records: [@product], associations: SHOW_PRODUCT_ASSOCIATIONS).call
    success_with_product(@product)
  end

  def comps
    if params[:query].present? && !params[:query].is_a?(String)
      return render_response(false, message: "query must be a string.")
    end

    if params[:taxonomy].blank? && params[:query].blank?
      return render_response(false, message: "A taxonomy or query parameter is required.")
    end

    # Percentiles over raw price_cents are only comparable within one currency — a $10 and a
    # €10 listing both contribute "1000" otherwise. Pin the aggregation to one currency rather
    # than converting at query time, matching how #create/#update already gate currency.
    currency = params.key?(:price_currency_type) ? normalize_price_currency_type(params[:price_currency_type]) : Currency::USD
    return render_response(false, message: "'#{params[:price_currency_type]}' is not a supported currency.") unless CURRENCY_CHOICES.key?(currency)

    taxonomy = nil
    if params[:taxonomy].present?
      taxonomy = if params[:taxonomy].to_s.match?(/\A\d+\z/)
        Taxonomy.find_by(id: params[:taxonomy])
      else
        Taxonomy.find_by_path(params[:taxonomy].to_s.split("/"))
      end
      return render_response(false, message: "The taxonomy was not found.") if taxonomy.nil?
    end

    search_params = {
      size: COMPS_EXAMPLES_COUNT,
      sort: ProductSortKey::REVENUE_DESCENDING,
      track_total_hits: true,
    }
    search_params[:query] = params[:query] if params[:query].present?
    if taxonomy
      search_params[:taxonomy_id] = taxonomy.id
      search_params[:include_taxonomy_descendants] = true
    end

    options = Link.search_options(search_params)
    # available_price_cents carries the purchasable amounts for every product shape (tiered
    # memberships index price_cents as 0), and excluding zeros keeps free listings from
    # dragging the percentiles toward nothing buyers actually pay. The currency term keeps
    # every contributing document (and the percentiles they feed) denominated the same way.
    (options[:query][:bool][:filter] ||= []) << { range: { available_price_cents: { gt: 0 } } } << { term: { price_currency_type: currency } }
    options[:aggregations] = {
      price_percentiles: { percentiles: { field: "available_price_cents", percents: COMPS_PRICE_PERCENTS } },
    }

    response = Link.search(options)
    percentile_values = response.aggregations.dig("price_percentiles", "values") || {}

    examples = response.records.map do |product|
      {
        name: product.name,
        price: product.price_formatted_including_rental_verbose,
        url: product.long_url,
      }
    end

    render_response(true, comps: {
                      count: response.results.total,
                      currency:,
                      price_cents: COMPS_PRICE_PERCENTS.index_with { |p| percentile_values["#{p}.0"]&.round }.transform_keys { |p| "p#{p}" },
                      examples:,
                    })
  end

  def update
    if @product.is_tiered_membership && params.key?(:price)
      return render_response(false, message: "Price cannot be updated for tiered membership products. Use the variant endpoints to manage tier pricing.")
    end

    currency = normalize_price_currency_type(params[:price_currency_type])
    if params.key?(:price_currency_type) && !CURRENCY_CHOICES.key?(currency)
      return render_response(false, message: "'#{params[:price_currency_type]}' is not a supported currency.")
    end

    # Changing currency means re-denominating every alive Price row, and this
    # endpoint can only carry the buy and rental amounts. A product whose prices
    # live elsewhere (tier variants) or span several recurrences would migrate
    # only partially and silently, so refuse rather than half-convert it.
    if params.key?(:price_currency_type) && currency != @product.price_currency_type
      if @product.is_tiered_membership
        return render_response(false, message: "Currency cannot be updated for tiered membership products. Use the variant endpoints to manage tier pricing.")
      end
      if @product.has_multiple_recurrences?
        return render_response(false, message: "Currency cannot be updated for products with multiple payment options. Update them in the product editor.")
      end
    end

    if params.key?(:custom_html) && !Feature.active?(:custom_html_pages, current_resource_owner)
      return render_response(false, message: "You do not have access to custom HTML pages.")
    end

    if params.key?(:custom_html) && !params[:custom_html].nil? && !params[:custom_html].is_a?(String)
      return render_response(false, message: "custom_html must be a string.")
    end

    if (length_error = custom_html_length_error)
      return render_response(false, message: length_error)
    end

    if (refund_policy_error = validate_product_refund_policy_params)
      return render_response(false, message: refund_policy_error)
    end

    if params.key?(:tags)
      if !params[:tags].is_a?(Array) || params[:tags].any? { |t| !t.respond_to?(:to_str) }
        return render_response(false, message: "tags must be an array of strings.")
      end
    end

    if (additional_details_error = additional_details_param_error)
      return render_response(false, message: additional_details_error)
    end

    if params.key?(:rich_content)
      if !params[:rich_content].is_a?(Array) || params[:rich_content].any? { |p| !p.respond_to?(:key?) }
        return render_response(false, message: "rich_content must be an array of content page objects.")
      end
      params[:rich_content].each do |p|
        desc = p[:description]
        next if desc.blank?
        if !desc.respond_to?(:key?) && !desc.is_a?(Array)
          return render_response(false, message: "Each rich_content page description must be a JSON object or array.")
        end
        content_nodes = if desc.respond_to?(:key?)
          if desc[:content].present? && !desc[:content].is_a?(Array)
            return render_response(false, message: "rich_content description content must be an array.")
          end
          desc[:content]
        else
          desc
        end
        if content_nodes.is_a?(Array) && content_nodes.any? { |n| !n.respond_to?(:key?) }
          return render_response(false, message: "Each rich_content content node must be a JSON object.")
        end
      end
    end

    if params.key?(:files)
      if !params[:files].is_a?(Array) || params[:files].any? { |f| !f.respond_to?(:key?) }
        return render_response(false, message: "files must be an array of file objects.")
      end
      if params[:files].any? { |f| f.key?(:modified) }
        return render_response(false, message: "'modified' is not an accepted parameter on files[]; it is an internal save-path flag.")
      end
      existing_files_by_id = @product.product_files.alive.index_by(&:external_id)
      @known_existing_file_ids = existing_files_by_id.keys
      new_files = []
      params[:files].each do |f|
        existing = f[:id].present? ? existing_files_by_id[f[:id]] : nil
        if existing
          if f[:url].blank?
            if (f.keys.map(&:to_s) - %w[id]).empty?
              f[:url] = existing.url
              f[:modified] = "false"
            else
              return render_response(false, message: "Include the canonical url returned by POST /v2/files/complete when updating fields on an existing file; an entry with only id keeps the file unchanged.")
            end
          elsif f[:url] != existing.url
            return render_response(false, message: "File URLs must reference your own uploaded files. Use the presigned upload endpoint to upload files first.")
          end
        elsif f[:url].blank?
          return render_response(false, message: "Each files entry must reference an existing file by id or include a url for a new file uploaded via POST /v2/files/complete.")
        else
          new_files << f
        end
      end
      error = validate_file_urls(new_files)
      return render_response(false, message: error) if error
      storage_status = uploaded_file_storage_status(new_files)
      return render_uploaded_file_error(storage_status) if storage_status

      # `create` permits files[] keys; update hands them to ProductFile#update!, where an unknown
      # key raises UnknownAttributeError — a NoMethodError, so the RecordInvalid rescue in
      # WithProductFiles#save_files! misses it and the whole update 500s. Reject it instead.
      unknown_key = params[:files].flat_map { |f| f.keys.map(&:to_s) }.uniq.find { |key| !product_file_param?(key) }
      if unknown_key
        return render_response(false, message: "'#{unknown_key}' is not an accepted parameter on files[]; it is not a writable ProductFile attribute.")
      end
    end

    if params.key?(:cover_ids)
      if !params[:cover_ids].is_a?(Array) || params[:cover_ids].any? { |id| !id.respond_to?(:to_str) }
        return render_response(false, message: "cover_ids must be an array of strings.")
      end
    end

    @normalized_files = normalize_params_recursively(params[:files]) if params.key?(:files)
    @normalized_rich_content = normalize_params_recursively(params[:rich_content]) if params.key?(:rich_content)

    if @normalized_files.present? && @normalized_files.any? { |f| !f.respond_to?(:key?) }
      return render_response(false, message: "files must be an array of file objects.")
    end

    if @normalized_rich_content.present? && @normalized_rich_content.any? { |p| !p.respond_to?(:key?) }
      return render_response(false, message: "rich_content must be an array of content page objects.")
    end

    # Normalization turns a numeric-keyed hash — an empty {} included — into an Array, so a
    # description node sent as {"0" => {...}} or a file embed's attrs: {} arrives here as an Array
    # where the save path expects a JSON object. Reject it before anything walks or saves it.
    if @normalized_rich_content.present?
      if (rich_content_error = rich_content_validation_error(@normalized_rich_content))
        return render_response(false, message: rich_content_error)
      end
    end

    previous_custom_html = nil
    sanitization_report = nil
    file_id_mappings = {}
    previous_receipt = [@product.custom_receipt.presence, @product.custom_receipt_text.presence]
    # MySQL rolls the whole transaction back when it picks it as a deadlock victim, so the update
    # is replayed once from a clean start. The save writes many rows (product, prices, files, pages,
    # tags, rich content) whose lock order varies with the payload, and two overlapping saves can
    # still deadlock. SaveFilesService and the rich-content savers mutate the normalized inputs, so
    # each attempt works on its own copy.
    deadlock_retried = false
    normalized_files_input = @normalized_files.deep_dup
    normalized_rich_content_input = @normalized_rich_content.deep_dup
    begin
      ActiveRecord::Base.transaction do
        # Lock the product row so concurrent custom_html PUTs serialize their
        # build_page calls — otherwise they race against the pages unique index.
        # Must precede assign_attributes — lock! raises on a dirty record. lock!
        # reloads the row, which also swaps in a fresh (empty) association cache,
        # so the previous_custom_html read below reflects a concurrent writer's
        # committed page rather than one cached before the lock.
        # A currency change is also a read-copy-write: it reads the current buy and
        # rental amounts and re-writes them under the new currency, so an overlapping
        # price PUT would otherwise be copied over by a stale read.
        # A permalink claim takes the seller row before the product row and before any file rows, so a claim
        # locks here too.
        if params.key?(:custom_html) || params.key?(:price_currency_type) || params.key?(:custom_permalink)
          @product.lock_for_permalink_claim!(params[:custom_permalink])
        end

        attrs = {}
        attrs[:name] = params[:name] if params.key?(:name)
        attrs[:custom_permalink] = params[:custom_permalink] if params.key?(:custom_permalink)
        # Currency before price: on a persisted product `price_cents=` writes a
        # Price row scoped to the currency set at that moment. A currency change
        # carries the current amounts across so rows exist in the target
        # currency — rental included, or a buy_and_rent product silently loses
        # its rental offer.
        if params.key?(:price_currency_type)
          attrs[:price_currency_type] = currency
          buy_price_cents = @product.default_price_cents
          attrs[:price_cents] = buy_price_cents if buy_price_cents.present?
          if @product.rentable?
            rental_price_cents = @product.rental_price_cents
            attrs[:rental_price_cents] = rental_price_cents if rental_price_cents.present?
          end
        end
        attrs[:price_cents] = params[:price] if params.key?(:price)
        attrs[:customizable_price] = params[:customizable_price] if params.key?(:customizable_price)
        attrs[:suggested_price_cents] = params[:suggested_price_cents] if params.key?(:suggested_price_cents)
        attrs[:max_purchase_count] = params[:max_purchase_count] if params.key?(:max_purchase_count)
        attrs[:quantity_enabled] = params[:quantity_enabled] if params.key?(:quantity_enabled)
        attrs[:is_adult] = params[:is_adult] if params.key?(:is_adult)
        attrs[:display_product_reviews] = params[:display_product_reviews] if params.key?(:display_product_reviews)
        attrs[:should_show_sales_count] = params[:should_show_sales_count] if params.key?(:should_show_sales_count)
        attrs[:taxonomy_id] = params[:taxonomy_id] if params.key?(:taxonomy_id)
        attrs[:custom_receipt] = params[:custom_receipt] if params.key?(:custom_receipt)

        rich_content_flag_was = @product.has_same_rich_content_for_all_variants?

        if params.key?(:has_same_rich_content_for_all_variants)
          attrs[:has_same_rich_content_for_all_variants] = ActiveModel::Type::Boolean.new.cast(params[:has_same_rich_content_for_all_variants])
        end

        @product.assign_attributes(attrs)

        if params.key?(:description)
          @product.description = SaveContentUpsellsService.new(seller: @product.user, content: params[:description], old_content: @product.description_was).from_html
        end

        if params.key?(:custom_summary)
          @product.json_data["custom_summary"] = params[:custom_summary]
        end

        if params.key?(:additional_details)
          @product.json_data["custom_attributes"] = normalized_additional_details(additional_details_rows)
        end

        # The receipt render reads these two off the product, so a non-string (a JSON array or
        # object) is dropped here rather than persisted and raised on when the mailer renders it.
        if params.key?(:custom_receipt_text) && params[:custom_receipt_text].is_a?(String)
          @product.json_data["custom_receipt_text"] = params[:custom_receipt_text]
        end
        if params.key?(:custom_view_content_button_text) && params[:custom_view_content_button_text].is_a?(String)
          @product.json_data["custom_view_content_button_text"] = params[:custom_view_content_button_text]
        end

        apply_product_refund_policy! if params.key?(:refund_period) || params.key?(:refund_fine_print)

        if params.key?(:custom_html)
          previous_custom_html = @product.custom_html
          if params[:custom_html].blank?
            @product.custom_html = nil
            sanitization_report = Ai::PageSanitizer.empty_report
          else
            result = Ai::PageSanitizer.sanitize_with_report(params[:custom_html])
            @product.custom_html = result.html.presence
            sanitization_report = result.report
          end
        end

        flag_changed = @product.has_same_rich_content_for_all_variants? != rich_content_flag_was

        unless @normalized_files.nil?
          # Unknown client ids (cli-upload-*) are creates. Only ids that matched
          # an alive file before this request can be a concurrent delete.
          referenced_existing_ids = @normalized_files.filter_map { |f| f[:id] if f[:id].present? && @known_existing_file_ids&.include?(f[:id]) }
          if referenced_existing_ids.any?
            locked_alive_ids = @product.product_files.alive.lock.map(&:external_id)
            missing_ids = referenced_existing_ids - locked_alive_ids
            raise Link::LinkInvalid, "File(s) #{missing_ids.join(', ')} no longer exist; they may have been deleted by a concurrent request. Retry with the current file list." if missing_ids.any?
          end

          validate_file_embed_conflicts!(skip_variant_embeds: flag_changed && @product.has_same_rich_content_for_all_variants? && !@normalized_rich_content.nil?)

          rich_content_params = build_rich_content_params
          file_id_mappings = SaveFilesService.perform(@product, { files: @normalized_files }, rich_content_params) || {}
        end

        @product.save!

        @product.save_tags!(params[:tags]) if params.key?(:tags)

        if params.key?(:cover_ids)
          cover_ids = normalize_params_recursively(params[:cover_ids])
          @product.reorder_previews(cover_ids.map.with_index.to_h)
        end

        if !@normalized_rich_content.nil? && !@product.has_same_rich_content_for_all_variants? && @product.alive_variants.exists?
          raise Link::LinkInvalid, "Cannot update product-level rich content while in per-variant mode. Set has_same_rich_content_for_all_variants to true first, or use the variant endpoint to update per-variant content."
        end

        if flag_changed
          if @normalized_rich_content.nil?
            migrate_rich_content_for_flag_change!
          else
            clear_inactive_rich_content_side!
            strip_upsell_ids_from_normalized_rich_content!
          end
        end

        rich_content_or_flag_changed = !@normalized_rich_content.nil? || flag_changed

        unless @normalized_rich_content.nil?
          save_rich_content!
        end

        if rich_content_or_flag_changed
          Product::SavePostPurchaseCustomFieldsService.new(@product).perform
          @product.recompute_is_licensed!
          @product.is_multiseat_license = false if !@product.is_licensed
          @product.save!
        end

        @product.invalidate_stale_product_files_archives! if !@normalized_files.nil? || rich_content_or_flag_changed
      end
    rescue ActiveRecord::Deadlocked
      raise if deadlock_retried || performed?

      deadlock_retried = true
      # reload drops the attributes the rolled-back attempt assigned; lock! refuses a dirty record.
      @product.reload
      @normalized_files = normalized_files_input.deep_dup
      @normalized_rich_content = normalized_rich_content_input.deep_dup
      previous_custom_html = nil
      sanitization_report = nil
      file_id_mappings = {}
      retry
    rescue Link::LinkInvalid => e
      return if performed?
      return render_response(false, message: e.message)
    rescue ActiveRecord::RecordNotSaved, ActiveRecord::RecordInvalid => e
      return if performed?
      object = e.respond_to?(:record) ? e.record : nil
      if object == @product || object.nil?
        return error_with_product(@product)
      else
        return render_response(false, message: object.errors.full_messages.to_sentence)
      end
    rescue ActiveModel::RangeError
      return render_response(false, message: "One or more numeric values are out of range.")
    rescue Link::PermalinkChangedDuringLock
      return render_response(false, message: "This product's custom_permalink changed while the update was waiting. Nothing was saved; retry the request.")
    end

    alert_seller_of_api_change(custom_page_change_kind(previous_custom_html, @product.custom_html), @product.name) if params.key?(:custom_html) && previous_custom_html.presence != @product.custom_html.presence
    alert_seller_of_api_change("receipt", @product.name) if previous_receipt != [@product.custom_receipt.presence, @product.custom_receipt_text.presence]

    additional_info = params.key?(:custom_html) ? { previous_custom_html: previous_custom_html, sanitization_report: sanitization_report } : {}
    additional_info[:file_id_mappings] = file_id_mappings if file_id_mappings.present?
    warnings = [check_offer_code_validity]
    if params[:custom_html].present?
      # Profiles share the sanitizer, so buy-affordance warnings stay in the product API.
      warnings << custom_html_buy_affordance_warning(@product.custom_html)
    end
    warning = warnings.compact.join(" ").presence
    additional_info[:warning] = warning if warning
    success_with_object(:product, @product, additional_info)
  end

  def disable
    return success_with_product(@product) if @product.unpublish!

    error_with_product(@product)
  end

  def enable
    return error_with_product(@product) unless @product.validate_product_price_against_all_offer_codes?

    begin
      @product.publish!
    rescue Link::LinkInvalid, ActiveRecord::RecordInvalid
      return error_with_product(@product)
    rescue => e
      ErrorNotifier.notify(e)
      return render_response(false, message: "Something broke. We're looking into what happened. Sorry about this!")
    end

    success_with_product(@product)
  end

  def destroy
    success_with_product if @product.delete!
  end

  # Mirrors the dashboard's section editor: `sections` is the COMPLETE ordered layout of the
  # product's own sections, so a section the list leaves out is destroyed. An entry is either a
  # section id (keep it as it is) or an object that changes one section's contents (its `id`) or
  # creates a new one (its `type`). Sections listed before main_section_index render above the
  # product.
  def update_sections
    options = {}
    options[:known_section_ids] = params[:known_section_ids] if params.key?(:known_section_ids)
    options[:main_section_index] = params[:main_section_index] if params.key?(:main_section_index)

    result = Api::V2::ProductSectionsWriter.new(@product).write!(sections: raw_sections_param, **options)
    if result.error
      return render_response(false, result.stale ? { message: result.error, reason: "stale_known_sections" } : { message: result.error })
    end

    success_with_product(@product.reload)
  end

  # Dry-run sanitize: returns what `custom_html` would look like after the
  # sanitizer runs, without writing. Lets agents iterate on prompts without
  # rewriting the live page every attempt. Mirrors `update`'s blank-to-nil
  # normalization so the dry-run and the real PUT agree on edge cases like
  # input that sanitizes entirely to an empty string.
  def preview_custom_html
    return render_response(false, message: "You do not have access to custom HTML pages.") unless Feature.active?(:custom_html_pages, current_resource_owner)
    return render_response(false, message: "custom_html is required.") unless params.key?(:custom_html)

    custom_html = params[:custom_html]
    return render_response(false, message: "custom_html must be a string.") unless custom_html.nil? || custom_html.is_a?(String)

    if (length_error = custom_html_length_error)
      return render_response(false, message: length_error)
    end

    result = Ai::PageSanitizer.sanitize_with_report(custom_html)
    sanitized = result.html.presence
    candidate_page = validate_custom_html_preview_candidate(@product, sanitized)
    # :base as well as :custom_html: moderation reports on :base, and a preview
    # that ignored it would call a page publishable that the real write rejects.
    errors = candidate_page.errors.where(:custom_html) + candidate_page.errors.where(:base)

    if errors.any?
      render_response(false, message: errors.map(&:full_message).to_sentence, sanitization_report: result.report)
    else
      additional_info = { custom_html: sanitized, sanitization_report: result.report }
      warning = custom_html_buy_affordance_warning(sanitized)
      additional_info[:warning] = warning if warning
      render_response(true, additional_info)
    end
  end

  # GET the product's custom landing page HTML. has_landing_page lets the agent decide whether it's
  # editing an existing page or authoring a new one; landing_url is where the page serves once
  # published. Mirrors GET /v2/user/custom_html, minus that endpoint's rendered_html: a profile
  # without a custom page still has a standalone default document to hand back as a starting point
  # (Pages::DefaultProfileDocument), but a product's native page is the React product page, which
  # has no server-side standalone render to offer.
  def custom_html
    render_response(true, custom_html: @product.custom_html, has_landing_page: @product.custom_html.present?, landing_url: @product.long_url)
  end

  # POST a targeted edit to the product's custom landing page: replaces exactly one occurrence of
  # the `find` snippet with `replace`, re-sanitizes the WHOLE spliced document, and saves. Mirrors
  # POST /v2/user/custom_html/edit — the matching rules, error copy, and blank-unpublish behavior
  # all live in Pages::CustomHtmlWriter so the two surfaces can't drift. The one product-specific
  # addition is the buy-affordance warning: unlike a profile, a product page replaces the native
  # buy button, so an edit that leaves the page without a buy element gets the same warning the
  # full update returns.
  def edit_custom_html
    find = params[:find]
    replace = params[:replace]
    unless find.is_a?(String) && find.present?
      return render_response(false, message: "find is required and must be a non-empty string copied exactly from the current custom HTML.")
    end
    unless replace.is_a?(String)
      return render_response(false, message: "replace is required and must be a string (use \"\" to delete the snippet).")
    end

    begin
      result = Pages::CustomHtmlWriter.edit!(@product, find:, replace:,
                                                       expected_custom_html_sha256: params[:expected_custom_html_sha256],
                                                       result_custom_html_sha256: params[:result_custom_html_sha256])
    rescue ActiveRecord::RecordInvalid => e
      object = e.record
      return (object == @product || object.nil?) ? error_with_product(@product) : render_response(false, message: object.errors.full_messages.to_sentence)
    end

    return render_response(false, message: result.error) unless result.success?
    alert_seller_of_api_change(custom_page_change_kind(result.previous_custom_html, result.custom_html), @product.name) if result.custom_html != result.previous_custom_html

    additional_info = { custom_html: result.custom_html, previous_custom_html: result.previous_custom_html, sanitization_report: result.sanitization_report, landing_url: @product.long_url }
    # An edit that empties the page unpublishes it and the native page (with its own buy button)
    # returns, so only a still-published page can be missing a buy element.
    if result.custom_html.present? && (warning = custom_html_buy_affordance_warning(result.custom_html))
      additional_info[:warning] = warning
    end
    render_response(true, additional_info)
  end

  private
    # Rails deep-munge drops nils from JSON arrays, so `[null]` reaches `params` as `[]` and would
    # clear every section. Read `sections` from the raw JSON body, where the nil is still visible.
    def raw_sections_param
      return params[:sections] unless request.media_type == "application/json"

      body = JSON.parse(request.raw_post)
      body.is_a?(Hash) ? body["sections"] : nil
    rescue JSON::ParserError
      nil
    end

    def success_with_product(product = nil)
      success_with_object(:product, product)
    end

    def create_as_draft?
      boolean = ActiveModel::Type::Boolean.new
      boolean.cast(params[:draft]) == true || (params.key?(:published) && boolean.cast(params[:published]) == false)
    end

    def publish_created_product
      return "Saved as a draft: #{@product.errors.full_messages.to_sentence}" unless @product.validate_product_price_against_all_offer_codes?

      @product.publish!
      nil
    rescue Link::LinkInvalid, ActiveRecord::RecordInvalid => e
      reason = @product.errors.full_messages.to_sentence.presence || e.message
      "Saved as a draft: #{reason}"
    rescue => e
      ErrorNotifier.notify(e, product_id: @product.id)
      # publish! runs after_commit work (affiliate mail, transcoding) once the row is already live, so read the persisted state.
      if @product.reload.published?
        "Published, but a post-publish step failed and has been reported."
      else
        "Saved as a draft: publishing failed. Retry with PUT /v2/products/#{@product.external_id}/enable."
      end
    end

    def normalize_price_currency_type(currency)
      currency.to_s.strip.downcase.presence
    end

    # Same gate the inline custom_html paths (update / preview_custom_html) apply; a before_action
    # for the dedicated page endpoints so they can't be reached at all while the feature is off.
    def ensure_custom_html_pages_enabled
      return if Feature.active?(:custom_html_pages, current_resource_owner)

      render_response(false, message: "You do not have access to custom HTML pages.")
    end

    # A JSON client sends the rows as an array; a form client sends Rails' collection encoding,
    # additional_details[0][name], which Rack reads back as a hash keyed by that index.
    def additional_details_rows
      rows = params[:additional_details]
      return rows if rows.is_a?(Array)
      return nil unless rows.respond_to?(:keys)

      rows.keys.sort_by { |index| index.to_i }.map { |index| rows[index] }
    end

    # Mirrors the MCP connector's rule for the same rows (Mcp::Server#normalized_additional_details):
    # the param replaces the whole list, a row is text name and value, and a value with no name is
    # refused because the editor keeps a row by its name.
    def additional_details_param_error
      return nil unless params.key?(:additional_details)

      rows = additional_details_rows
      return "additional_details must be an array of {name, value} objects." if rows.nil?
      return "additional_details must be an array of {name, value} objects." if rows.any? { |row| !row.respond_to?(:key?) }

      rows.each do |row|
        return "additional detail name must be a string." unless row[:name].nil? || row[:name].is_a?(String)
        return "additional detail value must be a string." unless row[:value].nil? || row[:value].is_a?(String)
        return "each additional detail needs a name; a value on its own is not saved." if row[:name].to_s.blank? && row[:value].to_s.present?
      end

      nil
    end

    def normalized_additional_details(rows)
      rows.filter_map do |row|
        name = row[:name].to_s
        value = row[:value].to_s
        { "name" => name, "value" => value } if name.present? || value.present?
      end
    end

    # Validates the product-level refund policy params shared by create and
    # update. Returns an error message string, or nil when the params are valid.
    def validate_product_refund_policy_params
      return nil if !params.key?(:refund_period) && !params.key?(:refund_fine_print)

      if current_resource_owner.account_level_refund_policy_enabled?
        return "Product-level refund policies are not available for this account; the account-level refund policy applies to all products. Use PUT /v2/refund_policy instead."
      end

      if params.key?(:refund_period)
        refund_period = params[:refund_period]
        if !refund_period.is_a?(String) || PRODUCT_REFUND_PERIOD_ALLOWED_VALUES.exclude?(refund_period)
          return "refund_period must be one of: #{PRODUCT_REFUND_PERIOD_ALLOWED_VALUES.join(', ')}."
        end
        if refund_period == "inherit" && params[:refund_fine_print].present?
          return "refund_fine_print cannot be set when refund_period is 'inherit'; the account-level policy's fine print applies."
        end
      end

      if params.key?(:refund_fine_print)
        fine_print = params[:refund_fine_print]
        if !fine_print.nil? && !fine_print.is_a?(String)
          return "refund_fine_print must be a string."
        end
        if !params.key?(:refund_period) && !(@product.present? && @product.product_refund_policy_enabled?)
          return "refund_fine_print requires refund_period, or an existing product-level refund policy."
        end
      end

      nil
    end

    # Applies the already-validated refund_period / refund_fine_print params to
    # @product. "inherit" switches the product back to the account default by
    # disabling the override; any other period enables the override and updates
    # the product's own policy record.
    def apply_product_refund_policy!
      if params[:refund_period] == "inherit"
        @product.update!(product_refund_policy_enabled: false)
        return
      end

      policy_attributes = {}
      if params.key?(:refund_period)
        policy_attributes[:max_refund_period_in_days] = Api::V2::RefundPoliciesController::REFUND_PERIOD_VALUES[params[:refund_period]]
      end
      policy_attributes[:fine_print] = params[:refund_fine_print] if params.key?(:refund_fine_print)

      @product.update!(product_refund_policy_enabled: true) unless @product.product_refund_policy_enabled?
      @product.find_or_initialize_product_refund_policy.update!(policy_attributes)
    end

    def error_with_product(product = nil)
      error_with_object(:product, product)
    end

    def custom_html_buy_affordance_warning(html)
      return unless Pages::BuyAffordance.missing?(html)
      return if @product.accepts_waitlist_signups? && Pages::WaitlistForm.found_in?(html)

      MISSING_BUY_AFFORDANCE_WARNING
    end

    UNSUPPORTED_UPLOAD_FIELDS = %i[file preview thumbnail].freeze

    # files[] keys the update path consumes itself rather than assigning to ProductFile: the
    # aliases SaveFilesService rewrites, the ProductFile#as_json echoes it drops, and the
    # entries WithProductFiles#save_files! deletes before the write.
    DERIVED_FILE_PARAMS = (SaveFilesService::UNWRITABLE_SERIALIZED_FILE_KEYS + %i[
      id external_id modified name file_name file_size subtitles subtitle_files
      thumbnail thumbnail_signed_id
    ]).map(&:to_s).freeze

    # Publicly writable ProductFile fields. Keep this explicit: attribute_names also contains
    # ownership and lifecycle fields such as link_id, installment_id, deleted_at, and flags. Letting
    # a new database column into the API automatically would turn this guard into mass assignment.
    WRITABLE_PRODUCT_FILE_ATTRIBUTES = %w[
      url display_name description folder_id size position isbn pagelength duration width height
      stream_only pdf_stamp_enabled hide_kindle_and_read_buttons epub_section_info
    ].freeze

    def product_file_param?(key)
      key = key.to_s
      DERIVED_FILE_PARAMS.include?(key) || WRITABLE_PRODUCT_FILE_ATTRIBUTES.include?(key)
    end

    def reject_unsupported_upload_fields
      rejected_field = UNSUPPORTED_UPLOAD_FIELDS.find { |key| legacy_upload_present?(params[key]) }
      return unless rejected_field

      render_response(false, message: unsupported_upload_field_message(rejected_field))
    end

    def legacy_upload_present?(value)
      return false if value.blank?

      case value
      when ActionController::Parameters, Hash
        value.each_value.any? { |v| legacy_upload_present?(v) }
      when Array
        value.any? { |v| legacy_upload_present?(v) }
      else
        true
      end
    end

    def unsupported_upload_field_message(field)
      verb_path = action_name == "create" ? "POST /v2/products" : "PUT /v2/products/:id"
      "'#{field}' is not an accepted parameter on #{verb_path}. #{upload_field_guidance(field)}"
    end

    def upload_field_guidance(field)
      case field
      when :file
        presign_flow = "Upload files with the presign flow (POST /v2/files/presign, upload parts to the returned S3 URLs, then POST /v2/files/complete), then attach them by including the returned URLs in files[][url]."
        if action_name == "create"
          presign_flow
        else
          "#{presign_flow} Note: files is a full replacement — to keep an existing file, include an entry with its id; files missing from the array are removed."
        end
      when :preview
        if action_name == "create"
          "Covers can only be added after the product is created. Create the product first, then POST to /v2/products/:id/covers with a url or signed_blob_id."
        else
          "Use POST /v2/products/:id/covers with a url or signed_blob_id to add a cover."
        end
      when :thumbnail
        if action_name == "create"
          "Thumbnails can only be set after the product is created. Create the product first, then POST to /v2/products/:id/thumbnail with a signed_blob_id."
        else
          "Use POST /v2/products/:id/thumbnail with a signed_blob_id to set the thumbnail."
        end
      end
    end

    def validate_file_urls(files)
      if files.any? { |f| !f[:url].respond_to?(:to_str) || f[:url].blank? }
        return "Each file must include a url string."
      end
      seller_s3_prefix = "#{S3_BASE_URL}attachments/#{current_resource_owner.external_id}/"
      if files.any? { |f| !f[:url].start_with?(seller_s3_prefix) || f[:url].include?("..") || f[:url].include?("%2F") || f[:url].include?("%2f") }
        return "File URLs must reference your own uploaded files. Use the presigned upload endpoint to upload files first."
      end
      nil
    end

    # Resolve reloadable references on the request thread: joining executor-wrapped workers
    # can deadlock a pending code reload. ProductFile#analyze re-points Unicode variants.
    def uploaded_file_storage_status(files)
      s3_keys = Queue.new
      files.each { |f| s3_keys << f[:url].delete_prefix(S3_BASE_URL) }
      s3_keys.close
      bucket_name = S3_BUCKET
      existing_variant = S3KeyUnicodeNormalization.method(:existing_variant)
      failure = nil
      failure_lock = Mutex.new
      workers = Array.new([files.size, UPLOADED_FILE_CHECK_CONCURRENCY].min) do
        Thread.new do
          Thread.current.report_on_exception = false
          bucket = Aws::S3::Resource.new.bucket(bucket_name)
          while failure.nil? && (s3_key = s3_keys.pop)
            next if bucket.object(s3_key).exists? || existing_variant.call(s3_key)
            failure_lock.synchronize { failure ||= :missing }
          end
        rescue Aws::S3::Errors::ServiceError, Seahorse::Client::NetworkingError
          failure_lock.synchronize { failure ||= :unavailable }
        rescue => e
          failure_lock.synchronize { failure ||= e }
        end
      end
      workers.each(&:join)
      raise failure if failure.is_a?(Exception)
      failure
    end

    def render_uploaded_file_error(status)
      if status == :unavailable
        render json: { success: false, message: "File storage is temporarily unavailable. Retry attaching your uploaded files." }, status: :service_unavailable
      else
        render json: {
          success: false,
          message: "One or more file URLs do not point to an uploaded file. Finish each upload with POST /v2/files/complete and attach the file_url it returns."
        }, status: :bad_request
      end
    end

    # A repeated or nested `price` (?price[]=100 or ?price[a]=b) arrives as an Array or
    # ActionController::Parameters. Product::Prices#price_cents= calls .to_i on it and
    # raises NoMethodError, which no rescue in create or update catches. Refuse it like the
    # other scalar params instead.
    def validate_price_param
      return unless params.key?(:price)

      price = params[:price]
      return if price.nil? || price.is_a?(String) || price.is_a?(Numeric)

      render_response(false, message: "price must be a number.")
    end

    def resolve_category_param
      if params.key?(:category)
        if params[:category].respond_to?(:key?) || params[:category].is_a?(Array)
          return render_response(false, message: "category must be a scalar value.")
        end

        if params[:category].present?
          if params[:taxonomy_id].present?
            return render_response(false, message: "Specify either category or taxonomy_id, not both.")
          end

          category = Discover::TaxonomyPresenter.new.category_for_path(params[:category].to_s)
          return render_response(false, message: "Invalid category.") if category.blank?

          params[:taxonomy_id] = category[:id]
          return validate_taxonomy_id_param(invalid_message: "Invalid category.")
        end
      end

      validate_taxonomy_id_param
    end

    def validate_taxonomy_id_param(invalid_message: "Invalid taxonomy_id.")
      return if params[:taxonomy_id].blank?

      if params[:taxonomy_id].respond_to?(:key?) || params[:taxonomy_id].is_a?(Array)
        return render_response(false, message: "taxonomy_id must be a scalar value.")
      end
      if !Taxonomy.exists?(params[:taxonomy_id])
        render_response(false, message: invalid_message)
      end
    rescue ActiveModel::RangeError
      render_response(false, message: "One or more numeric values are out of range.")
    end

    def set_link_id_to_id
      params[:link_id] = params[:id]
    end

    def create_permitted_params
      params.permit(
        :name, :description, :custom_permalink, :max_purchase_count,
        :customizable_price, :suggested_price_cents, :taxonomy_id
      )
    end

    def extract_rich_content_params
      return [] if !params.key?(:rich_content)

      rich_content = params[:rich_content]
      return [] if rich_content.blank?

      [*rich_content].flat_map { |page| page[:description].is_a?(Hash) ? page[:description][:content] : page[:description] }.compact
    end

    def process_rich_content(product, rich_content_array)
      return if rich_content_array.blank?

      existing_rich_contents = product.alive_rich_contents.to_a
      rich_contents_to_keep = []

      rich_content_array.each.with_index do |page, index|
        page = page.with_indifferent_access
        rich_content = existing_rich_contents.find { |c| c.external_id == page[:id] } || product.alive_rich_contents.build
        description = page[:description].respond_to?(:key?) ? page[:description][:content] : page[:description]
        description = Array.wrap(description)
        description = SaveContentUpsellsService.new(
          seller: product.user,
          content: description,
          old_content: rich_content.description || []
        ).from_rich_content
        rich_content.assign_attributes(title: page[:title].presence, description: description.presence || [], position: index)
        rich_content.layout = page[:layout] if page.key?(:layout)
        rich_content.remove_stale_dead_cross_product_file_embeds
        rich_content.save!
        rich_contents_to_keep << rich_content
      end

      (existing_rich_contents - rich_contents_to_keep).each(&:mark_deleted!)
    end

    def validate_file_embed_conflicts!(skip_variant_embeds: false)
      existing_file_ids = @product.alive_product_files.map(&:external_id)
      incoming_file_ids = (@normalized_files || []).filter_map { |f| f[:id] }
      removing_ids = existing_file_ids - incoming_file_ids
      return if removing_ids.empty?

      product_embed_ids = if @normalized_rich_content
        extract_file_embed_ids_from_params(@normalized_rich_content)
      else
        @product.alive_rich_contents.flat_map(&:embedded_product_file_ids_in_order).map { ObfuscateIds.encrypt(_1) }
      end

      variant_embed_ids = if skip_variant_embeds
        []
      else
        @product.alive_variants.flat_map { |v| v.alive_rich_contents.flat_map(&:embedded_product_file_ids_in_order) }.map { ObfuscateIds.encrypt(_1) }
      end

      all_embed_ids = (product_embed_ids + variant_embed_ids).uniq
      conflicting = removing_ids & all_embed_ids
      return if conflicting.empty?

      raise Link::LinkInvalid, "Cannot remove files still referenced in rich content: #{conflicting.join(", ")}. Remove the file embeds from rich content first, or send both changes together."
    end

    def extract_file_embed_ids_from_params(rich_content_pages)
      return [] if rich_content_pages.blank?

      rich_content_pages.flat_map do |page|
        content = unwrap_description_content(page[:description])
        next [] if content.blank?
        extract_file_ids_from_nodes(content)
      end.compact.uniq
    end

    def extract_file_ids_from_nodes(nodes)
      nodes.flat_map do |node|
        next [] unless node.respond_to?(:key?)
        ids = []
        if node[:type] == RichContent::FILE_EMBED_NODE_TYPE
          attrs = node[:attrs]
          id = attrs.dig(:id) if attrs.respond_to?(:dig)
          ids << id if id.present?
        end
        child_content = node[:content]
        ids.concat(extract_file_ids_from_nodes(Array(child_content))) if child_content.present?
        ids
      end
    end

    def build_rich_content_params
      return [] if @normalized_rich_content.blank?

      @normalized_rich_content.flat_map { |page| unwrap_description_content(page[:description]) }
    end

    def save_rich_content!
      rich_content = @normalized_rich_content || []
      existing_rich_contents = @product.alive_rich_contents.to_a
      rich_contents_to_keep = []

      rich_content.each.with_index do |page, index|
        description_content = unwrap_description_content(page[:description])
        page_id = page[:id]
        page_title = page[:title]

        record = existing_rich_contents.find { |c| c.external_id == page_id } || @product.alive_rich_contents.build
        description_content = SaveContentUpsellsService.new(seller: @product.user, content: description_content, old_content: record.description || []).from_rich_content
        record.assign_attributes(title: page_title.presence, description: description_content.presence || [], position: index)
        # An absent key keeps the page's stored layout, as the dashboard's save does.
        record.layout = page[:layout] if page.key?(:layout)
        record.remove_stale_dead_cross_product_file_embeds
        record.save!
        rich_contents_to_keep << record
      end

      removed = existing_rich_contents - rich_contents_to_keep
      retire_upsells_from_rich_contents!(removed)
      removed.each(&:mark_deleted!)
    end

    def migrate_rich_content_for_flag_change!
      if @product.has_same_rich_content_for_all_variants?
        migrate_to_shared_rich_content!
      else
        migrate_to_per_variant_rich_content!
      end
    end

    def migrate_to_shared_rich_content!
      variants_with_content = @product.alive_variants.select { |v| v.alive_rich_contents.any? }

      if @product.alive_rich_contents.any? && variants_with_content.any?
        raise Link::LinkInvalid, "Cannot switch to shared content: both product-level and variant-level content exist. Remove one side first, or send replacement rich_content in the same request."
      end

      if variants_with_content.length > 1
        canonical = canonicalize_rich_contents(variants_with_content.first)
        all_identical = variants_with_content.all? { |v| canonicalize_rich_contents(v) == canonical }
        if !all_identical
          raise Link::LinkInvalid, "Cannot switch to shared content: multiple variants have distinct content. Remove variant content first, or send replacement rich_content in the same request."
        end
      end

      source_variant = nil
      if @product.alive_rich_contents.empty? && variants_with_content.any?
        source_variant = variants_with_content.first
        source_variant.alive_rich_contents.sort_by(&:position).each_with_index do |rc, index|
          @product.alive_rich_contents.create!(title: rc.title, description: rc.description_without_stale_dead_cross_product_file_embeds, position: index, layout: rc.layout)
        end
      end

      @product.alive_variants.each do |variant|
        retire_upsells_from_rich_contents!(variant.alive_rich_contents) if variant != source_variant
        variant.alive_rich_contents.each(&:mark_deleted!)
        variant.product_files = []
      end
    end

    def clear_inactive_rich_content_side!
      if @product.has_same_rich_content_for_all_variants?
        clear_variant_rich_content!
      else
        retire_upsells_from_rich_contents!(@product.alive_rich_contents)
        @product.alive_rich_contents.each(&:mark_deleted!)
      end
    end

    def clear_variant_rich_content!(retire_upsells: true)
      @product.alive_variants.each do |variant|
        retire_upsells_from_rich_contents!(variant.alive_rich_contents) if retire_upsells
        variant.alive_rich_contents.each(&:mark_deleted!)
        variant.product_files = []
      end
    end

    def migrate_to_per_variant_rich_content!
      product_pages = @product.alive_rich_contents.sort_by(&:position)
      return if product_pages.empty?

      variants = @product.alive_variants
      if variants.empty?
        raise Link::LinkInvalid, "Cannot switch to per-variant content: the product has no variants to migrate content to."
      end

      destination_variant = variants.first
      variants.each do |variant|
        variant.alive_rich_contents.each(&:mark_deleted!)
        variant.product_files = []
      end

      created = product_pages.each_with_index.map do |rc, index|
        destination_variant.alive_rich_contents.create!(title: rc.title, description: rc.description_without_stale_dead_cross_product_file_embeds, position: index, layout: rc.layout)
      end
      file_ids = created.flat_map { _1.embedded_product_file_ids_in_order }.uniq
      destination_variant.product_files = file_ids.any? ? @product.product_files.alive.where(id: file_ids) : []

      product_pages.each(&:mark_deleted!)
    end

    def canonicalize_rich_contents(entity)
      entity.alive_rich_contents.sort_by(&:position).map do |rc|
        [rc.title, rc.layout, strip_upsell_ids(rc.description_without_stale_dead_cross_product_file_embeds)]
      end
    end

    def strip_upsell_ids_from_normalized_rich_content!
      return if @normalized_rich_content.nil?

      @normalized_rich_content = @normalized_rich_content.map do |page|
        page = page.dup
        description = unwrap_description_content(page[:description])
        page[:description] = { type: "doc", content: strip_upsell_ids(description) }
        page
      end
    end

    def strip_upsell_ids(description)
      description.map do |node|
        if node["type"] == "upsellCard" && node.dig("attrs", "id").present?
          node = node.deep_dup
          node["attrs"].delete("id")
        end
        node
      end
    end

    def check_offer_code_validity
      offer_codes = @product.product_and_universal_offer_codes
      invalid_currency_offer_codes = offer_codes.reject { |oc| oc.is_currency_valid?(@product) }.map(&:code)
      invalid_amount_offer_codes = offer_codes.reject { _1.is_amount_valid?(@product) }.map(&:code)
      all_invalid = (invalid_currency_offer_codes + invalid_amount_offer_codes).uniq
      return nil if all_invalid.empty?

      has_currency = invalid_currency_offer_codes.any?
      has_amount = invalid_amount_offer_codes.any?

      issue = if has_currency && has_amount
        "#{all_invalid.count > 1 ? "have" : "has"} currency mismatches or would discount this product below #{@product.min_price_formatted}"
      elsif has_currency
        "#{all_invalid.count > 1 ? "have" : "has"} currency #{"mismatch".pluralize(all_invalid.count)} with this product"
      else
        "#{all_invalid.count > 1 ? "discount" : "discounts"} this product below #{@product.min_price_formatted}"
      end

      "The following offer #{"code".pluralize(all_invalid.count)} #{issue}: #{all_invalid.join(", ")}. Please update #{all_invalid.length > 1 ? "them or they" : "it or it"} will not work at checkout."
    end
end
