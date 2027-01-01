# frozen_string_literal: true

# The buyer's address as Lulu wants it. Checkout asks for the error first, because after the sale it is too late.
class Lulu::Address
  # Lulu's limits for one line of the street, for the city and for the name.
  MAX_LINE_LENGTH = 30
  MAX_NAME_LENGTH = 35
  # Nunavut and the Northwest Territories share the first letter.
  PROVINCES = {
    "A" => %w[NL], "B" => %w[NS], "C" => %w[PE], "E" => %w[NB], "G" => %w[QC], "H" => %w[QC], "J" => %w[QC], "K" => %w[ON],
    "L" => %w[ON], "M" => %w[ON], "N" => %w[ON], "P" => %w[ON], "R" => %w[MB], "S" => %w[SK], "T" => %w[AB], "V" => %w[BC],
    "X0A" => %w[NU], "X0B" => %w[NU], "X0C" => %w[NU], "X0E" => %w[NT], "X0G" => %w[NT], "X1A" => %w[NT], "Y" => %w[YT],
  }.freeze

  def initialize(purchase)
    @purchase = purchase
  end

  # What the buyer has to change, or nil.
  def error
    if street_lines.nil?
      "Your street address is too long for the shipping label. Shorten it to about 50 characters."
    elsif city.length > MAX_LINE_LENGTH
      "Your city name is too long for the shipping label. Shorten it to #{MAX_LINE_LENGTH} characters or fewer."
    elsif !state_fits?
      "Your ZIP or postal code does not match your state or province. Please check them."
    end
  end

  def to_h
    {
      name: purchase.full_name.to_s.squish.truncate(MAX_NAME_LENGTH, omission: ""),
      street1: street_lines.first,
      street2: street_lines.second,
      city:,
      state_code: (purchase.state if states),
      postcode: purchase.zip_code,
      country_code:,
      # Lulu wants one for the courier, and checkout asks the buyer for none.
      phone_number: GlobalConfig.get("LULU_PHONE_NUMBER"),
    }.compact
  end

  private
    attr_reader :purchase

    def country_code = Compliance::Countries.find_by_name(purchase.country)&.alpha2

    def city = purchase.city.to_s.squish

    # One or two lines, or nil when the street does not fit.
    def street_lines
      street = purchase.street_address.to_s.squish
      return [street] if street.length <= MAX_LINE_LENGTH

      space = street.rindex(" ", MAX_LINE_LENGTH)
      lines = [street[...space], street[(space + 1)..]] if space
      lines if lines && lines.last.length <= MAX_LINE_LENGTH
    end

    def state_fits? = states.nil? || purchase.state.in?(states)

    # The states that the ZIP code can be in, or nil for a country where Lulu needs none.
    def states
      @_states ||= case country_code
                   when "US" then [UsZipCodes.identify_state_code(purchase.zip_code)]
                   when "CA"
                     code = purchase.zip_code.to_s.strip.upcase
                     PROVINCES.fetch(code.start_with?("X") ? code.first(3) : code.first, [])
      end
    end
end
