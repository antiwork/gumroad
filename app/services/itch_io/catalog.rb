# frozen_string_literal: true

# Turns an itch.io account into the projects that the seller picks from.
#
# One request lists every project, so this holds only what that list gives. The import job adds the
# rest of each picked project (ItchIo::Source#complete), because an account can have thousands.
class ItchIo::Catalog
  DEFAULT_CURRENCY = "usd"

  # `product` is a product from PartnerMigration.normalize_product, or nil when Gumroad cannot take it.
  Project = Struct.new(:id, :name, :cover_url, :price_label, :published, :product, :unavailable_reason, :selected, keyword_init: true)
  Result = Struct.new(:external_user_id, :projects, keyword_init: true)

  def initialize(api)
    @api = api
  end

  def fetch
    external_user_id = api.profile["id"].to_s
    raise ItchIo::Api::Error, ItchIo::Api::UNREADABLE_MESSAGE if external_user_id.blank?

    games = api.games
    currency = account_currency(games)
    Result.new(external_user_id:, projects: games.uniq { _1["id"] }.map { build_project(_1, currency) })
  end

  def self.https_url(url)
    url = url.to_s.sub(%r{\Ahttp://}, "https://")
    url if PartnerMigration.https_url?(url)
  end

  # Says in the seller's words why PartnerMigration.normalize_product did not take a project.
  def self.unavailable_reason(error, price:, currency:)
    return if error.nil?
    return "Gumroad does not support this project's currency. Add the product to Gumroad yourself." unless CURRENCY_CHOICES.key?(currency)

    minimum = CURRENCY_CHOICES[currency]["min_price"]
    return error.upcase_first unless price.positive? && price < minimum

    "Gumroad's minimum price is #{MoneyFormatter.format(minimum, currency.to_sym, no_cents_if_whole: true, symbol: true)}. Raise the price on itch.io or make the project free."
  end

  private
    attr_reader :api

    # The list has no currency, and an account has one. The page of a paid project shows it. The job
    # reads it again from each project's own page, so a page that does not open here is not an error.
    def account_currency(games)
      game = games.find { _1["published"] && _1["min_price"].to_i.positive? }
      return DEFAULT_CURRENCY if game.nil?

      currency = ItchIo::Page.fetch(game["url"], game_id: game["id"])&.currency
      CURRENCY_CHOICES.key?(currency) ? currency : DEFAULT_CURRENCY
    rescue PartnerMigration::RemoteFileTransfer::TemporaryError, SsrfFilter::Error, *INTERNET_EXCEPTIONS
      DEFAULT_CURRENCY
    end

    def build_project(game, currency)
      name = game["title"].to_s.squish.truncate(PartnerMigration::MAX_NAME_LENGTH)
      price = game["min_price"].to_i
      # itch.io always lets a buyer pay more than the minimum, unless the project takes no payments.
      pay_what_you_want = Array(game["traits"]).include?("can_be_bought")
      cover_url = self.class.https_url(game["still_cover_url"].presence || game["cover_url"])
      product, error = PartnerMigration.normalize_product(
        external_product_id: game["id"].to_s,
        name:,
        description: game["short_text"].presence && ERB::Util.html_escape(game["short_text"]).to_str,
        price:,
        price_currency_type: currency,
        customizable_price: pay_what_you_want,
        files: [],
        covers: cover_url ? [{ url: cover_url }] : [],
      )
      Project.new(
        id: game["id"].to_s,
        name: name.presence || "Untitled",
        cover_url:,
        price_label: price_label(price, currency, pay_what_you_want),
        published: game["published"] == true,
        product:,
        unavailable_reason: self.class.unavailable_reason(error, price:, currency:),
      )
    end

    def price_label(price, currency, pay_what_you_want)
      return "Free" if price.zero? && !pay_what_you_want

      "#{MoneyFormatter.format(price, currency.to_sym, no_cents_if_whole: true, symbol: true)}#{"+" if pay_what_you_want}"
    end
end
