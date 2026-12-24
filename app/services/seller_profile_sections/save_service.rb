# frozen_string_literal: true

class SellerProfileSections::SaveService
  # Raised when a Pages save would overwrite another editor's change to an add-new-products
  # section's product list. The controller answers it with the same "reload and try again" message
  # a stale profile version gets.
  StaleProductsListError = Class.new(StandardError)

  def initialize(seller:)
    @seller = seller
  end

  # keep_products_after: a stale editor snapshot must not drop products an import auto-added to an
  # add-new-products section since the editor loaded (ids above this limit).
  # guard_products_list: the caller is the Pages editor, whose form carries the version of each
  # section's product list it loaded. See .products_list_conflict?.
  def upsert!(attributes, keep_products_after: nil, guard_products_list: false)
    section = attributes[:id].present? ? seller.seller_profile_sections.find_by_external_id(attributes[:id]) : nil
    section ? update!(section, attributes, allow_shown_posts: true, keep_products_after:, guard_products_list:) : create!(attributes)
  end

  def create!(attributes)
    attributes = attributes.except(:id, :displayed_posts, :shown_products_version)
    section_class = section_class_for(attributes[:type])
    attributes = attributes.merge(type: section_class.name)
    ensure_section_fields!(section_class, attributes)
    attributes = decrypt_ids(attributes)
    attributes = derive_hide_header(attributes)
    if attributes[:text].present? && section_class == SellerProfileRichTextSection
      attributes[:text][:content] = process_text(attributes[:text][:content])
    end
    seller.seller_profile_sections.create!(attributes)
  end

  # The legacy per-section endpoint (ProfileSectionsController) intentionally does not allow
  # mutating shown_posts on update, while the new batched profile editor does. Callers opt in
  # via allow_shown_posts so both share this persistence path.
  def update!(section, attributes, allow_shown_posts: false, keep_products_after: nil, guard_products_list: false)
    list_version = attributes[:shown_products_version]
    excepted = [:id, :type, :product_id, :shown_products_version]
    excepted.push(:shown_posts, :displayed_posts) unless allow_shown_posts
    attributes = attributes.except(*excepted)
    ensure_section_fields!(section.class, attributes.except(:displayed_posts))
    attributes = decrypt_ids(attributes)
    attributes = derive_hide_header(attributes)
    attributes = keep_posts_not_displayed(section, attributes) if allow_shown_posts
    if guard_products_list && self.class.products_list_conflict?(section:, attributes:, submitted_ids: attributes[:shown_products], limit: keep_products_after, list_version:)
      raise StaleProductsListError
    end
    attributes = keep_auto_added_products(section, attributes, keep_products_after)
    if attributes[:text].present? && section.is_a?(SellerProfileRichTextSection)
      attributes[:text][:content] = process_text(attributes[:text][:content], section.json_data["text"]["content"] || [])
    end
    section.update!(attributes)
    section
  end

  # An add-new-products section's list is deliberately left out of the profile fingerprint: a
  # partner import rewrites it on every product it creates, which would otherwise invalidate every
  # open Pages editor for as long as the import runs. That leaves this one field as the only part of
  # a Pages save two editors can fight over without the version check noticing, so the editor sends
  # back the version of each list it loaded and the save is refused when the section no longer holds
  # that list.
  #
  # Ids above `limit` (the newest product id when the editor loaded) are an import's appends and are
  # ignored on both sides. A save carrying no version cannot tell an untick from an append, so it is
  # refused whenever it would drop a product the editor could have known: staying silent here drops
  # seller-visible products, which is the failure this whole path exists to prevent.
  def self.products_list_conflict?(section:, attributes:, submitted_ids:, limit:, list_version: nil)
    return false unless section.is_a?(SellerProfileProductsSection)
    return false unless attributes.key?(:shown_products)
    # Turning the toggle off hands the list back to the seller, and the flag itself is part of the
    # fingerprint, so a concurrent editor doing the same is already rejected by the version check.
    return false unless attributes.fetch(:add_new_products, section.add_new_products)

    current = Array(section.shown_products)
    known_now = limit.present? ? current.select { _1 <= limit.to_i } : current
    return list_version != SellerProfileProductsSection.products_version(known_now) if list_version.present?

    (known_now - Array(submitted_ids)).any?
  end

  private
    attr_reader :seller

    # The section header is the single source of truth for whether the name shows:
    # a blank header hides it, a present header shows it. Keep the persisted hide_header
    # flag derived from the header so the public renderer and API stay consistent even
    # though the editor no longer exposes a separate toggle.
    def derive_hide_header(attributes)
      return attributes unless attributes.key?(:header)
      attributes.merge(hide_header: attributes[:header].blank?)
    end

    # shown_posts only covers the posts the editor displayed, so keep the section's other alive ids.
    # Editors loaded before displayed_posts existed displayed published posts only.
    def keep_posts_not_displayed(section, attributes)
      displayed = attributes[:displayed_posts]
      attributes = attributes.except(:displayed_posts)
      return attributes unless section.is_a?(SellerProfilePostsSection) && attributes.key?(:shown_posts)
      submitted = Array(attributes[:shown_posts]).map(&:to_i)
      not_displayed = Array(section.shown_posts).map(&:to_i) - submitted - Array(displayed).map(&:to_i)
      keepable = displayed.nil? ? seller.installments.alive.not_published : seller.installments.alive
      kept_ids = not_displayed & keepable.where(id: not_displayed).pluck(:id)
      kept_ids.empty? ? attributes : attributes.merge(shown_posts: Array(attributes[:shown_posts]) + kept_ids)
    end

    # An add-new-products section is rewritten by every product a partner import creates, so the
    # editor's snapshot can miss products added after it loaded. Keep those (ids above the limit
    # the editor knew); products the seller unticked were known at load and still drop out.
    def keep_auto_added_products(section, attributes, limit)
      return attributes if limit.blank? || !attributes.key?(:shown_products) || !section.is_a?(SellerProfileProductsSection)
      return attributes unless attributes.fetch(:add_new_products, section.add_new_products)
      added_since_load = Array(section.shown_products).select { _1 > limit.to_i } - Array(attributes[:shown_products])
      added_since_load.empty? ? attributes : attributes.merge(shown_products: Array(attributes[:shown_products]) + added_since_load)
    end

    # GUMROAD-2HM: a create request carries every permitted section field, whichever type the
    # section is, and the json_schema setters exist only on the type that owns each field. Passing
    # another type's field to create!/update! raised ActiveModel::UnknownAttributeError (a
    # NoMethodError) inside ActiveRecord's attribute writer, which the controllers do not rescue:
    # a 500 instead of a validation error. Reject the field by name before assigning anything.
    def ensure_section_fields!(section_class, attributes)
      record = section_class.new
      unknown = attributes.keys.map(&:to_s).reject { |field| record.respond_to?(:"#{field}=") }
      return if unknown.empty?

      unknown.each { |field| record.errors.add(:base, "#{field} is not a field of this section") }
      raise ActiveRecord::RecordInvalid.new(record)
    end

    # The type names the STI subclass whose fields the payload may carry. A blank type is the
    # column default (a products section). The STI base class and unknown names are rejected the
    # same way ActiveRecord rejects them, so the controllers answer 422 "Invalid section type".
    def section_class_for(type)
      name = SellerProfileSection.type_for_attribute("type").cast(type.presence || SellerProfileSection.column_defaults["type"])
      section_class = SellerProfileSection.sti_class_for(name)
      raise ActiveRecord::SubclassNotFound, "Invalid section type: #{name}" unless section_class < SellerProfileSection

      section_class
    end

    def decrypt_ids(attributes)
      attributes[:shown_products]&.map! { ObfuscateIds.decrypt(_1) }
      attributes[:shown_posts]&.map! { ObfuscateIds.decrypt(_1) }
      attributes[:displayed_posts]&.map! { ObfuscateIds.decrypt(_1) }
      attributes[:shown_wishlists]&.map! { ObfuscateIds.decrypt(_1) }
      attributes[:product_id] = ObfuscateIds.decrypt(attributes[:product_id]) if attributes[:product_id].present?
      attributes[:featured_product_id] = ObfuscateIds.decrypt(attributes[:featured_product_id]) if attributes[:featured_product_id].present?
      attributes
    end

    def process_text(content, old_content = [])
      SaveContentUpsellsService.new(seller:, content:, old_content:).from_rich_content
    end
end
