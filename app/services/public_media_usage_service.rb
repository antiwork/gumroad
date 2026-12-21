# frozen_string_literal: true

# Tells which of a seller's media library files (PublicFile with resource = the seller, see
# Api::V2::MediaController) are referenced anywhere the seller can embed one, so a seller at the
# library cap can find the files that are safe to delete (gumroad-private#6424).
#
# A media URL always carries its storage blob key in the path, whatever host serves it (the
# bucket or the CDN), so a file counts as referenced when its blob key appears in any of:
#
# - the seller's own pages (root profile page and slugged pages): custom_html and content
# - each product's page (custom HTML takeover): custom_html and content
# - product descriptions
# - product and variant rich content (the buyer-facing content)
# - posts and emails (installments)
# - profile sections
#
# Deleted products, posts and rich content are scanned too: they can be restored, and a file wrongly
# reported as unused is a broken image after the seller deletes it, while a file wrongly reported as
# used only costs a slot. The scan reads in batches and stops once every file has been found.
class PublicMediaUsageService
  BATCH_SIZE = 100

  # @param seller [User]
  # @param public_files [Enumerable<PublicFile>] the seller's media files to check
  def initialize(seller:, public_files:)
    @seller = seller
    @public_files = public_files
  end

  # @return [Set<Integer>] ids of the given files whose URL is referenced somewhere
  def referenced_ids
    ids_by_key = public_files.each_with_object({}) do |public_file, hash|
      key = public_file.file.attached? ? public_file.file.blob.key : nil
      hash[key] = public_file.id if key.present?
    end
    found = Set.new
    return found if ids_by_key.empty?

    pattern = Regexp.union(ids_by_key.keys)
    catch(:all_found) do
      each_text do |text|
        next if text.blank?
        text.to_s.scan(pattern) { |key| found << ids_by_key[key] }
        throw :all_found if found.size == ids_by_key.size
      end
    end
    found
  end

  private
    attr_reader :seller, :public_files

    def each_text(&block)
      product_ids = Link.where(user_id: seller.id).select(:id)
      variant_ids = BaseVariant.where(variant_category_id: VariantCategory.where(link_id: product_ids).select(:id))
                               .or(BaseVariant.where(link_id: product_ids)).select(:id)

      sources = [
        [Page.where(pageable_type: "User", pageable_id: seller.id), :custom_html, :content],
        [Page.where(pageable_type: "Link", pageable_id: product_ids), :custom_html, :content],
        [Link.where(user_id: seller.id), :description],
        [RichContent.where(entity_type: "Link", entity_id: product_ids), :description],
        [RichContent.where(entity_type: "BaseVariant", entity_id: variant_ids), :description],
        [Installment.where(seller_id: seller.id), :message],
        [SellerProfileSection.where(seller_id: seller.id), :json_data],
      ]

      sources.each do |relation, *columns|
        relation.in_batches(of: BATCH_SIZE) do |batch|
          batch.pluck(*columns).each do |row|
            # pluck returns the bare value for one column, and a JSON column can itself be an array.
            values = columns.one? ? [row] : row
            values.each { |value| block.call(value.is_a?(String) ? value : value&.to_json) }
          end
        end
      end
    end
end
