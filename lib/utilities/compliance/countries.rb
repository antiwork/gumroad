# frozen_string_literal: true

module Compliance
  module Countries
    ISO3166::Country.all.each do |country|
      self.const_set(country.alpha3, country)
    end

    def self.mapping
      ISO3166::Country.all.to_h { |country| [country.alpha2, country.common_name] }
    end

    def self.alpha2_by_name
      @alpha2_by_name ||= begin
        result = {}
        all = ISO3166::Country.all
        all.each do |country|
          [country.common_name, country.iso_short_name, country.iso_long_name].compact.each do |name|
            result[name.downcase] ||= country.alpha2
          end
        end
        all.each do |country|
          country.unofficial_names&.each { |name| result[name.downcase] ||= country.alpha2 }
        end
        all.each do |country|
          country.data["gumroad_historical_names"]&.each { |name| result[name.downcase] ||= country.alpha2 }
        end
        result.freeze
      end
    end

    # The gem's any-name lookup scans every country's names and translations, and
    # UserComplianceInfo#country_code runs it several times per record. Only found names are
    # kept, and the cache starts over at the limit, so arbitrary input cannot grow it.
    FIND_BY_NAME_CACHE_LIMIT = 1_000
    @find_by_name_cache = Concurrent::Map.new

    def self.find_by_name(country_name)
      return if country_name.blank?
      cached = @find_by_name_cache[country_name]
      return cached if cached

      country = ISO3166::Country.find_country_by_any_name(country_name)
      if country
        @find_by_name_cache.clear if @find_by_name_cache.size >= FIND_BY_NAME_CACHE_LIMIT
        @find_by_name_cache[country_name] = country
      end
      country
    end

    def self.historical_names(country_name)
      country = find_by_name(country_name)
      return [] if country.nil?
      ([country.common_name] + (country.data["gumroad_historical_names"] || [])).uniq
    end
    # This list reflects countries under comprehensive OFAC sanctions.
    # Targeted SDN-list screening on individuals/entities is enforced
    # separately and is not based on country of residence.
    # Syria is deliberately absent: E.O. 14312 revoked the Syria program effective 2025-07-01 and
    # OFAC removed 31 CFR part 542 from the CFR. Secondary "sanctioned countries" lists still name it.
    BLOCKED_COUNTRY_CODES = [
      CUB, # Cuba
      IRN, # Iran
      PRK, # North Korea
    ].map(&:alpha2).freeze
    private_constant :BLOCKED_COUNTRY_CODES

    # Comprehensively sanctioned regions ISO 3166-1 has no country code for. Keyed by the alpha2 the
    # location may be attributed to; values are bare subdivision codes, the shape
    # `GeoIp::Result#region_name` returns — ISO for UA, non-ISO geo-database spellings for RU.
    # Keep the RU row: the first pair `sanctioned_location_signals` screens is buyer-declared, not a
    # lookup, so the mmdb's attribution does not bound it. ISO 3166-2:RU has no CR or SEV.
    BLOCKED_SUBDIVISION_CODES = {
      "UA" => %w[43 40 14 09], # Crimea, Sevastopol, Donetsk, Luhansk
      "RU" => %w[CR SEV], # Crimea, Sevastopol under Russian attribution
    }.transform_values(&:freeze).freeze
    private_constant :BLOCKED_SUBDIVISION_CODES

    def self.blocked?(alpha2)
      BLOCKED_COUNTRY_CODES.include?(alpha2)
    end

    # `subdivision_code` accepts either the bare code ("43") or the full ISO 3166-2 form ("UA-43").
    def self.blocked_subdivision?(alpha2, subdivision_code)
      return false if alpha2.blank? || subdivision_code.blank?

      country = alpha2.to_s.upcase
      codes = BLOCKED_SUBDIVISION_CODES[country]
      return false if codes.nil?

      codes.include?(subdivision_code.to_s.upcase.delete_prefix("#{country}-"))
    end

    # Single entry point for sanctions screening on a location: a comprehensively sanctioned country,
    # or a sanctioned region inside a country we otherwise sell to.
    def self.blocked_location?(alpha2:, subdivision_code: nil)
      blocked?(alpha2) || blocked_subdivision?(alpha2, subdivision_code)
    end
    # There are high levels of fraud originating in these countries.
    RISK_PHYSICAL_BLOCKED_COUNTRY_CODES = [
      ALB, # Albania,
      BGD, # Bangladesh,
      DZA, # Algeria,
      IDN, # Indonesia,
      LTU, # Lithuania,
      MAR, # Morocco,
      MMR, # Myanmar,
      PAN, # Panama,
      TUN, # Tunisia,
      VNM, # Vietnam
    ].map(&:alpha2).freeze
    private_constant :RISK_PHYSICAL_BLOCKED_COUNTRY_CODES

    def self.risk_physical_blocked?(alpha2)
      RISK_PHYSICAL_BLOCKED_COUNTRY_CODES.include?(alpha2)
    end

    # US outlying areas (territories) by ISO 3166-1 code. These are not sovereign countries, but ISO
    # assigns them codes and `for_select` lists them. How each is handled for seller compliance depends
    # on whether Stripe Connect accepts it — see `US_OUTLYING_AREAS_AS_STATES`.
    US_OUTLYING_AREA_ALPHA2 = %w[AS GU MP PR UM VI].freeze

    # The US outlying areas we model as a US state (`country: "US"`, `state: <code>`) rather than as
    # their own selectable country, because Stripe Connect onboards them under the US. Today that is
    # only Puerto Rico. These are filtered out of the seller country dropdown and rejected as a
    # compliance country, so a PR seller picks United States + state PR.
    #
    # The remaining outlying areas (Guam, US Virgin Islands, American Samoa, Northern Mariana Islands)
    # Stripe rejects outright, so they stay selectable as their own country and route to PayPal payouts
    # (`native_payouts_supported?` is false for them). #394 originally removed all six from the dropdown,
    # which left those four with no payout path at all — this restores it.
    US_OUTLYING_AREAS_AS_STATES = %w[PR].freeze

    # French overseas departments Stripe onboards as French businesses (Stripe: "register for a Stripe
    # account with France selected as the Country"). They have no payout rail as their own country, so
    # they are filtered out of the seller country dropdown and rejected as a compliance country: a
    # seller there picks France. Réunion is deliberately absent — it has a PayPal receiving rail.
    FRENCH_OVERSEAS_DEPARTMENTS_AS_FRANCE = %w[GF GP MQ YT MF].freeze

    # Stripe's restricted-businesses list still names Syria after OFAC revoked the
    # comprehensive program. Checkout (and other for_select consumers) must not offer it.
    def self.hidden_from_select?(alpha2)
      blocked?(alpha2) || alpha2 == SYR.alpha2
    end

    def self.for_select
      ISO3166::Country.all.filter_map do |country|
        next if hidden_from_select?(country.alpha2)

        [country.alpha2, country.common_name]
      end.sort_by { |pair| pair.last }
    end

    # A business representative's own residence is not the legal country, so French overseas
    # departments stay listed. PR is still excluded: it is entered as United States + state PR.
    def self.for_select_for_business_representative
      for_select.reject { |alpha2, _name| US_OUTLYING_AREAS_AS_STATES.include?(alpha2) }
    end

    # Same shape as `for_select`, but excludes the outlying areas we model as US states (PR) and the
    # French overseas departments we treat as France, so a
    # seller cannot pick one as their country and end up in the issue #394 catch-22. The other outlying
    # areas stay listed because they are valid PayPal payout countries. Buyer-facing flows (checkout,
    # invoice, customer addresses) continue to use `for_select` because billing addresses to any
    # territory can be legitimate.
    def self.for_select_for_seller_compliance
      for_select_for_business_representative.reject { |alpha2, _name| FRENCH_OVERSEAS_DEPARTMENTS_AS_FRANCE.include?(alpha2) }
    end

    GLOBE_SHOWING_AMERICAS_EMOJI = [127758].pack("U*")
    private_constant :GLOBE_SHOWING_AMERICAS_EMOJI

    def self.country_with_flag_by_name(country)
      country_code = Compliance::Countries.find_by_name(country)&.alpha2
      country_code.present? ?
        "#{country_code.codepoints.map { |char| 127397 + char }.pack('U*')} #{country}" :
        Compliance::Countries.elsewhere_with_flag
    end

    def self.elsewhere_with_flag
      "#{GLOBE_SHOWING_AMERICAS_EMOJI} Elsewhere"
    end

    JAPAN_PREFECTURE_KANA = {
      "北海道" => "ホッカイドウ",
      "青森県" => "アオモリケン",
      "岩手県" => "イワテケン",
      "宮城県" => "ミヤギケン",
      "秋田県" => "アキタケン",
      "山形県" => "ヤマガタケン",
      "福島県" => "フクシマケン",
      "茨城県" => "イバラキケン",
      "栃木県" => "トチギケン",
      "群馬県" => "グンマケン",
      "埼玉県" => "サイタマケン",
      "千葉県" => "チバケン",
      "東京都" => "トウキョウト",
      "神奈川県" => "カナガワケン",
      "新潟県" => "ニイガタケン",
      "富山県" => "トヤマケン",
      "石川県" => "イシカワケン",
      "福井県" => "フクイケン",
      "山梨県" => "ヤマナシケン",
      "長野県" => "ナガノケン",
      "岐阜県" => "ギフケン",
      "静岡県" => "シズオカケン",
      "愛知県" => "アイチケン",
      "三重県" => "ミエケン",
      "滋賀県" => "シガケン",
      "京都府" => "キョウトフ",
      "大阪府" => "オオサカフ",
      "兵庫県" => "ヒョウゴケン",
      "奈良県" => "ナラケン",
      "和歌山県" => "ワカヤマケン",
      "鳥取県" => "トットリケン",
      "島根県" => "シマネケン",
      "岡山県" => "オカヤマケン",
      "広島県" => "ヒロシマケン",
      "山口県" => "ヤマグチケン",
      "徳島県" => "トクシマケン",
      "香川県" => "カガワケン",
      "愛媛県" => "エヒメケン",
      "高知県" => "コウチケン",
      "福岡県" => "フクオカケン",
      "佐賀県" => "サガケン",
      "長崎県" => "ナガサキケン",
      "熊本県" => "クマモトケン",
      "大分県" => "オオイタケン",
      "宮崎県" => "ミヤザキケン",
      "鹿児島県" => "カゴシマケン",
      "沖縄県" => "オキナワケン",
    }.freeze
    private_constant :JAPAN_PREFECTURE_KANA

    # The countries gem drops a subdivision's translations for any locale not in
    # I18n.available_locales, and production loads no Japanese locale, so the gem's
    # Japanese prefecture names can be absent. The names live here, keyed by ISO 3166-2 code.
    JAPAN_PREFECTURES = {
      "01" => "北海道",
      "02" => "青森県",
      "03" => "岩手県",
      "04" => "宮城県",
      "05" => "秋田県",
      "06" => "山形県",
      "07" => "福島県",
      "08" => "茨城県",
      "09" => "栃木県",
      "10" => "群馬県",
      "11" => "埼玉県",
      "12" => "千葉県",
      "13" => "東京都",
      "14" => "神奈川県",
      "15" => "新潟県",
      "16" => "富山県",
      "17" => "石川県",
      "18" => "福井県",
      "19" => "山梨県",
      "20" => "長野県",
      "21" => "岐阜県",
      "22" => "静岡県",
      "23" => "愛知県",
      "24" => "三重県",
      "25" => "滋賀県",
      "26" => "京都府",
      "27" => "大阪府",
      "28" => "兵庫県",
      "29" => "奈良県",
      "30" => "和歌山県",
      "31" => "鳥取県",
      "32" => "島根県",
      "33" => "岡山県",
      "34" => "広島県",
      "35" => "山口県",
      "36" => "徳島県",
      "37" => "香川県",
      "38" => "愛媛県",
      "39" => "高知県",
      "40" => "福岡県",
      "41" => "佐賀県",
      "42" => "長崎県",
      "43" => "熊本県",
      "44" => "大分県",
      "45" => "宮崎県",
      "46" => "鹿児島県",
      "47" => "沖縄県",
    }.freeze
    private_constant :JAPAN_PREFECTURES

    def self.japan_prefecture_kana(kanji)
      JAPAN_PREFECTURE_KANA[kanji]
    end

    def self.japan_prefectures_for_select
      JAPAN_PREFECTURES.map do |_code, kanji|
        { value: kanji, label: kanji, kana: JAPAN_PREFECTURE_KANA[kanji] }
      end
    end

    # `US_OUTLYING_AREAS_AS_STATES` (PR) is exposed in the US state dropdown because Stripe Connect
    # onboards those sellers under `country: "US"` with the territory as the `state`.
    def self.subdivisions_for_select(alpha2)
      case alpha2
      when Compliance::Countries::USA.alpha2
        Compliance::Countries::USA
          .subdivisions.values
          .filter_map do |subdivision|
            next unless ["state", "district"].include?(subdivision.type) ||
                        US_OUTLYING_AREAS_AS_STATES.include?(subdivision.code)
            [subdivision.code, subdivision.name]
          end
          .sort_by { |pair| pair.last }
      when Compliance::Countries::CAN.alpha2
        Compliance::Countries::CAN.subdivisions.values.map { |subdivision| [subdivision.code, subdivision.name] }.sort_by { |pair| pair.last }
      when Compliance::Countries::AUS.alpha2
        Compliance::Countries::AUS.subdivisions.values.map { |subdivision| [subdivision.code, subdivision.name] }.sort_by { |pair| pair.last }
      when Compliance::Countries::ARE.alpha2
        Compliance::Countries::ARE.subdivisions.values.map { |subdivision| [subdivision.code, subdivision.translations["en"]] }.sort_by { |pair| pair.last }
      when Compliance::Countries::MEX.alpha2
        Compliance::Countries::MEX.subdivisions.values.map { |subdivision| [subdivision.code, subdivision.name] }.sort_by { |pair| pair.last }
      when Compliance::Countries::IRL.alpha2
        Compliance::Countries::IRL.subdivisions.values
                                  .filter_map { |subdivision| [subdivision.code, subdivision.name] if subdivision.type == "county" }
                                  .sort_by { |pair| pair.last }
      when Compliance::Countries::BRA.alpha2
        Compliance::Countries::BRA.subdivisions.values.map { |subdivision| [subdivision.code, subdivision.name] }.sort_by { |pair| pair.last }
      else
        raise ArgumentError, "Country subdivisions not supported"
      end
    end

    # Returns the subdivision code given a country's alpha2 and a subdivision string.
    #
    # subdivision_str can be a code (like "CA") or name (like "California").
    # subdivision_str is case insensitive
    def self.find_subdivision_code(alpha2, subdivision_str)
      return nil if subdivision_str.nil?
      iso_country = ISO3166::Country[alpha2]
      return nil if iso_country.nil?
      return subdivision_str if iso_country.subdivisions.values.map(&:code).include?(subdivision_str)
      iso_country.subdivisions.values.find { |subdivision| [subdivision.name, subdivision.translations["en"]].map(&:downcase).include?(subdivision_str.downcase) }&.code
    end

    # As a Merchant of Record, Gumroad is required to collect sales tax in these US states.
    TAXABLE_US_STATE_CODES = %w(AR AZ CO CT DC GA HI IA IL IN KS KY LA MA MD MI MN NC ND NE NJ NV NY OH OK PA RI SD TN TX UT VT WA WI WV WY).freeze

    def self.taxable_state?(state_code)
      TAXABLE_US_STATE_CODES.include?(state_code)
    end

    VALID_INDIAN_STATES = %w[
      AP AR AS BR CG GA GJ HR HP JK JH KA
      KL MP MH MN ML MZ NL OR PB RJ SK TN
      TR UK UP WB
      AN CH DH DD DL LD PY
    ].to_set.freeze

    def self.valid_indian_state?(state_code)
      return false if state_code.blank? || state_code.match?(/^\d+$/)

      VALID_INDIAN_STATES.include?(state_code)
    end
    EU_VAT_APPLICABLE_COUNTRY_CODES = [
      AUT, # Austria,
      BEL, # Belgium,
      BGR, # Bulgaria,
      HRV, # Croatia,
      CYP, # Cyprus,
      CZE, # Czechia,
      DNK, # Denmark,
      EST, # Estonia,
      FIN, # Finland,
      FRA, # France,
      DEU, # Germany,
      GRC, # Greece,
      HUN, # Hungary,
      IRL, # Ireland,
      ITA, # Italy,
      LVA, # Latvia,
      LTU, # Lithuania,
      LUX, # Luxembourg,
      MLT, # Malta,
      NLD, # Netherlands,
      POL, # Poland,
      PRT, # Portugal,
      ROU, # Romania,
      SVK, # Slovakia,
      SVN, # Slovenia,
      ESP, # Spain,
      SWE, # Sweden,
      GBR, # United Kingdom
    ].map(&:alpha2).freeze

    NORWAY_VAT_APPLICABLE_COUNTRY_CODES = [
      NOR, # Norway
    ].map(&:alpha2).freeze

    GST_APPLICABLE_COUNTRY_CODES = [
      AUS, # Australia
      SGP, # Singapore
    ].map(&:alpha2).freeze

    OTHER_TAXABLE_COUNTRY_CODES = [
      CAN, # Canada
    ].map(&:alpha2).freeze

    # Shops in these countries show prices without sales tax and add it at checkout. Everywhere else
    # people expect the listed price to be the price they pay, tax included.
    TAX_ADDED_AT_CHECKOUT_COUNTRY_CODES = [
      USA, # United States
      CAN, # Canada
    ].map(&:alpha2).freeze

    def self.listed_price_includes_tax?(country_code)
      country_code.present? && TAX_ADDED_AT_CHECKOUT_COUNTRY_CODES.exclude?(country_code)
    end

    # Some countries are left out of these lists on purpose (e.g. Uganda): Gumroad registers only
    # where it can do so directly. See "Where Gumroad Does Not Register" in docs/taxes.md.
    COUNTRIES_THAT_COLLECT_TAX_ON_ALL_PRODUCTS = [
      Compliance::Countries::ISL.alpha2, # Iceland
      Compliance::Countries::JPN.alpha2, # Japan
      Compliance::Countries::NZL.alpha2, # New Zealand
      Compliance::Countries::ZAF.alpha2, # South Africa
      Compliance::Countries::CHE.alpha2, # Switzerland
      Compliance::Countries::ARE.alpha2, # United Arab Emirates
      Compliance::Countries::IND.alpha2, # India
    ].freeze

    COUNTRIES_THAT_COLLECT_TAX_ON_DIGITAL_PRODUCTS_WITH_TAX_ID_PRO_VALIDATION = [
      Compliance::Countries::BLR.alpha2, # Belarus
      Compliance::Countries::CHL.alpha2, # Chile
      Compliance::Countries::COL.alpha2, # Colombia
      Compliance::Countries::CRI.alpha2, # Costa Rica
      Compliance::Countries::ECU.alpha2, # Ecuador
      Compliance::Countries::EGY.alpha2, # Egypt
      Compliance::Countries::GEO.alpha2, # Georgia
      Compliance::Countries::KAZ.alpha2, # Kazakhstan
      Compliance::Countries::MYS.alpha2, # Malaysia
      Compliance::Countries::MDA.alpha2, # Moldova
      Compliance::Countries::MAR.alpha2, # Morocco
      Compliance::Countries::RUS.alpha2, # Russia
      Compliance::Countries::SAU.alpha2, # Saudi Arabia
      Compliance::Countries::SRB.alpha2, # Serbia
      Compliance::Countries::KOR.alpha2, # South Korea
      Compliance::Countries::THA.alpha2, # Thailand
      Compliance::Countries::TUR.alpha2, # Turkey
      Compliance::Countries::UKR.alpha2, # Ukraine
      Compliance::Countries::UZB.alpha2, # Uzbekistan
      Compliance::Countries::VNM.alpha2 # Vietnam
    ].freeze

    COUNTRIES_THAT_COLLECT_TAX_ON_DIGITAL_PRODUCTS_WITHOUT_TAX_ID_PRO_VALIDATION = [
      Compliance::Countries::BHR.alpha2, # Bahrain
      Compliance::Countries::KEN.alpha2, # Kenya
      Compliance::Countries::NGA.alpha2, # Nigeria
      Compliance::Countries::OMN.alpha2, # Oman
      Compliance::Countries::TZA.alpha2, # Tanzania
    ].freeze

    COUNTRIES_THAT_COLLECT_TAX_ON_DIGITAL_PRODUCTS = COUNTRIES_THAT_COLLECT_TAX_ON_DIGITAL_PRODUCTS_WITH_TAX_ID_PRO_VALIDATION + COUNTRIES_THAT_COLLECT_TAX_ON_DIGITAL_PRODUCTS_WITHOUT_TAX_ID_PRO_VALIDATION

    # The name a buyer in this country actually knows the consumption tax by. Several countries we
    # collect tax in do not call it "VAT" — India and New Zealand call it GST, Japan calls it
    # consumption tax (abbreviated CT), Malaysia calls it service tax — and a receipt that says
    # "VAT" to an Indian buyer reads as if we charged them European tax. This only affects the
    # wording we display; rates, calculation and remittance are unchanged.
    #
    # The checkout UI has the same mapping in `nameOfSalesTaxForCountry`
    # (app/javascript/components/Checkout/index.tsx). Keep the two in sync: if you add a country
    # here, add it there too, otherwise the price a buyer sees at checkout and the receipt they
    # keep will name the same tax differently. (The US and Canada are not listed here because
    # their purchases never reach this mapping — they go through the "Sales tax" branch.)
    TAX_NAME_BY_COUNTRY_CODE = {
      IND.alpha2 => "GST",
      NZL.alpha2 => "GST",
      AUS.alpha2 => "GST",
      SGP.alpha2 => "GST",
      MYS.alpha2 => "Service tax",
      JPN.alpha2 => "CT",
    }.freeze

    # Falls back to "VAT", which is correct for the EU, the UK, Norway and the remaining countries
    # where we collect tax on digital products.
    def self.tax_name_for(country_code)
      TAX_NAME_BY_COUNTRY_CODE.fetch(country_code, "VAT")
    end
  end
end
