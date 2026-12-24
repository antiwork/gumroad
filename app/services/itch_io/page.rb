# frozen_string_literal: true

# A project's public itch.io page. The API gives only a one-line summary, one cover and the base price,
# so the full description, the screenshots, the currency and the prices of single files come from here.
class ItchIo::Page
  HOST_SUFFIX = ".itch.io"
  MAX_BYTES = 5.megabytes
  MAX_DURATION = 30.seconds
  # itch.io throttles its public pages (429) and answers 5xx at times. The import job tries a page this
  # many more times, a few seconds apart, before it goes on without the page.
  TEMPORARY_RETRIES = 2
  RETRY_WAIT = 2.seconds
  # A file's price reads "$4.99 USD".
  AMOUNT_FORMAT = /\d[\d,]*(?:\.\d+)?/
  CURRENCY_FORMAT = /\b[A-Z]{3}\b/

  FilePrice = Struct.new(:name, :cents, keyword_init: true)

  # Returns nil when the seller's project has no page that a visitor can open, such as a draft, a project
  # with a password, or a page that itch.io does not show to our servers. A page that itch.io throttles
  # or cannot serve right now is the same to the import: the project comes over without it.
  #
  # `patient` tries a throttled page again after a wait. For a background job only: a web request must
  # not sleep.
  def self.fetch(url, game_id:, patient: false)
    uri = https_uri(url)
    return if uri.nil?

    page = new(download(uri, patient:), uri, patient:)
    page if page.game_id == game_id.to_s
  rescue SsrfFilter::UnresolvedHostname
    raise
  rescue PartnerMigration::RemoteFileTransfer::Error, PartnerMigration::RemoteFileTransfer::TemporaryError, SsrfFilter::Error, URI::InvalidURIError
    nil
  end

  # Only `uri`s that https_uri built come here, so every request goes to an itch.io host over https.
  def self.download(uri, patient:)
    attempts = 0
    begin
      PartnerMigration::RemoteFileTransfer.download(uri.to_s, max_bytes: MAX_BYTES, max_duration: MAX_DURATION) { |file, _filename| file.read }
    rescue PartnerMigration::RemoteFileTransfer::TemporaryError
      raise unless patient && attempts < TEMPORARY_RETRIES

      attempts += 1
      sleep(RETRY_WAIT * attempts)
      retry
    end
  end

  # The API's documentation shows http addresses. itch.io serves the same pages over https.
  def self.https_uri(url)
    uri = URI.parse(url.to_s)
    return unless uri.is_a?(URI::HTTP) && uri.host.to_s.downcase.end_with?(HOST_SUFFIX) && uri.userinfo.nil?

    URI::HTTPS.build(host: uri.host.downcase, path: uri.path.presence || "/")
  rescue URI::InvalidURIError, URI::InvalidComponentError
    nil
  end

  def initialize(html, uri, patient: false)
    @document = Nokogiri::HTML(html, nil, "UTF-8")
    @uri = uri
    @patient = patient
  end

  # The page names its own project, so a redirect to another page is not taken for this one.
  def game_id = document.at_css("meta[name='itch:path']")&.[]("content").to_s[%r{\Agames/(\d+)\z}, 1]

  def description
    node = document.at_css(".formatted_description")
    return if node.nil?

    node = node.dup
    { "a" => "href", "img" => "src" }.each do |tag, attribute|
      node.css("#{tag}[#{attribute}]").each { |element| element[attribute] = absolute_url(element[attribute]) }
    end
    node.inner_html.strip.presence
  end

  # The cover first, then the screenshots, each in its original size.
  def image_urls
    cover = document.at_css("meta[property='og:image']")&.[]("content")
    screenshots = document.css(".screenshot_list a[href]").map { _1["href"] }
    [cover, *screenshots].compact.map { absolute_url(_1) }.select { PartnerMigration.https_url?(_1) }.uniq
  end

  def currency
    code = document.css("script[type='application/ld+json']").lazy.filter_map { offer_currency(_1.text) }.first
    code ||= document.at_css(".upload .file_price")&.text.to_s[CURRENCY_FORMAT]
    code&.downcase
  end

  # The files that have a price of their own, without the discount of a sale.
  def file_prices
    @file_prices ||= begin
      prices = document.css(".upload").filter_map do |upload|
        cents = price_cents(upload.at_css(".file_price")&.text)
        name = upload.at_css(".upload_name .name")
        FilePrice.new(name: (name["title"].presence || name.text).strip, cents:) if cents && name
      end
      if prices.any? && sale_rate.between?(1, 99)
        prices.each { _1.cents = undiscounted(_1.cents, 1 - sale_rate/100r) }
      end
      prices
    end
  end

  # While everything is 100% off, the page shows no price for any file.
  def file_prices_hidden? = document.at_css(".upload").present? && sale_rate == 100

  # itch.io did not say whether a sale is on, so the file prices may be the discounted ones.
  def sale_unknown?
    sale_rate
    @sale_unknown.present?
  end

  private
    attr_reader :document, :uri, :patient

    def absolute_url(url)
      URI.join(uri.to_s, url.to_s.strip).to_s
    rescue URI::Error
      url.to_s
    end

    def offer_currency(json)
      offers = JSON.parse(json)["offers"]
      offers["priceCurrency"].presence if offers.is_a?(Hash)
    rescue JSON::ParserError, TypeError
      nil
    end

    def price_cents(text)
      amount = text.to_s[AMOUNT_FORMAT]
      (amount.delete(",").to_r * 100).round if amount
    end

    # itch.io rounds a discounted price down: 50% off $9.99 shows $4.99. Several prices give the same
    # discounted one, so the usual price endings win.
    def undiscounted(cents, factor)
      candidates = (cents / factor).ceil...((cents + 1) / factor).ceil
      [99, 0, 95, 50].each do |ending|
        match = candidates.find { _1 % 100 == ending }
        return match if match
      end
      candidates.first
    end

    # During a sale the page shows the discounted price of each file.
    def sale_rate = @sale_rate ||= fetch_sale_rate

    def fetch_sale_rate
      data_uri = uri.dup.tap { _1.path = "#{uri.path.chomp("/")}/data.json" }
      sale = JSON.parse(self.class.download(data_uri, patient:))["sale"]
      sale.is_a?(Hash) ? sale["rate"].to_i.clamp(0, 100) : 0
    rescue PartnerMigration::RemoteFileTransfer::TemporaryError
      @sale_unknown = true
      0
    rescue PartnerMigration::RemoteFileTransfer::Error, JSON::ParserError, TypeError
      0
    end
end
