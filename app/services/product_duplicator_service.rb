# frozen_string_literal: true

class ProductDuplicatorService
  REDIS_STORAGE_NS = Redis::Namespace.new(:product_duplicator_service, redis: $redis)
  private_constant :REDIS_STORAGE_NS

  TIMEOUT_FOR_DUPLICATE_PRODUCT_CACHE = 10.minutes
  private_constant :TIMEOUT_FOR_DUPLICATE_PRODUCT_CACHE

  DUPLICATING = "product_duplicating"
  DUPLICATED = "product_duplicated"
  DUPLICATION_FAILED = "product_duplication_failed"

  attr_reader :product, :duplicated_product

  def initialize(product_id)
    @product = Link.find(product_id)

    # Maintains a mapping of original product file external IDs and
    # the new product file external IDs like:
    # { "old_product_file_external_id" => "new_product_file_external_id" }
    @product_file_external_ids_mapping = {}
  end

  def duplicate
    ApplicationRecord.connected_to(role: :writing) do
      ApplicationRecord.connection.transaction do
        @duplicated_product = product.dup
        duplicated_product.sales_count_for_inventory_cache = 0
        duplicated_product.unique_permalink = nil
        duplicated_product.send(:set_unique_permalink)
        duplicated_product.custom_permalink = nil
        duplicated_product.name = "#{product.name} (copy)"
        duplicated_product.price_cents = product.price_cents
        duplicated_product.rental_price_cents = product.rental_price_cents if product.rental_price_cents.present?
        duplicated_product.is_collab = false
        # `product.dup` copies the whole flags column, but this one describes a row the copy does
        # not get: no Community is created for the copy, so carrying it left the copy advertising a
        # chat with no starter, and `Link#toggle_community_chat!` would not repair it on re-save.
        # `is_unpublished_by_admin` deliberately still rides along: it is what stops a seller
        # laundering a Gumroad takedown by duplicating the product.
        duplicated_product.community_chat_enabled = false
        mark_duplicate_product_as_draft
        duplicated_product.is_duplicating = false
        enforce_one_coffee_per_user!
        duplicated_product.save!(validate: false) # Skip validations since the duplicated product may have invalid state (e.g. missing required fields) that will be fixed by subsequent duplication steps

        duplicate_prices
        duplicate_asset_previews
        duplicate_thumbnail
        duplicate_product_files # Copy product files before copying the variants and skus.
        duplicate_public_product_files
        duplicate_rich_content(original_entity: product, duplicate_entity: duplicated_product)
        duplicate_offer_codes
        duplicate_product_taggings
        duplicate_skus # Copy skus before variant categories and variants
        duplicate_variant_categories_and_variants
        duplicate_preorder_link
        duplicate_third_party_analytics
        duplicate_shipping_destinations
        duplicate_shipping_exclusions
        duplicate_refund_policy
        duplicate_profile_sections
        duplicate_bundle_products
      end

      # Post process Asset Previews if product was persisted from outside the transaction
      post_process_attachments

      set_recently_duplicated_product

      duplicated_product.reload
    end
  rescue => e
    error_message = e.is_a?(ActiveRecord::RecordInvalid) ? e.record.errors.full_messages.first : e.message
    store_duplication_error(error_message)
    raise
  end

  def recently_duplicated_product
    duplicated_product_id = REDIS_STORAGE_NS.get(product.id)
    Link.where(id: duplicated_product_id).first
  end

  def store_duplication_error(message)
    REDIS_STORAGE_NS.setex("error:#{product.id}", TIMEOUT_FOR_DUPLICATE_PRODUCT_CACHE, message)
  end

  def recently_failed_error_message
    REDIS_STORAGE_NS.get("error:#{product.id}")
  end

  private
    attr_reader :product_file_external_ids_mapping

    def set_recently_duplicated_product
      REDIS_STORAGE_NS.setex(product.id, TIMEOUT_FOR_DUPLICATE_PRODUCT_CACHE, duplicated_product.id)
    end

    def mark_duplicate_product_as_draft
      duplicated_product.draft = true
      # The copy has never been live, so it must not inherit the source's first-live date.
      duplicated_product.first_published_at = nil
      duplicated_product.purchase_disabled_at = Time.current
    end

    def enforce_one_coffee_per_user!
      return unless duplicated_product.native_type == Link::NATIVE_TYPE_COFFEE
      return if duplicated_product.archived? || duplicated_product.deleted_at.present?
      return unless product.user.links.visible_and_not_archived.where(native_type: Link::NATIVE_TYPE_COFFEE).exists?

      duplicated_product.errors.add(:base, "You can only have one coffee product.")
      raise ActiveRecord::RecordInvalid.new(duplicated_product)
    end

    def duplicate_prices
      duplicated_product.prices.each(&:mark_deleted!) # Delete the default prices that are associated with the product on creation. Ref: Product::Prices.associate_price.
      product.prices.alive.each do |price|
        new_price = price.dup
        new_price.link = duplicated_product
        new_price.save!
      end
    end

    def duplicate_asset_previews
      product.asset_previews.alive.in_order.each do |asset_preview|
        new_asset_preview = asset_preview.dup
        new_asset_preview.link = duplicated_product
        new_asset_preview.file.attach duped_blob(asset_preview.file) if asset_preview.file.attached?
        new_asset_preview.save!
      end
    end

    def duplicate_thumbnail
      return unless product.thumbnail.present?

      new_thumbnail = product.thumbnail.dup
      new_thumbnail.product = duplicated_product
      new_thumbnail.file.attach duped_blob(product.thumbnail.file) if product.thumbnail.file.attached?
      new_thumbnail.file.analyze
      new_thumbnail.save!
    end

    def post_process_attachments
      return unless duplicated_product.present?

      duplicated_product.asset_previews.each do |asset_preview|
        asset_preview.file.analyze if asset_preview.file.attached?
      end

      return unless duplicated_product.thumbnail.present?

      duplicated_product.thumbnail.file.analyze if duplicated_product.thumbnail.file.attached?
    end

    def duped_blob(file)
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(file.download), filename: file.filename, content_type: file.content_type)
      blob.analyze
      blob
    end

    def duplicate_product_files
      product_folder_ids_mapping = {}

      product.product_folders.alive.each do |product_folder|
        new_product_folder = product_folder.dup
        new_product_folder.link = duplicated_product
        new_product_folder.save!

        product_folder_ids_mapping[product_folder.id] = new_product_folder.id
      end

      product.product_files.alive.each do |product_file|
        new_product_file = product_file.dup
        new_product_file.link = duplicated_product
        new_product_file.is_linked_to_existing_file = true
        new_product_file.folder_id = product_folder_ids_mapping[product_file.folder_id]

        product_file.transcoded_videos.alive.each do |transcoded_video|
          new_transcoded_video = transcoded_video.dup
          # Only the original submission counts toward the GRMC stall alert.
          new_transcoded_video.via_grmc = false
          new_transcoded_video.streamable = new_product_file
          new_transcoded_video.link = duplicated_product
          new_transcoded_video.save!

          # The original file can disappear before its retry runs.
          if new_transcoded_video.waiting_for_grmc?
            ActiveRecord.after_all_transactions_commit { TranscodeVideoForStreamingWorker.schedule_grmc_retry(new_transcoded_video) }
          end
        end

        product_file.subtitle_files.each do |subtitle_file|
          new_subtitle_file = subtitle_file.dup
          new_subtitle_file.product_file = new_product_file
          new_subtitle_file.save!
        end

        if product_file.dropbox_file
          new_dropbox_file = product_file.dropbox_file.dup
          new_dropbox_file.product_file = new_product_file
          new_dropbox_file.link = duplicated_product
          new_dropbox_file.save!
        end

        new_product_file.save!

        @product_file_external_ids_mapping[product_file.external_id] = new_product_file.external_id
      end
    end

    def duplicate_public_product_files
      public_files = product.public_files.alive.with_attached_file
      description = duplicated_product.description
      doc = Nokogiri::HTML.fragment(description)

      doc.css("public-file-embed").each do |embed_node|
        id = embed_node.attr("id")
        if id.blank?
          embed_node.remove
          next
        end

        public_file = public_files.find { _1.public_id == id }
        if public_file.present?
          new_public_file = public_file.dup
          new_public_file.file.attach(public_file.file.blob)
          new_public_file.resource = duplicated_product
          new_public_file.public_id = PublicFile.generate_public_id
          new_public_file.save!

          embed_node.set_attribute("id", new_public_file.public_id)
        else
          embed_node.remove
        end
      end

      duplicated_product.description = doc.to_html
      duplicated_product.save!(validate: false) # Skip validations to persist the updated description with remapped public file IDs without triggering unrelated validation failures
    end

    def duplicate_offer_codes
      duplicated_product.offer_codes = product.offer_codes
    end

    def duplicate_product_taggings
      product.product_taggings.each do |product_tagging|
        new_product_tagging = product_tagging.dup
        new_product_tagging.product = duplicated_product
        new_product_tagging.save!
      end
    end

    def duplicate_variant_categories_and_variants
      if product.is_tiered_membership || product.native_type == Link::NATIVE_TYPE_CALL
        default_category = duplicated_product.variant_categories.alive.first
        default_category&.mark_deleted!
      end

      call_has_durations = product.native_type == Link::NATIVE_TYPE_CALL && product.alive_variants.exists?
      product.variant_categories.each do |variant_category|
        new_variant_category = variant_category.dup
        new_variant_category.link = duplicated_product
        if call_has_durations && variant_category.alive? && variant_category.alive_variants.empty?
          new_variant_category.deleted_at = Time.current
        end
        new_variant_category.save!
        variant_category.variants.each do |variant|
          new_variant = variant.dup
          new_variant.sales_count_for_inventory_cache = 0
          new_variant.variant_category = new_variant_category
          new_variant.apply_price_changes_to_existing_memberships = false
          new_variant.subscription_price_change_effective_date = nil
          new_variant.subscription_price_change_message = nil
          duplicate_variant_product_files(original_variant: variant, duplicate_variant: new_variant)
          variant.skus.each do |sku|
            new_sku = duplicated_product.skus.where(name: sku.name).first
            new_variant.skus << new_sku
          end
          new_variant.save!

          duplicate_rich_content(original_entity: variant, duplicate_entity: new_variant)
        end
      end
    end

    def duplicate_skus
      product.skus.each do |sku|
        new_sku = sku.dup
        new_sku.sales_count_for_inventory_cache = 0
        new_sku.link = duplicated_product
        new_sku.apply_price_changes_to_existing_memberships = false
        new_sku.subscription_price_change_effective_date = nil
        new_sku.subscription_price_change_message = nil
        duplicate_variant_product_files(original_variant: sku, duplicate_variant: new_sku)
        new_sku.save!
      end
    end

    def duplicate_variant_product_files(original_variant:, duplicate_variant:)
      original_variant.product_files.alive.each do |product_file|
        duplicate_product_file_external_id = product_file_external_ids_mapping[product_file.external_id]
        next if duplicate_product_file_external_id.blank?

        duplicate_product_file = ProductFile.find_by_external_id(duplicate_product_file_external_id)
        next if duplicate_product_file.blank?

        duplicate_variant.product_files << duplicate_product_file
      end
    end

    def duplicate_preorder_link
      return unless product.preorder_link

      new_preorder_link = product.preorder_link.dup
      new_preorder_link.link = duplicated_product
      new_preorder_link.release_at = 1.month.from_now if new_preorder_link.release_at <= 24.hours.from_now
      new_preorder_link.save!
    end

    def duplicate_third_party_analytics
      product.third_party_analytics.each do |third_party_analytic|
        new_third_party_analytic = third_party_analytic.dup
        new_third_party_analytic.link = duplicated_product
        new_third_party_analytic.save!
      end
    end

    def duplicate_shipping_destinations
      product.shipping_destinations.each do |shipping_destination|
        new_shipping_destination = shipping_destination.dup
        new_shipping_destination.link = duplicated_product
        new_shipping_destination.save!
      end
    end

    def duplicate_shipping_exclusions
      product.shipping_exclusions.each do |shipping_exclusion|
        duplicated_product.shipping_exclusions.create!(country_code: shipping_exclusion.country_code)
      end
    end

    def duplicate_refund_policy
      return unless product.product_refund_policy.present?

      new_refund_policy = product.product_refund_policy.dup
      new_refund_policy.product = duplicated_product
      new_refund_policy.save!
    end

    # `duplicated_product.dup` copies the `sections` json array verbatim, but the ids in it
    # point at the source product's own SellerProfileSection rows (scoped via product_id), so
    # they never match anything scoped to the duplicate and the section silently renders empty.
    def duplicate_profile_sections
      return if product.sections.blank?

      section_id_mapping = product.seller_profile_sections.each_with_object({}) do |section, mapping|
        new_section = section.dup
        new_section.product = duplicated_product
        new_section.save!
        mapping[section.id] = new_section.id
      end

      duplicated_product.sections = product.sections.filter_map { |id| section_id_mapping[id] }
      duplicated_product.save!(validate: false)
    end

    # A bundle's Contents list is BundleProduct rows keyed on the bundle, so nothing about the link's
    # own attributes carries them over; the members stay shared links. Saving skips validation because
    # an unversioned member that later gained versions fails `versioned_product_has_variant`.
    def duplicate_bundle_products
      product.bundle_products.alive.in_order.each do |bundle_product|
        new_bundle_product = duplicated_product.bundle_products.build(
          product: bundle_product.product,
          variant: bundle_product.variant,
          quantity: bundle_product.quantity,
          position: bundle_product.position
        )
        new_bundle_product.save!(validate: false)
      end
    end

    def duplicate_rich_content(original_entity:, duplicate_entity:)
      original_entity.alive_rich_contents.find_each do |original_entity_rich_content|
        duplicate_entity_rich_content = original_entity_rich_content.dup
        duplicate_entity_rich_content.entity = duplicate_entity
        duplicate_entity_rich_content.description = remap_file_embed_ids_in_rich_content(original_entity_rich_content.description_without_stale_dead_cross_product_file_embeds)
        duplicate_entity_rich_content.save!
      end
    end

    def remap_file_embed_ids_in_rich_content(content)
      Array(content).filter_map do |node|
        if node["type"] == "fileEmbed"
          old_external_id = node.dig("attrs", "id")
          next node if old_external_id.blank?

          new_external_id = product_file_external_ids_mapping[old_external_id]
          next nil if new_external_id.blank?

          node["attrs"]["id"] = new_external_id
          node
        elsif node["content"].is_a?(Array)
          node.merge("content" => remap_file_embed_ids_in_rich_content(node["content"]))
        else
          node
        end
      end
    end
end
