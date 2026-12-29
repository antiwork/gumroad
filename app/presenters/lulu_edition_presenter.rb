# frozen_string_literal: true

# What the product editor shows for a version that Lulu prints.
class LuluEditionPresenter
  include CurrencyHelper

  POINTS_PER_INCH = 72

  def initialize(edition)
    @edition = edition
  end

  def self.options
    { sizes: Lulu::BookFormat::SIZES, inks: Lulu::BookFormat::INKS, bindings: Lulu::BookFormat::BINDINGS }
      .transform_values { |choices| choices.map { |id, label| { id:, label: } } }
  end

  def props
    {
      **edition.book_format.to_h,
      page_count: edition.page_count,
      interior: file_props("interior"),
      cover: file_props("cover"),
      cover_size: edition.cover_width_points && { width: inches(edition.cover_width_points), height: inches(edition.cover_height_points) },
      # In the currency of the product.
      lowest_price_cents: lowest_price_cents && usd_cents_to_currency(edition.base_variant.owning_product.price_currency_type, lowest_price_cents),
    }
  end

  private
    attr_reader :edition

    def lowest_price_cents = @_lowest_price_cents ||= Lulu::LowestPrice.new(edition).cents

    def file_props(file)
      url = edition["#{file}_url"]
      return if url.nil?

      status = edition["#{file}_status"] || "waiting"
      return { name: File.basename(url), status: "failed", error: LuluEdition::CHECK_TOOK_TOO_LONG } if status == "checking" && edition.check_took_too_long?

      { name: File.basename(url), status:, error: edition["#{file}_error"] }
    end

    def inches(points) = (points / POINTS_PER_INCH).round(3).to_f
end
