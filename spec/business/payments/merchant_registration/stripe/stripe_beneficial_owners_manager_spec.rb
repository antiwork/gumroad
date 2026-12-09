# frozen_string_literal: true

require "spec_helper"

describe StripeBeneficialOwnersManager do
  let(:user) { create(:user) }
  let(:stripe_account_id) { "acct_test_1234" }
  let(:merchant_account) do
    create(:merchant_account, user:, country: "GB", currency: "gbp",
                              charge_processor_merchant_id: stripe_account_id)
  end

  let(:representative_person) do
    Stripe::StripeObject.construct_from(
      id: "person_rep",
      first_name: "Justin",
      last_name: "Director",
      relationship: { representative: true, owner: true, director: true, percent_ownership: 33.33, title: "CEO" },
      address: { line1: "1 High St", city: "London", country: "GB", postal_code: "EC1" },
      dob: { day: 1, month: 1, year: 1980 },
      id_number_provided: true,
      ssn_last_4_provided: false,
      verification: { status: "verified" },
      requirements: { currently_due: [] }
    )
  end

  let(:other_owner_person) do
    Stripe::StripeObject.construct_from(
      id: "person_phil",
      first_name: "Phil",
      last_name: "Owner",
      relationship: { representative: false, owner: true, director: true, percent_ownership: 33.33, title: "Director" },
      address: { line1: "2 High St", city: "London", country: "GB", postal_code: "EC2" },
      dob: { day: 2, month: 2, year: 1981 },
      id_number_provided: true,
      ssn_last_4_provided: false,
      verification: { status: "verified" },
      requirements: { currently_due: [] }
    )
  end

  let(:third_owner_person) do
    Stripe::StripeObject.construct_from(
      id: "person_graham",
      first_name: "Graham",
      last_name: "Owner",
      relationship: { representative: false, owner: true, director: true, percent_ownership: 33.33, title: "Director" },
      address: { line1: "3 High St", city: "London", country: "GB", postal_code: "EC3" },
      dob: { day: 3, month: 3, year: 1982 },
      id_number_provided: false,
      ssn_last_4_provided: false,
      verification: { status: "unverified" },
      requirements: { currently_due: ["verification.document"] }
    )
  end

  before do
    create(:user_compliance_info_business, user:, business_country: "United Kingdom", country: "United Kingdom")
    merchant_account
  end

  describe ".eligible?" do
    it "returns true for a business user with a Gumroad-managed Stripe merchant account" do
      expect(described_class.eligible?(user)).to be true
    end

    it "returns false when the user has no Gumroad-managed Stripe account" do
      allow(user).to receive(:stripe_account).and_return(nil)
      expect(described_class.eligible?(user)).to be false
    end

    it "returns false when the seller is on a Stripe Connect OAuth account" do
      allow(merchant_account).to receive(:is_a_stripe_connect_account?).and_return(true)
      allow(user).to receive(:stripe_account).and_return(merchant_account)
      expect(described_class.eligible?(user)).to be false
    end

    it "returns false for an individual account" do
      individual_user = create(:user)
      create(:user_compliance_info, user: individual_user)
      create(:merchant_account, user: individual_user)
      expect(described_class.eligible?(individual_user)).to be false
    end
  end

  describe ".list" do
    it "returns every person on the account, including the representative, with relationship flags intact" do
      allow(Stripe::Account).to receive(:list_persons)
        .with(stripe_account_id, limit: described_class::PERSON_LIST_LIMIT)
        .and_return({ "data" => [representative_person, other_owner_person, third_owner_person] })

      result = described_class.list(user)

      expect(result.map { |o| o[:id] }).to eq(["person_rep", "person_phil", "person_graham"])
      expect(result.first[:relationship]).to include(representative: true, owner: true, director: true, percent_ownership: 33.33, title: "CEO")
      expect(result[1]).to include(
        first_name: "Phil",
        last_name: "Owner",
        relationship: include(owner: true, director: true, representative: false, percent_ownership: 33.33, title: "Director"),
        verification_status: "verified",
        requirements_currently_due: [],
      )
      expect(result.last[:requirements_currently_due]).to eq(["verification.document"])
    end

    it "exposes Stripe's document alternative for a personal tax ID requirement" do
      alternative = { original_fields_due: ["id_number"], alternative_fields_due: ["verification.document"] }
      representative_person.requirements = { currently_due: ["id_number"], alternatives: [alternative] }
      allow(Stripe::Account).to receive(:list_persons).and_return({ "data" => [representative_person, other_owner_person] })

      result = described_class.list(user)
      expect(result.first[:requirements_alternatives]).to eq([alternative])
      expect(result.last[:requirements_alternatives]).to eq([])
    end

    it "returns the lone representative when no other owners exist" do
      allow(Stripe::Account).to receive(:list_persons).and_return({ "data" => [representative_person] })
      result = described_class.list(user)
      expect(result.length).to eq(1)
      expect(result.first[:relationship][:representative]).to be true
    end

    it "exposes nationality so the React form can pre-fill it when re-editing an owner" do
      person_with_nationality = Stripe::StripeObject.construct_from(
        id: "person_uae",
        first_name: "Hassan",
        last_name: "Al-Maktoum",
        relationship: { representative: false, owner: true, director: true },
        nationality: "AE",
      )
      allow(Stripe::Account).to receive(:list_persons).and_return({ "data" => [person_with_nationality] })
      expect(described_class.list(user).first[:nationality]).to eq("AE")
    end

    it "does not expose the raw id_number or ssn_last_4" do
      allow(Stripe::Account).to receive(:list_persons).and_return({ "data" => [other_owner_person] })
      result = described_class.list(user).first
      expect(result).not_to have_key(:id_number)
      expect(result).not_to have_key(:ssn_last_4)
      expect(result[:id_number_provided]).to be true
      expect(result[:ssn_last_4_provided]).to be false
    end

    it "raises NotEligibleError for ineligible users" do
      allow(user).to receive(:stripe_account).and_return(nil)
      expect { described_class.list(user) }.to raise_error(StripeBeneficialOwnersManager::NotEligibleError)
    end
  end

  describe ".create" do
    let(:params) do
      ActionController::Parameters.new(
        first_name: "Phil",
        last_name: "Owner",
        email: "phil@example.com",
        phone: "+447700900000",
        id_number: "AB123456C",
        title: "Director",
        owner: "true",
        director: "true",
        executive: "false",
        percent_ownership: "33.33",
        dob: { day: "2", month: "2", year: "1981" },
        address: { line1: "2 High St", city: "London", state: "Greater London", postal_code: "EC2", country: "GB" },
      ).permit!
    end

    it "creates a Stripe person with mapped relationship flags and no representative bit" do
      expect(Stripe::Account).to receive(:create_person) do |account_id, attrs|
        expect(account_id).to eq(stripe_account_id)
        expect(attrs[:first_name]).to eq("Phil")
        expect(attrs[:last_name]).to eq("Owner")
        expect(attrs[:email]).to eq("phil@example.com")
        expect(attrs[:id_number]).to eq("AB123456C")
        expect(attrs[:dob]).to eq(day: 2, month: 2, year: 1981)
        expect(attrs[:address]).to include(line1: "2 High St", city: "London", state: "Greater London", postal_code: "EC2", country: "GB")
        expect(attrs[:relationship]).to include(
          owner: true, director: true, executive: false,
          representative: false, title: "Director", percent_ownership: 33.33
        )
        other_owner_person
      end

      result = described_class.create(user, params)
      expect(result[:id]).to eq("person_phil")
    end

    it "lets a Stripe ownership-percent error propagate to the caller" do
      allow(Stripe::Account).to receive(:create_person)
        .and_raise(Stripe::InvalidRequestError.new("The total combined ownership of the company would exceed 100 percent.", "relationship[percent_ownership]"))
      expect { described_class.create(user, params) }.to raise_error(Stripe::InvalidRequestError, /exceed 100/)
    end

    context "when the seller's legal entity is in Colombia" do
      let(:colombia_params) { params.deep_dup.tap { |p| p[:address] = { line1: "Cra 7 #71", city: "Bogotá", state: "DC", postal_code: "110231", country: "CO" } } }

      before do
        # alive_user_compliance_info reads the newest alive row, so this supersedes the UK one the
        # outer before block created without touching the shared merchant account.
        user.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_business, user:, business_country: "Colombia", country: "Colombia")
      end

      it "rejects an ID whose digit count is outside Stripe's range even though it fits the input's character limit" do
        # 9 characters, so the form's maxLength of 13 accepts it, but only 5 digits.
        separated_five_digits = colombia_params.deep_dup.tap { |p| p[:id_number] = "4.8.2.9.1" }
        expect(Stripe::Account).not_to receive(:create_person)
        expect { described_class.create(user, separated_five_digits) }
          .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, /Cédula de Ciudadanía or Cédula de Extranjería must be 6-10 digits/)
      end

      it "rejects a bare 5-digit number and an 11-digit number" do
        %w[48291 12345678901].each do |value|
          out_of_range = colombia_params.deep_dup.tap { |p| p[:id_number] = value }
          expect { described_class.create(user, out_of_range) }
            .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError)
        end
      end

      it "sends Stripe the digits it counted, not the separators the seller typed" do
        pasted = colombia_params.deep_dup.tap { |p| p[:id_number] = "1.123.456.789" }
        expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
          expect(attrs[:id_number]).to eq("1123456789")
          other_owner_person
        end
        described_class.create(user, pasted)
      end

      it "accepts an in-range ID" do
        valid = colombia_params.deep_dup.tap { |p| p[:id_number] = "1020304050" }
        expect(Stripe::Account).to receive(:create_person).and_return(other_owner_person)
        expect { described_class.create(user, valid) }.not_to raise_error
      end

      it "accepts a six-digit Cédula de Extranjería at the widened floor" do
        valid = colombia_params.deep_dup.tap { |p| p[:id_number] = "482913" }
        expect(Stripe::Account).to receive(:create_person).and_return(other_owner_person)
        expect { described_class.create(user, valid) }.not_to raise_error
      end
    end

    context "when the seller's legal entity is in the Dominican Republic" do
      let(:dominican_params) do
        params.deep_dup.tap { |p| p[:address] = { line1: "Calle El Conde 1", city: "Santo Domingo", state: "Distrito Nacional", postal_code: "10101", country: "DO" } }
      end

      before do
        user.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_business, user:, business_country: "Dominican Republic", country: "Dominican Republic")
      end

      ["00112345678", "001-12345678", "001-1234567-88", "AB123456C", " 001-1234567-8", "001-1234567-8 ", "001 -1234567-8", "001-1234567-8\u00a0"].each do |value|
        it "rejects #{value.inspect} before it reaches Stripe" do
          invalid = dominican_params.deep_dup.tap { |p| p[:id_number] = value }
          expect(Stripe::Account).not_to receive(:create_person)
          expect { described_class.create(user, invalid) }
            .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::DominicanRepublicCie::ERROR_MESSAGE)
        end
      end

      it "sends a dashed CIE to Stripe" do
        valid = dominican_params.deep_dup.tap { |p| p[:id_number] = "001-1234567-8" }
        expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
          expect(attrs[:id_number]).to eq("001-1234567-8")
          other_owner_person
        end
        described_class.create(user, valid)
      end
    end

    context "when the seller's legal entity is in Pakistan" do
      # Pakistan is one of the countries Stripe requires a nationality for, and the required-field
      # check runs before the CNIC guard, so the fixture has to carry one.
      let(:pakistan_params) do
        params.deep_dup.tap do |p|
          p[:nationality] = "PK"
          p[:address] = { line1: "12 Clifton Road", city: "Karachi", state: "Sindh", postal_code: "74000", country: "PK" }
        end
      end

      before do
        user.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_business, user:, business_country: "Pakistan", country: "Pakistan")
      end

      it "rejects a CNIC that fits the input's character cap but is not 13 digits" do
        # "42101-1234567" is 13 characters, the value a dashed CNIC used to be truncated to, and
        # carries only 12 digits.
        truncated = pakistan_params.deep_dup.tap { |p| p[:id_number] = "42101-1234567" }
        expect(Stripe::Account).not_to receive(:create_person)
        expect { described_class.create(user, truncated) }
          .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::PakistanCnic::ERROR_MESSAGE)
      end

      it "rejects a CNIC with too few or too many digits" do
        %w[421011234567 42101123456712].each do |value|
          out_of_range = pakistan_params.deep_dup.tap { |p| p[:id_number] = value }
          expect { described_class.create(user, out_of_range) }
            .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::PakistanCnic::ERROR_MESSAGE)
        end
      end

      it "sends Stripe the 13 digits of a dashed CNIC" do
        pasted = pakistan_params.deep_dup.tap { |p| p[:id_number] = "42101-1234567-1" }
        expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
          expect(attrs[:id_number]).to eq("4210112345671")
          other_owner_person
        end
        described_class.create(user, pasted)
      end

      it "accepts a CNIC entered as 13 digits with no dashes" do
        valid = pakistan_params.deep_dup.tap { |p| p[:id_number] = "4210112345671" }
        expect(Stripe::Account).to receive(:create_person).and_return(other_owner_person)
        expect { described_class.create(user, valid) }.not_to raise_error
      end

      %w[P1234512345671 12345_1234567_1 1234-51234567-1].push("\uFEFF12345_1234567_1").each do |value|
        it "rejects #{value.inspect} rather than sending Stripe only its digits" do
          malformed = pakistan_params.deep_dup.tap { |p| p[:id_number] = value }
          expect(Stripe::Account).not_to receive(:create_person)
          expect { described_class.create(user, malformed) }
            .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::PakistanCnic::ERROR_MESSAGE)
        end
      end

      ["\u00a012345-1234567-1 ", "\uFEFF12345-1234567-1\u0085"].each do |value|
        it "sends Stripe the 13 digits of the CNIC pasted as #{value.inspect}" do
          pasted = pakistan_params.deep_dup.tap { |p| p[:id_number] = value }
          expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
            expect(attrs[:id_number]).to eq("1234512345671")
            other_owner_person
          end
          described_class.create(user, pasted)
        end
      end

      it "leaves a foreign owner's document number untouched" do
        foreign = pakistan_params.deep_dup.tap do |p|
          p[:id_number] = "AB1234567"
          p[:address][:country] = "US"
        end
        expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
          expect(attrs[:id_number]).to eq("AB1234567")
          other_owner_person
        end
        described_class.create(user, foreign)
      end
    end

    context "when the seller's legal entity is in Canada" do
      let(:canada_params) do
        params.deep_dup.tap do |p|
          p[:address] = { line1: "12 King Street", city: "Toronto", state: "ON", postal_code: "M5V 2T6", country: "CA" }
        end
      end

      before do
        user.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_business, user:, business_country: "Canada", country: "Canada")
      end

      it "rejects a SIN that the old 9-character cap had clipped to 7 digits" do
        # "571 118 0" is what a 9-character cap left of "571 118 045"; it saves clean and Stripe
        # refuses it on every retry.
        clipped = canada_params.deep_dup.tap { |p| p[:id_number] = "571 118 0" }
        expect(Stripe::Account).not_to receive(:create_person)
        expect { described_class.create(user, clipped) }
          .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::CanadaSin::ERROR_MESSAGE)
      end

      it "rejects a SIN with too few or too many digits" do
        %w[57111804 5711180456].each do |value|
          out_of_range = canada_params.deep_dup.tap { |p| p[:id_number] = value }
          expect { described_class.create(user, out_of_range) }
            .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::CanadaSin::ERROR_MESSAGE)
        end
      end

      ["571-118-045", "571 118 045", "571118045"].each do |value|
        it "sends Stripe the 9 digits of the SIN entered as #{value.inspect}" do
          given = canada_params.deep_dup.tap { |p| p[:id_number] = value }
          expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
            expect(attrs[:id_number]).to eq("571118045")
            other_owner_person
          end
          described_class.create(user, given)
        end
      end

      %w[571_118_045 5711-1804-5 57-1118-045].push("\uFEFF571_118_045").each do |value|
        it "rejects #{value.inspect} rather than sending Stripe only its digits" do
          malformed = canada_params.deep_dup.tap { |p| p[:id_number] = value }
          expect(Stripe::Account).not_to receive(:create_person)
          expect { described_class.create(user, malformed) }
            .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::CanadaSin::ERROR_MESSAGE)
        end
      end

      ["\u00a0571-118-045 ", "\uFEFF571-118-045\u0085"].each do |value|
        it "sends Stripe the 9 digits of the SIN pasted as #{value.inspect}" do
          pasted = canada_params.deep_dup.tap { |p| p[:id_number] = value }
          expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
            expect(attrs[:id_number]).to eq("571118045")
            other_owner_person
          end
          described_class.create(user, pasted)
        end
      end

      it "leaves a foreign owner's document number untouched" do
        foreign = canada_params.deep_dup.tap do |p|
          p[:id_number] = "AB1234567"
          p[:address] = p[:address].merge(country: "US", state: "NY", postal_code: "10001")
        end
        expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
          expect(attrs[:id_number]).to eq("AB1234567")
          other_owner_person
        end
        described_class.create(user, foreign)
      end
    end

    context "when the seller's legal entity is in the United Arab Emirates" do
      # The UAE is one of the countries Stripe requires a nationality for, and the required-field
      # check runs before the Emirates ID guard, so the fixture has to carry one.
      let(:uae_params) do
        params.deep_dup.tap do |p|
          p[:nationality] = "AE"
          p[:address] = { line1: "12 Sheikh Zayed Road", city: "Dubai", state: "DXB", postal_code: "00000", country: "AE" }
        end
      end

      before do
        user.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_business, user:, business_country: "United Arab Emirates", country: "United Arab Emirates")
      end

      it "rejects an Emirates ID that the old 15-character cap had clipped to 13 digits" do
        # "784-1234-1234567" is 15 characters, the value a dashed ID was truncated to, and carries
        # only 13 digits.
        clipped = uae_params.deep_dup.tap { |p| p[:id_number] = "784-1234-1234567" }
        expect(Stripe::Account).not_to receive(:create_person)
        expect { described_class.create(user, clipped) }
          .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::UaeEmiratesId::ERROR_MESSAGE)
      end

      it "rejects an Emirates ID with too few or too many digits" do
        %w[78412341234567 7841234123456712].each do |value|
          out_of_range = uae_params.deep_dup.tap { |p| p[:id_number] = value }
          expect { described_class.create(user, out_of_range) }
            .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::UaeEmiratesId::ERROR_MESSAGE)
        end
      end

      ["784-1234-1234567-1", "784 1234 1234567 1", "784123412345671"].each do |value|
        it "sends Stripe the 15 digits of the Emirates ID entered as #{value.inspect}" do
          given = uae_params.deep_dup.tap { |p| p[:id_number] = value }
          expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
            expect(attrs[:id_number]).to eq("784123412345671")
            other_owner_person
          end
          described_class.create(user, given)
        end
      end

      %w[784_1234_1234567_1 784-12341234567-1 7841-234-1234567-1].push("\uFEFF784_1234_1234567_1").each do |value|
        it "rejects #{value.inspect} rather than sending Stripe only its digits" do
          malformed = uae_params.deep_dup.tap { |p| p[:id_number] = value }
          expect(Stripe::Account).not_to receive(:create_person)
          expect { described_class.create(user, malformed) }
            .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::UaeEmiratesId::ERROR_MESSAGE)
        end
      end

      it "leaves a foreign owner's document number untouched" do
        foreign = uae_params.deep_dup.tap do |p|
          p[:id_number] = "AB1234567"
          p[:address] = p[:address].merge(country: "US", state: "NY", postal_code: "10001")
        end
        expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
          expect(attrs[:id_number]).to eq("AB1234567")
          other_owner_person
        end
        described_class.create(user, foreign)
      end
    end

    it "raises NotEligibleError for ineligible users" do
      allow(user).to receive(:stripe_account).and_return(nil)
      expect { described_class.create(user, params) }.to raise_error(StripeBeneficialOwnersManager::NotEligibleError)
    end

    it "raises MissingRequiredFieldError when email or phone is missing" do
      blank_email = params.merge(email: "")
      expect { described_class.create(user, blank_email) }
        .to raise_error(StripeBeneficialOwnersManager::MissingRequiredFieldError, /Email is required/)

      blank_phone = params.merge(phone: "  ")
      expect { described_class.create(user, blank_phone) }
        .to raise_error(StripeBeneficialOwnersManager::MissingRequiredFieldError, /Phone is required/)

      blank_both = params.merge(email: "", phone: nil, first_name: "")
      expect { described_class.create(user, blank_both) }
        .to raise_error(StripeBeneficialOwnersManager::MissingRequiredFieldError, /First name, Email, and Phone are required/)
    end

    it "raises MissingRequiredFieldError when address sub-fields are missing" do
      blank_state = params.deep_dup
      blank_state[:address] = blank_state[:address].merge(country: "US", state: "")
      expect { described_class.create(user, blank_state) }
        .to raise_error(StripeBeneficialOwnersManager::MissingRequiredFieldError, /State or region is required/)

      no_address = params.except(:address)
      expect { described_class.create(user, no_address) }
        .to raise_error(StripeBeneficialOwnersManager::MissingRequiredFieldError, /Street address, City, State or region, Postal code, and Country are required/)
    end

    it "does not require postal_code when the address country is Botswana (BW has no postal codes)" do
      bw_params = params.deep_dup
      bw_params[:address] = { line1: "Plot 50", city: "Gaborone", state: "South-East", country: "BW", postal_code: "" }
      allow(Stripe::Account).to receive(:create_person).and_return(other_owner_person)
      expect { described_class.create(user, bw_params) }.not_to raise_error
    end

    it "does not require postal_code when the address country is Gambia (GM has no postal codes)" do
      gm_params = params.deep_dup
      gm_params[:address] = { line1: "12 Kairaba Avenue", city: "Banjul", state: "Banjul", country: "GM", postal_code: "" }
      allow(Stripe::Account).to receive(:create_person).and_return(other_owner_person)
      expect { described_class.create(user, gm_params) }.not_to raise_error
    end

    it "requires nationality when seller's compliance country is one of AE/SG/BD/PK" do
      user.alive_user_compliance_info.mark_deleted!
      create(:user_compliance_info_uae_business, user: user)
      missing_nationality = params.deep_dup
      missing_nationality[:nationality] = ""
      expect { described_class.create(user, missing_nationality) }
        .to raise_error(StripeBeneficialOwnersManager::MissingRequiredFieldError, /Nationality is required/)
    end

    context "with a Hong Kong company" do
      before do
        user.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_business, user:, business_country: "Hong Kong", country: "Hong Kong")
        allow(Stripe::Account).to receive(:create_person).and_return(other_owner_person)
      end

      it "requires the passport issuing country when the owner lives outside Hong Kong" do
        foreign = params.deep_dup
        foreign[:address] = foreign[:address].merge(country: "GB")
        foreign[:nationality] = ""
        expect { described_class.create(user, foreign) }
          .to raise_error(StripeBeneficialOwnersManager::MissingRequiredFieldError, /Passport issuing country is required/)
      end

      it "sends the passport number as id_number with the issuing country as nationality" do
        foreign = params.deep_dup
        foreign[:address] = foreign[:address].merge(country: "GB", state: nil)
        foreign[:id_number] = "GB1234567"
        foreign[:nationality] = "GB"
        expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
          expect(attrs).to include(id_number: "GB1234567", nationality: "GB")
          other_owner_person
        end
        described_class.create(user, foreign)
      end

      it "does not ask for an issuing country when the owner lives in Hong Kong" do
        local = params.deep_dup
        local[:address] = { line1: "1 Queen's Rd", city: "Central", postal_code: "999077", country: "HK" }
        local[:nationality] = ""
        expect { described_class.create(user, local) }.not_to raise_error
      end
    end

    it "sends kanji/kana name + address_kanji + address_kana for JP business sellers" do
      user.alive_user_compliance_info.mark_deleted!
      create(:user_compliance_info, user: user, country: "Japan", is_business: true,
                                    first_name_kanji: "太郎", last_name_kanji: "山田",
                                    first_name_kana: "タロウ", last_name_kana: "ヤマダ")
      jp_params = params.deep_dup
      jp_params[:first_name_kanji] = "太郎"
      jp_params[:last_name_kanji] = "山田"
      jp_params[:first_name_kana] = "タロウ"
      jp_params[:last_name_kana] = "ヤマダ"
      jp_params[:address] = {
        country: "JP", state: "東京都", postal_code: "100-0001",
        building_number: "1-1", building_number_kana: "1-1",
        street_address_kanji: "千代田", street_address_kana: "チヨダ",
        city: "千代田区", city_kana: "チヨダク",
      }
      expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
        expect(attrs[:first_name_kanji]).to eq("太郎")
        expect(attrs[:last_name_kanji]).to eq("山田")
        expect(attrs[:first_name_kana]).to eq("タロウ")
        expect(attrs[:last_name_kana]).to eq("ヤマダ")
        expect(attrs[:address_kanji]).to include(line1: "1-1", town: "千代田", city: "千代田区", state: "東京都", country: "JP", postal_code: "100-0001")
        expect(attrs[:address_kana]).to include(line1: "1-1", town: "チヨダ", city: "チヨダク", state: "トウキョウト", country: "JP")
        expect(attrs).not_to have_key(:address)
        other_owner_person
      end
      described_class.create(user, jp_params)
    end

    it "rejects non-kana text in the JP kana address fields even though the browser also validates them" do
      user.alive_user_compliance_info.mark_deleted!
      create(:user_compliance_info, user: user, country: "Japan", is_business: true,
                                    first_name_kanji: "太郎", last_name_kanji: "山田",
                                    first_name_kana: "タロウ", last_name_kana: "ヤマダ")
      jp_params = params.deep_dup
      jp_params[:first_name_kanji] = "太郎"
      jp_params[:last_name_kanji] = "山田"
      jp_params[:first_name_kana] = "タロウ"
      jp_params[:last_name_kana] = "ヤマダ"
      jp_params[:address] = {
        country: "JP", state: "東京都", postal_code: "100-0001",
        building_number: "1-1", building_number_kana: "1-1",
        street_address_kanji: "千代田", street_address_kana: "チヨダ",
        city: "千代田区", city_kana: "チヨダク",
      }
      expect(Stripe::Account).not_to receive(:create_person)

      # Hiragana instead of katakana — allowed characters check fails.
      hiragana_city = jp_params.deep_dup
      hiragana_city[:address][:city_kana] = "ちよだく"
      expect { described_class.create(user, hiragana_city) }
        .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, /City\/Ward \(Kana\) may only contain/)

      # Latin-only text passes the character allowlist but has no katakana at all.
      latin_only_city = jp_params.deep_dup
      latin_only_city[:address][:city_kana] = "Chiyoda"
      expect { described_class.create(user, latin_only_city) }
        .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, /City\/Ward \(Kana\) must include katakana/)

      # The same server-side check covers the other kana address fields.
      kanji_town = jp_params.deep_dup
      kanji_town[:address][:street_address_kana] = "千代田"
      expect { described_class.create(user, kanji_town) }
        .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, /Town\/Cho-me \(Kana\) may only contain/)

      # And the kana name fields.
      kanji_name = jp_params.deep_dup
      kanji_name[:first_name_kana] = "太郎"
      expect { described_class.create(user, kanji_name) }
        .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, /First name \(Kana\) may only contain/)
    end

    it "rejects non-kana city_kana on update for a non-representative owner" do
      user.alive_user_compliance_info.mark_deleted!
      create(:user_compliance_info, user: user, country: "Japan", is_business: true,
                                    first_name_kanji: "太郎", last_name_kanji: "山田",
                                    first_name_kana: "タロウ", last_name_kana: "ヤマダ")
      allow(Stripe::Account).to receive(:retrieve_person).and_return(other_owner_person)
      expect(Stripe::Account).not_to receive(:update_person)
      jp_params = params.deep_dup
      jp_params[:first_name_kanji] = "太郎"
      jp_params[:last_name_kanji] = "山田"
      jp_params[:first_name_kana] = "タロウ"
      jp_params[:last_name_kana] = "ヤマダ"
      jp_params[:address] = {
        country: "JP", state: "東京都", postal_code: "100-0001",
        building_number: "1-1", building_number_kana: "1-1",
        street_address_kanji: "千代田", street_address_kana: "チヨダ",
        city: "千代田区", city_kana: "not kana at all 千代田",
      }
      expect { described_class.update(user, "person_123", jp_params) }
        .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, /City\/Ward \(Kana\)/)
    end

    it "still validates kana fields when the address country is blank and falls back to the JP seller country" do
      user.alive_user_compliance_info.mark_deleted!
      create(:user_compliance_info, user: user, country: "Japan", is_business: true,
                                    first_name_kanji: "太郎", last_name_kanji: "山田",
                                    first_name_kana: "タロウ", last_name_kana: "ヤマダ")
      # The required-fields check normally rejects a blank country before the kana validator
      # runs, so this exercises the validator directly to prove it uses the same country
      # fallback as the payload builder: blank submitted country + JP seller = JP kana rules.
      jp_params = {
        first_name_kana: "タロウ", last_name_kana: "ヤマダ",
        address: {
          country: "", state: "東京都", postal_code: "100-0001",
          building_number: "1-1", building_number_kana: "1-1",
          street_address_kanji: "千代田", street_address_kana: "チヨダ",
          city: "千代田区", city_kana: "Chiyoda",
        },
      }
      expect { described_class.send(:validate_jp_kana_address_format!, jp_params, user) }
        .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, /City\/Ward \(Kana\) must include katakana/)
    end

    it "sends kanji/kana names with a Latin address when a JP seller adds a non-JP-resident BO" do
      user.alive_user_compliance_info.mark_deleted!
      create(:user_compliance_info, user: user, country: "Japan", is_business: true,
                                    first_name_kanji: "太郎", last_name_kanji: "山田",
                                    first_name_kana: "タロウ", last_name_kana: "ヤマダ")
      jp_params = params.deep_dup
      jp_params[:first_name_kanji] = "太郎"
      jp_params[:last_name_kanji] = "山田"
      jp_params[:first_name_kana] = "タロウ"
      jp_params[:last_name_kana] = "ヤマダ"
      jp_params[:address] = {
        line1: "1 Market St", line2: "Suite 100", city: "San Francisco",
        state: "CA", postal_code: "94105", country: "US",
      }
      expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
        expect(attrs[:first_name_kanji]).to eq("太郎")
        expect(attrs[:last_name_kanji]).to eq("山田")
        expect(attrs[:address]).to include(line1: "1 Market St", line2: "Suite 100", city: "San Francisco",
                                           state: "CA", postal_code: "94105", country: "US")
        expect(attrs).not_to have_key(:address_kanji)
        expect(attrs).not_to have_key(:address_kana)
        other_owner_person
      end
      described_class.create(user, jp_params)
    end

    it "sends full_name_aliases for SGP sellers (Singapore MAS rule — required on every Person)" do
      user.alive_user_compliance_info.mark_deleted!
      sg_compliance = create(:user_compliance_info_singapore, user: user)
      sg_compliance.dup_and_save! { |c| c.is_business = true }
      sg_params = params.deep_dup
      sg_params[:nationality] = "SG"
      expect(Stripe::Account).to receive(:create_person) do |_account_id, attrs|
        expect(attrs[:full_name_aliases]).to eq([""])
        other_owner_person
      end
      described_class.create(user, sg_params)
    end

    it "raises MissingRequiredFieldError when id_number is missing on create" do
      no_id = params.merge(id_number: "")
      expect { described_class.create(user, no_id) }
        .to raise_error(StripeBeneficialOwnersManager::MissingRequiredFieldError, /Personal tax ID number is required/)
    end

    it "raises MissingRequiredFieldError when dob is missing entirely (API client bypassing the UI)" do
      no_dob = params.except(:dob)
      expect { described_class.create(user, no_dob) }
        .to raise_error(StripeBeneficialOwnersManager::MissingRequiredFieldError, /Date of birth is required/)
    end

    it "raises MissingRequiredFieldError when one of day/month/year is blank" do
      partial_dob = params.deep_dup
      partial_dob[:dob][:day] = ""
      expect { described_class.create(user, partial_dob) }
        .to raise_error(StripeBeneficialOwnersManager::MissingRequiredFieldError, /Date of birth is required/)
    end

    it "accepts a blank address.state for countries outside the curated state-list set (Singapore, mirroring the rep flow)" do
      user.alive_user_compliance_info.mark_deleted!
      sg_compliance = create(:user_compliance_info_singapore, user: user)
      sg_compliance.dup_and_save! { |c| c.is_business = true }
      sg_params = params.deep_dup
      sg_params[:nationality] = "SG"
      sg_params[:address] = sg_params[:address].merge(country: "SG", state: "")
      expect(Stripe::Account).to receive(:create_person).and_return(other_owner_person)
      described_class.create(user, sg_params)
    end

    it "raises MissingRequiredFieldError when owner=true but percent_ownership is blank" do
      bad = params.merge(owner: "true", percent_ownership: "")
      expect { described_class.create(user, bad) }
        .to raise_error(StripeBeneficialOwnersManager::MissingRequiredFieldError, /Ownership percentage is required/)
    end

    it "allows owner=false with blank percent_ownership (director-only BO)" do
      ok = params.merge(owner: "false", director: "true", percent_ownership: "")
      expect(Stripe::Account).to receive(:create_person).and_return(other_owner_person)
      described_class.create(user, ok)
    end
  end

  describe ".update" do
    let(:params) do
      ActionController::Parameters.new(
        first_name: "Phil",
        last_name: "Owner",
        email: "phil@example.com",
        phone: "+447700900000",
        title: "Director",
        owner: "true",
        director: "true",
        executive: "false",
        percent_ownership: "34",
        dob: { day: "2", month: "2", year: "1981" },
      ).permit!
    end

    it "updates the person and never sets representative: true" do
      allow(Stripe::Account).to receive(:retrieve_person).with(stripe_account_id, "person_phil").and_return(other_owner_person)
      expect(Stripe::Account).to receive(:update_person) do |account_id, person_id, attrs|
        expect(account_id).to eq(stripe_account_id)
        expect(person_id).to eq("person_phil")
        expect(attrs[:relationship][:representative]).to be false
        expect(attrs[:relationship][:percent_ownership]).to eq(34.0)
        other_owner_person
      end

      described_class.update(user, "person_phil", params)
    end

    it "allows editing the representative's percent_ownership, title, and role flags only" do
      allow(Stripe::Account).to receive(:retrieve_person).with(stripe_account_id, "person_rep").and_return(representative_person)

      rep_params = ActionController::Parameters.new(
        first_name: "ShouldBeIgnored",
        last_name: "AlsoIgnored",
        title: "Founder",
        owner: "true",
        director: "true",
        executive: "false",
        percent_ownership: "50",
        dob: { day: "9", month: "9", year: "1999" },
        address: { line1: "Ignored", city: "Ignored", postal_code: "Ignored", country: "GB" },
      ).permit!

      expect(Stripe::Account).to receive(:update_person) do |account_id, person_id, attrs|
        expect(account_id).to eq(stripe_account_id)
        expect(person_id).to eq("person_rep")
        expect(attrs.keys).to eq([:relationship])
        expect(attrs[:relationship]).to include(
          representative: true, owner: true, director: true, executive: false,
          title: "Founder", percent_ownership: 50.0,
        )
        representative_person
      end

      described_class.update(user, "person_rep", rep_params)
    end

    it "omits id_number when the form value is blank, preserving Stripe's stored value" do
      allow(Stripe::Account).to receive(:retrieve_person).and_return(other_owner_person)
      blank_id_params = params.merge(id_number: "")
      expect(Stripe::Account).to receive(:update_person) do |_account_id, _person_id, attrs|
        expect(attrs).not_to have_key(:id_number)
        expect(attrs).not_to have_key(:ssn_last_4)
        other_owner_person
      end

      described_class.update(user, "person_phil", blank_id_params)
    end

    context "when the seller's legal entity is in the Dominican Republic" do
      before do
        user.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_business, user:, business_country: "Dominican Republic", country: "Dominican Republic")
      end

      ["00112345678", "001-1234567-88", "AB123456C", " 001-1234567-8", "001 -1234567-8"].each do |value|
        it "rejects #{value.inspect} for a non-representative before it reaches Stripe" do
          allow(Stripe::Account).to receive(:retrieve_person).with(stripe_account_id, "person_phil").and_return(other_owner_person)
          expect(Stripe::Account).not_to receive(:update_person)
          expect { described_class.update(user, "person_phil", params.merge(id_number: value)) }
            .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::DominicanRepublicCie::ERROR_MESSAGE)
        end
      end

      it "sends a dashed CIE to Stripe" do
        allow(Stripe::Account).to receive(:retrieve_person).with(stripe_account_id, "person_phil").and_return(other_owner_person)
        expect(Stripe::Account).to receive(:update_person) do |_account_id, _person_id, attrs|
          expect(attrs[:id_number]).to eq("001-1234567-8")
          other_owner_person
        end
        described_class.update(user, "person_phil", params.merge(id_number: "001-1234567-8"))
      end

      it "leaves the stored CIE untouched when the form value is blank" do
        allow(Stripe::Account).to receive(:retrieve_person).with(stripe_account_id, "person_phil").and_return(other_owner_person)
        expect(Stripe::Account).to receive(:update_person) do |_account_id, _person_id, attrs|
          expect(attrs).not_to have_key(:id_number)
          other_owner_person
        end
        described_class.update(user, "person_phil", params.merge(id_number: ""))
      end

      it "does not validate or send id_number when updating the representative" do
        allow(Stripe::Account).to receive(:retrieve_person).with(stripe_account_id, "person_rep").and_return(representative_person)
        expect(Stripe::Account).to receive(:update_person) do |_account_id, _person_id, attrs|
          expect(attrs.keys).to eq([:relationship])
          representative_person
        end
        described_class.update(user, "person_rep", params.merge(id_number: "00112345678"))
      end
    end

    context "when the seller's legal entity is in Pakistan" do
      let(:pakistan_params) do
        params.merge(address: { line1: "12 Main Road", city: "Lahore", state: "Punjab", postal_code: "54000", country: "PK" })
      end

      before do
        user.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_business, user:, business_country: "Pakistan", country: "Pakistan")
        allow(Stripe::Account).to receive(:retrieve_person).with(stripe_account_id, "person_phil").and_return(other_owner_person)
      end

      it "rejects a malformed CNIC before it reaches Stripe" do
        expect(Stripe::Account).not_to receive(:update_person)
        expect { described_class.update(user, "person_phil", pakistan_params.merge(id_number: "P1234512345671")) }
          .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::PakistanCnic::ERROR_MESSAGE)
      end

      it "sends Stripe the 13 digits of a dashed CNIC" do
        expect(Stripe::Account).to receive(:update_person) do |_account_id, _person_id, attrs|
          expect(attrs[:id_number]).to eq("1234512345671")
          other_owner_person
        end
        described_class.update(user, "person_phil", pakistan_params.merge(id_number: " 12345-1234567-1"))
      end

      it "leaves a foreign owner's document number untouched" do
        foreign = pakistan_params.merge(id_number: "AB1234567")
        foreign[:address] = foreign[:address].merge(country: "GB", state: "London", postal_code: "EC2")
        expect(Stripe::Account).to receive(:update_person) do |_account_id, _person_id, attrs|
          expect(attrs[:id_number]).to eq("AB1234567")
          other_owner_person
        end
        described_class.update(user, "person_phil", foreign)
      end
    end

    context "when the seller's legal entity is in Canada" do
      let(:canada_params) do
        params.merge(address: { line1: "12 King Street", city: "Toronto", state: "ON", postal_code: "M5V 2T6", country: "CA" })
      end

      before do
        user.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_business, user:, business_country: "Canada", country: "Canada")
        allow(Stripe::Account).to receive(:retrieve_person).with(stripe_account_id, "person_phil").and_return(other_owner_person)
      end

      it "rejects a clipped SIN before it reaches Stripe" do
        expect(Stripe::Account).not_to receive(:update_person)
        expect { described_class.update(user, "person_phil", canada_params.merge(id_number: "571 118 0")) }
          .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::CanadaSin::ERROR_MESSAGE)
      end

      it "sends Stripe the 9 digits of a dashed SIN" do
        expect(Stripe::Account).to receive(:update_person) do |_account_id, _person_id, attrs|
          expect(attrs[:id_number]).to eq("571118045")
          other_owner_person
        end
        described_class.update(user, "person_phil", canada_params.merge(id_number: " 571-118-045"))
      end

      it "leaves a foreign owner's document number untouched" do
        foreign = canada_params.merge(id_number: "AB1234567")
        foreign[:address] = foreign[:address].merge(country: "GB", state: "London", postal_code: "EC2")
        expect(Stripe::Account).to receive(:update_person) do |_account_id, _person_id, attrs|
          expect(attrs[:id_number]).to eq("AB1234567")
          other_owner_person
        end
        described_class.update(user, "person_phil", foreign)
      end
    end

    context "when the seller's legal entity is in the United Arab Emirates" do
      let(:uae_params) do
        params.merge(
          nationality: "AE",
          address: { line1: "12 Sheikh Zayed Road", city: "Dubai", state: "DXB", postal_code: "00000", country: "AE" },
        )
      end

      before do
        user.alive_user_compliance_info.mark_deleted!
        create(:user_compliance_info_business, user:, business_country: "United Arab Emirates", country: "United Arab Emirates")
        allow(Stripe::Account).to receive(:retrieve_person).with(stripe_account_id, "person_phil").and_return(other_owner_person)
      end

      it "rejects a clipped Emirates ID before it reaches Stripe" do
        expect(Stripe::Account).not_to receive(:update_person)
        expect { described_class.update(user, "person_phil", uae_params.merge(id_number: "784-1234-1234567")) }
          .to raise_error(StripeBeneficialOwnersManager::InvalidFieldError, Compliance::UaeEmiratesId::ERROR_MESSAGE)
      end

      it "sends Stripe the 15 digits of a dashed Emirates ID" do
        expect(Stripe::Account).to receive(:update_person) do |_account_id, _person_id, attrs|
          expect(attrs[:id_number]).to eq("784123412345671")
          other_owner_person
        end
        described_class.update(user, "person_phil", uae_params.merge(id_number: " 784-1234-1234567-1"))
      end

      it "leaves a foreign owner's document number untouched" do
        foreign = uae_params.merge(id_number: "AB1234567")
        foreign[:address] = foreign[:address].merge(country: "GB", state: "London", postal_code: "EC2")
        expect(Stripe::Account).to receive(:update_person) do |_account_id, _person_id, attrs|
          expect(attrs[:id_number]).to eq("AB1234567")
          other_owner_person
        end
        described_class.update(user, "person_phil", foreign)
      end
    end

    it "raises MissingRequiredFieldError when email or phone is missing on a non-rep update" do
      allow(Stripe::Account).to receive(:retrieve_person).with(stripe_account_id, "person_phil").and_return(other_owner_person)
      expect(Stripe::Account).not_to receive(:update_person)
      expect { described_class.update(user, "person_phil", params.merge(email: "")) }
        .to raise_error(StripeBeneficialOwnersManager::MissingRequiredFieldError, /Email is required/)
    end

    it "does not re-assert full_name_aliases on SGP non-rep updates so externally-set aliases are preserved" do
      user.alive_user_compliance_info.mark_deleted!
      sg_compliance = create(:user_compliance_info_singapore, user: user)
      sg_compliance.dup_and_save! { |c| c.is_business = true }
      allow(Stripe::Account).to receive(:retrieve_person).with(stripe_account_id, "person_phil").and_return(other_owner_person)
      sg_params = params.deep_dup
      sg_params[:nationality] = "SG"
      expect(Stripe::Account).to receive(:update_person) do |_account_id, _person_id, attrs|
        expect(attrs).not_to have_key(:full_name_aliases)
        other_owner_person
      end

      described_class.update(user, "person_phil", sg_params)
    end
  end

  describe ".destroy" do
    it "deletes the person and returns a confirmation hash" do
      allow(Stripe::Account).to receive(:retrieve_person).with(stripe_account_id, "person_phil").and_return(other_owner_person)
      expect(Stripe::Account).to receive(:delete_person).with(stripe_account_id, "person_phil")
      expect(described_class.destroy(user, "person_phil")).to eq(deleted: true, id: "person_phil")
    end

    it "refuses to delete the representative" do
      allow(Stripe::Account).to receive(:retrieve_person).with(stripe_account_id, "person_rep").and_return(representative_person)
      expect(Stripe::Account).not_to receive(:delete_person)
      expect { described_class.destroy(user, "person_rep") }
        .to raise_error(StripeBeneficialOwnersManager::RepresentativeNotEditableError)
    end
  end
end
