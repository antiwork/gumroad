# frozen_string_literal: true

class RichContent < ApplicationRecord
  include Deletable, ExternalId, Versionable

  has_paper_trail

  FILE_EMBED_NODE_TYPE = "fileEmbed"
  FILE_EMBED_GROUP_NODE_TYPE = "fileEmbedGroup"
  ORDERED_LIST_NODE_TYPE = "orderedList"
  BULLET_LIST_NODE_TYPE = "bulletList"
  LIST_ITEM_NODE_TYPE = "listItem"
  BLOCKQUOTE_NODE_TYPE = "blockquote"
  BUTTON_NODE_TYPE = "button"
  LICENSE_KEY_NODE_TYPE = "licenseKey"
  POSTS_NODE_TYPE = "posts"
  SHORT_ANSWER_NODE_TYPE = "shortAnswer"
  LONG_ANSWER_NODE_TYPE = "longAnswer"
  FILE_UPLOAD_NODE_TYPE = "fileUpload"
  MORE_LIKE_THIS_NODE_TYPE = "moreLikeThis"
  REVIEW_CARD_NODE_TYPE = "reviewCard"
  UPSELL_CARD_NODE_TYPE = "upsellCard"
  CUSTOM_FIELD_NODE_TYPES = [SHORT_ANSWER_NODE_TYPE, LONG_ANSWER_NODE_TYPE, FILE_UPLOAD_NODE_TYPE].freeze
  COMMON_CONTAINER_NODE_TYPES = [ORDERED_LIST_NODE_TYPE, BULLET_LIST_NODE_TYPE, LIST_ITEM_NODE_TYPE, BLOCKQUOTE_NODE_TYPE].freeze
  FILE_EMBED_CONTAINER_NODE_TYPES = [FILE_EMBED_GROUP_NODE_TYPE, *COMMON_CONTAINER_NODE_TYPES].freeze

  LAYOUT_LIST = "list"
  LAYOUT_GRID = "grid"
  LAYOUTS = [LAYOUT_LIST, LAYOUT_GRID].freeze

  # Nodes that occupy space in the editor but do not, by themselves, mean the
  # buyer receives anything. Each one is a single click to insert and costs the
  # seller no work, so their presence proves nothing about what was written or
  # attached. Two reasons a node lands here:
  #
  # It renders content fetched from elsewhere, and that elsewhere can be empty —
  # in which case the buyer opens the page and sees nothing at all:
  #
  #   - `posts` renders the product's published posts, and renders nothing when
  #     the seller has published none,
  #   - `fileEmbed` / `fileEmbedGroup` render an uploaded file, and render
  #     nothing once that file is deleted or was never finished uploading,
  #   - `reviewCard` renders one of the product's reviews, and renders nothing
  #     when that review can't be fetched.
  #
  # Or it points at something other than this listing's deliverable, so it can't
  # stand in for one no matter how well it renders:
  #
  #   - `moreLikeThis` renders other listings Gumroad recommends,
  #   - `upsellCard` advertises another product the buyer could also buy,
  #   - the custom-field nodes (`shortAnswer`, `longAnswer`, `fileUpload`) are
  #     form inputs that ask the BUYER for something rather than giving them
  #     anything.
  #
  # Callers that need "did the seller put something here themselves" (rather than
  # "does the editor show a block here") pass this to `has_body_content?`.
  NODE_TYPES_WITHOUT_OWN_CONTENT = [
    POSTS_NODE_TYPE,
    FILE_EMBED_NODE_TYPE,
    FILE_EMBED_GROUP_NODE_TYPE,
    REVIEW_CARD_NODE_TYPE,
    MORE_LIKE_THIS_NODE_TYPE,
    UPSELL_CARD_NODE_TYPE,
    *CUSTOM_FIELD_NODE_TYPES
  ].freeze

  DESCRIPTION_JSON_SCHEMA = {
    type: "array",
    items: { "$ref": "#/$defs/content" },

    "$defs": {
      content: {
        type: "object",
        properties: {
          type: { type: "string" },
          attrs: { type: "object", additionalProperties: true },
          content: { type: "array", items: { "$ref": "#/$defs/content" } },
          marks: {
            type: "array",
            items: {
              type: "object",
              properties: {
                type: { type: "string" },
                attrs: { type: "object", additionalProperties: true }
              },
              required: ["type"],
              additionalProperties: true
            }
          },
          text: { type: "string" }
        },
        additionalProperties: true
      }
    }
  }

  # Link and button hrefs may use any URL scheme — custom app schemes like `myapp://activate` are
  # supported on purpose so sellers can deep-link buyers into their own app — except the ones below,
  # which either execute script or read local resources in the buyer's browser. Content pages render
  # on Gumroad-owned domains, so a seller must never be able to store one of these. The editor blocks
  # them client-side too (validateUrl in app/javascript/components/RichTextEditor.tsx); this is the
  # backstop for anything writing rich content through the API.
  BLOCKED_HREF_SCHEMES = %w[javascript data vbscript file blob].freeze
  LINK_NODE_TYPES = ["link", "tiptap-link", BUTTON_NODE_TYPE].freeze
  # Not every node keeps its click-through URL under `attrs.href`. An image stores it in
  # `attrs.link` and a media embed in `attrs.url`, and both renderers turn that value straight into
  # an anchor's `href` on the content page, so all of them need the same scheme check. Keep this map
  # in sync whenever a node type starts rendering a seller-supplied URL as a link.
  URL_ATTRS_BY_NODE_TYPE = {
    "link" => "href",
    "tiptap-link" => "href",
    BUTTON_NODE_TYPE => "href",
    "image" => "link",
    "mediaEmbed" => "url",
  }.freeze

  belongs_to :entity, polymorphic: true, optional: true

  validates :entity, presence: true
  validates :description, json: { schema: DESCRIPTION_JSON_SCHEMA, message: :invalid }
  validate :file_embed_ids_are_strings, if: :will_save_change_to_description?
  validate :embedded_files_belong_to_product, if: :will_save_change_to_description?
  validate :link_hrefs_use_permitted_schemes, if: :will_save_change_to_description?
  validate :layout_is_known

  # Link queues the backfill on the product's is_licensed false -> true transition, which a version
  # that gains the block after its siblings never sees — the product is already licensed. Queue it
  # from the page instead. The worker is idempotent and skips content without a block.
  after_commit :enqueue_license_backfill, on: %i[create update]

  # Pages saved before the column existed hold NULL and keep the one-column list.
  def layout = self[:layout] == LAYOUT_GRID ? LAYOUT_GRID : LAYOUT_LIST

  # The default is stored as NULL, so an editor save that sends "list" for an untouched page leaves
  # the row clean: no updated_at bump for the stale-write guard to trip on, no paper_trail version.
  def layout=(value)
    super(value.presence == LAYOUT_LIST ? nil : value.presence)
  end

  def grid? = layout == LAYOUT_GRID

  def embedded_product_file_ids_in_order
    embedded_product_file_ids_in(description)
  end

  # True when the page carries anything a buyer could actually see. A page whose
  # description is only empty structural nodes (e.g. a single bare paragraph —
  # the shape the editor creates as a blank placeholder) has no content, unless
  # the seller gave the page a title: a titled page renders its title in the
  # page list, so it is seller-authored work even with an empty body. This
  # matters for content resolution: an empty product-level placeholder page must
  # not make the product look like it has product-level content, which would
  # hide the real variant-level content from buyers.
  def has_editor_content?
    return true if title.present?

    has_body_content?
  end

  # Whether the page body itself renders something for the buyer. Unlike
  # `has_editor_content?` this ignores the page title: a titled but otherwise
  # empty page shows up in the buyer's page list, which is enough to say the
  # seller did some work, but it is not something the buyer can read.
  #
  # `excluding_node_types:` drops node types from the walk entirely, for callers
  # that need a stricter answer than "the editor shows something here". See
  # NODE_TYPES_WITHOUT_OWN_CONTENT for the set the moderation code passes and
  # why.
  def has_body_content?(excluding_node_types: [])
    self.class.has_body_content?(description, excluding_node_types:)
  end

  def self.has_body_content?(description, excluding_node_types: [])
    description.present? && description.any? { node_has_content?(_1, excluding_node_types:) }
  end

  def owning_product
    entity.is_a?(Link) ? entity : entity.try(:link)
  end

  def cross_product_file_embed_ids(nodes = description)
    embedded_ids = embedded_product_file_ids_in(nodes)
    return [] if embedded_ids.empty?

    product = owning_product
    return [] if product.nil?

    ProductFile.where(id: embedded_ids).where.not(link_id: product.id).pluck(:id)
  end

  # Cross-product embeds split by whether the file they point at is still alive.
  #
  # A soft-deleted foreign file delivers nothing: the editor renders its embed as
  # nothing at all, so there is no node for the seller to click and remove. Those
  # are dead content and get dropped at product-save boundaries (see
  # #remove_stale_dead_cross_product_file_embeds).
  # An alive foreign file is the case #5416 was written to stop, and it stays a
  # hard validation failure. It may still be content the seller meant to include,
  # so silently deleting it would discard that intent.
  def cross_product_file_embeds_by_liveness(nodes = description)
    foreign_ids = cross_product_file_embed_ids(nodes)
    return { alive: [], dead: [] } if foreign_ids.empty?

    alive_ids = ProductFile.alive.where(id: foreign_ids).pluck(:id)
    { alive: alive_ids, dead: foreign_ids - alive_ids }
  end

  def self.decrypt_file_embed_id(raw_id)
    ObfuscateIds.decrypt(raw_id) if raw_id.is_a?(String) && raw_id.present?
  end

  def self.reject_file_embeds(nodes, product_file_ids)
    Array(nodes).filter_map do |node|
      if node["type"] == FILE_EMBED_NODE_TYPE
        raw_id = node.dig("attrs", "id")
        decrypted_id = decrypt_file_embed_id(raw_id)
        next if decrypted_id.present? && product_file_ids.include?(decrypted_id)
        node
      elsif node["content"].is_a?(Array) && node["type"].in?(FILE_EMBED_CONTAINER_NODE_TYPES)
        remaining = reject_file_embeds(node["content"], product_file_ids)
        next if node["type"] == FILE_EMBED_GROUP_NODE_TYPE && remaining.empty?
        node.merge("content" => remaining)
      else
        node
      end
    end
  end

  # Product-save paths call this after assigning the submitted description and
  # before saving. It deliberately is not an Active Record callback: cleanup of
  # legacy data must happen only at the save boundaries that opted into it.
  #
  # For an existing page, only file ids already present in its stored
  # description are eligible. A new destination page may instead receive ids
  # proven to come from another stored page in the same product. The dashboard
  # needs that narrow exception when it moves a page between shared and
  # per-version content or copies one version's pages to another; both flows
  # create destination records. A new page without that server-verified
  # provenance still fails ownership validation rather than silently
  # discarding input.
  #
  # Returns the external ids it removed so an interactive caller can reconcile
  # its in-memory document with the value that was actually saved. Without
  # that, the editor resubmits the invisible node and its next save fails.
  def remove_stale_dead_cross_product_file_embeds(legacy_dead_file_ids: [])
    removable_ids = persisted? ? stored_stale_dead_cross_product_file_embed_ids : Array(legacy_dead_file_ids)
    return [] if removable_ids.empty?

    cleaned_description = self.class.reject_file_embeds(description, removable_ids.to_set)
    return [] if cleaned_description == description

    removed_ids = embedded_product_file_ids_in(description) - embedded_product_file_ids_in(cleaned_description)
    self.description = cleaned_description
    removed_ids.map { ObfuscateIds.encrypt(_1) }
  end

  # Trusted copy paths use the cleaned value when moving a stored page into a
  # new record. The persisted source, not the new destination, establishes
  # which dead foreign ids are legacy content and therefore safe to remove.
  def description_without_stale_dead_cross_product_file_embeds
    dead_ids = stored_stale_dead_cross_product_file_embed_ids
    return description if dead_ids.empty?

    self.class.reject_file_embeds(description, dead_ids.to_set)
  end

  # Captures the dead foreign ids from the database value, not from the
  # submitted candidate. Save coordinators use this before mutating any pages
  # so a copy still has valid provenance even if its source page is repaired
  # earlier in the same transaction.
  def stored_stale_dead_cross_product_file_embed_ids
    return [] unless persisted? && description.is_a?(Array)

    stored_description = attribute_in_database("description")
    return [] unless stored_description.is_a?(Array)

    cross_product_file_embeds_by_liveness(stored_description)[:dead]
  end

  def custom_field_nodes
    select_custom_field_nodes(description).uniq
  end

  # The same walk as #has_license_key?, for a value the callback below reads from before the save.
  def self.has_license_key_in?(nodes)
    return false unless nodes.is_a?(Array)

    contains_license_key_node = ->(node) do
      node["type"] == LICENSE_KEY_NODE_TYPE || (node["type"].in?(COMMON_CONTAINER_NODE_TYPES) && node["content"].to_s.include?(LICENSE_KEY_NODE_TYPE) && node["content"].any? { |child_node| contains_license_key_node.(child_node) })
    end
    nodes.any? { |node| contains_license_key_node.(node) }
  end

  def has_license_key?
    self.class.has_license_key_in?(description)
  end

  def enqueue_license_backfill
    return unless starts_offering_license_key?

    product = owning_product
    return unless product&.is_licensed?

    CreateLicensesForExistingCustomersWorker.perform_in(5.seconds, product.id)
  end

  # The save that starts this page offering a license key to its product's existing buyers: creating
  # it with the block, or adding the block to it. The stored row is compared with the submitted one
  # so that re-saving an unchanged page does not re-queue the backfill.
  def starts_offering_license_key?
    return false unless deleted_at.nil? && self.class.has_license_key_in?(description)

    was_offering = attribute_before_last_save("deleted_at").nil? &&
      attribute_before_last_save("entity_type") == entity_type &&
      attribute_before_last_save("entity_id") == entity_id &&
      self.class.has_license_key_in?(attribute_before_last_save("description"))

    !was_offering
  end

  def has_posts?
    contains_posts_node = ->(node) do
      node["type"] == POSTS_NODE_TYPE || (node["type"].in?(COMMON_CONTAINER_NODE_TYPES) && node["content"].to_s.include?(POSTS_NODE_TYPE) && node["content"].any? { |child_node| contains_posts_node.(child_node) })
    end
    description.any? { |node| contains_posts_node.(node) }
  end

  def self.human_attribute_name(attr, _)
    attr == "description" ? "Content" : super
  end

  private
    # Reads the stored value: #layout already folds anything unknown into the list.
    def layout_is_known
      return if self[:layout].nil? || self[:layout].in?(LAYOUTS)

      errors.add(:layout, "must be one of: #{LAYOUTS.join(', ')}")
    end

    def link_hrefs_use_permitted_schemes
      return unless description.is_a?(Array)

      offending = collect_blocked_hrefs(description)
      return if offending.empty?

      errors.add(:base, "Links cannot use these URL schemes: #{offending.uniq.join(', ')}")
    end

    # Walks the whole document (any nesting) collecting URLs whose scheme is blocked. A URL can
    # arrive two ways: as a link mark on some text (`marks: [{type: "link", attrs: {href:}}]`), or
    # as an attribute on a node that renders an anchor (see URL_ATTRS_BY_NODE_TYPE — the attribute
    # name differs per node type).
    def collect_blocked_hrefs(nodes)
      Array(nodes).flat_map do |node|
        next [] unless node.is_a?(Hash)

        hrefs = []
        url_attr = URL_ATTRS_BY_NODE_TYPE[node["type"]]
        hrefs << node.dig("attrs", url_attr) if url_attr
        Array(node["marks"]).each do |mark|
          next unless mark.is_a?(Hash) && mark["type"].in?(LINK_NODE_TYPES)
          hrefs << mark.dig("attrs", "href")
        end

        blocked = hrefs.compact.filter_map do |href|
          scheme = browser_canonicalized_scheme(href)
          scheme if scheme.in?(BLOCKED_HREF_SCHEMES)
        end

        blocked + collect_blocked_hrefs(node["content"])
      end
    end

    # Returns the scheme a BROWSER will see, not the scheme the raw string appears to have.
    #
    # Browsers do not read a URL literally. Before parsing it they discard any leading and trailing
    # C0 control characters and spaces, and they delete every tab, newline, and carriage return from
    # anywhere inside the string (this is the "URL cleanup" step in the WHATWG URL standard,
    # https://url.spec.whatwg.org/#url-parsing). So `"\u0001javascript:alert(1)"` and
    # `"java\tscript:alert(1)"` both load as plain `javascript:alert(1)` once the browser is done
    # with them, and clicking such a link runs the script.
    #
    # Ruby's `String#strip` only removes ASCII whitespace and NUL, and it never touches the middle
    # of the string, so matching a scheme against the stored value would let both of the examples
    # above through this validation and then hand them to a browser that happily executes them.
    # Doing the same cleanup here first is what makes the stored value and the loaded value agree.
    URL_CLEANUP_LEADING_TRAILING = /\A[\x00-\x20]+|[\x00-\x20]+\z/
    URL_CLEANUP_TAB_OR_NEWLINE = /[\t\n\r]/
    def browser_canonicalized_scheme(href)
      canonicalized = href.to_s
        .gsub(URL_CLEANUP_LEADING_TRAILING, "")
        .gsub(URL_CLEANUP_TAB_OR_NEWLINE, "")

      canonicalized[/\A([a-zA-Z][a-zA-Z0-9+.-]*):/, 1]&.downcase
    end

    def embedded_product_file_ids_in(nodes)
      Array(nodes).flat_map { select_file_embed_ids(_1) }.compact.uniq
    end

    # The editor and the download page look files up by string id, so an embed
    # with any other kind of id shows no file to the seller or the buyer.
    def file_embed_ids_are_strings
      return unless non_string_file_embed_id_in?(description)

      errors.add(:base, "This page wasn't saved because one of its files didn't load. Remove that file and add it again.")
    end

    def non_string_file_embed_id_in?(nodes)
      return false unless nodes.is_a?(Array)

      nodes.any? do |node|
        next false unless node.is_a?(Hash)

        id = node["attrs"]["id"] if node["type"] == FILE_EMBED_NODE_TYPE && node["attrs"].is_a?(Hash)
        (!id.nil? && !id.is_a?(String)) || non_string_file_embed_id_in?(node["content"])
      end
    end

    def embedded_files_belong_to_product
      return unless description.is_a?(Array)

      foreign_ids = cross_product_file_embed_ids
      return if foreign_ids.empty?

      errors.add(:base, "File embeds reference files not belonging to this product: #{cross_product_file_embed_error_details(foreign_ids)}")
    end

    # Names same-seller files and their products so the seller can identify the
    # source. Keep the opaque ID for another seller's file and for products with
    # product-scoped collaborators: this model does not know which actor caused
    # validation, and a collaborator who can edit this product may not access
    # the seller's other products.
    def cross_product_file_embed_error_details(foreign_ids)
      product = owning_product
      files_by_id = ProductFile.where(id: foreign_ids).includes(:link).index_by(&:id)
      names_are_safe = product.present? && !product.confirmed_collaborators.alive.exists?

      foreign_ids.map do |file_id|
        file = files_by_id[file_id]
        next ObfuscateIds.encrypt(file_id) if file.nil? || file.link&.user_id != product&.user_id || !names_are_safe

        label = file.name_displayable.presence || ObfuscateIds.encrypt(file.id)
        owner = file.link&.name.presence
        owner.present? ? "#{label} (from \"#{owner}\")" : label
      end.join(", ")
    end

    def select_file_embed_ids(node)
      if node["type"] == FILE_EMBED_NODE_TYPE
        return self.class.decrypt_file_embed_id(node.dig("attrs", "id"))
      end

      if node["type"].in?(FILE_EMBED_CONTAINER_NODE_TYPES) && node["content"].to_s.include?(FILE_EMBED_NODE_TYPE)
        node["content"].flat_map { select_file_embed_ids(_1) }
      end
    end

    def select_custom_field_nodes(nodes)
      nodes.flat_map do |node|
        if CUSTOM_FIELD_NODE_TYPES.include?(node["type"])
          next [node]
        end

        if COMMON_CONTAINER_NODE_TYPES.include?(node["type"])
          next select_custom_field_nodes(node["content"])
        end

        []
      end
    end

    # A node counts as content when it's anything other than an empty container:
    # text, media/embed nodes (which have no "content" array), or a container
    # with at least one contentful child. A bare `{"type" => "paragraph"}` — the
    # editor's blank placeholder — is not content.
    def self.node_has_content?(node, excluding_node_types: [])
      return false unless node.is_a?(Hash)
      return false if node["type"].in?(excluding_node_types)
      return true if node["text"].present?

      children = node["content"]
      if children.is_a?(Array)
        children.any? { node_has_content?(_1, excluding_node_types:) }
      else
        # Leaf nodes without a content array (fileEmbed, image, licenseKey,
        # posts, horizontal rule, etc.) render something by themselves —
        # except structural placeholders like an empty paragraph/heading.
        !node["type"].in?(%w[paragraph heading])
      end
    end
    private_class_method :node_has_content?
end
