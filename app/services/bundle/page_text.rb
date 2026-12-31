# frozen_string_literal: true

# The text a product had on its content page before it became a bundle. The bundle's page still shows it, so the
# Content tab shows it to the seller too, and lets them remove it.
class Bundle::PageText
  # The Content tab lists the files, and posts are managed on the Emails page.
  OTHER_CONTENT_NODE_TYPES = [
    RichContent::FILE_EMBED_NODE_TYPE,
    RichContent::FILE_EMBED_GROUP_NODE_TYPE,
    RichContent::POSTS_NODE_TYPE,
  ].freeze

  def initialize(bundle)
    @bundle = bundle
  end

  # All pages as one document, or nil when they hold nothing but files and posts.
  def document
    content = pages.flat_map { |page| [title_heading(page), *text_in(page.description)].compact }
    { type: "doc", content: } if RichContent.has_body_content?(content)
  end

  # Each page as its text and files in the order buyers see them, for the preview. A list that holds a file comes
  # before that file.
  def pages_in_order
    pages.map do |page|
      nodes = [title_heading(page), *page.description].compact
      parts = nodes.flat_map { |node| [[:text, text_in([node])], [:files, file_ids_in([node])]] }.reject { _2.empty? }
      parts.chunk_while { |(kind, _), (next_kind, _)| kind == next_kind }.filter_map do |chunk|
        content = chunk.flat_map(&:last)
        next { file_ids: content } if chunk.first.first == :files

        { text: { type: "doc", content: } } if RichContent.has_body_content?(content)
      end
    end
  end

  # Which files buyers get stays the same. A page that shows files decides which ones they get
  # (UrlRedirect#alive_product_files), so one page keeps them. Without such a page, buyers get every file.
  def remove!
    bundle.with_lock do
      old_pages = pages
      old_content = old_pages.flat_map(&:description)
      if old_pages.any? { _1.embedded_product_file_ids_in_order.any? }
        file_page = old_pages.shift
        file_page.assign_attributes(title: nil, description: other_content_in(old_content).uniq { _1.dig("attrs", "id") || _1 })
        # Unvalidated, like the deletions: an old embed of another product's file fails validation.
        file_page.save!(validate: false)
      end
      old_pages.each { _1.mark_deleted!(validate: false) }
      clean_up_after(old_content)
    end
  end

  private
    attr_reader :bundle

    def pages
      bundle.alive_rich_contents.sort_by(&:position)
    end

    def title_heading(page)
      return if page.title.blank?

      { "type" => "heading", "attrs" => { "level" => 2 }, "content" => [{ "type" => "text", "text" => page.title }] }
    end

    def text_in(nodes)
      nodes.filter_map do |node|
        next if node["type"].in?(OTHER_CONTENT_NODE_TYPES)
        next node unless container?(node)

        content = text_in(node["content"])
        node.merge("content" => content) if content.any?
      end
    end

    def file_ids_in(nodes)
      nodes.flat_map do |node|
        next [node.dig("attrs", "id")].compact if node["type"] == RichContent::FILE_EMBED_NODE_TYPE

        node["content"].is_a?(Array) ? file_ids_in(node["content"]) : []
      end
    end

    def other_content_in(nodes)
      nodes.flat_map do |node|
        next [node] if node["type"].in?(OTHER_CONTENT_NODE_TYPES)

        container?(node) ? other_content_in(node["content"]) : []
      end
    end

    def container?(node)
      node["type"].in?(RichContent::COMMON_CONTAINER_NODE_TYPES) && node["content"].is_a?(Array)
    end

    # What the product editor does after it saves pages without a block they had.
    def clean_up_after(old_content)
      SaveContentUpsellsService.new(seller: bundle.user, content: [], old_content:).from_rich_content
      Product::SavePostPurchaseCustomFieldsService.new(bundle).perform
      bundle.recompute_is_licensed!
      bundle.is_multiseat_license = false unless bundle.is_licensed?
      bundle.save!(validate: false)
    end
end
