# frozen_string_literal: true

# Creates one draft product from a normalized partner product (see PartnerMigration.normalize_products),
# in four steps that PartnerMigrationImportJob runs in order:
#
# 1. validate_product!: the attributes that create_product! would reject, checked before the download.
# 2. download_files: before the product exists, so a network error leaves no partial product.
# 3. create_product!: in one transaction, which the job also uses to record the product.
# 4. attach_media: covers and the thumbnail are optional, so a failure is a warning, not an error.
class PartnerMigration::ProductImporter
  MEDIA_ERRORS = [
    PartnerMigration::RemoteFileTransfer::Error, PartnerMigration::RemoteFileTransfer::TemporaryError,
    URI::InvalidURIError, Addressable::URI::InvalidURIError, ActiveRecord::RecordInvalid, ActiveStorage::FileNotFoundError,
    SsrfFilter::Error, Thumbnail::RemoteFileTooLarge, Aws::S3::Errors::ServiceError, Seahorse::Client::NetworkingError,
    *INTERNET_EXCEPTIONS
  ].freeze

  # `heartbeat` runs around each remote transfer, so the caller can record that the import is alive.
  # `source` is the service that a seller imports from with their own key (see PartnerMigration#source).
  # It turns a stored file URL into { url:, filename: } just before the download, because its links
  # expire, and decides whether a file that cannot be downloaded fails the product or becomes a note.
  def initialize(seller:, attributes:, heartbeat: -> { }, source: nil)
    @seller = seller
    @attributes = attributes
    @heartbeat = heartbeat
    @source = source
    @notes = attributes["notes"].to_a.dup
  end

  # What the product misses, in sentences for the seller.
  attr_reader :notes

  # Raises the same error that create_product! would, for the validations that read only the
  # attributes. A product can have files of many GB, so this runs before download_files. The account
  # can change during a long download, so create_product! still saves.
  def validate_product!
    product = build_product
    # create_product! saves inside the same bypass, so the daily limit must not fail this check.
    valid = Link.bypass_product_creation_limit { product.valid? }
    raise ActiveRecord::RecordInvalid.new(product) unless valid
  end

  # Returns the S3 URLs of unique_files, in order. On an error, deletes the files it uploaded.
  def download_files
    @uploaded_urls = []
    unique_files.dup.each do |file|
      heartbeat.call
      link = source ? source.file(file["url"]) : { url: file["url"] }
      @uploaded_urls << PartnerMigration::RemoteFileTransfer.new(seller:, **link).perform
      heartbeat.call
    rescue SsrfFilter::UnresolvedHostname
      # A DNS lookup can fail for a moment, so the job tries again.
      raise
    rescue PartnerMigration::RemoteFileTransfer::Error, SsrfFilter::Error, URI::InvalidURIError => e
      raise if !source&.partial_products? || e.is_a?(PartnerMigration::RemoteFileTransfer::SourceKeyError)

      skip_file(file, e)
    end
    @uploaded_urls
  rescue StandardError
    discard_uploaded_files
    raise
  end

  # Deletes the uploaded files when the product that would keep them is not created. No database
  # record points to them, so RemoveDeletedFilesFromS3Job cannot find them later.
  def discard_uploaded_files
    keys = @uploaded_urls.to_a.map { _1.delete_prefix(S3_BASE_URL) }
    return if keys.empty?

    S3Deleter.delete!(keys)
  rescue S3Deleter::Error => e
    ErrorNotifier.notify(e, partner_migration_s3_keys: keys)
  end

  def create_product!(file_urls)
    product = build_product

    ActiveRecord::Base.transaction do
      # The partner endpoint bounds the catalog; the daily editor quota must not truncate an import.
      Link.bypass_product_creation_limit { product.save! }
      product.set_template_properties_if_needed
      product.save_tags!(attributes["tags"]) if attributes["tags"].present?
      variants = create_variant_categories!(product)
      save_content!(product, file_urls, variants) if file_urls.any? || licensed?
    end

    product
  end

  # Returns warnings for the covers and thumbnail that were not imported.
  def attach_media(product)
    warnings = attach_covers(product) + attach_thumbnail(product)
    notes << "We could not copy #{warnings.one? ? "1 image. Add it" : "#{warnings.size} images. Add them"} to the draft yourself." if warnings.any? && source&.partial_products?
    warnings
  end

  private
    attr_reader :seller, :attributes, :heartbeat, :source

    # Both validate_product! and create_product! build the product here, so the check reads the
    # attributes that save! validates.
    def build_product
      seller.links.build(
        name: attributes["name"],
        description: attributes["description"],
        price_cents: attributes["price"],
        price_currency_type: attributes["price_currency_type"],
        native_type: Link::NATIVE_TYPE_DIGITAL,
        draft: true,
        purchase_disabled_at: Time.current,
        display_product_reviews: true,
        is_adult: attributes["is_adult"],
        customizable_price: attributes["customizable_price"] || false,
        # Without variant content, every variant (for example, each license) gets the same content.
        has_same_rich_content_for_all_variants: !variant_content?,
        is_licensed: licensed?,
        taxonomy: Taxonomy.find_by(id: attributes["taxonomy_id"]) || Taxonomy.find_by(slug: "other"),
      )
    end

    def variant_attributes_list = attributes["variant_categories"].flat_map { _1["variants"] }

    def variant_content? = variant_attributes_list.any? { _1["files"] || _1["license_keys"] }

    def licensed? = [attributes, *variant_attributes_list].any? { _1["license_keys"] }

    # The files of the product and its variants, each URL once, so a file that several licenses share
    # downloads once.
    def unique_files
      @unique_files ||= (attributes["files"] + variant_attributes_list.flat_map { _1["files"].to_a }).uniq { _1["url"] }
    end

    # Leaves the file out of the product and its variants, so unique_files stays in step with the uploads.
    def skip_file(file, error)
      Rails.logger.info("Partner migration file not copied: #{error.message}")
      notes << "We could not download #{file["display_name"].present? ? "\"#{file["display_name"]}\"" : "a file"}. Add it to the draft yourself."
      keep = ->(files) { files&.reject { _1["url"] == file["url"] } }
      @attributes = attributes.merge(
        "files" => keep.call(attributes["files"]),
        "variant_categories" => attributes["variant_categories"].map do |category|
          category.merge("variants" => category["variants"].map { |variant| variant.key?("files") ? variant.merge("files" => keep.call(variant["files"])) : variant })
        end,
      )
      @unique_files = nil
    end

    # Returns [variant, its attributes] pairs.
    def create_variant_categories!(product)
      attributes["variant_categories"].flat_map do |category_attributes|
        category = VariantCategory.create!(link: product, title: category_attributes["title"])
        category_attributes["variants"].map do |variant_attributes|
          variant = Variant.create!(variant_category: category, name: variant_attributes["name"], description: variant_attributes["description"], price_difference_cents: variant_attributes["price_difference_cents"])
          [variant, variant_attributes]
        end
      end
    end

    # Buyers see what the content pages embed. Without variant content, one product page embeds it all.
    # With it, each variant gets a page with its own files, or with the product's files.
    def save_content!(product, file_urls, variants)
      files = file_urls.each_with_index.map do |url, position|
        { url:, display_name: unique_files[position]["display_name"].presence, position: }.compact
      end
      SaveFilesService.perform(product, { files: })
      product.save!

      product_files = unique_files.map { _1["url"] }.zip(product.alive_product_files.sort_by(&:position)).to_h
      if variant_content?
        variants.each do |variant, variant_attributes|
          variant_product_files = (variant_attributes["files"] || attributes["files"]).map { product_files.fetch(_1["url"]) }
          # Without a page, the variant would give a key: see Purchase#variant_content_permits_license_key?.
          next if variant_product_files.empty? && !licensed?

          variant.product_files = variant_product_files
          create_page!(variant, variant_product_files, license_key: variant_attributes["license_keys"])
        end
      else
        create_page!(product, product_files.values, license_key: attributes["license_keys"])
      end
      product.invalidate_stale_product_files_archives!
    end

    def create_page!(owner, product_files, license_key:)
      blocks = product_files.map { { "type" => RichContent::FILE_EMBED_NODE_TYPE, "attrs" => { "id" => _1.external_id, "uid" => SecureRandom.uuid } } }
      blocks << { "type" => RichContent::LICENSE_KEY_NODE_TYPE } if license_key
      owner.alive_rich_contents.create!(title: nil, description: blocks.presence || [{ "type" => "paragraph" }], position: 0)
    end

    # AssetPreview#url= reads the whole response into memory, so covers use the bounded download.
    def attach_covers(product)
      attributes["covers"].filter_map do |cover|
        heartbeat.call
        PartnerMigration::RemoteFileTransfer.download(cover["url"], max_bytes: AssetPreview::MAX_IMAGE_FILE_SIZE) do |tempfile, filename|
          blob = ActiveStorage::Blob.create_and_upload!(io: tempfile, filename:, content_type: Marcel::MimeType.for(tempfile, name: filename))
          asset_preview = product.asset_previews.build
          asset_preview.file.attach(blob.signed_id)
          asset_preview.analyze_file
          asset_preview.save!
        rescue StandardError
          # Nothing keeps a blob that is not saved.
          blob&.purge
          raise
        end
        nil
      rescue *MEDIA_ERRORS => e
        product.asset_previews.reset
        "Cover #{cover["url"]} was not imported: #{e.message}"
      end
    end

    # Thumbnail#url= limits the size but not the time, so the thumbnail also uses the bounded download.
    def attach_thumbnail(product)
      return [] if attributes["thumbnail_url"].blank?

      heartbeat.call
      PartnerMigration::RemoteFileTransfer.download(attributes["thumbnail_url"], max_bytes: Thumbnail::MAX_FILE_SIZE) do |tempfile, filename|
        blob = ActiveStorage::Blob.create_and_upload!(io: tempfile, filename:, content_type: Marcel::MimeType.for(tempfile, name: filename))
        thumbnail = product.build_thumbnail
        thumbnail.file.attach(blob.signed_id)
        thumbnail.file.analyze
        thumbnail.save!
      rescue StandardError
        # Nothing keeps a blob that is not saved.
        blob&.purge
        raise
      end
      []
    rescue *MEDIA_ERRORS => e
      ["Thumbnail #{attributes["thumbnail_url"]} was not imported: #{e.message}"]
    end
end
