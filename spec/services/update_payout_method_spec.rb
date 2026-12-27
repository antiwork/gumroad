# frozen_string_literal: true

require "spec_helper"

describe UpdatePayoutMethod do
  describe "#process" do
    describe "bank updates during a repeated-failure hold" do
      let(:user) { create(:named_user) }
      let!(:bank) { create(:ach_account, user:) }
      let!(:hold) do
        Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS.times do
          create(:payment, user:, bank_account: bank, processor: PayoutProcessorType::STRIPE, state: "processing").mark_failed!
        end
        user.reload.comments.with_type_on_probation.last
      end

      def save_bank(name: "Updated Name", **params)
        input = ActionController::Parameters.new(bank_account: { type: AchAccount.name, account_holder_full_name: name, **params })
        described_class.new(user_params: input, seller: user).process
      end

      it "requests one review for repeated edits and leaves both pauses and the original reason alone" do
        user.update!(payouts_paused_by_user: true)
        expect do
          expect(save_bank).to eq(success: true)
          expect(save_bank(name: "Second Edit")).to eq(success: true)
        end.to have_enqueued_mail(AdminMailer, :failed_payout_bank_update).with(user.id, hold.id).once

        expect(user.reload.payouts_paused_internally?).to be(true)
        expect(user.payouts_paused_by_user?).to be(true)
        expect(user.repeated_failed_payouts_hold_started_at).to eq(hold.reload.created_at)
        expect(user.comments.with_type_payouts_resumed).to be_empty
        expect(PayoutsPresenter.new(seller: user).automatic_payout_hold).to eq(reason: "failed_payout", bank_update_received: true)
      end

      it "also requests review when a different bank replaces the failed one" do
        expect do
          expect(save_bank(account_number: "123456789", account_number_confirmation: "123456789", routing_number: "110000000")).to eq(success: true)
        end.to have_enqueued_mail(AdminMailer, :failed_payout_bank_update).with(user.id, hold.id)
        expect(bank.reload).to be_deleted
        expect(user.reload.payouts_paused_internally?).to be(true)
      end

      it "leaves no receipt or notification for an unchanged name, rejected save or rolled back update" do
        expect do
          expect(save_bank(name: bank.account_holder_full_name)).to eq(success: true)
          expect(save_bank(account_number: "123", account_number_confirmation: "456")).to include(error: :account_number_does_not_match)
          User.transaction(requires_new: true) do
            expect(save_bank).to eq(success: true)
            raise ActiveRecord::Rollback
          end
        end.not_to have_enqueued_mail(AdminMailer, :failed_payout_bank_update)
        expect(PayoutsPresenter.new(seller: user.reload).automatic_payout_hold).to eq(reason: "failed_payout")
      end

      it "does not confuse PayPal, unaccounted funds, an admin hold or a retracted pause with a failed bank" do
        expect do
          hold.update!(content: hold.content.sub("same bank", "same PayPal"))
          save_bank
          hold.update!(content: StripePayoutProcessor::UNACCOUNTED_MONEY_HOLD_MARKER)
          save_bank(name: "Another Name")
          hold.update!(content: "Payouts paused automatically after 4 consecutive failed payouts to the same bank account.")
          user.update!(payouts_paused_by: GUMROAD_ADMIN_ID)
          save_bank(name: "New Name")
          user.update!(payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
          hold.mark_deleted!
          save_bank(name: "Last Edit")
        end.not_to have_enqueued_mail(AdminMailer, :failed_payout_bank_update)
      end

      it "limits the notification to Risk and drops a stale notification and receipt on a new hold" do
        save_bank
        mail = AdminMailer.failed_payout_bank_update(user.id, hold.id)
        expect(mail.to).to eq([ApplicationMailer::RISK_EMAIL])
        expect(mail.body.decoded).to include(user.external_id, "does not authorize")
        expect(mail.body.decoded).not_to include("Updated Name")
        expect(mail.body.decoded).not_to include(bank.account_number)
        next_hold = user.comments.create!(hold.attributes.slice("author_name", "comment_type", "content"))
        expect(AdminMailer.failed_payout_bank_update(user.id, hold.id).message).to be_a(ActionMailer::Base::NullMail)
        expect(PayoutsPresenter.new(seller: user).automatic_payout_hold).to eq(reason: "failed_payout")
        expect { save_bank(name: "More Recent") }.to have_enqueued_mail(AdminMailer, :failed_payout_bank_update).with(user.id, next_hold.id)
      end
    end

    describe "updating only the account holder name" do
      let(:user) { create(:named_user) }

      # gumroad-private#6228: a name alone saves nothing when there is no bank account to rename.
      it "asks for the account number when the seller has no bank account on file" do
        params = ActionController::Parameters.new(bank_account: { type: VietnamBankAccount.name, account_holder_full_name: "Test Seller" })

        expect(described_class.new(user_params: params, seller: user).process).to eq(
          error: :bank_account_error, data: "Please enter your account number.", field: :account_number
        )
        expect(user.bank_accounts.alive).to be_empty
      end

      it "asks for the account number when the seller has only a debit card on file", :vcr do
        create(:card_bank_account, user:)
        params = ActionController::Parameters.new(bank_account: { type: AchAccount.name, account_holder_full_name: "Test Seller" })

        expect(described_class.new(user_params: params, seller: user).process).to include(error: :bank_account_error, field: :account_number)
      end

      it "refuses a name with no account type when the seller has no bank account on file" do
        params = ActionController::Parameters.new(bank_account: { account_holder_full_name: "Test Seller" })

        expect(described_class.new(user_params: params, seller: user).process).to include(error: :bank_account_error)
      end

      it "refuses a name with no account type for a seller whose bank account is on file, leaving the name unchanged" do
        bank_account = create(:ach_account, user:)
        params = ActionController::Parameters.new(bank_account: { account_holder_full_name: "Test Seller" })

        expect(described_class.new(user_params: params, seller: user).process).to include(error: :bank_account_error)
        expect(bank_account.reload.account_holder_full_name).not_to eq("Test Seller")
      end

      it "accepts the stored holder name sent with no account type, so the rest of the save goes on" do
        bank_account = create(:ach_account, user:)
        params = ActionController::Parameters.new(
          bank_account: { account_holder_full_name: bank_account.account_holder_full_name },
          payout_frequency: "monthly"
        )

        expect(described_class.new(user_params: params, seller: user).process).to eq(success: true)
        expect(bank_account.reload.account_holder_full_name).to eq("Gumbot Gumstein I")
      end

      it "refuses an account number with no account type" do
        params = ActionController::Parameters.new(bank_account: { account_number: "000123456789", account_number_confirmation: "000123456789" })

        expect(described_class.new(user_params: params, seller: user).process).to include(error: :bank_account_error)
        expect(user.bank_accounts.alive).to be_empty
      end

      context "when the seller is in a country that syncs holder name to Stripe" do
        let!(:bank_account) { create(:japan_bank_account, user:) }
        let!(:compliance_info) { create(:user_compliance_info, user:, country: "Japan") }

        it "saves the name and enqueues HandleNewBankAccountWorker" do
          params = ActionController::Parameters.new(
            bank_account: { type: JapanBankAccount.name, account_holder_full_name: "ヤマダ\u3000タロウ" }
          )

          expect do
            result = described_class.new(user_params: params, seller: user).process
            expect(result).to eq(success: true)
          end.to change { HandleNewBankAccountWorker.jobs.size }.by(1)

          expect(bank_account.reload.account_holder_full_name).to eq("ヤマダ\u3000タロウ")
        end

        it "normalizes ASCII spaces to full-width and enqueues HandleNewBankAccountWorker" do
          params = ActionController::Parameters.new(
            bank_account: { type: JapanBankAccount.name, account_holder_full_name: "ハルナ マサシ" }
          )

          expect do
            result = described_class.new(user_params: params, seller: user).process
            expect(result).to eq(success: true)
          end.to change { HandleNewBankAccountWorker.jobs.size }.by(1)

          expect(bank_account.reload.account_holder_full_name).to eq("ハルナ　マサシ")
        end

        it "syncs a pre-validator invalid stored ASCII-space name when the seller re-saves it" do
          bank_account.update_columns(account_holder_full_name: "ハルナ マサシ")

          params = ActionController::Parameters.new(
            bank_account: { type: JapanBankAccount.name, account_holder_full_name: "ハルナ マサシ" }
          )

          expect do
            result = described_class.new(user_params: params, seller: user).process
            expect(result).to eq(success: true)
          end.to change { HandleNewBankAccountWorker.jobs.size }.by(1)

          expect(bank_account.reload.account_holder_full_name).to eq("ハルナ　マサシ")
        end

        it "returns a validation error and does not enqueue HandleNewBankAccountWorker when the name mixes scripts" do
          params = ActionController::Parameters.new(
            bank_account: { type: JapanBankAccount.name, account_holder_full_name: "Haruna マサシ" }
          )

          expect do
            result = described_class.new(user_params: params, seller: user).process
            expect(result[:error]).to eq(:bank_account_error)
          end.not_to change { HandleNewBankAccountWorker.jobs.size }

          expect(bank_account.reload.account_holder_full_name).to eq("Japanese Creator")
        end

        it "does not enqueue HandleNewBankAccountWorker when the submitted name differs only by surrounding whitespace" do
          params = ActionController::Parameters.new(
            bank_account: { type: JapanBankAccount.name, account_holder_full_name: "Japanese Creator " }
          )

          expect do
            result = described_class.new(user_params: params, seller: user).process
            expect(result).to eq(success: true)
          end.not_to change { HandleNewBankAccountWorker.jobs.size }

          expect(bank_account.reload.account_holder_full_name).to eq("Japanese Creator")
        end

        {
          VietnamBankAccount => :vietnam_bank_account,
          IndonesiaBankAccount => :indonesia_bank_account,
        }.each do |klass, factory|
          it "does not enqueue HandleNewBankAccountWorker for #{klass.name.gsub('BankAccount', '')} when the submitted name differs only by surrounding whitespace" do
            user = create(:named_user)
            bank_account = create(factory, user:, account_holder_full_name: "Pham Minh")
            create(:user_compliance_info, user:, country: klass == VietnamBankAccount ? "Vietnam" : "Indonesia")

            params = ActionController::Parameters.new(
              bank_account: { type: klass.name, account_holder_full_name: "Pham Minh " }
            )

            expect do
              result = described_class.new(user_params: params, seller: user).process
              expect(result).to eq(success: true)
            end.not_to change { HandleNewBankAccountWorker.jobs.size }

            expect(bank_account.reload.account_holder_full_name).to eq("Pham Minh")
          end
        end
      end

      context "when the seller is in Taiwan" do
        let!(:bank_account) { create(:taiwan_bank_account, user:, account_holder_full_name: "Old Name") }
        let!(:compliance_info) { create(:user_compliance_info, user:, country: "Taiwan") }

        it "enqueues HandleNewBankAccountWorker when the saved name is ASCII" do
          params = ActionController::Parameters.new(
            bank_account: { type: TaiwanBankAccount.name, account_holder_full_name: "SHIE BING YUAN" }
          )

          expect do
            result = described_class.new(user_params: params, seller: user).process
            expect(result).to eq(success: true)
          end.to change { HandleNewBankAccountWorker.jobs.size }.by(1)

          expect(bank_account.reload.account_holder_full_name).to eq("SHIE BING YUAN")
        end

        it "does not enqueue HandleNewBankAccountWorker when the submitted name equals the stored one" do
          bank_account.update!(account_holder_full_name: "SHIE BING YUAN")
          params = ActionController::Parameters.new(
            bank_account: { type: TaiwanBankAccount.name, account_holder_full_name: "SHIE BING YUAN" }
          )

          expect do
            result = described_class.new(user_params: params, seller: user).process
            expect(result).to eq(success: true)
          end.not_to change { HandleNewBankAccountWorker.jobs.size }
        end

        it "stores the name without surrounding whitespace" do
          params = ActionController::Parameters.new(
            bank_account: { type: TaiwanBankAccount.name, account_holder_full_name: " SHIE BING YUAN " }
          )

          expect(described_class.new(user_params: params, seller: user).process).to eq(success: true)
          expect(bank_account.reload.account_holder_full_name).to eq("SHIE BING YUAN")
        end

        it "enqueues HandleNewBankAccountWorker when the name changes to non-ASCII, so Stripe drops the old name" do
          params = ActionController::Parameters.new(
            bank_account: { type: TaiwanBankAccount.name, account_holder_full_name: "謝秉原" }
          )

          expect do
            result = described_class.new(user_params: params, seller: user).process
            expect(result).to eq(success: true)
          end.to change { HandleNewBankAccountWorker.jobs.size }.by(1)
        end
      end

      context "when the seller is an Ecuador company" do
        let!(:bank_account) { create(:ecuador_bank_account, user:, account_holder_full_name: "Old Name") }
        let!(:compliance_info) do
          create(:user_compliance_info_business, user:, country: "Ecuador", business_country: "Ecuador",
                                                 business_state: nil, business_zip_code: "170102", business_city: "Quito")
        end

        it "saves the name and enqueues HandleNewBankAccountWorker" do
          params = ActionController::Parameters.new(
            bank_account: { type: EcuadorBankAccount.name, account_holder_full_name: "Personal Name" }
          )

          expect do
            result = described_class.new(user_params: params, seller: user).process
            expect(result).to eq(success: true)
          end.to change { HandleNewBankAccountWorker.jobs.size }.by(1)

          expect(bank_account.reload.account_holder_full_name).to eq("Personal Name")
          expect(HandleNewBankAccountWorker.jobs.last["args"]).to eq([bank_account.id, true])
        end

        it "does not enqueue HandleNewBankAccountWorker when the seller is an individual" do
          compliance_info.update_columns(is_business: false)
          params = ActionController::Parameters.new(
            bank_account: { type: EcuadorBankAccount.name, account_holder_full_name: "Personal Name" }
          )

          expect do
            result = described_class.new(user_params: params, seller: user).process
            expect(result).to eq(success: true)
          end.not_to change { HandleNewBankAccountWorker.jobs.size }
        end
      end

      context "when the seller is in a country that does NOT sync holder name to Stripe" do
        let!(:bank_account) { create(:ach_account, user:, account_holder_full_name: "Old Name") }

        it "saves the name without enqueueing HandleNewBankAccountWorker" do
          params = ActionController::Parameters.new(
            bank_account: { type: AchAccount.name, account_holder_full_name: "New Name" }
          )

          expect do
            result = described_class.new(user_params: params, seller: user).process
            expect(result).to eq(success: true)
          end.not_to change { HandleNewBankAccountWorker.jobs.size }

          expect(bank_account.reload.account_holder_full_name).to eq("New Name")
        end
      end
    end

    describe "replacing the active bank account" do
      let(:user) { create(:named_user) }
      let!(:existing_bank_account) { create(:ach_account, user:) }

      context "when the new bank account fails validation" do
        it "returns bank_account_error and keeps the existing bank account alive" do
          params = ActionController::Parameters.new(
            bank_account: {
              type: AchAccount.name,
              account_holder_full_name: "",
              account_number: "123456789",
              account_number_confirmation: "123456789",
              routing_number: "110000000",
            }
          )

          result = described_class.new(user_params: params, seller: user).process

          expect(result[:error]).to eq(:bank_account_error)
          expect(user.bank_accounts.alive.count).to eq(1)
          expect(user.active_bank_account).to eq(existing_bank_account)
        end
      end

      context "when the new bank account has a copied example branch code" do
        it "returns the reason and keeps the existing bank account alive" do
          params = ActionController::Parameters.new(
            bank_account: {
              type: JamaicaBankAccount.name,
              account_holder_full_name: "Named User",
              account_number: "000123456789",
              account_number_confirmation: "000123456789",
              bank_code: "111",
              branch_code: "12345",
            }
          )

          result = described_class.new(user_params: params, seller: user).process

          expect(result).to include(error: :bank_account_error, data: "Enter the 5-digit branch code of your own bank branch.")
          expect(user.active_bank_account).to eq(existing_bank_account)
        end
      end

      context "when the new bank account has the form's example BIC" do
        before { allow(Stripe).to receive(:api_key).and_return("sk_live_dummy") }

        it "returns the reason and keeps the existing bank account alive" do
          params = ActionController::Parameters.new(
            bank_account: {
              type: AlgeriaBankAccount.name,
              account_holder_full_name: "Named User",
              account_number: "00001234567890123457",
              account_number_confirmation: "00001234567890123457",
              bank_code: "AAAADZDZXXX",
            }
          )

          result = described_class.new(user_params: params, seller: user).process

          expect(result).to eq(error: :bank_account_error, data: "That is the form's example, not a real code. Enter your own bank's SWIFT / BIC code.")
          expect(user.active_bank_account).to eq(existing_bank_account)
          expect(user.bank_accounts.where(type: AlgeriaBankAccount.name)).to be_empty
        end
      end

      context "when the user already has multiple alive bank accounts" do
        let!(:orphaned_bank_account) { create(:ach_account, user:) }

        it "deletes all existing alive bank accounts and does not report an inconsistency" do
          params = ActionController::Parameters.new(
            bank_account: {
              type: AchAccount.name,
              account_holder_full_name: "Named User",
              account_number: "123456789",
              account_number_confirmation: "123456789",
              routing_number: "110000000",
            }
          )

          allow(ErrorNotifier).to receive(:notify)

          result = described_class.new(user_params: params, seller: user).process

          expect(result).to eq(success: true)
          expect(user.bank_accounts.alive.count).to eq(1)
          expect(existing_bank_account.reload.deleted_at).to be_present
          expect(orphaned_bank_account.reload.deleted_at).to be_present
          expect(ErrorNotifier).not_to have_received(:notify)
        end
      end
    end

    describe "when the country's bank code is validated by Stripe's directory" do
      let(:user) { create(:named_user) }
      let!(:existing_bank_account) { create(:egypt_bank_account, user:, bank_code: "QNBAEGCX", stripe_bank_account_id: "ba_123") }

      def egypt_params(bank_code:, account_number: "EG800002000156789012345180002")
        ActionController::Parameters.new(
          bank_account: {
            type: EgyptBankAccount.name,
            account_holder_full_name: "Named User",
            bank_code:,
            account_number:,
            account_number_confirmation: account_number,
          }
        )
      end

      it "saves a code Stripe resolves" do
        expect(Stripe::Token).to receive(:create).and_return(double)

        result = described_class.new(user_params: egypt_params(bank_code: "NBEGEGCX331"), seller: user).process

        expect(result).to eq(success: true)
        expect(user.reload.active_bank_account.bank_code).to eq("NBEGEGCX331")
        expect(existing_bank_account.reload).to be_deleted
      end

      it "rejects a code Stripe cannot resolve, keeps the current account, and names the 8-character code" do
        allow(Stripe::Token).to receive(:create).and_raise(
          Stripe::InvalidRequestError.new("We couldn't find the bank for that BIC", "bank_account[routing_number]", code: "routing_number_invalid")
        )

        result = described_class.new(user_params: egypt_params(bank_code: "QNBAEGCX027"), seller: user).process

        expect(result[:error]).to eq(:bank_account_error)
        expect(result[:data]).to include("couldn't find a bank for the bank code QNBAEGCX027")
        expect(result[:data]).to include("QNBAEGCX rather than QNBAEGCX027")
        expect(user.reload.active_bank_account).to eq(existing_bank_account)
        expect(user.bank_accounts.count).to eq(1)
      end

      it "rejects an account number whose branch Stripe cannot resolve and flags the account number" do
        allow(Stripe::Token).to receive(:create).and_raise(
          Stripe::InvalidRequestError.new("We couldn't find the bank for this account number", "bank_account[account_number]", code: "bank_account_unusable")
        )

        result = described_class.new(user_params: egypt_params(bank_code: "NBEGEGCX"), seller: user).process

        expect(result[:error]).to eq(:bank_account_error)
        expect(result[:data]).to include("couldn't find the branch this account number belongs to")
        expect(result[:field]).to eq(:account_number)
        expect(user.reload.active_bank_account).to eq(existing_bank_account)
        expect(user.bank_accounts.count).to eq(1)
      end

      it "probes a new account number even under the code the current account already attached" do
        expect(Stripe::Token).to receive(:create).and_raise(
          Stripe::InvalidRequestError.new("We couldn't find the bank for this account number", "bank_account[account_number]", code: "bank_account_unusable")
        )

        result = described_class.new(
          user_params: egypt_params(bank_code: "QNBAEGCX", account_number: "EG380019000500000000263180002"),
          seller: user
        ).process

        expect(result[:error]).to eq(:bank_account_error)
        expect(user.reload.active_bank_account).to eq(existing_bank_account)
      end

      it "saves when Stripe cannot be reached" do
        allow(Stripe::Token).to receive(:create).and_raise(Stripe::APIConnectionError.new("timed out"))

        result = described_class.new(user_params: egypt_params(bank_code: "QNBAEGCX027"), seller: user).process

        expect(result).to eq(success: true)
        expect(user.reload.active_bank_account.bank_code).to eq("QNBAEGCX027")
      end

      it "skips the probe when the code matches the attached account" do
        expect(Stripe::Token).not_to receive(:create)

        result = described_class.new(user_params: egypt_params(bank_code: "QNBAEGCX"), seller: user).process

        expect(result).to eq(success: true)
      end

      it "does not probe a record our own validation already rejected" do
        expect(Stripe::Token).not_to receive(:create)

        result = described_class.new(user_params: egypt_params(bank_code: "qnbaegcx027"), seller: user).process

        expect(result[:error]).to eq(:bank_account_error)
      end

      it "does not overwrite a payout method saved while Stripe was being asked" do
        concurrent_account = nil
        allow(Stripe::Token).to receive(:create) do
          existing_bank_account.mark_deleted!
          concurrent_account = create(:egypt_bank_account, user:, bank_code: "CIBEEGCX")
          double
        end

        result = described_class.new(user_params: egypt_params(bank_code: "NBEGEGCX331"), seller: user).process

        expect(result).to eq(error: :concurrent_payout_method_change)
        expect(user.reload.active_bank_account).to eq(concurrent_account)
        expect(user.bank_accounts.alive.count).to eq(1)
      end
    end

    describe "when an Argentine CBU belongs to a bank Stripe cannot pay" do
      let(:user) { create(:named_user) }
      let!(:existing_bank_account) { create(:argentina_bank_account, user:, stripe_bank_account_id: "ba_123") }
      let(:cbu) { "4530001512345678901233" }
      let(:params) do
        ActionController::Parameters.new(
          bank_account: {
            type: ArgentinaBankAccount.name,
            account_holder_full_name: "Named User",
            account_number: cbu,
            account_number_confirmation: cbu,
          }
        )
      end

      it "names the bank, flags the account number, and keeps the current account" do
        allow(Stripe::Token).to receive(:create).and_raise(
          Stripe::InvalidRequestError.new("Invalid account number", "bank_account[account_number]", code: "account_number_invalid")
        )

        result = described_class.new(user_params: params, seller: user).process

        expect(result[:error]).to eq(:bank_account_error)
        expect(result[:data]).to include("doesn't support the bank this account number belongs to (bank code 453)")
        expect(result[:field]).to eq(:account_number)
        expect(user.reload.active_bank_account).to eq(existing_bank_account)
        expect(user.bank_accounts.count).to eq(1)
      end
    end

    describe "when account number exceeds maximum length" do
      let(:user) { create(:named_user) }

      it "returns an error without attempting RSA encryption" do
        oversized_number = "1" * 201
        params = ActionController::Parameters.new(
          bank_account: {
            type: AchAccount.name,
            account_holder_full_name: "Named User",
            account_number: oversized_number,
            account_number_confirmation: oversized_number,
            routing_number: "110000000",
          }
        )

        result = described_class.new(user_params: params, seller: user).process

        expect(result[:error]).to eq(:bank_account_error)
        expect(result[:data]).to eq("Account number is too long")
      end
    end

    describe "when the IBAN is pasted with invisible separator characters" do
      let(:user) { create(:named_user) }

      before { allow(Rails.env).to receive(:production?).and_return(true) }

      it "strips non-breaking and zero-width characters so a valid IBAN is accepted and stored clean" do
        clean_iban = "BH29BMAG1299123456BH00"
        non_breaking_space = [0x00A0].pack("U")
        zero_width_space = [0x200B].pack("U")
        pasted_iban = "BH29#{non_breaking_space}BMAG#{zero_width_space}1299123456BH00"

        params = ActionController::Parameters.new(
          bank_account: {
            type: BahrainBankAccount.name,
            account_holder_full_name: "Named User",
            bank_code: "AAAABHBMXYZ",
            account_number: pasted_iban,
            account_number_confirmation: pasted_iban,
          }
        )

        result = described_class.new(user_params: params, seller: user).process

        expect(result).to eq(success: true)
        bank_account = user.reload.active_bank_account
        expect(bank_account).to be_a(BahrainBankAccount)
        expect(bank_account.send(:account_number_decrypted)).to eq(clean_iban)
        expect(bank_account.account_number_last_four).to eq("BH00")
      end

      it "strips the hyphens New Zealand account numbers are printed with" do
        # New Zealand numbers are written bank-branch-account-suffix with hyphens on statements and
        # in banking apps, so this is the form a seller copies. The model wants the bare 16 digits.
        params = ActionController::Parameters.new(
          bank_account: {
            type: NewZealandBankAccount.name,
            account_holder_full_name: "Named User",
            account_number: "11-0000-00000000-10",
            account_number_confirmation: "11-0000-00000000-10",
          }
        )

        result = described_class.new(user_params: params, seller: user).process

        expect(result).to eq(success: true)
        bank_account = user.reload.active_bank_account
        expect(bank_account).to be_a(NewZealandBankAccount)
        expect(bank_account.send(:account_number_decrypted)).to eq("1100000000000010")
        expect(bank_account.account_number_last_four).to eq("0010")
      end
    end

    describe "switching to card payouts" do
      let(:user) { create(:named_user) }
      let!(:existing_bank_account) { create(:ach_account, user:) }
      let(:concurrent_bank_account) { instance_double(BankAccount, id: existing_bank_account.id + 1) }
      let(:prepared_credit_card) { instance_double(CreditCard, destroy!: true) }
      let(:params) { ActionController::Parameters.new(card: { token: "tok_123" }) }
      subject(:service) { described_class.new(user_params: params, seller: user) }

      before do
        allow(service).to receive(:prepare_credit_card).and_return([prepared_credit_card, nil])
        allow(user).to receive(:active_bank_account).and_return(existing_bank_account, concurrent_bank_account)
      end

      it "discards the prepared credit card when a concurrent payout-method change wins the race" do
        expect(prepared_credit_card).to receive(:destroy!)

        expect(service.process).to eq(error: :concurrent_payout_method_change)
      end

      it "discards the prepared credit card when an exception escapes after card preparation" do
        allow(user).to receive(:active_bank_account).and_return(existing_bank_account, existing_bank_account)
        allow(service).to receive(:process_card_params).with(prepared_credit_card).and_raise("boom")

        expect(prepared_credit_card).to receive(:destroy!)

        expect { service.process }.to raise_error(RuntimeError, "boom")
      end
    end

    describe "switching to card payouts when the existing bank account's provider is no longer supported", :vcr do
      let(:user) { create(:named_user) }
      let!(:existing_bank_account) { create(:ach_account, user:) }
      let(:credit_card) { create(:credit_card, chargeable: create(:cc_token_chargeable, card: CardParamsSpecHelper.success_debit_visa)) }
      let(:params) { ActionController::Parameters.new(card: { token: "tok_123" }) }
      subject(:service) { described_class.new(user_params: params, seller: user) }

      before do
        create(:bank, routing_number: existing_bank_account.routing_number, name: "GREEN DOT BANK")
        allow(service).to receive(:prepare_credit_card).and_return([credit_card, nil])
      end

      it "replaces the payout method instead of raising" do
        expect(service.process).to eq(success: true)
        expect(existing_bank_account.reload.deleted_at).to be_present
        expect(user.active_bank_account).to be_a(CardBankAccount)
      end
    end

    describe "saving a PayPal address when the bank rail cannot be re-created" do
      let(:user) { create(:named_user) }
      let(:params) { ActionController::Parameters.new(payment_address: "paypal@example.com") }

      before do
        user.update!(payment_address: "")
        create(:user_compliance_info, user:, country: "India")
        create(:indian_bank_account, user:)
        create(:merchant_account, user:)
      end

      # Stripe refuses new IND accounts, so without confirmation this save would strip a rail the
      # seller can never rebuild (gumroad-private#2774).
      it "is refused, and the bank rail is left alone" do
        result = described_class.new(user_params: params, seller: user).process

        expect(result).to eq(error: :paypal_switch_loses_bank_rail)
        expect(user.reload.payment_address).to be_blank
        expect(user.active_bank_account).to be_present
        expect(user.stripe_account).to be_present
      end

      it "goes through once the seller confirms" do
        params = ActionController::Parameters.new(payment_address: "paypal@example.com", confirm_bank_rail_loss: "true")

        result = described_class.new(user_params: params, seller: user).process

        expect(result).to eq(success: true)
        expect(user.reload.payment_address).to eq("paypal@example.com")
        expect(user.active_bank_account).to be_nil
        expect(user.stripe_account).to be_nil
      end

      # The switch deletes the Stripe account the note names, so no later submission can carry the
      # field it asks for — UpdateUserCountry retires the same notes when it tears the rail down.
      it "retires the payout-setup-rejection notes the torn-down rail produced" do
        note = create(:comment,
                      commentable: user,
                      author_id: GUMROAD_ADMIN_ID,
                      comment_type: Comment::COMMENT_TYPE_PAYOUT_NOTE,
                      content: "Our payment partner couldn't accept the business tax ID you entered.",
                      json_data: { StripeMerchantAccountManager::PAYOUT_SETUP_REJECTION_NOTE_FLAG => true, seller_visible: true })
        other_note = create(:comment,
                            commentable: user,
                            author_id: GUMROAD_ADMIN_ID,
                            comment_type: Comment::COMMENT_TYPE_PAYOUT_NOTE,
                            content: "Internal payout note")
        confirmed = ActionController::Parameters.new(payment_address: "paypal@example.com", confirm_bank_rail_loss: "true")

        result = described_class.new(user_params: confirmed, seller: user).process

        expect(result).to eq(success: true)
        expect(note.reload.deleted_at).to be_present
        expect(other_note.reload.deleted_at).to be_nil
        expect(user.reload.latest_payout_setup_rejection_note).to be_nil
      end

      # Egypt offers both rails (`can_setup_paypal_payouts?` lists it) and Stripe can rebuild the
      # bank rail there, so the switch is an ordinary save.
      it "needs no confirmation where the country can re-create the rail" do
        user.alive_user_compliance_info.mark_deleted!
        user.bank_accounts.alive.each(&:mark_deleted!)
        create(:user_compliance_info, user:, country: "Egypt")
        create(:egypt_bank_account, user:)
        user.reload
        expect(user.paypal_switch_loses_bank_rail?).to be(false)

        result = described_class.new(user_params: params, seller: user).process

        expect(result).to eq(success: true)
        expect(user.reload.payment_address).to eq("paypal@example.com")
      end
    end

    describe "saving a PayPal address when the saved payout method is a debit card and a balance would be forfeited" do
      let(:user) { create(:named_user, payment_address: "") }
      let(:params) { ActionController::Parameters.new(payment_address: "paypal@example.com") }
      let!(:merchant_account) { create(:merchant_account, user:, charge_processor_merchant_id: "acct_#{SecureRandom.hex(6)}") }
      let!(:card_bank_account) do
        card = CreditCard.create!(
          charge_processor_id: StripeChargeProcessor.charge_processor_id,
          stripe_customer_id: "cus_card_#{SecureRandom.hex(4)}",
          stripe_fingerprint: "fp_card_#{SecureRandom.hex(4)}",
          visual: "**** **** **** 4431",
          card_type: CardType::VISA,
          card_country: Compliance::Countries::USA.alpha2,
          funding_type: ChargeableFundingType::DEBIT,
          expiry_month: 11,
          expiry_year: Time.current.year + 2
        )
        CardBankAccount.create!(user:, credit_card: card)
      end
      let!(:merchant_account_paypal) { create(:merchant_account_paypal, user:, charge_processor_merchant_id: "B#{SecureRandom.hex(6).upcase}") }
      let!(:balance) do
        create(:balance,
               user:,
               merchant_account:,
               currency: "usd",
               amount_cents: 331_00,
               holding_currency: "usd",
               holding_amount_cents: 331_00)
      end

      before do
        create(:user_compliance_info, user:, country: Compliance::Countries::USA.alpha2)
        stub_const("GUMROAD_ADMIN_ID", create(:admin_user).id)
      end

      # The switch deletes the card's Connect account and forfeits the unpaid balance on it. Terms
      # §11.4: the seller is told the amount and must confirm before the change is processed.
      it "is refused without the seller's confirmation and leaves the card and balance alone" do
        result = described_class.new(user_params: params, seller: user).process

        expect(result).to eq(error: :confirm_balance_forfeit)
        expect(user.reload.payment_address).to be_blank
        expect(user.active_bank_account).to eq(card_bank_account)
        expect(user.stripe_account).to eq(merchant_account)
        expect(balance.reload).to be_unpaid
      end

      # The page showed $331, then another sale arrived before the seller confirmed.
      it "is refused when the balance is no longer the amount the seller confirmed" do
        new_balance = create(:balance, user:, merchant_account:, date: balance.date - 1, amount_cents: 200_00, holding_amount_cents: 200_00)
        confirmed = ActionController::Parameters.new(payment_address: "paypal@example.com", confirm_balance_forfeit: "$331")

        expect(described_class.new(user_params: confirmed, seller: user).process).to eq(error: :confirm_balance_forfeit)
        expect(user.reload.payment_address).to be_blank
        expect(user.active_bank_account).to eq(card_bank_account)
        expect([balance.reload, new_balance.reload]).to all(be_unpaid)

        confirmed[:confirm_balance_forfeit] = "$531"
        expect(described_class.new(user_params: confirmed, seller: user).process).to eq(success: true)
        expect([balance.reload, new_balance.reload]).to all(be_forfeited)
      end

      it "is refused when the confirmation carries no amount" do
        confirmed = ActionController::Parameters.new(payment_address: "paypal@example.com", confirm_balance_forfeit: "true")

        expect(described_class.new(user_params: confirmed, seller: user).process).to eq(error: :confirm_balance_forfeit)
        expect(balance.reload).to be_unpaid
      end

      it "goes through once the seller confirms, and forfeits the balance" do
        confirmed = ActionController::Parameters.new(payment_address: "paypal@example.com", confirm_balance_forfeit: "$331")

        result = described_class.new(user_params: confirmed, seller: user).process

        expect(result).to eq(success: true)
        expect(user.reload.payment_address).to eq("paypal@example.com")
        expect(user.active_bank_account).to be_nil
        expect(user.stripe_account).to be_nil
        expect(balance.reload).to be_forfeited
        expect(user.comments.where(comment_type: Comment::COMMENT_TYPE_BALANCE_FORFEITED).last.content).to include("Balance of $331 has been forfeited. Reason: Payout method changed.")
      end

      it "needs no confirmation when nothing would be forfeited" do
        balance.update!(state: "paid")

        expect(described_class.new(user_params: params, seller: user).process).to eq(success: true)
        expect(user.reload.payment_address).to eq("paypal@example.com")
      end

      # The balance is forfeited in this case too, so the amount has to be confirmed all the same.
      it "needs the confirmation when the seller has no saved payout method" do
        card_bank_account.mark_deleted!

        result = described_class.new(user_params: params, seller: user.reload).process

        expect(result).to eq(error: :confirm_balance_forfeit)
        expect(user.reload.payment_address).to be_blank
        expect(balance.reload).to be_unpaid

        confirmed = ActionController::Parameters.new(payment_address: "paypal@example.com", confirm_balance_forfeit: "$331")
        expect(described_class.new(user_params: confirmed, seller: user).process).to eq(success: true)
        expect(user.reload.payment_address).to eq("paypal@example.com")
        expect(balance.reload).to be_forfeited
      end
    end

    describe "saving a PayPal address in a native-bank country" do
      let(:user) { create(:named_user, payment_address: "") }
      let(:params) { ActionController::Parameters.new(payment_address: "paypal@example.com") }

      before { create(:user_compliance_info, user:, country: "Norway") }

      it "is refused when nothing grandfathers the seller into PayPal" do
        expect(described_class.new(user_params: params, seller: user).process).to eq(error: :paypal_payouts_not_supported)
        expect(user.reload.payment_address).to eq("")
      end

      it "is saved when the seller is paid through a connected PayPal account" do
        create(:merchant_account_paypal, user:, charge_processor_merchant_id: "B66YJBBNCRW6L")

        expect(described_class.new(user_params: params, seller: user).process).to eq(success: true)
        expect(user.reload.payment_address).to eq("paypal@example.com")
        expect(user.paypal_payout_email).to eq("paypal@example.com")
      end
    end

    describe "saving a PayPal address PayPal has permanently refused" do
      let(:user) { create(:named_user) }
      let(:params) { ActionController::Parameters.new(payment_address: "refused@example.com") }

      before do
        create(:payment_failed, user:, payment_address: "refused@example.com",
                                failure_reason: "PAYPAL 3148", txn_id: nil, processor_fee_cents: nil)
        user.update!(payment_address: "", invalidated_paypal_payout_address: "refused@example.com")
      end

      # Accepting it would put the seller straight back behind the payout block, with their settings
      # page once again claiming they have a working payout method (gumroad-private#1478).
      it "is refused, and the account is left alone" do
        result = described_class.new(user_params: params, seller: user).process

        expect(result).to eq(error: :paypal_address_permanently_refused)
        expect(user.reload.payment_address).to be_blank
        expect(user.invalidated_paypal_payout_address).to eq("refused@example.com")
      end

      # A different address has no rejection standing against it, and once the seller has chosen a
      # payout method the record of the one we removed has done its job.
      it "accepts a different address and clears the record of the removed one" do
        params = ActionController::Parameters.new(payment_address: "working@example.com")

        result = described_class.new(user_params: params, seller: user).process

        expect(result).to eq(success: true)
        expect(user.reload.payment_address).to eq("working@example.com")
        expect(user.invalidated_paypal_payout_address).to be_blank
      end

      # A currency rejection is repairable on the same account, so re-saving that address is a
      # legitimate thing for a seller to do after fixing it.
      it "accepts an address whose only rejection was a currency one" do
        user.payments.each { |payment| payment.update!(failure_reason: "PAYPAL 14159") }

        result = described_class.new(user_params: params, seller: user).process

        expect(result).to eq(success: true)
        expect(user.reload.payment_address).to eq("refused@example.com")
      end

      # Switching to a bank account resolves the situation just as much as saving a working PayPal
      # address does. Leaving the record set would let the old rejection come back as this account's
      # live situation the moment the bank account goes away — UpdateUserCountry deletes it, so that
      # is reachable, and the seller would be blocked by a rejection of an address they no longer use.
      it "clears the record of the removed address when the seller switches to a bank account" do
        bank_params = ActionController::Parameters.new(
          bank_account: {
            type: AchAccount.name, account_number: "000123456789", account_number_confirmation: "000123456789",
            routing_number: "110000000", account_holder_full_name: "Gum Road"
          }
        )

        result = described_class.new(user_params: bank_params, seller: user).process

        expect(result).to eq(success: true)
        expect(user.reload.invalidated_paypal_payout_address).to be_blank
        # Asserted with the bank account gone, since its mere presence short-circuits the block —
        # asserting while it is alive would pass no matter what the record holds.
        user.bank_accounts.alive.each(&:mark_deleted!)
        expect(PaypalPayoutProcessor.terminal_failure_blocking_payouts?(user.reload)).to eq(false)
      end
    end
  end
end
