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

    parts = products.each_slice(PartnerMigration::MAX_PRODUCTS).to_a
    raise Error, "This catalog has more than #{PartnerMigration::MAX_PRODUCTS * PartnerMigration::MAX_PARTS} products. Contact Gumroad support to import it." if parts.size > PartnerMigration::MAX_PARTS

    application = PartnerMigration.lemon_squeezy_application
    # One transaction, so a job that a retry queues waits for the key that it reads.
    PartnerMigration.transaction do
      head = code = nil
      parts.each.with_index(1) do |part_products, part|
        # Each call replaces the code of part 1, so the last one opens the page.
        migration, code = PartnerMigration.create_for!(oauth_application: application, external_user_id: catalog.external_user_id, products: part_products, part:, total_parts: parts.size, new_link: true)
        head = migration if part == 1
      end
      head.reload
      running = head.parts.where(status: [PartnerMigration::STATUS_PENDING, PartnerMigration::STATUS_CLAIMED]).exists?
      head.update!(source_api_key: running ? api_key.to_s.strip : nil, skipped_products: skipped.presence)
      [head, code]
    end
  rescue PartnerMigration::CatalogConflict
    raise Error, "You already imported this Lemon Squeezy account, and its products have changed since then. Importing the changes is not supported yet."
  end
end
