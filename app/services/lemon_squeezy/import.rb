# frozen_string_literal: true

# Starts a seller's own import from Lemon Squeezy: reads the catalog with the seller's API key and stores
# it as a PartnerMigration, which the seller then confirms on the same page as a partner's import.
class LemonSqueezy::Import
  class Error < StandardError; end

  NOTHING_TO_IMPORT_MESSAGE = "This Lemon Squeezy account has no products that we can import."

  # Returns the migration of part 1 and the code that opens its confirmation page.
  def self.start!(api_key:)
    catalog = LemonSqueezy::Catalog.new(LemonSqueezy::Api.new(api_key)).fetch
    products = []
    skipped = catalog.skipped.dup
    catalog.products.each do |raw|
      normalized, error = PartnerMigration.normalize_products([raw])
      if error
        skipped << { "name" => raw[:name].to_s.truncate(PartnerMigration::MAX_NAME_LENGTH), "reason" => error.delete_prefix("products[0]: ").upcase_first }
      else
        products.concat(normalized)
      end
    end
    if products.empty?
      test_mode_only = skipped.any? && skipped.all? { _1["reason"] == LemonSqueezy::Catalog::SKIPPED_TEST_MODE }
      raise Error, test_mode_only ? "This is a test mode key. Create a live mode API key in Lemon Squeezy." : NOTHING_TO_IMPORT_MESSAGE
    end

    max_products = PartnerMigration::MAX_PRODUCTS * PartnerMigration::MAX_PARTS
    raise Error, "This catalog has more than #{max_products} products. Contact Gumroad support to import it." if products.size > max_products

    PartnerMigration.create_self_serve!(oauth_application: PartnerMigration.lemon_squeezy_application, external_user_id: catalog.external_user_id, products:, source_api_key: api_key.to_s.strip, skipped_products: skipped.presence)
  rescue PartnerMigration::CatalogConflict
    raise Error, "You already imported this Lemon Squeezy account, and its products have changed since then. Importing the changes is not supported yet."
  end
end
