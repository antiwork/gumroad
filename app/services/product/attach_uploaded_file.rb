# frozen_string_literal: true

# Adds one file that is already in storage to a product and makes sure its buyers see it. For callers
# that add a file on its own; an editor save sends all of the product's files to SaveFilesService.
class Product::AttachUploadedFile
  # +reuse_identical+ gives the upload the row of a file with the same bytes, for a caller that stores
  # the file again each time it tries. Without it, the files already on the product stay as they are.
  def initialize(product, url:, display_name:, size:, reuse_identical: false)
    @product = product
    @url = url
    @display_name = display_name
    @size = size
    @reuse_identical = reuse_identical
  end

  # @return [ProductFile] the file now attached to the product
  def perform
    # One commit for the row, its embeds and the archives, so a failed page save leaves no hidden
    # file behind. The lock serializes concurrent adds, whose position and page appends are
    # read-modify-write; lock! reloads associations but not the memoized file list.
    ActiveRecord::Base.transaction do
      product.lock!
      product.cached_alive_product_files = nil
      # Appends to the download list and sets the size the analyze job would only fill in later.
      # delete_missing stays false: this adds a file, it is not a full snapshot of them.
      file_params = { url:, display_name:, size:, position: (product.alive_product_files.map(&:position).compact.max || 0) + 1 }
      product.save_files!([file_params], [], delete_missing: false, unreusable_external_ids:)
      # save_files! only assigns the product's content_updated_at, which orders the buyers' libraries.
      # Unvalidated: a product that fails an unrelated validation must still take the file.
      product.save!(validate: false)
      # save_files! rewrites the URL in the params when storage holds the key in another Unicode form.
      file = product.alive_product_files.find { |product_file| product_file.url == file_params[:url] }
      ensure_buyers_see(file) if file
      product.invalidate_stale_product_files_archives!
      file
    end
  end

  private
    attr_reader :product, :url, :display_name, :size, :reuse_identical

    # The row of this same upload stays reusable, so trying again adds it once. Storage can hold its
    # name in another Unicode form than the caller sends.
    def unreusable_external_ids
      return [] if reuse_identical

      product.alive_product_files.reject { _1.url.unicode_normalize == url.unicode_normalize }.map(&:external_id)
    end

    # A per-variant product delivers each variant's own files, hence the links. Buyers without a
    # version still read the product's own pages while any has content (UrlRedirect).
    def ensure_buyers_see(file)
      per_variant = !product.has_product_level_rich_content?
      append_embeds(product.alive_rich_contents, product.alive_product_files, file) if !per_variant || product.alive_rich_contents.any?(&:has_editor_content?)
      return unless per_variant

      product.alive_variants.each do |variant|
        variant.product_files << file unless variant.product_files.include?(file)
        append_embeds(variant.alive_rich_contents, variant.product_files.alive.in_order, file)
      end
    end

    # Once pages exist, the download page shows only the files they embed. Pages that embed none
    # still give every file to the app and the download links (UrlRedirect#alive_product_files),
    # so they get all of them; embedding only the new one would take the rest from those buyers.
    def append_embeds(pages, delivered_files, file)
      pages = pages.to_a
      return if pages.empty?

      embedded_ids = pages.flat_map(&:embedded_product_file_ids_in_order)
      missing = (embedded_ids.empty? ? delivered_files.to_a : [file]).reject { embedded_ids.include?(_1.id) }
      return if missing.empty?

      first_page = pages.min_by(&:position)
      first_page.update!(description: first_page.description.to_a + missing.map { file_embed_node(_1) })
    end

    def file_embed_node(file)
      { "type" => RichContent::FILE_EMBED_NODE_TYPE, "attrs" => { "id" => file.external_id, "uid" => SecureRandom.uuid } }
    end
end
