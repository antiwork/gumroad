# frozen_string_literal: true

class SellerProfileProductsSection < SellerProfileSection
  # Fingerprint of a products list as the Pages editor received it, so a later save can tell a list
  # only an import appended to from one another editor changed. Order-sensitive on purpose: the
  # array order is the section's display order when it sorts by page layout, so a reorder is an edit.
  def self.products_version(ids)
    Digest::SHA256.hexdigest(Array(ids).join(","))
  end

  def product_names
    # Prevents a full table scan (see https://github.com/gumroad/web/pull/26855)
    Link.where(user_id: seller_id, id: shown_products).pluck(:name)
  end
end
