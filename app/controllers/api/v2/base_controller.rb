# frozen_string_literal: true

class Api::V2::BaseController < ApplicationController
  after_action :log_method_use

  private
    def doorkeeper_authorize!(*scopes)
      super(*scopes, :account)
    end

    # Closure revokes the owner's tokens, but accounts closed before it did still hold theirs.
    # Both overrides are needed: the second makes Doorkeeper answer 401, not 403.
    def valid_doorkeeper_token?
      super && !resource_owner_deleted?
    end

    def doorkeeper_invalid_token_response?
      super || resource_owner_deleted?
    end

    # Client-credentials tokens have no resource owner, so they are left to the scope check.
    def resource_owner_deleted?
      doorkeeper_token&.resource_owner_id.present? && !current_resource_owner&.alive?
    end

    # Most legacy v2 endpoints intentionally accept the broad `account` scope as a fallback. New
    # endpoints with a narrower security boundary can call this immediately after
    # `doorkeeper_authorize!` to preserve the normal OAuth 401/expired-token handling while refusing
    # an otherwise-valid broad `account` token. Doorkeeper treats the requested scopes as "any of";
    # this helper keeps that behavior, but without the implicit account fallback above.
    def require_oauth_scope!(*scopes)
      return if doorkeeper_token&.scopes && scopes.any? { |scope| doorkeeper_token.scopes.include?(scope.to_s) }

      render json: { success: false, message: "This endpoint requires the #{scopes.to_sentence(last_word_connector: ' or ')} scope." }, status: :forbidden
    end

    # 403 with the standard v2 `{ success: false, message: ... }` body. Rendering from a
    # before_action halts the request, so the action never runs for inactive accounts.
    def render_account_inactive
      render json: { success: false, message: "Your account is not active." }, status: :forbidden
    end

    def fetch_product
      products = current_resource_owner.links
      @product = products.find_by_external_id(params[:link_id]) || products.find_by(unique_permalink: params[:link_id]) || error_with_object(:product, nil)
    end

    def render_response(success, result = {})
      result = result.as_json(api_scopes: doorkeeper_token.scopes)
      render json: { success: }.merge(result)
    end

    def current_resource_owner
      return unless doorkeeper_token.present?

      @current_resource_owner ||= User.find(doorkeeper_token.resource_owner_id)
    end

    # Call only after the change is saved.
    def alert_seller_of_api_change(kind, subject)
      ApiChangeAlert.record(user: current_resource_owner, application: doorkeeper_token.application, kind:, subject:)
    end

    def custom_page_change_kind(before, after)
      if before.blank?
        "page_added"
      elsif after.blank?
        "page_deleted"
      else
        "page_changed"
      end
    end

    def success_with_object(object_type, object, additional_info = {})
      if object.nil?
        render_response(true, message: "The #{object_type} was deleted successfully.")
      else
        render_response(true, { object_type => object }.merge(additional_info))
      end
    end

    # TODO we should return status code 404 Not Found when object is not found and 422 Unprocessable Entity when it's unable to be modified.
    # There's a (small) chance this will break existing integrations, but should be improved in the next version of the API.
    def error_with_object(object_name, object)
      message = if object.present?
        if object.respond_to?(:errors) && object.errors.present?
          object.errors.full_messages.to_sentence
        else
          "The #{object_name} was unable to be modified."
        end
      else
        "The #{object_name} was not found."
      end
      render_response(false, message:)
    end

    def error_with_creating_object(object_name, object = nil)
      message = if object.present?
        object.errors.full_messages.to_sentence
      else
        "The #{object_name} was unable to be created."
      end
      render_response(false, message:)
    end

    def error_400(error_output = "Invalid request.")
      output = { status: 400, error: error_output }
      render status: :bad_request, json: output
    end

    # Reject oversized custom HTML before the sanitizer parses it. Page validates
    # the same 500 KB cap, but only after Nokogiri has parsed the whole payload — a
    # cheap length check first bounds CPU on the rate-limited agent path. Shared by
    # the product and profile custom_html endpoints, which guard the same column.
    def custom_html_length_error
      value = params[:custom_html]
      return unless value.is_a?(String) && value.length > Page::MAX_CUSTOM_HTML_LENGTH

      "custom_html is too long (maximum is #{Page::MAX_CUSTOM_HTML_LENGTH} characters)."
    end

    # Validated candidate for the dry-run preview endpoints. When a root page is
    # already live, the preview validates THAT page with the new HTML swapped in
    # memory: moderation's over-budget exception keys on `persisted?` and
    # `custom_html_was`, so an unsaved stand-in would preview-reject a 1:1 image
    # swap the real write allows. Attributes are restored afterward so nothing
    # is saved.
    def validate_custom_html_preview_candidate(pageable, sanitized_html)
      live = nil
      live = pageable.page
      return Page.new(pageable:, custom_html: sanitized_html, moderation_preview: true).tap(&:validate) if live.nil?

      live.moderation_preview = true
      live.custom_html = sanitized_html
      live.validate
      live
    ensure
      if live
        live.restore_attributes
        live.moderation_preview = nil
      end
    end

    def log_method_use
      return unless current_resource_owner.present?
      return unless doorkeeper_token.present?

      Rails.logger.info("api v2 user:#{current_resource_owner.id} token:#{doorkeeper_token.id} in #{params[:controller]}##{params[:action]}")

      mark_cli_user
    end

    def mark_cli_user
      return unless request_from_cli?
      return if current_resource_owner.has_used_cli?

      mask = User.flag_mapping["flags"][:has_used_cli]
      User.where(id: current_resource_owner.id).where("flags & ? = 0", mask).update_all(["flags = flags | ?", mask])
    rescue => e
      Rails.logger.error("Failed to mark CLI user: #{e.message}")
    end

    def request_from_cli?
      request.user_agent&.match?(/\Agumroad-cli\//i)
    end

    def next_page_url(page_key)
      uri = Addressable::URI.parse(request.original_url)
      uri.query_values = (uri.query_values || {}).except("access_token", "page", "page_key").merge(page_key:)
      "#{uri.path}?#{uri.query}"
    end

    def encode_page_key(record)
      record.created_at.to_fs(:usec) + "-" + ObfuscateIds.encrypt_numeric(record.id).to_s
    end

    def decode_page_key(string)
      # Callers check `params[:page_key].present?` first, so a repeated or nested `page_key`
      # (Array or ActionController::Parameters) reaches here; answer it like any malformed key.
      raise ArgumentError unless string.is_a?(String)

      date_string, obfuscated_id = string.split("-")
      last_record_obfuscated_id = obfuscated_id.to_i
      raise ArgumentError if last_record_obfuscated_id == 0
      [Time.zone.parse(date_string.gsub(/(\d{6})\z/, '.\1')), ObfuscateIds.decrypt_numeric(last_record_obfuscated_id).to_i]
    end

    def pagination_info(record)
      next_page_key = encode_page_key(record)
      {
        next_page_key:,
        next_page_url: next_page_url(next_page_key)
      }
    end

    def unwrap_description_content(description)
      return [] if blank_description_content?(description)

      content = description.respond_to?(:key?) ? description[:content] : description
      content.is_a?(Array) ? content : []
    end

    # Blank means the caller described an empty page: nil, "", [], or a { content: } wrapper whose
    # content is nil, "" or []. Anything else that is not an array of content nodes — a hash with
    # no :content key, a non-blank non-array content, or a node that is not an object — is
    # malformed and is rejected by rich_content_validation_error: coercing it to [] would
    # overwrite the page's existing content with nothing and report success.
    def blank_description_content?(description)
      return description.blank? unless description.respond_to?(:key?)

      description.key?(:content) && description[:content].blank?
    end

    # First validation error for normalized rich_content pages, or nil. Call it on the output of
    # normalize_params_recursively, where a numeric-keyed hash (an empty one included) has already
    # become an Array in a spot that expects a JSON object.
    def rich_content_validation_error(pages)
      pages.each do |page|
        return "rich_content must be an array of content page objects." unless page.respond_to?(:key?)
        next unless page.key?(:description)

        description = page[:description]
        next if blank_description_content?(description)

        if description.respond_to?(:key?)
          content = description[:content]
          return "rich_content description content must be an array." unless content.is_a?(Array)
        elsif description.is_a?(Array)
          content = description
        else
          return "Each rich_content page description must be a JSON object or array."
        end

        content.each do |node|
          if (node_error = rich_content_node_error(node))
            return node_error
          end
        end
      end
      nil
    end

    def rich_content_node_error(node)
      return "Each rich_content content node must be a JSON object." unless node.respond_to?(:key?)
      return "Each rich_content node attrs must be a JSON object." unless node[:attrs].nil? || node[:attrs].respond_to?(:key?)

      marks = node[:marks]
      unless marks.nil? || marks.is_a?(Array)
        return "Each rich_content node marks must be an array of JSON objects."
      end
      marks&.each do |mark|
        return "Each rich_content node marks must be an array of JSON objects." unless mark.respond_to?(:key?)
        return "Each rich_content node marks attrs must be a JSON object." unless mark[:attrs].nil? || mark[:attrs].respond_to?(:key?)
      end

      nested = node[:content]
      return nil if nested.nil?
      return "Each rich_content content node must be a JSON object." unless nested.is_a?(Array)

      nested.each do |child|
        if (child_error = rich_content_node_error(child))
          return child_error
        end
      end
      nil
    end

    def retire_upsells_from_rich_contents!(rich_contents)
      upsell_ids = rich_contents.flat_map do |rc|
        rc.description.filter_map { |node| node["type"] == "upsellCard" ? node.dig("attrs", "id") : nil }
      end
      return if upsell_ids.empty?

      current_resource_owner.upsells.by_external_ids(upsell_ids).find_each do |upsell|
        upsell.owned_offer_code&.mark_deleted!
        upsell.mark_deleted!
      end
    end

    def normalize_params_recursively(obj)
      case obj
      when ActionController::Parameters
        normalize_params_recursively(obj.to_unsafe_h)
      when Hash
        if obj.keys.all? { |k| k.to_s.match?(/\A\d+\z/) }
          obj.sort_by { |k, _| k.to_i }.map { |_, v| normalize_params_recursively(v) }
        else
          obj.transform_values { |v| normalize_params_recursively(v) }.with_indifferent_access
        end
      when Array
        obj.map { |v| normalize_params_recursively(v) }
      else
        obj
      end
    end
end
