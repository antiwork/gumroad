# frozen_string_literal: true

require "spec_helper"

describe Compliance do
  describe Countries do
    describe ".listed_price_includes_tax?" do
      it "is false for the US and Canada, where tax is added at checkout" do
        %w[US CA].each { expect(Compliance::Countries.listed_price_includes_tax?(_1)).to be(false) }
      end

      it "is true for every other country" do
        %w[DE GB AU IN JP SG BR].each { expect(Compliance::Countries.listed_price_includes_tax?(_1)).to be(true) }
      end

      it "is false when the country is not known" do
        [nil, ""].each { expect(Compliance::Countries.listed_price_includes_tax?(_1)).to be(false) }
      end
    end

    describe ".mapping" do
      it "returns a Hash of country codes to countries" do
        expect(Compliance::Countries.mapping).to eq(mapping_expected)
      end
    end

    describe ".alpha2_by_name" do
      it "maps common, ISO, unofficial, and historical country names (case-insensitively) to country codes" do
        expect(Compliance::Countries.alpha2_by_name).to include(
          "united states" => "US",
          "the netherlands" => "NL",
          "russia" => "RU",
          "congo republic" => "CG",
          "macedonia" => "MK",
          "réunion" => "RE",
          "macau" => "MO",
          "ivory coast" => "CI",
        )
      end

      it "downcases keys so casing variations in stored country names still resolve" do
        lookup = Compliance::Countries.alpha2_by_name
        expect(lookup["macedonia, the former yugoslav republic of"]).to eq("MK")
        expect(lookup["MACEDONIA".downcase]).to eq("MK")
      end

      it "keeps common-name precedence over unofficial and historical aliases" do
        expect(Compliance::Countries.alpha2_by_name["united states"]).to eq("US")
      end
    end

    describe ".find_by_name" do
      it "returns the country for a country whose name is the same for `countries` gem and `iso_country_codes` gem" do
        expect(Compliance::Countries.find_by_name("Mexico")).to eq(Compliance::Countries::MEX)
      end

      it "returns the country for a country whose name is different for `countries` gem and `iso_country_codes` gem" do
        expect(Compliance::Countries.find_by_name("South Korea")).to eq(Compliance::Countries::KOR)
        expect(Compliance::Countries.find_by_name("Korea, Republic of")).to eq(Compliance::Countries::KOR)
      end

      it "returns the country for a country whose name is different for `countries` gem and `maxmind/geoip2`" do
        expect(Compliance::Countries.find_by_name("Micronesia, Federated States of")).to eq(Compliance::Countries::FSM)
        expect(Compliance::Countries.find_by_name("Federated States of Micronesia")).to eq(Compliance::Countries::FSM)
      end

      it "returns nil for a nil country name" do
        expect(Compliance::Countries.find_by_name(nil)).to be_nil
      end

      it "resolves the bare long form of an EU VAT state, which the gem itself does not know" do
        # An unresolved name here means the purchase drops out of the EU OSS return entirely.
        expect(Compliance::Countries.find_by_name("Slovak Republic")).to eq(Compliance::Countries::SVK)
      end

      it "returns nil for an empty country name" do
        expect(Compliance::Countries.find_by_name("")).to be_nil
      end

      describe "cache" do
        before { Compliance::Countries.instance_variable_get(:@find_by_name_cache).clear }

        it "looks a found name up in the gem only once" do
          expect(ISO3166::Country).to receive(:find_country_by_any_name).with("Mexico").once.and_call_original

          2.times { expect(Compliance::Countries.find_by_name("Mexico")).to eq(Compliance::Countries::MEX) }
        end

        it "does not keep a name that matches no country" do
          expect(ISO3166::Country).to receive(:find_country_by_any_name).with("Atlantis").twice.and_call_original

          2.times { expect(Compliance::Countries.find_by_name("Atlantis")).to be_nil }
        end

        it "starts over at the limit, so arbitrary names cannot grow it" do
          stub_const("Compliance::Countries::FIND_BY_NAME_CACHE_LIMIT", 2)
          expect(ISO3166::Country).to receive(:find_country_by_any_name).with("Mexico").twice.and_call_original
          allow(ISO3166::Country).to receive(:find_country_by_any_name).with("Canada").and_call_original
          allow(ISO3166::Country).to receive(:find_country_by_any_name).with("Peru").and_call_original

          ["Mexico", "Canada", "Peru", "Mexico"].each { |name| Compliance::Countries.find_by_name(name) }

          expect(Compliance::Countries.instance_variable_get(:@find_by_name_cache).size).to be <= 2
        end
      end
    end

    describe ".historical_names" do
      it "returns an empty array for a nil country name" do
        expect(Compliance::Countries.historical_names(nil)).to eq([])
      end

      it "returns the common name and gumroad historical names" do
        expected_historical_names = ["United States"]

        expect(Compliance::Countries.historical_names("United States")).to eq(expected_historical_names)
      end

      it "returns the common name and gumroad historical names for a country whose name is different for `countries` gem and `iso_country_codes` gem" do
        expected_historical_names = ["South Korea", "Korea, Republic of"]

        expect(Compliance::Countries.historical_names("South Korea")).to eq(expected_historical_names)
        expect(Compliance::Countries.historical_names("Korea, Republic of")).to eq(expected_historical_names)
      end

      it "returns the known names for a country whose name is different for `countries` gem and `maxmind/geoip2`" do
        expected_historical_names = ["Micronesia, Federated States of", "Federated States of Micronesia"]

        expect(Compliance::Countries.historical_names("Micronesia, Federated States of")).to eq(expected_historical_names)
        expect(Compliance::Countries.historical_names("Federated States of Micronesia")).to eq(expected_historical_names)
      end
    end

    describe ".blocked?" do
      it "returns false for United States" do
        expect(Compliance::Countries.blocked?("US")).to be false
      end

      it "returns true for Cuba" do
        expect(Compliance::Countries.blocked?("CU")).to be true
      end

      it "returns true for Iran" do
        expect(Compliance::Countries.blocked?("IR")).to be true
      end

      it "returns true for North Korea" do
        expect(Compliance::Countries.blocked?("KP")).to be true
      end

      it "returns false for Afghanistan (no comprehensive sanctions)" do
        expect(Compliance::Countries.blocked?("AF")).to be false
      end

      it "returns false for Syria (sanctions lifted 2025)" do
        expect(Compliance::Countries.blocked?("SY")).to be false
      end

      it "returns false for Sudan (sanctions lifted 2017)" do
        expect(Compliance::Countries.blocked?("SD")).to be false
      end

      it "returns false for Zimbabwe (sanctions lifted 2024)" do
        expect(Compliance::Countries.blocked?("ZW")).to be false
      end

      it "returns false for Yemen" do
        expect(Compliance::Countries.blocked?("YE")).to be false
      end

      it "returns false for Iraq (sanctions lifted 2004)" do
        expect(Compliance::Countries.blocked?("IQ")).to be false
      end

      it "returns false for Libya (sanctions lifted 2004)" do
        expect(Compliance::Countries.blocked?("LY")).to be false
      end

      it "returns false for Côte d'Ivoire (sanctions lifted 2016)" do
        expect(Compliance::Countries.blocked?("CI")).to be false
      end

      it "returns false for Liberia (sanctions lifted 2016)" do
        expect(Compliance::Countries.blocked?("LR")).to be false
      end

      it "returns false for Lebanon (targeted SDN only)" do
        expect(Compliance::Countries.blocked?("LB")).to be false
      end

      it "returns false for Myanmar (targeted SDN only)" do
        expect(Compliance::Countries.blocked?("MM")).to be false
      end

      it "returns false for Somalia (targeted SDN only)" do
        expect(Compliance::Countries.blocked?("SO")).to be false
      end

      it "returns false for Democratic Republic of the Congo (targeted SDN only)" do
        expect(Compliance::Countries.blocked?("CD")).to be false
      end
    end

    describe ".blocked_subdivision?" do
      it "blocks the occupied Ukrainian regions by their Ukrainian subdivision codes" do
        expect(Compliance::Countries.blocked_subdivision?("UA", "43")).to be true # Crimea
        expect(Compliance::Countries.blocked_subdivision?("UA", "40")).to be true # Sevastopol
        expect(Compliance::Countries.blocked_subdivision?("UA", "14")).to be true # Donetsk
        expect(Compliance::Countries.blocked_subdivision?("UA", "09")).to be true # Luhansk
      end

      it "blocks Crimea when a lookup attributes it to Russia instead of Ukraine" do
        expect(Compliance::Countries.blocked_subdivision?("RU", "CR")).to be true
        expect(Compliance::Countries.blocked_subdivision?("RU", "SEV")).to be true
      end

      it "accepts the full ISO 3166-2 form as well as the bare code" do
        expect(Compliance::Countries.blocked_subdivision?("UA", "UA-43")).to be true
        expect(Compliance::Countries.blocked_subdivision?("ua", "ua-43")).to be true
      end

      it "does not block the rest of Ukraine or Russia" do
        expect(Compliance::Countries.blocked_subdivision?("UA", "30")).to be false # Kyiv
        expect(Compliance::Countries.blocked_subdivision?("UA", "63")).to be false # Kharkiv
        expect(Compliance::Countries.blocked_subdivision?("RU", "MOW")).to be false # Moscow
      end

      it "does not read one country's subdivision codes as another's" do
        # "43" is Crimea under UA and not an RU code at all (ISO 3166-2:RU is alphabetic), so the
        # same string must not cross over.
        expect(Compliance::Countries.blocked_subdivision?("RU", "43")).to be false
        expect(Compliance::Countries.blocked_subdivision?("US", "14")).to be false
      end

      it "returns false when either argument is missing" do
        expect(Compliance::Countries.blocked_subdivision?("UA", nil)).to be false
        expect(Compliance::Countries.blocked_subdivision?(nil, "43")).to be false
        expect(Compliance::Countries.blocked_subdivision?("UA", "")).to be false
      end
    end

    describe ".blocked_location?" do
      it "blocks a comprehensively sanctioned country regardless of subdivision" do
        expect(Compliance::Countries.blocked_location?(alpha2: "CU")).to be true
        expect(Compliance::Countries.blocked_location?(alpha2: "IR", subdivision_code: "07")).to be true
      end

      it "blocks a sanctioned region inside a country we otherwise sell to" do
        expect(Compliance::Countries.blocked_location?(alpha2: "UA", subdivision_code: "14")).to be true
      end

      it "allows a country we sell to when the subdivision is not sanctioned" do
        expect(Compliance::Countries.blocked_location?(alpha2: "UA", subdivision_code: "30")).to be false
        expect(Compliance::Countries.blocked_location?(alpha2: "US", subdivision_code: "CA")).to be false
      end
    end

    describe ".for_select" do
      it "returns a sorted array of country names and codes" do
        expect(Compliance::Countries.for_select).to eq(for_select_expected)
      end

      it "omits OFAC-blocked countries and Stripe-restricted Syria" do
        codes = Compliance::Countries.for_select.map(&:first)
        expect(codes).not_to include("CU", "IR", "KP", "SY")
      end
    end

    describe ".for_select_for_seller_compliance" do
      it "excludes Puerto Rico so sellers cannot pick the territory we model as a US state" do
        codes = Compliance::Countries.for_select_for_seller_compliance.map(&:first)
        expect(codes).not_to include("PR")
      end

      it "keeps the other US outlying areas because they are valid PayPal payout countries" do
        codes = Compliance::Countries.for_select_for_seller_compliance.map(&:first)
        %w[AS GU MP UM VI].each do |territory|
          expect(codes).to include(territory), "expected #{territory} to remain selectable but it was excluded"
        end
      end

      it "leaves every other country in place" do
        full = Compliance::Countries.for_select.map(&:first)
        filtered = Compliance::Countries.for_select_for_seller_compliance.map(&:first)
        expect(full - filtered).to match_array(%w[PR GF GP MQ YT MF])
      end

      it "excludes the French overseas departments Stripe onboards under France from the seller list" do
        codes = Compliance::Countries.for_select_for_seller_compliance.map(&:first)
        expect(codes & %w[GF GP MQ YT MF]).to be_empty
        expect(codes).to include("FR", "RE")
      end

      it "keeps the French overseas departments in the buyer-facing list" do
        codes = Compliance::Countries.for_select.map(&:first)
        expect(codes).to include("GF", "GP", "MQ", "YT", "MF")
      end
    end

    describe ".for_select_for_business_representative" do
      it "keeps the French overseas departments, drops Puerto Rico, and otherwise matches for_select" do
        codes = Compliance::Countries.for_select_for_business_representative.map(&:first)
        expect(codes).to include("GF", "GP", "MQ", "YT", "MF")
        expect(Compliance::Countries.for_select.map(&:first) - codes).to eq(["PR"])
      end
    end

    describe ".country_with_flag_by_name" do
      context "for a valid country name" do
        it "returns a country with its corresponding flag" do
          expect(Compliance::Countries.country_with_flag_by_name("United States")).to eq("🇺🇸 United States")
        end
      end

      context "for an invalid country name" do
        it "returns 'Elsewhere'" do
          expect(Compliance::Countries.country_with_flag_by_name("Mordor")).to eq("🌎 Elsewhere")
        end
      end

      context "when country name is nil" do
        it "returns 'Elsewhere'" do
          expect(Compliance::Countries.country_with_flag_by_name(nil)).to eq("🌎 Elsewhere")
        end
      end
    end

    describe ".elsewhere_with_flag" do
      it "returns 'Elsewhere' with globe emoji" do
        expect(Compliance::Countries.elsewhere_with_flag).to eq("🌎 Elsewhere")
      end
    end

    describe ".subdivisions_for_select" do
      it "returns expected subdivisions for united states" do
        expect(Compliance::Countries.subdivisions_for_select(Compliance::Countries::USA.alpha2)).to eq(united_states_subdivisions_for_select_expected)
      end

      it "returns expected subdivisions for canada" do
        expect(Compliance::Countries.subdivisions_for_select(Compliance::Countries::CAN.alpha2)).to eq(canada_subdivisions_for_select_expected)
      end

      it "returns expected subdivisions for australia" do
        expect(Compliance::Countries.subdivisions_for_select(Compliance::Countries::AUS.alpha2)).to eq(australia_subdivisions_for_select_expected)
      end

      it "returns expected subdivisions for united arab emirates" do
        expect(Compliance::Countries.subdivisions_for_select(Compliance::Countries::ARE.alpha2)).to eq(united_arab_emirates_subdivisions_for_select_expected)
      end

      it "returns expected subdivisions for mexico" do
        expect(Compliance::Countries.subdivisions_for_select(Compliance::Countries::MEX.alpha2)).to eq(mexico_subdivisions_for_select_expected)
      end

      it "returns expected subdivisions for ireland" do
        expect(Compliance::Countries.subdivisions_for_select(Compliance::Countries::IRL.alpha2)).to eq(ireland_subdivisions_for_select_expected)
      end

      it "raises an ArgumentError for a country we haven't added subdivision support for yet" do
        expect do
          Compliance::Countries.subdivisions_for_select(Compliance::Countries::QAT.alpha2)
        end.to raise_error(ArgumentError).with_message("Country subdivisions not supported")
      end
    end

    describe ".japan_prefectures_for_select" do
      it "returns all 47 Japan prefectures" do
        prefectures = Compliance::Countries.japan_prefectures_for_select
        expect(prefectures.length).to eq(47)
      end

      it "includes value, label, and kana for each prefecture" do
        prefectures = Compliance::Countries.japan_prefectures_for_select
        prefectures.each do |prefecture|
          expect(prefecture).to have_key(:value)
          expect(prefecture).to have_key(:label)
          expect(prefecture).to have_key(:kana)
          expect(prefecture[:value]).to eq(prefecture[:label])
        end
      end

      it "covers exactly the ISO 3166-2 prefecture codes" do
        expect(Compliance::Countries::JPN.subdivisions.keys.sort).to eq((1..47).map { |n| format("%02d", n) })
      end

      it "has a name and a kana reading for every prefecture" do
        prefectures = Compliance::Countries.japan_prefectures_for_select
        expect(prefectures.map { |prefecture| prefecture[:value] }).to all(be_present)
        expect(prefectures.map { |prefecture| prefecture[:value] }.uniq.length).to eq(47)
        prefectures.each do |prefecture|
          expect(prefecture[:kana]).to be_present
          expect(prefecture[:kana]).to eq(Compliance::Countries.japan_prefecture_kana(prefecture[:value]))
        end
      end

      it "returns named prefectures when the countries gem carries no Japanese translations" do
        # Production loads no Japanese locale, so the countries gem slices every
        # subdivision's translations down to the loaded locales and the Japanese name is gone.
        subdivisions_without_ja = Compliance::Countries::JPN.subdivisions.transform_values do |subdivision|
          ISO3166::Subdivision.new(
            "code" => subdivision.code,
            "name" => subdivision.name,
            "translations" => { "en" => subdivision.name }
          )
        end
        allow(Compliance::Countries::JPN).to receive(:subdivisions).and_return(subdivisions_without_ja)

        prefectures = Compliance::Countries.japan_prefectures_for_select
        expect(prefectures.length).to eq(47)
        expect(prefectures.map { |prefecture| prefecture[:value] }).to all(be_present)
        expect(prefectures.map { |prefecture| prefecture[:label] }).to all(be_present)
      end
    end

    describe ".japan_prefecture_kana" do
      it "returns the kana reading for a valid prefecture" do
        expect(Compliance::Countries.japan_prefecture_kana("東京都")).to eq("トウキョウト")
        expect(Compliance::Countries.japan_prefecture_kana("北海道")).to eq("ホッカイドウ")
        expect(Compliance::Countries.japan_prefecture_kana("大阪府")).to eq("オオサカフ")
      end

      it "returns nil for an invalid prefecture" do
        expect(Compliance::Countries.japan_prefecture_kana("Invalid")).to be_nil
      end
    end

    describe ".find_subdivision_code" do
      it "returns the subdivision code for a valid subdivision code" do
        expect(Compliance::Countries.find_subdivision_code(Compliance::Countries::USA.alpha2, "CA")).to eq("CA")
      end

      it "returns the subdivision code for a valid subdivision name" do
        expect(Compliance::Countries.find_subdivision_code(Compliance::Countries::USA.alpha2, "California")).to eq("CA")
      end

      it "returns a subdivision code for a valid subdivision name with more than one word" do
        expect(Compliance::Countries.find_subdivision_code(Compliance::Countries::USA.alpha2, "North Dakota")).to eq("ND")
      end

      it "returns a subdivision code for a valid but mixed case subdivision name" do
        expect(Compliance::Countries.find_subdivision_code(Compliance::Countries::USA.alpha2, "caliFornia")).to eq("CA")
      end

      it "returns a subdivision code for a valid but mixed case subdivision name with more than one word" do
        expect(Compliance::Countries.find_subdivision_code(Compliance::Countries::USA.alpha2, "north dakota")).to eq("ND")
      end

      it "returns a subdivision code for mixed case District of Columbia" do
        expect(Compliance::Countries.find_subdivision_code(Compliance::Countries::USA.alpha2, "distriCt of columbiA")).to eq("DC")
      end

      it "returns nil for an invalid subdivision name" do
        expect(Compliance::Countries.find_subdivision_code(Compliance::Countries::USA.alpha2, nil)).to eq(nil)
      end

      it "returns nil for a nil country code" do
        expect(Compliance::Countries.find_subdivision_code(nil, "California")).to eq(nil)
      end

      it "returns nil for a mismatched country and subdivision combination" do
        expect(Compliance::Countries.find_subdivision_code(Compliance::Countries::AUS.alpha2, "California")).to eq(nil)
      end

      it "returns a subdivision code for mixed case Newfoundland and Labrador" do
        expect(Compliance::Countries.find_subdivision_code(Compliance::Countries::CAN.alpha2, "newfoundlanD and labraDor")).to eq("NL")
      end

      it "returns nil for a country without any subdivisions" do
        expect(Compliance::Countries.find_subdivision_code(Compliance::Countries::PRI.alpha2, "Puerto Rico")).to eq(nil)
      end

      it "returns the expected subdivision code for a subdivision name given in the `countries` gem" do
        expect(Compliance::Countries.find_subdivision_code(Compliance::Countries::ARE.alpha2, "Dubayy")).to eq("DU")
      end

      it "returns the expected subdivision code for a subdivision name's English translation in the `countries` gem" do
        expect(Compliance::Countries.find_subdivision_code(Compliance::Countries::ARE.alpha2, "Dubai")).to eq("DU")
      end
    end
  end

  def mapping_expected
    {
      "AD" => "Andorra",
      "AE" => "United Arab Emirates",
      "AF" => "Afghanistan",
      "AG" => "Antigua and Barbuda",
      "AI" => "Anguilla",
      "AL" => "Albania",
      "AM" => "Armenia",
      "AO" => "Angola",
      "AQ" => "Antarctica",
      "AR" => "Argentina",
      "AS" => "American Samoa",
      "AT" => "Austria",
      "AU" => "Australia",
      "AW" => "Aruba",
      "AX" => "Åland Islands",
      "AZ" => "Azerbaijan",
      "BA" => "Bosnia and Herzegovina",
      "BB" => "Barbados",
      "BD" => "Bangladesh",
      "BE" => "Belgium",
      "BF" => "Burkina Faso",
      "BG" => "Bulgaria",
      "BH" => "Bahrain",
      "BI" => "Burundi",
      "BJ" => "Benin",
      "BL" => "Saint Barthélemy",
      "BM" => "Bermuda",
      "BN" => "Brunei Darussalam",
      "BO" => "Bolivia",
      "BQ" => "Bonaire, Sint Eustatius and Saba",
      "BR" => "Brazil",
      "BS" => "Bahamas",
      "BT" => "Bhutan",
      "BV" => "Bouvet Island",
      "BW" => "Botswana",
      "BY" => "Belarus",
      "BZ" => "Belize",
      "CA" => "Canada",
      "CC" => "Cocos (Keeling) Islands",
      "CD" => "Congo, The Democratic Republic of the",
      "CF" => "Central African Republic",
      "CG" => "Congo",
      "CH" => "Switzerland",
      "CI" => "Côte d'Ivoire",
      "CK" => "Cook Islands",
      "CL" => "Chile",
      "CM" => "Cameroon",
      "CN" => "China",
      "CO" => "Colombia",
      "CR" => "Costa Rica",
      "CU" => "Cuba",
      "CV" => "Cabo Verde",
      "CW" => "Curaçao",
      "CX" => "Christmas Island",
      "CY" => "Cyprus",
      "CZ" => "Czechia",
      "DE" => "Germany",
      "DJ" => "Djibouti",
      "DK" => "Denmark",
      "DM" => "Dominica",
      "DO" => "Dominican Republic",
      "DZ" => "Algeria",
      "EC" => "Ecuador",
      "EE" => "Estonia",
      "EG" => "Egypt",
      "EH" => "Western Sahara",
      "ER" => "Eritrea",
      "ES" => "Spain",
      "ET" => "Ethiopia",
      "FI" => "Finland",
      "FJ" => "Fiji",
      "FK" => "Falkland Islands (Malvinas)",
      "FM" => "Micronesia, Federated States of",
      "FO" => "Faroe Islands",
      "FR" => "France",
      "GA" => "Gabon",
      "GB" => "United Kingdom",
      "GD" => "Grenada",
      "GE" => "Georgia",
      "GF" => "French Guiana",
      "GG" => "Guernsey",
      "GH" => "Ghana",
      "GI" => "Gibraltar",
      "GL" => "Greenland",
      "GM" => "Gambia",
      "GN" => "Guinea",
      "GP" => "Guadeloupe",
      "GQ" => "Equatorial Guinea",
      "GR" => "Greece",
      "GS" => "South Georgia and the South Sandwich Islands",
      "GT" => "Guatemala",
      "GU" => "Guam",
      "GW" => "Guinea-Bissau",
      "GY" => "Guyana",
      "HK" => "Hong Kong",
      "HM" => "Heard Island and McDonald Islands",
      "HN" => "Honduras",
      "HR" => "Croatia",
      "HT" => "Haiti",
      "HU" => "Hungary",
      "ID" => "Indonesia",
      "IE" => "Ireland",
      "IL" => "Israel",
      "IM" => "Isle of Man",
      "IN" => "India",
      "IO" => "British Indian Ocean Territory",
      "IQ" => "Iraq",
      "IR" => "Iran",
      "IS" => "Iceland",
      "IT" => "Italy",
      "JE" => "Jersey",
      "JM" => "Jamaica",
      "JO" => "Jordan",
      "JP" => "Japan",
      "KE" => "Kenya",
      "KG" => "Kyrgyzstan",
      "KH" => "Cambodia",
      "KI" => "Kiribati",
      "KM" => "Comoros",
      "KN" => "Saint Kitts and Nevis",
      "KP" => "North Korea",
      "KR" => "South Korea",
      "KW" => "Kuwait",
      "KY" => "Cayman Islands",
      "KZ" => "Kazakhstan",
      "LA" => "Lao People's Democratic Republic",
      "LB" => "Lebanon",
      "LC" => "Saint Lucia",
      "LI" => "Liechtenstein",
      "LK" => "Sri Lanka",
      "LR" => "Liberia",
      "LS" => "Lesotho",
      "LT" => "Lithuania",
      "LU" => "Luxembourg",
      "LV" => "Latvia",
      "LY" => "Libya",
      "MA" => "Morocco",
      "MC" => "Monaco",
      "MD" => "Moldova",
      "ME" => "Montenegro",
      "MF" => "Saint Martin (French part)",
      "MG" => "Madagascar",
      "MH" => "Marshall Islands",
      "MK" => "North Macedonia",
      "ML" => "Mali",
      "MM" => "Myanmar",
      "MN" => "Mongolia",
      "MO" => "Macao",
      "MP" => "Northern Mariana Islands",
      "MQ" => "Martinique",
      "MR" => "Mauritania",
      "MS" => "Montserrat",
      "MT" => "Malta",
      "MU" => "Mauritius",
      "MV" => "Maldives",
      "MW" => "Malawi",
      "MX" => "Mexico",
      "MY" => "Malaysia",
      "MZ" => "Mozambique",
      "NA" => "Namibia",
      "NC" => "New Caledonia",
      "NE" => "Niger",
      "NF" => "Norfolk Island",
      "NG" => "Nigeria",
      "NI" => "Nicaragua",
      "NL" => "Netherlands",
      "NO" => "Norway",
      "NP" => "Nepal",
      "NR" => "Nauru",
      "NU" => "Niue",
      "NZ" => "New Zealand",
      "OM" => "Oman",
      "PA" => "Panama",
      "PE" => "Peru",
      "PF" => "French Polynesia",
      "PG" => "Papua New Guinea",
      "PH" => "Philippines",
      "PK" => "Pakistan",
      "PL" => "Poland",
      "PM" => "Saint Pierre and Miquelon",
      "PN" => "Pitcairn",
      "PR" => "Puerto Rico",
      "PS" => "Palestine, State of",
      "PT" => "Portugal",
      "PW" => "Palau",
      "PY" => "Paraguay",
      "QA" => "Qatar",
      "RE" => "Réunion",
      "RO" => "Romania",
      "RS" => "Serbia",
      "RU" => "Russian Federation",
      "RW" => "Rwanda",
      "SA" => "Saudi Arabia",
      "SB" => "Solomon Islands",
      "SC" => "Seychelles",
      "SD" => "Sudan",
      "SE" => "Sweden",
      "SG" => "Singapore",
      "SH" => "Saint Helena, Ascension and Tristan da Cunha",
      "SI" => "Slovenia",
      "SJ" => "Svalbard and Jan Mayen",
      "SK" => "Slovakia",
      "SL" => "Sierra Leone",
      "SM" => "San Marino",
      "SN" => "Senegal",
      "SO" => "Somalia",
      "SR" => "Suriname",
      "SS" => "South Sudan",
      "ST" => "Sao Tome and Principe",
      "SV" => "El Salvador",
      "SX" => "Sint Maarten (Dutch part)",
      "SY" => "Syrian Arab Republic",
      "SZ" => "Eswatini",
      "TC" => "Turks and Caicos Islands",
      "TD" => "Chad",
      "TF" => "French Southern Territories",
      "TG" => "Togo",
      "TH" => "Thailand",
      "TJ" => "Tajikistan",
      "TK" => "Tokelau",
      "TL" => "Timor-Leste",
      "TM" => "Turkmenistan",
      "TN" => "Tunisia",
      "TO" => "Tonga",
      "TR" => "Türkiye",
      "TT" => "Trinidad and Tobago",
      "TV" => "Tuvalu",
      "TW" => "Taiwan",
      "TZ" => "Tanzania",
      "UA" => "Ukraine",
      "UG" => "Uganda",
      "UM" => "United States Minor Outlying Islands",
      "US" => "United States",
      "UY" => "Uruguay",
      "UZ" => "Uzbekistan",
      "VA" => "Holy See (Vatican City State)",
      "VC" => "Saint Vincent and the Grenadines",
      "VE" => "Venezuela",
      "VG" => "Virgin Islands, British",
      "VI" => "Virgin Islands, U.S.",
      "VN" => "Vietnam",
      "VU" => "Vanuatu",
      "WF" => "Wallis and Futuna",
      "WS" => "Samoa",
      "XK" => "Kosovo",
      "YE" => "Yemen",
      "YT" => "Mayotte",
      "ZA" => "South Africa",
      "ZM" => "Zambia",
      "ZW" => "Zimbabwe"
    }
  end

  def for_select_expected
    [
      ["AF", "Afghanistan"],
      ["AL", "Albania"],
      ["DZ", "Algeria"],
      ["AS", "American Samoa"],
      ["AD", "Andorra"],
      ["AO", "Angola"],
      ["AI", "Anguilla"],
      ["AQ", "Antarctica"],
      ["AG", "Antigua and Barbuda"],
      ["AR", "Argentina"],
      ["AM", "Armenia"],
      ["AW", "Aruba"],
      ["AU", "Australia"],
      ["AT", "Austria"],
      ["AZ", "Azerbaijan"],
      ["BS", "Bahamas"],
      ["BH", "Bahrain"],
      ["BD", "Bangladesh"],
      ["BB", "Barbados"],
      ["BY", "Belarus"],
      ["BE", "Belgium"],
      ["BZ", "Belize"],
      ["BJ", "Benin"],
      ["BM", "Bermuda"],
      ["BT", "Bhutan"],
      ["BO", "Bolivia"],
      ["BQ", "Bonaire, Sint Eustatius and Saba"],
      ["BA", "Bosnia and Herzegovina"],
      ["BW", "Botswana"],
      ["BV", "Bouvet Island"],
      ["BR", "Brazil"],
      ["IO", "British Indian Ocean Territory"],
      ["BN", "Brunei Darussalam"],
      ["BG", "Bulgaria"],
      ["BF", "Burkina Faso"],
      ["BI", "Burundi"],
      ["CV", "Cabo Verde"],
      ["KH", "Cambodia"],
      ["CM", "Cameroon"],
      ["CA", "Canada"],
      ["KY", "Cayman Islands"],
      ["CF", "Central African Republic"],
      ["TD", "Chad"],
      ["CL", "Chile"],
      ["CN", "China"],
      ["CX", "Christmas Island"],
      ["CC", "Cocos (Keeling) Islands"],
      ["CO", "Colombia"],
      ["KM", "Comoros"],
      ["CG", "Congo"],
      ["CD", "Congo, The Democratic Republic of the"],
      ["CK", "Cook Islands"],
      ["CR", "Costa Rica"],
      ["HR", "Croatia"],
      ["CW", "Curaçao"],
      ["CY", "Cyprus"],
      ["CZ", "Czechia"],
      ["CI", "Côte d'Ivoire"],
      ["DK", "Denmark"],
      ["DJ", "Djibouti"],
      ["DM", "Dominica"],
      ["DO", "Dominican Republic"],
      ["EC", "Ecuador"],
      ["EG", "Egypt"],
      ["SV", "El Salvador"],
      ["GQ", "Equatorial Guinea"],
      ["ER", "Eritrea"],
      ["EE", "Estonia"],
      ["SZ", "Eswatini"],
      ["ET", "Ethiopia"],
      ["FK", "Falkland Islands (Malvinas)"],
      ["FO", "Faroe Islands"],
      ["FJ", "Fiji"],
      ["FI", "Finland"],
      ["FR", "France"],
      ["GF", "French Guiana"],
      ["PF", "French Polynesia"],
      ["TF", "French Southern Territories"],
      ["GA", "Gabon"],
      ["GM", "Gambia"],
      ["GE", "Georgia"],
      ["DE", "Germany"],
      ["GH", "Ghana"],
      ["GI", "Gibraltar"],
      ["GR", "Greece"],
      ["GL", "Greenland"],
      ["GD", "Grenada"],
      ["GP", "Guadeloupe"],
      ["GU", "Guam"],
      ["GT", "Guatemala"],
      ["GG", "Guernsey"],
      ["GN", "Guinea"],
      ["GW", "Guinea-Bissau"],
      ["GY", "Guyana"],
      ["HT", "Haiti"],
      ["HM", "Heard Island and McDonald Islands"],
      ["VA", "Holy See (Vatican City State)"],
      ["HN", "Honduras"],
      ["HK", "Hong Kong"],
      ["HU", "Hungary"],
      ["IS", "Iceland"],
      ["IN", "India"],
      ["ID", "Indonesia"],
      ["IQ", "Iraq"],
      ["IE", "Ireland"],
      ["IM", "Isle of Man"],
      ["IL", "Israel"],
      ["IT", "Italy"],
      ["JM", "Jamaica"],
      ["JP", "Japan"],
      ["JE", "Jersey"],
      ["JO", "Jordan"],
      ["KZ", "Kazakhstan"],
      ["KE", "Kenya"],
      ["KI", "Kiribati"],
      ["XK", "Kosovo"],
      ["KW", "Kuwait"],
      ["KG", "Kyrgyzstan"],
      ["LA", "Lao People's Democratic Republic"],
      ["LV", "Latvia"],
      ["LB", "Lebanon"],
      ["LS", "Lesotho"],
      ["LR", "Liberia"],
      ["LY", "Libya"],
      ["LI", "Liechtenstein"],
      ["LT", "Lithuania"],
      ["LU", "Luxembourg"],
      ["MO", "Macao"],
      ["MG", "Madagascar"],
      ["MW", "Malawi"],
      ["MY", "Malaysia"],
      ["MV", "Maldives"],
      ["ML", "Mali"],
      ["MT", "Malta"],
      ["MH", "Marshall Islands"],
      ["MQ", "Martinique"],
      ["MR", "Mauritania"],
      ["MU", "Mauritius"],
      ["YT", "Mayotte"],
      ["MX", "Mexico"],
      ["FM", "Micronesia, Federated States of"],
      ["MD", "Moldova"],
      ["MC", "Monaco"],
      ["MN", "Mongolia"],
      ["ME", "Montenegro"],
      ["MS", "Montserrat"],
      ["MA", "Morocco"],
      ["MZ", "Mozambique"],
      ["MM", "Myanmar"],
      ["NA", "Namibia"],
      ["NR", "Nauru"],
      ["NP", "Nepal"],
      ["NL", "Netherlands"],
      ["NC", "New Caledonia"],
      ["NZ", "New Zealand"],
      ["NI", "Nicaragua"],
      ["NE", "Niger"],
      ["NG", "Nigeria"],
      ["NU", "Niue"],
      ["NF", "Norfolk Island"],
      ["MK", "North Macedonia"],
      ["MP", "Northern Mariana Islands"],
      ["NO", "Norway"],
      ["OM", "Oman"],
      ["PK", "Pakistan"],
      ["PW", "Palau"],
      ["PS", "Palestine, State of"],
      ["PA", "Panama"],
      ["PG", "Papua New Guinea"],
      ["PY", "Paraguay"],
      ["PE", "Peru"],
      ["PH", "Philippines"],
      ["PN", "Pitcairn"],
      ["PL", "Poland"],
      ["PT", "Portugal"],
      ["PR", "Puerto Rico"],
      ["QA", "Qatar"],
      ["RO", "Romania"],
      ["RU", "Russian Federation"],
      ["RW", "Rwanda"],
      ["RE", "Réunion"],
      ["BL", "Saint Barthélemy"],
      ["SH", "Saint Helena, Ascension and Tristan da Cunha"],
      ["KN", "Saint Kitts and Nevis"],
      ["LC", "Saint Lucia"],
      ["MF", "Saint Martin (French part)"],
      ["PM", "Saint Pierre and Miquelon"],
      ["VC", "Saint Vincent and the Grenadines"],
      ["WS", "Samoa"],
      ["SM", "San Marino"],
      ["ST", "Sao Tome and Principe"],
      ["SA", "Saudi Arabia"],
      ["SN", "Senegal"],
      ["RS", "Serbia"],
      ["SC", "Seychelles"],
      ["SL", "Sierra Leone"],
      ["SG", "Singapore"],
      ["SX", "Sint Maarten (Dutch part)"],
      ["SK", "Slovakia"],
      ["SI", "Slovenia"],
      ["SB", "Solomon Islands"],
      ["SO", "Somalia"],
      ["ZA", "South Africa"],
      ["GS", "South Georgia and the South Sandwich Islands"],
      ["KR", "South Korea"],
      ["SS", "South Sudan"],
      ["ES", "Spain"],
      ["LK", "Sri Lanka"],
      ["SD", "Sudan"],
      ["SR", "Suriname"],
      ["SJ", "Svalbard and Jan Mayen"],
      ["SE", "Sweden"],
      ["CH", "Switzerland"],
      ["TW", "Taiwan"],
      ["TJ", "Tajikistan"],
      ["TZ", "Tanzania"],
      ["TH", "Thailand"],
      ["TL", "Timor-Leste"],
      ["TG", "Togo"],
      ["TK", "Tokelau"],
      ["TO", "Tonga"],
      ["TT", "Trinidad and Tobago"],
      ["TN", "Tunisia"],
      ["TM", "Turkmenistan"],
      ["TC", "Turks and Caicos Islands"],
      ["TV", "Tuvalu"],
      ["TR", "Türkiye"],
      ["UG", "Uganda"],
      ["UA", "Ukraine"],
      ["AE", "United Arab Emirates"],
      ["GB", "United Kingdom"],
      ["US", "United States"],
      ["UM", "United States Minor Outlying Islands"],
      ["UY", "Uruguay"],
      ["UZ", "Uzbekistan"],
      ["VU", "Vanuatu"],
      ["VE", "Venezuela"],
      ["VN", "Vietnam"],
      ["VG", "Virgin Islands, British"],
      ["VI", "Virgin Islands, U.S."],
      ["WF", "Wallis and Futuna"],
      ["EH", "Western Sahara"],
      ["YE", "Yemen"],
      ["ZM", "Zambia"],
      ["ZW", "Zimbabwe"],
      ["AX", "Åland Islands"]
    ]
  end

  def united_states_subdivisions_for_select_expected
    [
      ["AL", "Alabama"],
      ["AK", "Alaska"],
      ["AZ", "Arizona"],
      ["AR", "Arkansas"],
      ["CA", "California"],
      ["CO", "Colorado"],
      ["CT", "Connecticut"],
      ["DE", "Delaware"],
      ["DC", "District of Columbia"],
      ["FL", "Florida"],
      ["GA", "Georgia"],
      ["HI", "Hawaii"],
      ["ID", "Idaho"],
      ["IL", "Illinois"],
      ["IN", "Indiana"],
      ["IA", "Iowa"],
      ["KS", "Kansas"],
      ["KY", "Kentucky"],
      ["LA", "Louisiana"],
      ["ME", "Maine"],
      ["MD", "Maryland"],
      ["MA", "Massachusetts"],
      ["MI", "Michigan"],
      ["MN", "Minnesota"],
      ["MS", "Mississippi"],
      ["MO", "Missouri"],
      ["MT", "Montana"],
      ["NE", "Nebraska"],
      ["NV", "Nevada"],
      ["NH", "New Hampshire"],
      ["NJ", "New Jersey"],
      ["NM", "New Mexico"],
      ["NY", "New York"],
      ["NC", "North Carolina"],
      ["ND", "North Dakota"],
      ["OH", "Ohio"],
      ["OK", "Oklahoma"],
      ["OR", "Oregon"],
      ["PA", "Pennsylvania"],
      ["PR", "Puerto Rico"],
      ["RI", "Rhode Island"],
      ["SC", "South Carolina"],
      ["SD", "South Dakota"],
      ["TN", "Tennessee"],
      ["TX", "Texas"],
      ["UT", "Utah"],
      ["VT", "Vermont"],
      ["VA", "Virginia"],
      ["WA", "Washington"],
      ["WV", "West Virginia"],
      ["WI", "Wisconsin"],
      ["WY", "Wyoming"]
    ]
  end

  def canada_subdivisions_for_select_expected
    [
      ["AB", "Alberta"],
      ["BC", "British Columbia"],
      ["MB", "Manitoba"],
      ["NB", "New Brunswick"],
      ["NL", "Newfoundland and Labrador"],
      ["NT", "Northwest Territories"],
      ["NS", "Nova Scotia"],
      ["NU", "Nunavut"],
      ["ON", "Ontario"],
      ["PE", "Prince Edward Island"],
      ["QC", "Quebec"],
      ["SK", "Saskatchewan"],
      ["YT", "Yukon"]
    ]
  end

  def australia_subdivisions_for_select_expected
    [
      ["ACT", "Australian Capital Territory"],
      ["NSW", "New South Wales"],
      ["NT", "Northern Territory"],
      ["QLD", "Queensland"],
      ["SA", "South Australia"],
      ["TAS", "Tasmania"],
      ["VIC", "Victoria"],
      ["WA", "Western Australia"]
    ]
  end

  def united_arab_emirates_subdivisions_for_select_expected
    [
      ["AZ", "Abu Dhabi"],
      ["AJ", "Ajman"],
      ["DU", "Dubai"],
      ["FU", "Fujairah"],
      ["RK", "Ras al-Khaimah"],
      ["SH", "Sharjah"],
      ["UQ", "Umm al-Quwain"]
    ]
  end

  def mexico_subdivisions_for_select_expected
    [
      ["AGU", "Aguascalientes"],
      ["BCN", "Baja California"],
      ["BCS", "Baja California Sur"],
      ["CAM", "Campeche"],
      ["CHP", "Chiapas"],
      ["CHH", "Chihuahua"],
      ["CMX", "Ciudad de México"],
      ["COA", "Coahuila"],
      ["COL", "Colima"],
      ["DUR", "Durango"],
      ["GUA", "Guanajuato"],
      ["GRO", "Guerrero"],
      ["HID", "Hidalgo"],
      ["JAL", "Jalisco"],
      ["MIC", "Michoacán"],
      ["MOR", "Morelos"],
      ["MEX", "México"],
      ["NAY", "Nayarit"],
      ["NLE", "Nuevo León"],
      ["OAX", "Oaxaca"],
      ["PUE", "Puebla"],
      ["QUE", "Querétaro"],
      ["ROO", "Quintana Roo"],
      ["SLP", "San Luis Potosí"],
      ["SIN", "Sinaloa"],
      ["SON", "Sonora"],
      ["TAB", "Tabasco"],
      ["TAM", "Tamaulipas"],
      ["TLA", "Tlaxcala"],
      ["VER", "Veracruz"],
      ["YUC", "Yucatán"],
      ["ZAC", "Zacatecas"]
    ]
  end

  def ireland_subdivisions_for_select_expected
    [
      ["CW", "Carlow"],
      ["CN", "Cavan"],
      ["CE", "Clare"],
      ["CO", "Cork"],
      ["DL", "Donegal"],
      ["D", "Dublin"],
      ["G", "Galway"],
      ["KY", "Kerry"],
      ["KE", "Kildare"],
      ["KK", "Kilkenny"],
      ["LS", "Laois"],
      ["LM", "Leitrim"],
      ["LK", "Limerick"],
      ["LD", "Longford"],
      ["LH", "Louth"],
      ["MO", "Mayo"],
      ["MH", "Meath"],
      ["MN", "Monaghan"],
      ["OY", "Offaly"],
      ["RN", "Roscommon"],
      ["SO", "Sligo"],
      ["TA", "Tipperary"],
      ["WD", "Waterford"],
      ["WH", "Westmeath"],
      ["WX", "Wexford"],
      ["WW", "Wicklow"]
    ]
  end

  def taxable_region_codes_expected
    [
      "US_AL",
      "US_AK",
      "US_AZ",
      "US_AR",
      "US_CA",
      "US_CO",
      "US_CT",
      "US_DE",
      "US_DC",
      "US_FL",
      "US_GA",
      "US_HI",
      "US_ID",
      "US_IL",
      "US_IN",
      "US_IA",
      "US_KS",
      "US_KY",
      "US_LA",
      "US_ME",
      "US_MD",
      "US_MA",
      "US_MI",
      "US_MN",
      "US_MS",
      "US_MO",
      "US_MT",
      "US_NE",
      "US_NV",
      "US_NH",
      "US_NJ",
      "US_NM",
      "US_NY",
      "US_NC",
      "US_ND",
      "US_OH",
      "US_OK",
      "US_OR",
      "US_PA",
      "US_PR",
      "US_RI",
      "US_SC",
      "US_SD",
      "US_TN",
      "US_TX",
      "US_UT",
      "US_VT",
      "US_VA",
      "US_WA",
      "US_WV",
      "US_WI",
      "US_WY",
    ]
  end

  describe ".es_postal_code_vat_exempt?" do
    it "is true for Las Palmas, Santa Cruz de Tenerife, Ceuta and Melilla codes" do
      %w[35000 35001 38001 38999 51001 52001 52080].each { expect(described_class.es_postal_code_vat_exempt?(_1)).to be(true) }
    end

    it "is false for mainland, malformed and blank codes" do
      ["08001", "28001", "34999", "39000", "3500", "350000", "35", "3500A", " 35001x", nil, "", "   "].each do |code|
        expect(described_class.es_postal_code_vat_exempt?(code)).to be(false)
      end
    end

    it "tolerates surrounding whitespace" do
      expect(described_class.es_postal_code_vat_exempt?(" 38400 ")).to be(true)
    end
  end
end
