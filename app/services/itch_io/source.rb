# frozen_string_literal: true

# What the import job asks itch.io for while it copies the projects that the seller confirmed (see
# PartnerMigration#source). `complete` adds the description, images, files and file prices of one project,
# and `file` gives a download link just before the download, because that link expires.
#
# A detail that itch.io does not give us never stops a project: it goes into the product's "notes",
# which the result email lists for the seller.
class ItchIo::Source
  VERSION_CATEGORY_TITLE = "Version"
  BASE_VERSION_NAME = "Standard"
  # The first version holds the files without a price of their own.
  MAX_PAID_VERSIONS = PartnerMigration::MAX_VARIANTS_PER_CATEGORY - 1
  MAX_FILES = PartnerMigration::MAX_FILES_PER_PRODUCT

  NO_FILES_NOTE = "This project has no files on itch.io."
  FILES_NOT_LISTED_NOTE = "itch.io did not let us list this project's files. Add them to the draft yourself."
  TOO_MANY_FILES_NOTE = "We copied only the first #{MAX_FILES} files. Add the rest to the draft yourself."
  NO_PAGE_NOTE = "We copied only the short description, cover and files, because we could not open this project's itch.io page. Check the description, images and prices in the draft."

  SALE_UNKNOWN_NOTE = "We could not check whether this project is on sale on itch.io right now. If it is, files that cost extra may have their sale price, or be included at the base price. Check the files and prices in the draft."
  HIDDEN_PRICES_NOTE = "Files that cost extra may be included at the base price, because this project is 100% off on itch.io right now. Check the files and prices in the draft."

  def initialize(api_key)
    @api_key = api_key
  end

  def file(url)
    with_transfer_errors { { url: api.download_url(url), filename: filenames[url] }.compact }
  end

  # A file that cannot be downloaded becomes a note, and the rest of its product still imports.
  def partial_products? = true

  # Returns the stored product with the rest of the project, and with its "notes".
  def complete(attributes)
    with_transfer_errors do
      game_id = attributes["external_product_id"]
      game = games[game_id]
      raise ItchIo::Api::NotFound, "itch.io no longer has this project." if game.nil?

      notes = []
      page = ItchIo::Page.fetch(game["url"], game_id:, patient: true)
      notes << NO_PAGE_NOTE if page.nil?
      notes << HIDDEN_PRICES_NOTE if page&.file_prices_hidden?
      notes << SALE_UNKNOWN_NOTE if page&.sale_unknown?
      files = list_files(game_id, notes)
      currency = page&.currency || attributes["price_currency_type"]

      raw = attributes.deep_symbolize_keys.merge(price_currency_type: currency)
      if page
        raw[:description] = page.description || raw[:description]
        raw[:covers] = page.image_urls.first(Link::MAX_PREVIEW_COUNT).map { { url: _1 } }.presence || raw[:covers]
      end
      raw.merge!(split_by_price(files, page ? page.file_prices : [], raw[:price], currency, notes))

      product, error = PartnerMigration.normalize_product(raw)
      raise ItchIo::Api::Error, ItchIo::Catalog.unavailable_reason(error, price: raw[:price], currency:) if error

      product.merge("notes" => notes)
    end
  end

  private
    attr_reader :api_key

    def api
      raise PartnerMigration::RemoteFileTransfer::SourceKeyError, "The itch.io API key is no longer stored. Start the import again." if api_key.blank?

      @api ||= ItchIo::Api.new(api_key, patient: true)
    end

    # The stored catalog has no address of the project's page, so one list serves the whole import.
    def games = @games ||= api.games.index_by { _1["id"].to_s }

    # The API address of each file with the name that the developer uploaded it under.
    def filenames = @filenames ||= {}

    def with_transfer_errors
      yield
    rescue ItchIo::Api::TemporaryError => e
      raise PartnerMigration::RemoteFileTransfer::TemporaryError, e.message
    rescue ItchIo::Api::InvalidKey
      raise PartnerMigration::RemoteFileTransfer::SourceKeyError, "itch.io no longer accepts the API key. Start the import again with a new key."
    rescue ItchIo::Api::Error => e
      raise PartnerMigration::RemoteFileTransfer::Error, e.message
    end

    def list_files(game_id, notes)
      uploads = api.uploads(game_id)
      notes << NO_FILES_NOTE if uploads.empty?
      hosted = uploads.select do |upload|
        note = skip_note(upload)
        notes << note if note
        note.nil?
      end
      notes << TOO_MANY_FILES_NOTE if hosted.size > MAX_FILES
      hosted.first(MAX_FILES).map do |upload|
        url = ItchIo::Api.file_url(upload["id"])
        filenames[url] = filename(upload)
        { url:, display_name: title(upload).delete_suffix(File.extname(upload["filename"].to_s)).truncate(PartnerMigration::MAX_NAME_LENGTH).presence, names: [upload["display_name"], upload["filename"]].compact_blank }
      end
    rescue ItchIo::Api::InvalidKey
      raise
    rescue ItchIo::Api::Error
      notes << FILES_NOT_LISTED_NOTE
      []
    end

    def skip_note(upload)
      # Its download link opens the other site's page, not a file.
      return "\"#{title(upload)}\" is hosted outside itch.io, so we could not copy it. Add it to the draft yourself." if upload["storage"] == "external"

      "\"#{title(upload)}\" is a pre-order placeholder, not a file, so we did not copy it." if Array(upload["traits"]).include?("preorder")
    end

    def title(upload) = upload["display_name"].presence || upload["filename"].presence || upload["channel_name"].presence || "File #{upload["id"]}"

    # A build that the butler tool pushed can have no filename. itch.io serves it as a zip of its channel.
    def filename(upload)
      upload["filename"].presence || (upload["storage"] == "build" ? "#{upload["channel_name"].presence || "build-#{upload["id"]}"}.zip" : nil)
    end

    # On itch.io a buyer gets the files whose price they reached. Each such price becomes a version with
    # its files and the cheaper ones, so no buyer of the base price gets a file that costs more.
    def split_by_price(files, file_prices, base_price, currency, notes)
      price_by_url = {}
      file_prices.select { _1.cents > base_price }.each do |file_price|
        file = files.find { !price_by_url.key?(_1[:url]) && _1[:names].include?(file_price.name) }
        if file
          price_by_url[file[:url]] = file_price.cents
        else
          price = MoneyFormatter.format(file_price.cents, currency.to_sym, no_cents_if_whole: true, symbol: true)
          notes << "We could not set the #{price} price for \"#{file_price.name}\". Check the files and prices in the draft."
        end
      end
      plain_files = files.map { _1.slice(:url, :display_name) }
      return { files: plain_files, variant_categories: [] } if price_by_url.empty?

      # Prices above the limit of versions share the highest one, so no file gets cheaper.
      prices = price_by_url.values.uniq.sort
      prices = prices.first(MAX_PAID_VERSIONS - 1) << prices.last if prices.size > MAX_PAID_VERSIONS
      price_by_url.transform_values! { |cents| prices.find { _1 >= cents } }
      versions = [0, *prices].map do |version_price|
        added = plain_files.select { price_by_url[_1[:url]] == version_price }
        {
          name: version_price.zero? ? BASE_VERSION_NAME : "With #{added.map { _1[:display_name] }.to_sentence}".truncate(PartnerMigration::MAX_NAME_LENGTH),
          price_difference_cents: version_price.zero? ? 0 : version_price - base_price,
          files: plain_files.select { price_by_url.fetch(_1[:url], 0) <= version_price },
        }
      end
      { files: [], variant_categories: [{ title: VERSION_CATEGORY_TITLE, variants: versions }] }
    end
end
