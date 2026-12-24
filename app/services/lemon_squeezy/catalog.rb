# frozen_string_literal: true

# Turns a Lemon Squeezy account into the product list that PartnerMigration.normalize_products takes.
#
# A Lemon Squeezy product has one or more variants, which hold the price, the files and the license keys.
# A product with one variant becomes a product with that price and those files. A product with several
# becomes a product with one "Version" category, as Gumroad sells them.
#
# A file is stored as its API address (LemonSqueezy::Api.file_url), which never changes. The import
# job asks for the download link just before each download, because the link expires after an hour.
class LemonSqueezy::Catalog
  FETCH_DURATION = 25.seconds
  VARIANT_CATEGORY_TITLE = "Version"

  SKIPPED_TEST_MODE = "It is a test mode product."
  SKIPPED_SUBSCRIPTION = "Subscriptions are not imported."
  SKIPPED_NO_VARIANT = "It has no price."

  Result = Struct.new(:external_user_id, :products, :skipped, keyword_init: true)

  def initialize(api)
    @api = api
  end

  # Returns the Lemon Squeezy user ID, the raw products, and [{ "name" =>, "reason" => }] for the
  # products that Gumroad cannot take.
  def fetch
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + FETCH_DURATION
    external_user_id = api.get("/users/me").dig("data", "id").to_s
    raise LemonSqueezy::Api::Error, "Lemon Squeezy sent a response that we could not read." if external_user_id.blank?

    currencies = api.list("/stores", deadline:).to_h { [_1["id"].to_s, _1.dig("attributes", "currency").to_s.downcase] }
    products = api.list("/products", deadline:)
    variants = api.list("/variants", deadline:).group_by { _1.dig("attributes", "product_id").to_s }
    files = api.list("/files", deadline:).group_by { _1.dig("attributes", "variant_id").to_s }

    imported = []
    skipped = []
    products.each do |product|
      attributes = product["attributes"].to_h
      raw, reason = build_product(product["id"].to_s, attributes, currencies[attributes["store_id"].to_s], variants[product["id"].to_s].to_a, files)
      if raw
        imported << raw
      else
        skipped << { "name" => attributes["name"].to_s.truncate(PartnerMigration::MAX_NAME_LENGTH), "reason" => reason }
      end
    end
    Result.new(external_user_id:, products: imported, skipped:)
  end

  private
    attr_reader :api

    def build_product(id, attributes, currency, variants, files)
      return [nil, SKIPPED_TEST_MODE] if attributes["test_mode"]

      variants = sellable(variants)
      return [nil, SKIPPED_NO_VARIANT] if variants.empty?
      return [nil, SKIPPED_SUBSCRIPTION] if variants.any? { _1.dig("attributes", "is_subscription") }

      prices = variants.map { price_cents(_1["attributes"]) }
      base_price = prices.min
      variant_files = variants.map { |variant| file_list(files[variant["id"].to_s].to_a) }
      image_url = attributes["large_thumb_url"].presence

      [{
        external_product_id: id,
        name: attributes["name"],
        description: attributes["description"],
        price: base_price,
        price_currency_type: currency,
        customizable_price: variants.any? { _1.dig("attributes", "pay_what_you_want") },
        files: variants.one? ? variant_files.first : [],
        license_keys: variants.one? && license_keys?(variants.first),
        covers: image_url ? [{ url: image_url }] : [],
        thumbnail_url: image_url,
        variant_categories: variants.one? ? [] : [{
          title: VARIANT_CATEGORY_TITLE,
          variants: variants.each_with_index.map do |variant, index|
            {
              name: variant.dig("attributes", "name"),
              description: TextScrubber.plain_text(variant.dig("attributes", "description").to_s).squish.truncate(PartnerMigration::MAX_VARIANT_DESCRIPTION_LENGTH).presence,
              price_difference_cents: prices[index] - base_price,
              # Without files or license keys on any variant, the importer gives every variant the same content.
              files: variant_files.all?(&:empty?) ? nil : variant_files[index],
              license_keys: license_keys?(variant),
            }
          end,
        }],
      }, nil]
    end

    # A draft variant is not for sale. A product without variants has one "pending" variant, which
    # holds its price and files. Once the product has published variants, checkout shows only those.
    def sellable(variants)
      published, pending = variants.reject { _1.dig("attributes", "status") == "draft" }.partition { _1.dig("attributes", "status") != "pending" }
      (published.presence || pending).sort_by { _1.dig("attributes", "sort").to_i }
    end

    # A "pay what you want" variant sells from its minimum price.
    def price_cents(variant_attributes)
      variant_attributes["pay_what_you_want"] ? variant_attributes["min_price"].to_i : variant_attributes["price"].to_i
    end

    def license_keys?(variant) = variant.dig("attributes", "has_license_keys") == true

    def file_list(files)
      files.select { _1.dig("attributes", "status") == "published" }.sort_by { _1.dig("attributes", "sort").to_i }.map do |file|
        name = file.dig("attributes", "name").to_s
        { url: LemonSqueezy::Api.file_url(file["id"]), display_name: File.basename(name, ".*").truncate(PartnerMigration::MAX_NAME_LENGTH).presence }
      end
    end
end
