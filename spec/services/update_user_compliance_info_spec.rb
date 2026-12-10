# frozen_string_literal: true

require "spec_helper"

describe UpdateUserComplianceInfo do
  describe "#process" do
    let(:user) { create(:user) }

    context "when individual_tax_id exceeds maximum length" do
      it "returns an error without attempting RSA encryption" do
        oversized_tax_id = "1" * 201
        params = ActionController::Parameters.new(individual_tax_id: oversized_tax_id)

        result = described_class.new(compliance_params: params, user: user).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Individual tax id is too long")
      end
    end

    context "when business_tax_id exceeds maximum length" do
      it "returns an error without attempting RSA encryption" do
        oversized_tax_id = "1" * 201
        params = ActionController::Parameters.new(business_tax_id: oversized_tax_id)

        result = described_class.new(compliance_params: params, user: user).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Business tax id is too long")
      end
    end

    context "when ssn_last_four exceeds maximum length" do
      it "returns an error without attempting RSA encryption" do
        oversized_ssn = "1" * 201
        params = ActionController::Parameters.new(ssn_last_four: oversized_ssn)

        result = described_class.new(compliance_params: params, user: user).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Individual tax id is too long")
      end
    end

    context "when individual_tax_id is valid but ssn_last_four exceeds maximum length" do
      it "returns an error before assigning either value" do
        params = ActionController::Parameters.new(individual_tax_id: "123456789", ssn_last_four: "1" * 201)

        result = described_class.new(compliance_params: params, user: user).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Individual tax id is too long")
      end
    end

    context "when the submitted birthday is not a real calendar date" do
      let!(:compliance_info) { create(:user_compliance_info, user:) }

      it "returns an error without creating a new compliance info row" do
        params = ActionController::Parameters.new(
          dob_year: "2005",
          dob_month: "6",
          dob_day: "31",
        )

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user: user).process
        end.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Please enter a valid date of birth")
        expect(user.reload.alive_user_compliance_info.id).to eq(compliance_info.id)
      end
    end

    context "when an unchanged save is made by an India sole proprietorship" do
      let!(:compliance_info) do
        create(:user_compliance_info_business,
               user:,
               business_country: "India",
               business_type: UserComplianceInfo::BusinessTypes::SOLE_PROPRIETORSHIP)
      end
      let(:params) { ActionController::Parameters.new(first_name: compliance_info.first_name, last_name: compliance_info.last_name) }

      it "retires the old business-tax-ID rejection note" do
        user.add_payout_note(
          content: "Our payment partner couldn't accept the business tax ID you entered.",
          seller_visible: true,
          json_data: {
            StripeMerchantAccountManager::PAYOUT_SETUP_REJECTION_NOTE_FLAG => true,
            StripeMerchantAccountManager::PAYOUT_SETUP_REJECTED_FIELD_KEY => "tax_id",
          }
        )

        expect do
          described_class.new(compliance_params: params, user:).process
        end.not_to change { UserComplianceInfo.count }

        expect(user.latest_payout_setup_rejection_note).to be_nil
      end
    end

    context "when an unchanged save is made by an individual whose structure rejection was never cleared" do
      let!(:previous) { create(:user_compliance_info_business, user:, business_type: UserComplianceInfo::BusinessTypes::SOLE_PROPRIETORSHIP) }
      let!(:compliance_info) do
        previous.mark_deleted!
        create(:user_compliance_info, user:)
      end
      let!(:merchant_account) { create(:merchant_account, user:, charge_processor_merchant_id: "acct_structure_retry") }
      let!(:note) do
        note = user.add_payout_note(content: "Our payment partner couldn't accept the structure you entered.", seller_visible: true)
        note.update!(author_id: GUMROAD_ADMIN_ID, json_data: {
                       StripeMerchantAccountManager::PAYOUT_SETUP_REJECTION_NOTE_FLAG => true,
                       StripeMerchantAccountManager::PAYOUT_SETUP_REJECTED_FIELD_KEY => "structure",
                     })
        note
      end
      let(:params) { ActionController::Parameters.new(first_name: compliance_info.first_name, last_name: compliance_info.last_name) }

      before do
        create(:tos_agreement, user:)
        stripe_account = Stripe::Account.construct_from(
          id: "acct_structure_retry",
          object: "account",
          business_type: "individual",
          country: "US",
          metadata: { user_compliance_info_id: previous.external_id },
          capabilities: {},
          requirements: { currently_due: [], eventually_due: [], past_due: [] }
        )
        allow(Stripe::Account).to receive(:retrieve).with("acct_structure_retry").and_return(stripe_account)
        allow(Stripe::Account).to receive(:list_persons).and_return("data" => [])
        allow(Stripe::Account).to receive(:update_person)
        allow(Stripe::Account).to receive(:create_person)
        allow(StripeGuardianManager).to receive(:sync)
      end

      it "re-drives the sync and retires the structure rejection note" do
        expect(Stripe::Account).not_to receive(:update).with("acct_structure_retry", { company: { structure: "" } })
        expect(Stripe::Account).to receive(:update).with("acct_structure_retry", hash_including(business_type: "individual"))

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user:).process
        end.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be true
        expect(note.reload.deleted_at).to be_present
        expect(user.latest_payout_setup_rejection_note).to be_nil
      end

      it "still reports the save as successful when the re-driven sync fails" do
        allow(Stripe::Account).to receive(:update).and_raise(Stripe::InvalidRequestError.new("boom", nil))
        allow(ErrorNotifier).to receive(:notify)

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user:).process
        end.not_to raise_error

        expect(result[:success]).to be true
        expect(ErrorNotifier).to have_received(:notify).with(an_instance_of(Stripe::InvalidRequestError))
        expect(note.reload.deleted_at).to be_nil
      end

      it "leaves the account alone when the individual has no structure rejection to finish" do
        note.mark_deleted!
        expect(StripeMerchantAccountManager).not_to receive(:update_account)

        expect(described_class.new(compliance_params: params, user:).process[:success]).to be true
      end
    end

    context "when an unchanged save is made by an individual whose live Stripe account is non_profit" do
      let!(:compliance_info) { create(:user_compliance_info, user:) }
      let(:params) { ActionController::Parameters.new(first_name: compliance_info.first_name, last_name: compliance_info.last_name) }

      before do
        create(:merchant_account, user:, charge_processor_merchant_id: "acct_hosted_non_profit")
        create(:tos_agreement, user:)
        allow(Stripe::Account).to receive(:retrieve).with("acct_hosted_non_profit").and_return(
          Stripe::Account.construct_from(
            id: "acct_hosted_non_profit",
            object: "account",
            business_type: "non_profit",
            country: "US",
            metadata: { user_compliance_info_id: compliance_info.external_id },
            capabilities: {},
            requirements: { currently_due: [], eventually_due: [], past_due: [] }
          )
        )
        allow(Stripe::Account).to receive(:list_persons).and_return("data" => [])
        allow(StripeGuardianManager).to receive(:sync)
      end

      it "sends business_type individual back to Stripe" do
        expect(Stripe::Account).to receive(:update).with("acct_hosted_non_profit", hash_including(business_type: "individual"))

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user:).process
        end.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be true
      end
    end

    context "when an unchanged save is made by a company seller" do
      let!(:individual_info) { create(:user_compliance_info, user:) }
      let!(:compliance_info) do
        individual_info.mark_deleted!
        create(:user_compliance_info_business, user:)
      end
      let!(:merchant_account) { create(:merchant_account, user:, charge_processor_merchant_id: "acct_unchanged_save") }
      let(:params) { ActionController::Parameters.new(first_name: compliance_info.first_name, last_name: compliance_info.last_name) }

      def stripe_account(owners_provided_in:)
        Stripe::Account.construct_from(
          id: "acct_unchanged_save",
          object: "account",
          business_type: "company",
          company: { owners_provided: false },
          requirements: { currently_due: owners_provided_in ? ["company.owners_provided"] : [], past_due: [], eventually_due: [] }
        )
      end

      def sole_owner(percent)
        Stripe::Person.construct_from(
          id: "person_representative",
          object: "person",
          account: "acct_unchanged_save",
          relationship: { representative: true, owner: true, percent_ownership: percent }
        )
      end

      def stub_stripe(owners_provided_in: true, percent: 100)
        allow(Stripe::Account).to receive(:retrieve).with("acct_unchanged_save").and_return(stripe_account(owners_provided_in:))
        allow(Stripe::Account).to receive(:list_persons)
          .with("acct_unchanged_save", relationship: { owner: true }, limit: 100)
          .and_return("data" => [sole_owner(percent)])
      end

      # No Stripe sync runs for an unchanged save, so this is the only chance to state the owner list
      # on a company Stripe holds on company.owners_provided (gumroad-private#3353).
      it "tells Stripe the owner list is complete without syncing the account" do
        stub_stripe
        expect(StripeMerchantAccountManager).not_to receive(:update_account)
        expect(Stripe::Account).to receive(:update).with("acct_unchanged_save", { company: { owners_provided: true } })

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user:).process
        end.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be true
      end

      it "leaves a list that covers only part of the company alone" do
        stub_stripe(percent: 25)
        expect(Stripe::Account).not_to receive(:update)

        expect(described_class.new(compliance_params: params, user:).process[:success]).to be true
      end

      it "does not look at Stripe on a save that changes the compliance info" do
        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)
        expect(StripeMerchantAccountManager).not_to receive(:attest_owners_provided_if_blocking)

        described_class.new(compliance_params: ActionController::Parameters.new(first_name: "Changed"), user:).process
      end
    end

    context "when submitted compliance values match the current compliance info" do
      let!(:compliance_info) { create(:user_compliance_info, user:) }

      it "returns success without creating a new compliance info row or submitting it to Stripe" do
        request = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::Address::STREET)
        params = ActionController::Parameters.new(
          first_name: compliance_info.first_name,
          last_name: compliance_info.last_name,
          street_address: compliance_info.street_address,
          city: compliance_info.city,
          state: compliance_info.state,
          zip_code: compliance_info.zip_code,
          country: compliance_info.country_code,
          business_country: compliance_info.country_code,
          is_business: false,
          ssn_last_four: "000000000",
          dob_month: compliance_info.birthday.month.to_s,
          dob_day: compliance_info.birthday.day.to_s,
          dob_year: compliance_info.birthday.year.to_s,
          phone: compliance_info.phone,
        )

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user: user).process
        end.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be true
        expect(user.reload.alive_user_compliance_info.id).to eq(compliance_info.id)
        expect(request.reload.state).to eq("provided")
      end
    end

    context "when submitted compliance values change the current compliance info" do
      let!(:compliance_info) { create(:user_compliance_info, user:) }

      it "creates a new compliance info row and submits it to Stripe" do
        params = ActionController::Parameters.new(first_name: "Morgan")

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info) do |new_compliance_info|
          expect(new_compliance_info.first_name).to eq("Morgan")
        end

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user: user).process
        end.to change { UserComplianceInfo.count }.by(1)

        expect(result[:success]).to be true
        expect(user.reload.alive_user_compliance_info.first_name).to eq("Morgan")
        expect(user.alive_user_compliance_info.id).not_to eq(compliance_info.id)
      end

      it "persists nationality and submits it to Stripe" do
        params = ActionController::Parameters.new(nationality: "GR")

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info) do |new_compliance_info|
          expect(new_compliance_info.nationality).to eq("GR")
        end

        result = described_class.new(compliance_params: params, user: user).process

        expect(result[:success]).to be true
        expect(user.reload.alive_user_compliance_info.nationality).to eq("GR")
      end

      it "keeps mapped and raw individual nationality requests open until Stripe resolves them" do
        mapped_request = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::NATIONALITY)
        raw_request = create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::STRIPE_NATIONALITY)
        params = ActionController::Parameters.new(nationality: "GR")

        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user: user).process

        expect(result[:success]).to be true
        expect(mapped_request.reload.state).to eq("requested")
        expect(raw_request.reload.state).to eq("requested")
      end

      it "persists the Japanese city kana fields (city_kana and business_city_kana)" do
        params = ActionController::Parameters.new(
          city_kana: "シブヤク",
          business_city_kana: "チヨダク",
        )

        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user: user).process

        expect(result[:success]).to be true
        new_compliance_info = user.reload.alive_user_compliance_info
        expect(new_compliance_info.city_kana).to eq("シブヤク")
        expect(new_compliance_info.business_city_kana).to eq("チヨダク")
      end
    end

    context "with a Japanese individual account" do
      let(:japan_user) { create(:user) }
      let!(:japan_compliance_info) do
        create(
          :user_compliance_info,
          user: japan_user,
          country: "Japan",
          city: nil,
          state: "東京都",
          zip_code: "1130022",
          json_data: {
            street_address_kanji: "文京区千駄木3丁目",
            street_address_kana: "ブンキョウクセンダギ3チョウメ",
            building_number: "1-1",
            building_number_kana: "1-1",
          }
        )
      end

      it "rejects an address submission without a city" do
        params = ActionController::Parameters.new(
          street_address_kanji: "文京区千駄木4丁目",
          street_address_kana: "ブンキョウクセンダギ4チョウメ",
          building_number: "2-2",
          building_number_kana: "2-2",
        )

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user: japan_user).process
        end.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("City/Ward is required for Japanese addresses. Please re-enter your address including the city/ward.")
      end

      it "rejects a submission that fills in only one of the city pair" do
        # A direct request (bypassing the form) that sets `city` without `city_kana` would
        # otherwise sync a half-populated address to Stripe.
        params = ActionController::Parameters.new(city: "文京区")

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user: japan_user).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("City/Ward is required for Japanese addresses. Please re-enter your address including the city/ward.")
      end

      it "rejects a postal-code-only update on a record with no city" do
        # Changing just the postal code (or prefecture) still re-syncs the whole address to
        # Stripe, so it must count as an address change and require the city like any other
        # address edit — otherwise a legacy no-city record can keep updating its address
        # piecemeal without ever entering one.
        params = ActionController::Parameters.new(zip_code: "1130023")

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user: japan_user).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("City/Ward is required for Japanese addresses. Please re-enter your address including the city/ward.")
      end

      it "accepts an address submission that includes the city fields" do
        params = ActionController::Parameters.new(
          street_address_kanji: "千駄木3丁目",
          street_address_kana: "センダギ3チョウメ",
          building_number: "1-1",
          building_number_kana: "1-1",
          city: "文京区",
          city_kana: "ブンキョウク",
        )

        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user: japan_user).process

        expect(result[:success]).to be true
        new_compliance_info = japan_user.reload.alive_user_compliance_info
        expect(new_compliance_info.city).to eq("文京区")
        expect(new_compliance_info.city_kana).to eq("ブンキョウク")
        expect(new_compliance_info.street_address_kanji).to eq("千駄木3丁目")
      end

      it "accepts a full settings-form save that changes only the phone on a legacy record with no city" do
        # The Payments settings form echoes back every stored compliance field on save, so a
        # phone-only change still arrives with the whole stored (city-less) Japanese address.
        # That must not trip the city requirement — the seller didn't touch their address.
        params = ActionController::Parameters.new(
          is_business: false,
          first_name: japan_compliance_info.first_name,
          last_name: japan_compliance_info.last_name,
          street_address: japan_compliance_info.street_address,
          building_number: "1-1",
          building_number_kana: "1-1",
          street_address_kanji: "文京区千駄木3丁目",
          street_address_kana: "ブンキョウクセンダギ3チョウメ",
          city: "",
          city_kana: "",
          state: "東京都",
          zip_code: "1130022",
          country: "JP",
          dob_month: japan_compliance_info.birthday.month.to_s,
          dob_day: japan_compliance_info.birthday.day.to_s,
          dob_year: japan_compliance_info.birthday.year.to_s,
          phone: "+81312345678",
        )

        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user: japan_user).process

        expect(result[:success]).to be true
        expect(japan_user.reload.alive_user_compliance_info.phone).to eq("+81312345678")
      end

      it "requires the kana block number when a Japanese address changes, and saves once it is filled in" do
        japan_compliance_info.dup_and_save! do |n|
          n.city = "文京区"
          n.city_kana = "ブンキョウク"
          n.building_number_kana = nil
          n.skip_stripe_job_on_create = true
        end
        params = ActionController::Parameters.new(
          building_number: "2-2",
          building_number_kana: "",
          street_address_kanji: "千駄木4丁目",
          street_address_kana: "センダギ4チョウメ",
        )

        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user: japan_user).process
        end.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Block / Building number (Kana) is required for Japanese addresses.")
        expect(StripeMerchantAccountManager).not_to have_received(:handle_new_user_compliance_info)

        params[:building_number_kana] = "2-2"

        result = described_class.new(compliance_params: params, user: japan_user).process

        expect(result[:success]).to be true
        expect(StripeMerchantAccountManager).to have_received(:handle_new_user_compliance_info).once
        saved = japan_user.reload.alive_user_compliance_info
        expect(saved.building_number).to eq("2-2")
        expect(saved.building_number_kana).to eq("2-2")
      end

      it "keeps saving unrelated changes on a record without the kana block number, but not address changes" do
        japan_compliance_info.dup_and_save! do |n|
          n.city = "文京区"
          n.city_kana = "ブンキョウク"
          n.building_number_kana = nil
          n.skip_stripe_job_on_create = true
        end
        form_params = {
          is_business: false,
          first_name: japan_compliance_info.first_name,
          last_name: japan_compliance_info.last_name,
          building_number: "1-1",
          building_number_kana: "",
          street_address_kanji: "文京区千駄木3丁目",
          street_address_kana: "ブンキョウクセンダギ3チョウメ",
          city: "文京区",
          city_kana: "ブンキョウク",
          state: "東京都",
          zip_code: "1130022",
          country: "JP",
          phone: "+81312345678",
        }
        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: ActionController::Parameters.new(form_params), user: japan_user).process

        expect(result[:success]).to be true
        saved = japan_user.reload.alive_user_compliance_info
        expect(saved.phone).to eq("+81312345678")
        expect(saved.building_number_kana).to be_nil

        result = described_class.new(compliance_params: ActionController::Parameters.new(form_params.merge(building_number: "2-2")), user: japan_user).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Block / Building number (Kana) is required for Japanese addresses.")
        expect(japan_user.reload.alive_user_compliance_info.building_number).to eq("1-1")
      end

      it "accepts an address submission without city params when the record already has a city" do
        _result, with_city = japan_compliance_info.dup_and_save! do |n|
          n.city = "文京区"
          n.city_kana = "ブンキョウク"
          n.skip_stripe_job_on_create = true
        end
        expect(with_city.city).to eq("文京区")

        params = ActionController::Parameters.new(
          street_address_kanji: "千駄木4丁目",
          street_address_kana: "センダギ4チョウメ",
        )

        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user: japan_user).process

        expect(result[:success]).to be true
        expect(japan_user.reload.alive_user_compliance_info.street_address_kanji).to eq("千駄木4丁目")
      end
    end

    context "with a Japanese business account" do
      let(:japan_business_user) { create(:user) }
      let!(:japan_business_compliance_info) do
        create(
          :user_compliance_info,
          user: japan_business_user,
          country: "Japan",
          city: "文京区",
          state: "東京都",
          zip_code: "1130022",
          is_business: true,
          business_name: "Buy More KK",
          business_country: "Japan",
          business_city: nil,
          business_state: "東京都",
          business_zip_code: "1130022",
          business_type: UserComplianceInfo::BusinessTypes::LLC,
          business_tax_id: "0000000000000",
          json_data: {
            city_kana: "ブンキョウク",
            street_address_kanji: "千駄木3丁目",
            street_address_kana: "センダギ3チョウメ",
          }
        )
      end

      it "rejects a business address submission without a business city" do
        params = ActionController::Parameters.new(
          is_business: true,
          business_street_address_kanji: "千代田区丸の内1丁目",
          business_street_address_kana: "チヨダクマルノウチ1チョウメ",
        )

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user: japan_business_user).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Business city/Ward is required for Japanese addresses. Please re-enter your business address including the city/ward.")
      end

      it "rejects a business postal-code-only update on a record with no business city" do
        # Same reasoning as the individual case: a postal code (or prefecture) change alone
        # still re-syncs the business address to Stripe, so the business city pair must be
        # present before it goes through.
        params = ActionController::Parameters.new(
          is_business: true,
          business_zip_code: "1000005",
        )

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user: japan_business_user).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Business city/Ward is required for Japanese addresses. Please re-enter your business address including the city/ward.")
      end

      it "accepts a business address submission that includes the business city fields" do
        params = ActionController::Parameters.new(
          is_business: true,
          business_street_address_kanji: "丸の内1丁目",
          business_street_address_kana: "マルノウチ1チョウメ",
          business_city: "千代田区",
          business_city_kana: "チヨダク",
        )

        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user: japan_business_user).process

        expect(result[:success]).to be true
        new_compliance_info = japan_business_user.reload.alive_user_compliance_info
        expect(new_compliance_info.business_city).to eq("千代田区")
        expect(new_compliance_info.business_city_kana).to eq("チヨダク")
      end

      it "requires the kana business block number when a Japanese business address changes, and saves once it is filled in" do
        params = ActionController::Parameters.new(
          is_business: true,
          business_building_number: "1-1",
          business_building_number_kana: "",
          business_street_address_kanji: "丸の内1丁目",
          business_street_address_kana: "マルノウチ1チョウメ",
          business_city: "千代田区",
          business_city_kana: "チヨダク",
        )

        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user: japan_business_user).process
        end.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Business block / building number (Kana) is required for Japanese addresses.")
        expect(StripeMerchantAccountManager).not_to have_received(:handle_new_user_compliance_info)

        params[:business_building_number_kana] = "1-1"

        result = described_class.new(compliance_params: params, user: japan_business_user).process

        expect(result[:success]).to be true
        expect(StripeMerchantAccountManager).to have_received(:handle_new_user_compliance_info).once
        expect(japan_business_user.reload.alive_user_compliance_info.business_building_number_kana).to eq("1-1")
      end

      it "keeps saving unrelated changes on a business record without the kana business block number, but not business address changes" do
        japan_business_compliance_info.dup_and_save! do |n|
          n.business_building_number = "1-1"
          n.business_building_number_kana = nil
          n.business_street_address_kanji = "丸の内1丁目"
          n.business_street_address_kana = "マルノウチ1チョウメ"
          n.business_city = "千代田区"
          n.business_city_kana = "チヨダク"
          n.skip_stripe_job_on_create = true
        end
        form_params = {
          is_business: true,
          business_building_number: "1-1",
          business_building_number_kana: "",
          business_street_address_kanji: "丸の内1丁目",
          business_street_address_kana: "マルノウチ1チョウメ",
          business_city: "千代田区",
          business_city_kana: "チヨダク",
          business_state: "東京都",
          business_zip_code: "1130022",
          business_phone: "+81398765432",
        }
        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: ActionController::Parameters.new(form_params), user: japan_business_user).process

        expect(result[:success]).to be true
        saved = japan_business_user.reload.alive_user_compliance_info
        expect(saved.business_phone).to eq("+81398765432")
        expect(saved.business_building_number_kana).to be_nil

        result = described_class.new(compliance_params: ActionController::Parameters.new(form_params.merge(business_building_number: "2-2")), user: japan_business_user).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Business block / building number (Kana) is required for Japanese addresses.")
        expect(japan_business_user.reload.alive_user_compliance_info.business_building_number).to eq("1-1")
      end

      it "accepts a business address submission without business city params when the record already has a business city" do
        _result, with_business_city = japan_business_compliance_info.dup_and_save! do |n|
          n.business_city = "千代田区"
          n.business_city_kana = "チヨダク"
          n.skip_stripe_job_on_create = true
        end
        expect(with_business_city.business_city).to eq("千代田区")

        params = ActionController::Parameters.new(
          is_business: true,
          business_street_address_kanji: "丸の内2丁目",
          business_street_address_kana: "マルノウチ2チョウメ",
        )

        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user: japan_business_user).process

        expect(result[:success]).to be true
        expect(japan_business_user.reload.alive_user_compliance_info.business_street_address_kanji).to eq("丸の内2丁目")
      end
    end

    context "with a US business that already has a 9-digit business_tax_id saved" do
      let(:us_business_user) do
        create(:user).tap { |u| create(:user_compliance_info_business, user: u) }
      end

      it "accepts a non-tax-id field update without re-submitting business_tax_id" do
        params = ActionController::Parameters.new(
          is_business: true,
          business_street_address: "456 Updated Street",
        )

        result = described_class.new(compliance_params: params, user: us_business_user).process

        expect(result[:success]).to be true
        expect(us_business_user.alive_user_compliance_info.business_street_address).to eq("456 Updated Street")
      end

      it "rejects a too-short business_tax_id submitted in the same request" do
        params = ActionController::Parameters.new(
          is_business: true,
          business_tax_id: "12345",
        )

        result = described_class.new(compliance_params: params, user: us_business_user).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("US business tax IDs (EIN) must have 9 digits.")
      end

      it "accepts a 9-digit business_tax_id submitted with formatting" do
        params = ActionController::Parameters.new(
          is_business: true,
          business_tax_id: "12-3456789",
        )

        result = described_class.new(compliance_params: params, user: us_business_user).process

        expect(result[:success]).to be true
      end

      it "ignores a masked business_tax_id resubmission (containing bullet characters)" do
        params = ActionController::Parameters.new(
          is_business: true,
          business_street_address: "456 Updated Street",
          business_tax_id: "\u2022\u2022-\u2022\u2022\u2022\u20221234",
        )

        result = described_class.new(compliance_params: params, user: us_business_user).process

        expect(result[:success]).to be true
        expect(us_business_user.alive_user_compliance_info.business_street_address).to eq("456 Updated Street")
      end

      it "ignores a masked individual_tax_id resubmission (containing asterisks)" do
        params = ActionController::Parameters.new(
          is_business: true,
          business_street_address: "456 Updated Street",
          individual_tax_id: "***-**-1234",
        )

        result = described_class.new(compliance_params: params, user: us_business_user).process

        expect(result[:success]).to be true
      end
    end

    context "with a Peru individual" do
      def create_peru_individual_user(individual_tax_id:)
        create(:user).tap do |u|
          create(
            :user_compliance_info,
            user: u,
            country: "Peru",
            state: nil,
            city: "Lima",
            zip_code: "15074",
            individual_tax_id:,
          )
        end
      end

      it "rejects a bare 8-digit DNI submitted without the verification digit" do
        user = create_peru_individual_user(individual_tax_id: "12345678-9")
        original = user.alive_user_compliance_info

        params = ActionController::Parameters.new(
          is_business: false,
          individual_tax_id: "12349316",
        )

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user:).process
        end.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Your Peru DNI must include the verification digit (for example, 12345678-9).")
        expect(user.reload.alive_user_compliance_info.id).to eq(original.id)
      end

      it "rejects a DNI longer than 9 digits" do
        user = create_peru_individual_user(individual_tax_id: "12345678-9")

        params = ActionController::Parameters.new(
          is_business: false,
          individual_tax_id: "1234567890",
        )

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Your Peru DNI must include the verification digit (for example, 12345678-9).")
      end

      it "accepts the DNI with its verification digit and a dash" do
        user = create_peru_individual_user(individual_tax_id: "00000000-0")

        params = ActionController::Parameters.new(
          is_business: false,
          individual_tax_id: "12345678-9",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        stored = user.reload.alive_user_compliance_info.individual_tax_id
        expect(stored).to eq("12345678-9")
      end

      it "accepts the DNI with its verification digit and no dash" do
        user = create_peru_individual_user(individual_tax_id: "00000000-0")

        params = ActionController::Parameters.new(
          is_business: false,
          individual_tax_id: "123456789",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
      end

      it "rejects a representative's bare 8-digit DNI for a Peru business" do
        user = create(:user).tap do |u|
          create(
            :user_compliance_info_business,
            user: u,
            country: "Peru",
            business_country: "Peru",
            business_type: UserComplianceInfo::BusinessTypes::CORPORATION,
            individual_tax_id: "12345678-9",
          )
        end

        params = ActionController::Parameters.new(
          is_business: true,
          individual_tax_id: "12349316",
        )

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Your Peru DNI must include the verification digit (for example, 12345678-9).")
      end

      it "accepts a representative's 9-digit DNI for a Peru business" do
        user = create(:user).tap do |u|
          create(
            :user_compliance_info_business,
            user: u,
            country: "Peru",
            business_country: "Peru",
            business_type: UserComplianceInfo::BusinessTypes::CORPORATION,
            individual_tax_id: "00000000-0",
          )
        end

        params = ActionController::Parameters.new(
          is_business: true,
          individual_tax_id: "12345678-9",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
      end

      it "accepts a representative's non-DNI personal tax ID for a Peru business whose representative lives outside Peru" do
        user = create(:user).tap do |u|
          create(
            :user_compliance_info_business,
            user: u,
            country: "Vietnam",
            business_country: "Peru",
            business_type: UserComplianceInfo::BusinessTypes::CORPORATION,
            individual_tax_id: "12345678-9",
          )
        end

        params = ActionController::Parameters.new(
          is_business: true,
          individual_tax_id: "B1234567",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
      end
    end

    context "with a Singapore individual" do
      def create_singapore_individual_user(individual_tax_id:)
        create(:user).tap do |u|
          create(
            :user_compliance_info,
            user: u,
            country: "Singapore",
            state: nil,
            city: "Singapore",
            zip_code: "018956",
            individual_tax_id:,
          )
        end
      end

      it "rejects an NRIC missing its leading letter" do
        user = create_singapore_individual_user(individual_tax_id: "S1234567A")
        original = user.alive_user_compliance_info

        params = ActionController::Parameters.new(
          is_business: false,
          individual_tax_id: "1234567A",
        )

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user:).process
        end.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Your NRIC/FIN must start with S, T, F, G or M and end with a letter (for example, S1234567A). Please enter it exactly as it appears on your ID.")
        expect(user.reload.alive_user_compliance_info.id).to eq(original.id)
      end

      it "rejects an NRIC that is only digits" do
        user = create_singapore_individual_user(individual_tax_id: "S1234567A")

        params = ActionController::Parameters.new(
          is_business: false,
          individual_tax_id: "123456789",
        )

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Your NRIC/FIN must start with S, T, F, G or M and end with a letter (for example, S1234567A). Please enter it exactly as it appears on your ID.")
      end

      it "accepts a well-formed NRIC and stores it exactly as entered" do
        user = create_singapore_individual_user(individual_tax_id: "S0000000A")

        params = ActionController::Parameters.new(
          is_business: false,
          individual_tax_id: "T7654321B",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        stored = user.reload.alive_user_compliance_info.individual_tax_id
        expect(stored).to eq("T7654321B")
      end

      it "accepts a lowercase FIN" do
        user = create_singapore_individual_user(individual_tax_id: "S0000000A")

        params = ActionController::Parameters.new(
          is_business: false,
          individual_tax_id: "g1234567x",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
      end

      it "tolerates spaces and dashes when checking the shape" do
        user = create_singapore_individual_user(individual_tax_id: "S0000000A")

        # Includes a non-breaking space (common when the ID is copied from a PDF
        # or website) alongside a regular space and a dash.
        params = ActionController::Parameters.new(
          is_business: false,
          individual_tax_id: "S 1234567-\u00A0A",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
      end

      it "ignores a masked NRIC resubmission while saving other edited fields" do
        user = create_singapore_individual_user(individual_tax_id: "S1234567A")

        # The city differs from the stored record so the save path actually runs —
        # otherwise the service early-returns "nothing changed" before the NRIC
        # guard executes and this spec would pass even if the masked-value filter
        # were removed.
        params = ActionController::Parameters.new(
          is_business: false,
          individual_tax_id: "•••••567A",
          city: "Bukit Timah",
        )

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        expect(user.reload.alive_user_compliance_info.city).to eq("Bukit Timah")
      end
    end

    context "with a Singapore business" do
      def create_singapore_business_user(country:, business_country:)
        create(:user).tap do |u|
          create(
            :user_compliance_info_business,
            user: u,
            country:,
            business_country:,
            business_type: UserComplianceInfo::BusinessTypes::CORPORATION,
            individual_tax_id: "S1234567A",
          )
        end
      end

      it "accepts a representative's non-NRIC personal tax ID when the representative lives outside Singapore" do
        user = create_singapore_business_user(country: "Vietnam", business_country: "Singapore")

        params = ActionController::Parameters.new(
          is_business: true,
          individual_tax_id: "B1234567",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
      end

      it "rejects a malformed NRIC when the representative lives in Singapore" do
        user = create_singapore_business_user(country: "Singapore", business_country: "Singapore")

        params = ActionController::Parameters.new(
          is_business: true,
          individual_tax_id: "123456789",
        )

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Your NRIC/FIN must start with S, T, F, G or M and end with a letter (for example, S1234567A). Please enter it exactly as it appears on your ID.")
      end
    end

    context "with a Hong Kong company" do
      def create_hong_kong_business_user(country:)
        create(:user).tap do |u|
          create(
            :user_compliance_info_business,
            user: u,
            country:,
            business_country: "Hong Kong",
            business_type: UserComplianceInfo::BusinessTypes::CORPORATION,
            individual_tax_id: "A1234567",
          )
        end
      end

      def process_with(user, **extra)
        params = ActionController::Parameters.new(is_business: true, **extra)
        described_class.new(compliance_params: params, user:).process
      end

      it "stores a passport number and its issuing country for a representative who lives outside Hong Kong" do
        user = create_hong_kong_business_user(country: "United Kingdom")
        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = process_with(user, individual_tax_id: "GB1234567", nationality: "GB")

        expect(result[:success]).to be true
        info = user.reload.alive_user_compliance_info
        expect(info.individual_tax_id).to eq("GB1234567")
        expect(info.nationality).to eq("GB")
        expect(info.country).to eq("United Kingdom")
        expect(info.business_country).to eq("Hong Kong")
      end

      it "rejects a passport number without an issuing country" do
        user = create_hong_kong_business_user(country: "United Kingdom")
        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = process_with(user, individual_tax_id: "GB1234567")

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Choose the country that issued your passport.")
      end

      it "does not ask a Hong Kong resident for an issuing country" do
        user = create_hong_kong_business_user(country: "Hong Kong")
        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = process_with(user, individual_tax_id: "B7654321")

        expect(result[:success]).to be true
      end
    end

    context "with a Pakistani individual" do
      def create_pakistani_individual_user(individual_tax_id:)
        create(:user).tap do |u|
          create(
            :user_compliance_info,
            user: u,
            country: "Pakistan",
            state: nil,
            city: "Karachi",
            zip_code: "74000",
            individual_tax_id:,
          )
        end
      end

      def process_with(user, individual_tax_id)
        params = ActionController::Parameters.new(is_business: false, individual_tax_id:)
        described_class.new(compliance_params: params, user:).process
      end

      it "stores a dashed CNIC as its 13 digits, so Stripe receives what the guard counted" do
        user = create_pakistani_individual_user(individual_tax_id: "1234512345671")

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = process_with(user, "42101-1234567-1")

        expect(result[:success]).to be true
        expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("4210112345671")
      end

      it "accepts a CNIC entered as 13 digits with no dashes" do
        user = create_pakistani_individual_user(individual_tax_id: "1234512345671")

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        expect(process_with(user, "4210112345671")[:success]).to be true
        expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("4210112345671")
      end

      it "rejects the 13-character value a dashed CNIC used to be truncated to" do
        user = create_pakistani_individual_user(individual_tax_id: "1234512345671")
        original = user.alive_user_compliance_info

        # "42101-1234567" fits the old 13-character cap, so it used to save and reach Stripe with the
        # last digit missing — refused at the processor, with nothing shown to the seller.
        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = nil
        expect { result = process_with(user, "42101-1234567") }.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq(Compliance::PakistanCnic::ERROR_MESSAGE)
        expect(user.reload.alive_user_compliance_info.id).to eq(original.id)
      end

      it "rejects a CNIC with too few or too many digits" do
        user = create_pakistani_individual_user(individual_tax_id: "1234512345671")

        %w[421011234567 42101123456712].each do |value|
          expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)
          expect(process_with(user, value)[:success]).to be false
        end
      end

      [" 12345-1234567-1\u00a0", "12345 1234567 1", "\uFEFF12345-1234567-1\u0085"].each do |value|
        it "accepts the pasted CNIC #{value.inspect} and sends Stripe its 13 digits" do
          user = create_pakistani_individual_user(individual_tax_id: nil)

          expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info) do |info|
            expect(StripeMerchantAccountManager.send(:person_hash, info)).to include(id_number: "1234512345671")
          end

          expect(process_with(user, value)[:success]).to be true
          expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("1234512345671")
        end
      end

      %w[P1234512345671 AB12345-1234567-1 12345_1234567_1 12345.1234567.1 1234-51234567-1 12345--1234567-1 n/a]
        .push("\uFEFFP1234512345671", "12345\u200B-1234567-1").each do |value|
        it "rejects #{value.inspect} rather than keeping only its digits" do
          user = create_pakistani_individual_user(individual_tax_id: nil)
          original = user.alive_user_compliance_info

          expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

          result = nil
          expect { result = process_with(user, value) }.not_to change { UserComplianceInfo.count }

          expect(result[:error_message]).to eq(Compliance::PakistanCnic::ERROR_MESSAGE)
          expect(user.reload.alive_user_compliance_info.id).to eq(original.id)
        end
      end

      it "checks a CNIC submitted as ssn_last_four, which is stored in the same field" do
        user = create_pakistani_individual_user(individual_tax_id: "1234512345671")

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        params = ActionController::Parameters.new(is_business: false, ssn_last_four: "P1234512345671")
        result = described_class.new(compliance_params: params, user:).process

        expect(result[:error_message]).to eq(Compliance::PakistanCnic::ERROR_MESSAGE)
        expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("1234512345671")
      end

      it "stores a valid CNIC submitted as ssn_last_four as its 13 digits" do
        user = create_pakistani_individual_user(individual_tax_id: nil)

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        params = ActionController::Parameters.new(is_business: false, ssn_last_four: "12345-1234567-1")
        expect(described_class.new(compliance_params: params, user:).process[:success]).to be true
        expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("1234512345671")
      end

      it "treats the dashed form of the stored CNIC as unchanged" do
        user = create_pakistani_individual_user(individual_tax_id: "1234512345671")
        original = user.alive_user_compliance_info

        expect(process_with(user, "12345-1234567-1")[:success]).to be true
        expect(user.reload.alive_user_compliance_info.id).to eq(original.id)
      end

      it "keeps the browser's bounds and message identical to this guard's" do
        # The same rule is enforced in the browser so the seller gets the error before a round trip.
        # Two copies can drift silently: the form would accept a value this service then refuses, or
        # refuse one it would accept.
        helper = Rails.root.join("app/javascript/utils/pakistanCnic.ts").read

        expect(helper).to include("PAKISTAN_CNIC_DIGITS = #{Compliance::PakistanCnic::DIGIT_COUNT}")
        browser_pattern = helper[%r{PAKISTAN_CNIC_PATTERN = /(.+)/u;}, 1]
        expect(browser_pattern).to eq(Compliance::PakistanCnic::PATTERN.source.sub('\A', "^").sub('\z', "$"))
        # JS \s lacks U+0085 and Ruby [[:space:]] lacks U+FEFF; each side adds the other's.
        expect(helper).to include('PAKISTAN_CNIC_WHITESPACE = /[\s\u0085]/gu;')
        expect(Compliance::PakistanCnic::WHITESPACE.source).to eq('[[:space:]\uFEFF]')
        expect(helper).to include("must be ${PAKISTAN_CNIC_DIGITS} digits")
        expect(helper).to include("Enter it exactly as it appears on your card")
      end

      it "accepts a representative's own document for a Pakistani business whose representative lives outside Pakistan" do
        user = create(:user).tap do |u|
          create(
            :user_compliance_info_business,
            user: u,
            country: "Vietnam",
            business_country: "Pakistan",
            business_type: UserComplianceInfo::BusinessTypes::CORPORATION,
            individual_tax_id: "1234512345671",
          )
        end

        params = ActionController::Parameters.new(
          is_business: true,
          individual_tax_id: "B123456789",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("B123456789")
      end
    end

    context "with a UAE seller" do
      def create_uae_individual_user(individual_tax_id:)
        create(:user).tap { |u| create(:user_compliance_info_uae, user: u, individual_tax_id:) }
      end

      def create_uae_business_user(country:, individual_tax_id: "784199012345671")
        create(:user).tap { |u| create(:user_compliance_info_uae_business, user: u, country:, individual_tax_id:) }
      end

      def process_with(user, **params)
        described_class.new(compliance_params: ActionController::Parameters.new(is_business: false, **params), user:).process
      end

      def stored_individual_tax_id(user)
        user.reload.alive_user_compliance_info.individual_tax_id
      end

      def expect_stripe_to_receive_id_number(id_number)
        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info) do |info|
          expect(StripeMerchantAccountManager.send(:person_hash, info)).to include(id_number:)
        end
      end

      def expect_rejected_before_save(user, **params)
        original = user.alive_user_compliance_info
        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = nil
        expect { result = process_with(user, **params) }.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq(Compliance::UaeEmiratesId::ERROR_MESSAGE)
        expect(user.reload.alive_user_compliance_info.id).to eq(original.id)
      end

      ["784-1990-1234567-1", "784 1990 1234567 1", "784199012345671", " 784-1990-1234567-1\u00a0", "\uFEFF784-1990-1234567-1\u0085"].each do |value|
        it "stores #{value.inspect} as its 15 digits and sends Stripe all 15" do
          user = create_uae_individual_user(individual_tax_id: nil)

          expect_stripe_to_receive_id_number("784199012345671")

          expect(process_with(user, individual_tax_id: value)[:success]).to be true
          expect(stored_individual_tax_id(user)).to eq("784199012345671")
        end
      end

      it "rejects the 15-character value a dashed Emirates ID used to be truncated to" do
        user = create_uae_individual_user(individual_tax_id: "784199012345671")

        # "784-1990-123456" fits the old 15-character cap, so it used to save and reach Stripe two
        # digits short, failing the document match with nothing the seller could act on.
        expect_rejected_before_save(user, individual_tax_id: "784-1990-123456")
      end

      %w[78419901234567 7841990123456712 784-1990-123456-1 784199012345A71 A784199012345671 784-1990-1234567-A
         784_1990_1234567_1 784.1990.1234567.1 7841-990-1234567-1 784--1990-1234567-1 784-1990-12345671 n/a]
        .push("７８４１９９０１２３４５６７１", "784\u200B-1990-1234567-1").each do |value|
        it "rejects #{value.inspect} rather than keeping only its digits" do
          user = create_uae_individual_user(individual_tax_id: nil)

          expect_rejected_before_save(user, individual_tax_id: value)
        end
      end

      it "checks an Emirates ID submitted as ssn_last_four, which is stored in the same field" do
        user = create_uae_individual_user(individual_tax_id: "784199012345671")

        expect_rejected_before_save(user, ssn_last_four: "784-1990-123456")
        expect(stored_individual_tax_id(user)).to eq("784199012345671")
      end

      it "treats the dashed form of the stored Emirates ID as unchanged" do
        user = create_uae_individual_user(individual_tax_id: "784199012345671")
        original = user.alive_user_compliance_info

        expect(process_with(user, individual_tax_id: "784-1990-1234567-1")[:success]).to be true
        expect(user.reload.alive_user_compliance_info.id).to eq(original.id)
      end

      it "leaves a stored ID alone when the save omits it or sends it blank" do
        user = create_uae_individual_user(individual_tax_id: "784199012345671")

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info).twice

        expect(process_with(user, phone: "+971501234567")[:success]).to be true
        expect(process_with(user, phone: "+971501234568", individual_tax_id: "")[:success]).to be true
        expect(stored_individual_tax_id(user)).to eq("784199012345671")
      end

      it "still saves other fields for a seller whose stored ID was truncated, and replaces it once re-entered" do
        user = create_uae_individual_user(individual_tax_id: "784-1990-123456")

        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        expect(process_with(user, phone: "+971501234567")[:success]).to be true
        expect(stored_individual_tax_id(user)).to eq("784-1990-123456")

        expect_stripe_to_receive_id_number("784199012345671")
        expect(process_with(user, individual_tax_id: "784-1990-1234567-1")[:success]).to be true
        expect(stored_individual_tax_id(user)).to eq("784199012345671")
      end

      it "keeps the browser's bounds and message identical to this guard's" do
        helper = Rails.root.join("app/javascript/utils/uaeEmiratesId.ts").read

        expect(helper).to include("UAE_EMIRATES_ID_DIGITS = #{Compliance::UaeEmiratesId::DIGIT_COUNT}")
        browser_pattern = helper[%r{UAE_EMIRATES_ID_PATTERN = /(.+)/u;}, 1]
        expect(browser_pattern).to eq(Compliance::UaeEmiratesId::PATTERN.source.sub('\A', "^").sub('\z', "$"))
        expect(helper).to include('UAE_EMIRATES_ID_WHITESPACE = /[\s\u0085]/gu;')
        expect(Compliance::UaeEmiratesId::WHITESPACE.source).to eq('[[:space:]\uFEFF]')
        expect(helper).to include("must be ${UAE_EMIRATES_ID_DIGITS} digits (for example, 784-1234-1234567-1)")
        expect(Compliance::UaeEmiratesId::ERROR_MESSAGE).to include("must be 15 digits (for example, 784-1234-1234567-1)")
        expect(helper).to include("Enter it exactly as it appears on your card")
      end

      context "as a UAE company" do
        def process_business_with(user, individual_tax_id)
          params = ActionController::Parameters.new(is_business: true, individual_tax_id:)
          described_class.new(compliance_params: params, user:).process
        end

        it "stores a UAE-resident representative's dashed Emirates ID as its 15 digits and sends Stripe all 15" do
          user = create_uae_business_user(country: "United Arab Emirates", individual_tax_id: nil)

          expect_stripe_to_receive_id_number("784199012345671")

          expect(process_business_with(user, "784-1990-1234567-1")[:success]).to be true
          expect(stored_individual_tax_id(user)).to eq("784199012345671")
        end

        it "rejects a UAE-resident representative's truncated Emirates ID" do
          user = create_uae_business_user(country: "United Arab Emirates")
          original = user.alive_user_compliance_info

          expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

          result = nil
          expect { result = process_business_with(user, "784-1990-123456") }.not_to change { UserComplianceInfo.count }

          expect(result[:error_message]).to eq(Compliance::UaeEmiratesId::ERROR_MESSAGE)
          expect(user.reload.alive_user_compliance_info.id).to eq(original.id)
        end

        it "accepts the own document of a representative who lives outside the UAE, separators and all" do
          user = create_uae_business_user(country: "United Kingdom")

          expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

          expect(process_business_with(user, "AB-123456")[:success]).to be true
          expect(stored_individual_tax_id(user)).to eq("AB-123456")
        end
      end

      it "does not apply to a non-UAE company whose representative lives in the UAE" do
        user = create(:user).tap do |u|
          create(:user_compliance_info_business, user: u, country: "United Arab Emirates", business_country: "United Kingdom")
        end

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        params = ActionController::Parameters.new(is_business: true, individual_tax_id: "AB-123456")
        expect(described_class.new(compliance_params: params, user:).process[:success]).to be true
        expect(stored_individual_tax_id(user)).to eq("AB-123456")
      end
    end
    context "with a Canadian individual" do
      def create_canada_individual_user(individual_tax_id:)
        create(:user).tap { |u| create(:user_compliance_info_canada, user: u, individual_tax_id:) }
      end

      def process_with(user, **params)
        described_class.new(compliance_params: ActionController::Parameters.new(is_business: false, **params), user:).process
      end

      def stored_individual_tax_id(user)
        user.reload.alive_user_compliance_info.individual_tax_id
      end

      def expect_stripe_to_receive_id_number(id_number)
        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info) do |info|
          expect(StripeMerchantAccountManager.send(:person_hash, info)).to include(id_number:)
        end
      end

      def expect_rejected_before_save(user, **params)
        original = user.alive_user_compliance_info
        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = nil
        expect { result = process_with(user, **params) }.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq(Compliance::CanadaSin::ERROR_MESSAGE)
        expect(user.reload.alive_user_compliance_info.id).to eq(original.id)
      end

      ["571-118-000", "571 118 000", "571118000", " 571-118-000\u00a0", "\uFEFF571-118-000\u0085"].each do |value|
        it "stores #{value.inspect} as its 9 digits and sends Stripe all 9" do
          user = create_canada_individual_user(individual_tax_id: nil)

          expect_stripe_to_receive_id_number("571118000")

          expect(process_with(user, individual_tax_id: value)[:success]).to be true
          expect(stored_individual_tax_id(user)).to eq("571118000")
        end
      end

      it "rejects the 9-character value a grouped SIN is truncated to" do
        user = create_canada_individual_user(individual_tax_id: "571118000")

        # "571 118 0" fills the old 9-character cap while holding only 7 digits, so it used to save
        # and reach Stripe short, failing on every retry with nothing the seller could act on.
        expect_rejected_before_save(user, individual_tax_id: "571 118 0")
        expect_rejected_before_save(user, individual_tax_id: "5711180")
        expect("571 118 0".length).to eq(Compliance::CanadaSin::DIGIT_COUNT)
      end

      %w[57111800 5711180000 571-118-0001 571-118-0000-1 AB1118000 57111800A 571_118_000 571.118.000
         5711-18-000 571--118-000 571-118-00011 n/a].push("５７１１１８０００", "571\u200B-118-000")
        .each do |value|
        it "rejects #{value.inspect} rather than keeping only its digits" do
          user = create_canada_individual_user(individual_tax_id: nil)

          expect_rejected_before_save(user, individual_tax_id: value)
        end
      end

      it "checks a SIN submitted as ssn_last_four, which is stored in the same field" do
        user = create_canada_individual_user(individual_tax_id: "571118000")

        expect_rejected_before_save(user, ssn_last_four: "571 118 0")
        expect(stored_individual_tax_id(user)).to eq("571118000")
      end

      it "treats the grouped form of the stored SIN as unchanged" do
        user = create_canada_individual_user(individual_tax_id: "571118000")
        original = user.alive_user_compliance_info

        expect(process_with(user, individual_tax_id: "571-118-000")[:success]).to be true
        expect(user.reload.alive_user_compliance_info.id).to eq(original.id)
      end

      it "leaves a stored SIN alone when the save omits it or sends it blank" do
        user = create_canada_individual_user(individual_tax_id: "571118000")

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info).twice

        expect(process_with(user, phone: "+14165550101")[:success]).to be true
        expect(process_with(user, phone: "+14165550102", individual_tax_id: "")[:success]).to be true
        expect(stored_individual_tax_id(user)).to eq("571118000")
      end

      it "still saves other fields for a seller whose stored SIN was truncated, and replaces it once re-entered" do
        user = create_canada_individual_user(individual_tax_id: "5711180")

        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        expect(process_with(user, phone: "+14165550101")[:success]).to be true
        expect(stored_individual_tax_id(user)).to eq("5711180")

        expect_stripe_to_receive_id_number("571118000")
        expect(process_with(user, individual_tax_id: "571-118-000")[:success]).to be true
        expect(stored_individual_tax_id(user)).to eq("571118000")
      end

      it "keeps the browser's bounds and message identical to this guard's" do
        helper = Rails.root.join("app/javascript/utils/canadaSin.ts").read

        expect(helper).to include("CANADA_SIN_DIGITS = #{Compliance::CanadaSin::DIGIT_COUNT}")
        browser_pattern = helper[%r{CANADA_SIN_PATTERN = /(.+)/u;}, 1]
        expect(browser_pattern).to eq(Compliance::CanadaSin::PATTERN.source.sub('\A', "^").sub('\z', "$"))
        expect(helper).to include('CANADA_SIN_WHITESPACE = /[\s\u0085]/gu;')
        expect(Compliance::CanadaSin::WHITESPACE.source).to eq('[[:space:]\uFEFF]')
        expect(helper).to include("must be exactly ${CANADA_SIN_DIGITS} digits (for example, 123-456-789)")
        expect(Compliance::CanadaSin::ERROR_MESSAGE).to include("must be exactly 9 digits (for example, 123-456-789)")
      end

      it "does not apply to a company whose representative lives in Canada but is registered elsewhere" do
        user = create(:user).tap do |u|
          create(:user_compliance_info_business, user: u, country: "Canada", business_country: "United States")
        end

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        params = ActionController::Parameters.new(is_business: true, individual_tax_id: "AB-123456")
        expect(described_class.new(compliance_params: params, user:).process[:success]).to be true
        expect(stored_individual_tax_id(user)).to eq("AB-123456")
      end
    end

    context "with a Guatemalan individual" do
      let!(:user) do
        create(:user).tap do |u|
          create(:user_compliance_info, user: u, country: "Guatemala", state: nil, city: "Guatemala City", zip_code: "01001", individual_tax_id: "12345678")
        end
      end

      def process_with(individual_tax_id)
        params = ActionController::Parameters.new(is_business: false, individual_tax_id:)
        described_class.new(compliance_params: params, user:).process
      end

      %w[805813K 805813-K 4829137 4829137K 4829137-K 48291374K 48291374 482913749].each do |value|
        it "accepts #{value}, which Stripe accepts" do
          expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

          expect(process_with(value)[:success]).to be true
        end
      end

      it "stores the dash-stripped value that was checked" do
        expect(process_with("482-9137-4")[:success]).to be true

        expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("48291374")
      end

      it "validates an ID submitted as ssn_last_four" do
        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        params = ActionController::Parameters.new(is_business: false, ssn_last_four: "80581")
        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq(Compliance::GuatemalaNit::ERROR_MESSAGE)
      end

      %w[80581 80581K 4829-13 482913749K 4829137490].each do |value|
        it "rejects #{value}, which Stripe refuses" do
          expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

          result = nil
          expect { result = process_with(value) }.not_to change { UserComplianceInfo.count }

          expect(result[:success]).to be false
          expect(result[:error_message]).to eq(Compliance::GuatemalaNit::ERROR_MESSAGE)
        end
      end

      context "as a business whose representative lives outside Guatemala" do
        let!(:user) do
          create(:user).tap do |u|
            create(
              :user_compliance_info_business,
              user: u,
              country: "Peru",
              business_country: "Guatemala",
              business_type: UserComplianceInfo::BusinessTypes::CORPORATION,
              individual_tax_id: "12345678",
            )
          end
        end

        it "stores the representative's own document as entered, separators and all" do
          params = ActionController::Parameters.new(is_business: true, individual_tax_id: "12345678-9")

          expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

          result = described_class.new(compliance_params: params, user:).process

          expect(result[:success]).to be true
          expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("12345678-9")
        end
      end
    end

    context "with a Dominican Republic individual" do
      def create_dominican_individual_user(individual_tax_id:)
        create(:user).tap do |u|
          create(
            :user_compliance_info,
            user: u,
            country: "Dominican Republic",
            state: nil,
            city: "Santo Domingo",
            zip_code: "10101",
            individual_tax_id:,
          )
        end
      end

      def process_with(user, **params)
        described_class.new(compliance_params: ActionController::Parameters.new(is_business: false, **params), user:).process
      end

      let(:expected_error) { Compliance::DominicanRepublicCie::ERROR_MESSAGE }

      it "accepts a dashed CIE and stores it as entered" do
        user = create_dominican_individual_user(individual_tax_id: nil)

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = process_with(user, individual_tax_id: "001-1234567-8")

        expect(result[:success]).to be true
        expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("001-1234567-8")
      end

      %w[00112345678 001-12345678 001-123456-78 01-1234567-8 001-1234567-88 001-1234567-A AB1234567 n/a].push(" 001-1234567-8", "001-1234567-8 ", "001 -1234567-8", "001-1234567-8\u00a0", "001-1234567-8\n").each do |value|
        it "rejects #{value.inspect}, which is not the exact dashed CIE shape" do
          user = create_dominican_individual_user(individual_tax_id: nil)
          original = user.alive_user_compliance_info

          expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

          result = nil
          expect { result = process_with(user, individual_tax_id: value) }.not_to change { UserComplianceInfo.count }

          expect(result[:success]).to be false
          expect(result[:error_message]).to eq(expected_error)
          expect(user.reload.alive_user_compliance_info.id).to eq(original.id)
        end
      end

      it "replaces a stored CIE only with a valid one" do
        user = create_dominican_individual_user(individual_tax_id: "001-1234567-8")

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = process_with(user, individual_tax_id: "P1234567")

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq(expected_error)
      end

      it "validates a CIE submitted as ssn_last_four" do
        user = create_dominican_individual_user(individual_tax_id: "001-1234567-8")
        original = user.alive_user_compliance_info

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = nil
        expect { result = process_with(user, ssn_last_four: "P1234567") }.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq(expected_error)
        info = user.reload.alive_user_compliance_info
        expect(info.id).to eq(original.id)
        expect(info.individual_tax_id).to eq("001-1234567-8")
      end

      it "keeps the stored CIE when a masked value is resubmitted with another edit" do
        user = create_dominican_individual_user(individual_tax_id: "001-1234567-8")

        result = process_with(user, individual_tax_id: "•••-•••••••-8", city: "Santiago")

        expect(result[:success]).to be true
        info = user.reload.alive_user_compliance_info
        expect(info.city).to eq("Santiago")
        expect(info.individual_tax_id).to eq("001-1234567-8")
      end

      it "saves other fields when no CIE is submitted and none is on file" do
        user = create_dominican_individual_user(individual_tax_id: nil)

        result = process_with(user, city: "Santiago")

        expect(result[:success]).to be true
        expect(user.reload.alive_user_compliance_info.city).to eq("Santiago")
      end

      it "leaves other countries' individual tax IDs alone" do
        user = create(:user).tap do |u|
          create(:user_compliance_info, user: u, country: "Uruguay", individual_tax_id: "1.123.123-1")
        end

        result = process_with(user, individual_tax_id: "00112345678", city: "Montevideo")

        expect(result[:success]).to be true
      end

      context "as a business" do
        def create_dominican_business_user(representative_country:)
          create(:user).tap do |u|
            create(
              :user_compliance_info_business,
              user: u,
              country: representative_country,
              business_country: "Dominican Republic",
              business_type: UserComplianceInfo::BusinessTypes::CORPORATION,
              individual_tax_id: "12345678",
            )
          end
        end

        it "rejects a malformed CIE from a representative who lives in the Dominican Republic" do
          user = create_dominican_business_user(representative_country: "Dominican Republic")

          expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

          result = process_with(user, is_business: true, individual_tax_id: "00112345678")

          expect(result[:success]).to be false
          expect(result[:error_message]).to eq(expected_error)
        end

        it "accepts a representative's own document when they live outside the Dominican Republic" do
          user = create_dominican_business_user(representative_country: "Peru")

          expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

          result = process_with(user, is_business: true, individual_tax_id: "12345678-9")

          expect(result[:success]).to be true
          expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("12345678-9")
        end
      end

      it "keeps the browser's pattern and message identical to this guard's" do
        helper = Rails.root.join("app/javascript/utils/dominicanRepublicCie.ts").read
        browser_pattern = helper[%r{DOMINICAN_REPUBLIC_CIE_PATTERN = /(.+)/u;}, 1]

        expect(browser_pattern).to eq(Compliance::DominicanRepublicCie::PATTERN.source.sub('\A', "^").sub('\z', "$"))
        expect(helper).to include(%("#{expected_error}"))
      end
    end

    context "with a Colombian individual" do
      def create_colombian_individual_user(individual_tax_id:)
        create(:user).tap do |u|
          create(
            :user_compliance_info,
            user: u,
            country: "Colombia",
            state: nil,
            city: "Medellin",
            zip_code: "050022",
            individual_tax_id:,
          )
        end
      end

      let(:expected_error) do
        "Your Cédula de Ciudadanía or Cédula de Extranjería must be 6-10 digits. Enter it exactly as it appears on your document — do not add leading zeros, as the number has to match the document you may later be asked to upload."
      end

      it "accepts a six-digit Cédula de Extranjería, which Stripe accepts since 2026-08-05" do
        user = create_colombian_individual_user(individual_tax_id: "1234567")

        params = ActionController::Parameters.new(is_business: false, individual_tax_id: "482913")

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("482913")
      end

      it "rejects a five-digit number, which Stripe refuses" do
        user = create_colombian_individual_user(individual_tax_id: "1234567")
        original = user.alive_user_compliance_info

        params = ActionController::Parameters.new(is_business: false, individual_tax_id: "48291")

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user:).process
        end.not_to change { UserComplianceInfo.count }

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq(expected_error)
        expect(user.reload.alive_user_compliance_info.id).to eq(original.id)
      end

      it "cannot detect a zero-padded number, so the message is what warns against it" do
        user = create_colombian_individual_user(individual_tax_id: "1234567")

        # Padding a 5-digit number to six satisfies Stripe's length rule, so no guard can catch
        # it: the number simply stops matching the document and fails id_number_match verification
        # later, once the seller has a balance. Pinned as passing so the limitation is visible
        # rather than assumed, and so the warning in the message stays load-bearing.
        params = ActionController::Parameters.new(is_business: false, individual_tax_id: "048291")

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        expect(expected_error).to include("do not add leading zeros")
      end

      it "rejects a number longer than Stripe's upper bound" do
        user = create_colombian_individual_user(individual_tax_id: "1234567")

        params = ActionController::Parameters.new(is_business: false, individual_tax_id: "12345678901")

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq(expected_error)
      end

      it "accepts a seven-digit number and stores it exactly as entered" do
        user = create_colombian_individual_user(individual_tax_id: "1234567")

        params = ActionController::Parameters.new(is_business: false, individual_tax_id: "4829137")

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("4829137")
      end

      it "accepts a ten-digit number entered with thousands separators" do
        user = create_colombian_individual_user(individual_tax_id: "1234567")

        params = ActionController::Parameters.new(is_business: false, individual_tax_id: "1.123.456.789")

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
      end

      it "stores a separator-formatted number as digits only, matching what the guard counted" do
        user = create_colombian_individual_user(individual_tax_id: "1234567")

        params = ActionController::Parameters.new(is_business: false, individual_tax_id: "1.123.456.789")

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        described_class.new(compliance_params: params, user:).process

        # The guard measures digits, and StripeMerchantAccountManager sends this value to Stripe
        # verbatim. Storing "1.123.456.789" would hand Stripe a 13-character string the guard had
        # judged as 10 digits, so what is stored has to be what was counted.
        stored = user.reload.alive_user_compliance_info.individual_tax_id
        expect(stored).to eq("1123456789")
      end

      it "refuses a value that is not a number at all, rather than reporting success" do
        user = create_colombian_individual_user(individual_tax_id: "1234567")
        original = user.alive_user_compliance_info

        # "n/a" normalizes to an empty string, which would otherwise read as "nothing changed" and
        # early-return success for a save that stored nothing.
        params = ActionController::Parameters.new(is_business: false, individual_tax_id: "n/a")

        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq(expected_error)
        expect(user.reload.alive_user_compliance_info.id).to eq(original.id)
      end

      it "leaves other countries' individual tax IDs alone" do
        user = create(:user).tap do |u|
          create(:user_compliance_info, user: u, country: "Uruguay", individual_tax_id: "482913")
        end

        params = ActionController::Parameters.new(is_business: false, individual_tax_id: "482914", city: "Montevideo")

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
      end

      it "ignores a masked resubmission while saving other edited fields" do
        user = create_colombian_individual_user(individual_tax_id: "4829137")

        # The city differs from the stored record so the save path actually runs — otherwise the
        # service early-returns "nothing changed" before the guard executes.
        params = ActionController::Parameters.new(
          is_business: false,
          individual_tax_id: "•••9137",
          city: "Bogotá",
        )

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        expect(user.reload.alive_user_compliance_info.city).to eq("Bogotá")
      end

      it "keeps the browser's bounds and message identical to this guard's" do
        # The same rule is enforced in the browser so the seller gets the error before a round
        # trip. Two copies can drift silently, and the drift is invisible: the form would accept a
        # value this service then refuses, or refuse one it would accept.
        helper = Rails.root.join("app/javascript/utils/colombiaIdNumbers.ts").read

        expect(helper).to include("COLOMBIA_ID_MIN_DIGITS = #{Compliance::ColombiaIdNumber::DIGIT_RANGE.first}")
        expect(helper).to include("COLOMBIA_ID_MAX_DIGITS = #{Compliance::ColombiaIdNumber::DIGIT_RANGE.last}")

        # The browser builds its copy by interpolating those two constants, so comparing the
        # invariant part of the sentence is what catches a reworded message on one side only.
        expect(helper).to include("digits. Enter it exactly as it appears on your document")
        expect(helper).to include("do not add leading zeros")
      end

      it "accepts a representative's non-Cédula personal tax ID for a Colombian business whose representative lives outside Colombia" do
        user = create(:user).tap do |u|
          create(
            :user_compliance_info_business,
            user: u,
            country: "Vietnam",
            business_country: "Colombia",
            business_type: UserComplianceInfo::BusinessTypes::CORPORATION,
            individual_tax_id: "1234567",
          )
        end

        params = ActionController::Parameters.new(
          is_business: true,
          individual_tax_id: "B12345",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("B12345")
      end
    end

    context "with a non-US business" do
      def create_ie_business_user(business_tax_id:)
        create(:user).tap do |u|
          create(
            :user_compliance_info_business,
            user: u,
            country: "Ireland",
            business_country: "Ireland",
            business_state: "D",
            business_city: "Dublin",
            business_zip_code: "D02 XE80",
            business_type: UserComplianceInfo::BusinessTypes::CORPORATION,
            business_tax_id:,
          )
        end
      end

      it "preserves trailing letters in an Irish business_tax_id" do
        user = create_ie_business_user(business_tax_id: "000000000")

        params = ActionController::Parameters.new(
          is_business: true,
          business_tax_id: "3490731JH",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info) do |new_compliance_info|
          stored = new_compliance_info.business_tax_id
          expect(stored).to eq("3490731JH")
        end

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        stored = user.reload.alive_user_compliance_info.business_tax_id
        expect(stored).to eq("3490731JH")
      end

      it "detects re-adding trailing letters as a change after the bug previously stripped them" do
        user = create_ie_business_user(business_tax_id: "3490731")

        params = ActionController::Parameters.new(
          is_business: true,
          business_tax_id: "3490731JH",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = nil
        expect do
          result = described_class.new(compliance_params: params, user:).process
        end.to change { UserComplianceInfo.count }.by(1)

        expect(result[:success]).to be true
        stored = user.reload.alive_user_compliance_info.business_tax_id
        expect(stored).to eq("3490731JH")
      end

      it "strips internal and surrounding whitespace but preserves alphanumeric characters" do
        user = create_ie_business_user(business_tax_id: "000000000")

        params = ActionController::Parameters.new(
          is_business: true,
          business_tax_id: "  3490731 JH  ",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        stored = user.reload.alive_user_compliance_info.business_tax_id
        expect(stored).to eq("3490731JH")
      end

      it "strips Unicode whitespace such as U+202F narrow no-break space" do
        user = create_ie_business_user(business_tax_id: "000000000")

        # macOS in French locale inserts U+202F as a thousands separator, so a SIREN
        # pasted from a document arrives as "912 904 331" with invisible narrow
        # no-break spaces between the digit groups.
        params = ActionController::Parameters.new(
          is_business: true,
          business_tax_id: "912\u202F904\u202F331",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        stored = user.reload.alive_user_compliance_info.business_tax_id
        expect(stored).to eq("912904331")
      end

      it "strips Unicode whitespace from a submitted individual_tax_id" do
        user = create(:user).tap do |u|
          create(
            :user_compliance_info,
            user: u,
            country: "France",
            individual_tax_id: "0000000000000",
          )
        end

        params = ActionController::Parameters.new(
          is_business: false,
          individual_tax_id: "12\u00A034\u202F56\u200989",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        stored = user.reload.alive_user_compliance_info.individual_tax_id
        expect(stored).to eq("12345689")
      end

      it "collapses internal whitespace in a UK UTR-style business_tax_id" do
        user = create(:user).tap do |u|
          create(
            :user_compliance_info_business,
            user: u,
            country: "United Kingdom",
            business_country: "United Kingdom",
            business_state: "London",
            business_city: "London",
            business_zip_code: "SW1A 1AA",
            business_type: UserComplianceInfo::BusinessTypes::CORPORATION,
            business_tax_id: "0000000000",
          )
        end

        params = ActionController::Parameters.new(
          is_business: true,
          business_tax_id: "1234 5678 90",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        stored = user.reload.alive_user_compliance_info.business_tax_id
        expect(stored).to eq("1234567890")
      end

      it "collapses dashes in a non-US business_tax_id" do
        user = create_ie_business_user(business_tax_id: "000000000")

        params = ActionController::Parameters.new(
          is_business: true,
          business_tax_id: "3490-731-JH",
        )

        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be true
        stored = user.reload.alive_user_compliance_info.business_tax_id
        expect(stored).to eq("3490731JH")
      end
    end

    context "when Stripe rejects the account" do
      let(:user) { create(:user) }
      # Seven digits so the submission clears our own Colombia length guard and actually reaches
      # Stripe — these examples are about what we keep when Stripe rejects, not about the length.
      let(:params) { ActionController::Parameters.new(is_business: false, individual_tax_id: "1234567") }

      before do
        create(:user_compliance_info, user:, country: "Colombia", individual_tax_id: "0000000000000")
      end

      it "records the Stripe error code and param as a private payout note" do
        # A Colombian seller hit five consecutive rejections with nothing kept on our side, so
        # support could not tell which field Stripe objected to (gumroad-private#1429).
        error = Stripe::InvalidRequestError.new("Invalid value for individual[id_number]", "individual[id_number]", code: "invalid_request_error")
        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info).and_raise(error)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be false

        note = user.reload.comments.with_type_payout_note.alive.find { |c| c.content.include?("Stripe rejected payout setup") }
        expect(note).to be_present
        expect(note.content).to include("code=invalid_request_error")
        expect(note.content).to include("param=individual[id_number]")
        expect(note.content).to include("Invalid value for individual[id_number]")
      end

      it "also tells the seller which field was refused, in a note they can read later" do
        # The internal breadcrumb is support-only, so before this a seller who left the page had no
        # way to find out why they had no payout rail (gumroad-private#1777).
        error = Stripe::InvalidRequestError.new("Invalid value for individual[id_number]", "individual[id_number]", code: "invalid_request_error")
        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info).and_raise(error)

        described_class.new(compliance_params: params, user:).process

        note = user.reload.latest_payout_setup_rejection_note
        expect(note).to be_present
        expect(PayoutNoteVisibility.seller_visible?(note)).to be true
        expect(note.content).to include("couldn't accept the Tax ID you entered")
        expect(note.content).not_to include("individual[id_number]")
      end

      it "still returns Stripe's message to the seller" do
        error = Stripe::InvalidRequestError.new("Something is wrong. Please contact us if this continues.", "individual[id_number]")
        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info).and_raise(error)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Something is wrong.")
      end

      it "does not leave a rejection note for a postal code failure, which has its own breadcrumb" do
        error = Stripe::InvalidRequestError.new("Invalid postal code", "individual[address][postal_code]", code: "postal_code_invalid")
        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info).and_raise(error)

        described_class.new(compliance_params: params, user:).process

        rejection_notes = user.reload.comments.with_type_payout_note.alive.select do |c|
          c.content.include?("Stripe rejected payout setup")
        end
        expect(rejection_notes).to be_empty
      end

      it "surfaces Stripe's message even when the breadcrumb itself fails" do
        # The seller's error must never be replaced by one of ours: a diagnostics failure is
        # strictly less important than telling the seller what went wrong.
        error = Stripe::InvalidRequestError.new("Invalid value for individual[id_number]", "individual[id_number]")
        allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info).and_raise(error)
        allow_any_instance_of(User).to receive(:add_payout_note).and_raise(StandardError, "note write failed")
        expect(ErrorNotifier).to receive(:notify)

        result = described_class.new(compliance_params: params, user:).process

        expect(result[:success]).to be false
        expect(result[:error_message]).to include("Invalid value for individual[id_number]")
      end
    end
  end
end


describe UpdateUserComplianceInfo, "Stripe failure after a partial update" do
  self.use_transactional_tests = false

  before do
    @user = create(:user)
    @compliance_info = create(:user_compliance_info_business, user: @user, business_type: UserComplianceInfo::BusinessTypes::SINGLE_MEMBER_LLC)
    @merchant_account = create(:merchant_account, user: @user)
    @stripe_account = Stripe::Account.construct_from(
      id: @merchant_account.charge_processor_merchant_id,
      country: "US",
      capabilities: {},
      metadata: { user_compliance_info_id: @compliance_info.external_id },
      company: { structure: "single_member_llc" }
    )
    allow(Stripe::Account).to receive(:retrieve).with(@stripe_account.id).and_return(@stripe_account)
  end

  after do
    @user.user_compliance_info_requests.destroy_all
    @user.user_compliance_infos.destroy_all
    @user.merchant_accounts.destroy_all
    @user.comments.destroy_all
    GlobalAffiliate.where(affiliate_user_id: @user.id).delete_all
    @user.destroy!
  end

  it "commits the revision when the structure clear reaches Stripe but its response is lost" do
    provider_error = Stripe::APIConnectionError.new("Synthetic provider failure")
    submitted_revision_id = nil
    allow(Stripe::Account).to receive(:update).with(@stripe_account.id, { company: { structure: "" } }) do
      @stripe_account.company.structure = nil
      submitted_revision_id = @user.reload.alive_user_compliance_info.id
      raise provider_error
    end

    expect do
      described_class.new(compliance_params: ActionController::Parameters.new(is_business: false, first_name: "Updated"), user: @user).process
    end.to raise_error { |error| expect(error).to equal(provider_error) }

    committed = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        User.find(@user.id).alive_user_compliance_info.attributes.slice("id", "first_name", "is_business")
      end
    end.value
    expect(committed).to include("id" => submitted_revision_id, "first_name" => "Updated", "is_business" => false)
    expect(@compliance_info.reload).to be_deleted
    expect(@user.user_compliance_infos.alive.count).to eq(1)
    expect(@stripe_account.company.structure).to be_nil
    expect(Stripe::Account).to have_received(:update).once
  end

  [Stripe::APIConnectionError, Stripe::AuthenticationError, Stripe::RateLimitError].each do |error_class|
    it "commits the revision before propagating #{error_class.name} without releasing the lock during Stripe work" do
      provider_error = error_class.new("Synthetic provider failure")
      submitted_revision_id = nil
      allow(Stripe::Account).to receive(:update).with(@stripe_account.id, anything) do |_id, attributes|
        if attributes == { company: { structure: "" } }
          @stripe_account.company.structure = nil
          @stripe_account
        else
          expect(@stripe_account.company.structure).to be_nil
          submitted_revision_id = @user.reload.alive_user_compliance_info.id
          country_writer = Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do |connection|
              connection.execute("SET SESSION innodb_lock_wait_timeout = 1")
              begin
                UpdateUserCountry.new(new_country_code: "CA", user: User.find(@user.id)).process
              rescue ActiveRecord::LockWaitTimeout => error
                error
              ensure
                connection.execute("SET SESSION innodb_lock_wait_timeout = DEFAULT")
              end
            end
          end
          expect(country_writer.value).to be_a(ActiveRecord::LockWaitTimeout)
          raise provider_error
        end
      end
      params = ActionController::Parameters.new(is_business: false, first_name: "Updated")

      expect do
        described_class.new(compliance_params: params, user: @user).process
      end.to raise_error { |error| expect(error).to equal(provider_error) }

      committed = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          User.find(@user.id).alive_user_compliance_info.attributes.slice("id", "first_name", "is_business")
        end
      end.value
      expect(committed).to include("id" => submitted_revision_id, "first_name" => "Updated", "is_business" => false)
      expect(@compliance_info.reload).to be_deleted
      expect(@user.user_compliance_infos.alive.count).to eq(1)
      expect(@stripe_account.company.structure).to be_nil
      expect(Stripe::Account).to have_received(:update).twice
    end
  end
end
describe UpdateUserComplianceInfo, "Stripe failure before the first provider write" do
  self.use_transactional_tests = false

  before do
    @user = create(:user)
    @compliance_info = create(:user_compliance_info_business, user: @user, business_type: UserComplianceInfo::BusinessTypes::SINGLE_MEMBER_LLC)
    @merchant_account = create(:merchant_account, user: @user)
    @original_first_name = @compliance_info.first_name
    allow(Stripe::Account).to receive(:update)
  end

  after do
    @user.user_compliance_info_requests.destroy_all
    @user.user_compliance_infos.destroy_all
    @user.merchant_accounts.destroy_all
    @user.comments.destroy_all
    GlobalAffiliate.where(affiliate_user_id: @user.id).delete_all
    @user.destroy!
  end

  it "rolls the revision back when reading owners fails before the account update" do
    saved, @compliance_info = @compliance_info.dup_and_save { |info| info.is_business = false }
    expect(saved).to be true
    stripe_account = Stripe::Account.construct_from(
      id: @merchant_account.charge_processor_merchant_id,
      country: "US",
      capabilities: {},
      metadata: { user_compliance_info_id: @compliance_info.external_id }
    )
    provider_error = Stripe::APIConnectionError.new("Synthetic provider failure")
    allow(Stripe::Account).to receive(:retrieve).and_return(stripe_account)
    allow(Stripe::Account).to receive(:list_persons).and_raise(provider_error)

    expect do
      described_class.new(compliance_params: ActionController::Parameters.new(is_business: true, first_name: "Updated"), user: @user).process
    end.to raise_error { |error| expect(error).to equal(provider_error) }

    committed = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        User.find(@user.id).alive_user_compliance_info.attributes.slice("id", "first_name", "is_business")
      end
    end.value
    expect(committed).to include("id" => @compliance_info.id, "first_name" => @original_first_name, "is_business" => false)
    expect(@compliance_info.reload).not_to be_deleted
    expect(Stripe::Account).to have_received(:list_persons).once
    expect(Stripe::Account).not_to have_received(:update)
  end

  [Stripe::APIConnectionError, Stripe::AuthenticationError, Stripe::RateLimitError].each do |error_class|
    it "rolls the submitted revision back when #{error_class.name} arrives before any provider write" do
      provider_error = error_class.new("Synthetic provider failure")
      allow(Stripe::Account).to receive(:retrieve).and_raise(provider_error)
      params = ActionController::Parameters.new(is_business: false, first_name: "Updated")

      expect do
        described_class.new(compliance_params: params, user: @user).process
      end.to raise_error { |error| expect(error).to equal(provider_error) }

      committed = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          User.find(@user.id).alive_user_compliance_info.attributes.slice("id", "first_name", "is_business")
        end
      end.value
      expect(committed).to include("id" => @compliance_info.id, "first_name" => @original_first_name, "is_business" => true)
      expect(@compliance_info.reload).not_to be_deleted
      expect(Stripe::Account).not_to have_received(:update)

      stripe_account = Stripe::Account.construct_from(
        id: @merchant_account.charge_processor_merchant_id,
        country: "US",
        capabilities: {},
        metadata: { user_compliance_info_id: @compliance_info.external_id },
        company: { structure: "single_member_llc" }
      )
      allow(Stripe::Account).to receive(:retrieve).and_return(stripe_account)
      allow(Stripe::Account).to receive(:update).and_return(stripe_account)

      expect(described_class.new(compliance_params: params, user: @user).process).to eq(success: true)
      expect(@user.reload.alive_user_compliance_info.first_name).to eq("Updated")
      expect(@compliance_info.reload).to be_deleted
      expect(Stripe::Account).to have_received(:update).with(stripe_account.id, hash_including(individual: hash_including(first_name: "Updated")))
      expect(Stripe::Account).to have_received(:update).twice
    end
  end
end

describe UpdateUserComplianceInfo do
  describe "#process" do
    let(:user) { create(:user) }

    describe "clear_individual_tax_id" do
      let(:rep_country) { "India" }
      let!(:compliance_info) do
        create(:user_compliance_info_business, user:, country: rep_country, individual_tax_id: "123456789", business_tax_id: "123456789")
      end
      let(:params) { ActionController::Parameters.new(clear_individual_tax_id: true) }

      it "writes a new revision without the personal tax ID, keeps the business EIN and still syncs to Stripe" do
        expect(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info) do |new_info|
          expect(new_info.individual_tax_id.present?).to be false
        end

        expect(described_class.new(compliance_params: params, user:).process).to eq(success: true)

        current = user.reload.alive_user_compliance_info
        expect(current.id).not_to eq(compliance_info.id)
        expect(compliance_info.reload).to be_deleted
        expect(current.individual_tax_id.present?).to be false
        expect(current.business_tax_id).to eq("123456789")
      end

      it "is a no-op when no personal tax ID is stored" do
        compliance_info.update_columns(individual_tax_id: nil)
        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        expect do
          expect(described_class.new(compliance_params: params, user:).process).to eq(success: true)
        end.not_to change { UserComplianceInfo.count }
      end

      it "rejects a clear for a US representative of a US business" do
        compliance_info.dup_and_save! { |info| info.country = "United States" }
        expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

        result = described_class.new(compliance_params: params, user:).process

        expect(result).to eq(success: false, error_message: described_class::CLEAR_PERSONAL_TAX_ID_ERROR)
        expect(user.reload.alive_user_compliance_info.individual_tax_id).to eq("123456789")
      end

      context "when the legal entity is not in the US" do
        let!(:compliance_info) do
          create(:user_compliance_info_business, user:, country: "India", business_country: "Canada", individual_tax_id: "123456789", business_tax_id: "123456789")
        end

        it "rejects the clear and leaves the stored ID" do
          expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

          result = described_class.new(compliance_params: params, user:).process

          expect(result[:success]).to be false
          expect(user.reload.alive_user_compliance_info.id).to eq(compliance_info.id)
        end
      end

      context "when the same submission also changes the account's shape" do
        def submit(**shape)
          described_class.new(compliance_params: ActionController::Parameters.new(clear_individual_tax_id: true, **shape), user:).process
        end

        it "clears the ID when the form echoes the unchanged shape" do
          allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

          expect(submit(is_business: true, country: "IN", business_country: "US", phone: "5555555555")).to eq(success: true)

          current = user.reload.alive_user_compliance_info
          expect(current.individual_tax_id.present?).to be false
          expect(current.phone).to eq("5555555555")
          expect(current.business_tax_id).to eq("123456789")
        end

        [
          ["moves the representative to the US", { is_business: true, country: "US", business_country: "US" }],
          ["moves the business out of the US", { is_business: true, country: "IN", business_country: "CA" }],
          ["switches to an individual account", { is_business: false }],
        ].each do |description, shape|
          it "rejects the clear when it #{description}, and saves nothing" do
            expect(StripeMerchantAccountManager).not_to receive(:handle_new_user_compliance_info)

            expect(submit(**shape)).to eq(success: false, error_message: described_class::CLEAR_PERSONAL_TAX_ID_ERROR)

            current = user.reload.alive_user_compliance_info
            expect(current.id).to eq(compliance_info.id)
            expect(current.individual_tax_id).to eq("123456789")
          end
        end

        context "when the stored representative is in the US" do
          let(:rep_country) { "United States" }

          it "clears the ID when the submission moves the representative outside the US" do
            allow(StripeMerchantAccountManager).to receive(:handle_new_user_compliance_info)

            expect(submit(is_business: true, country: "IN", business_country: "US")).to eq(success: true)

            current = user.reload.alive_user_compliance_info
            expect(current.country).to eq("India")
            expect(current.individual_tax_id.present?).to be false
            expect(current.business_tax_id).to eq("123456789")
          end
        end
      end
    end
  end
end
