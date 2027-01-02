# frozen_string_literal: true

describe PayoutsPresenter do
  include PayoutsHelper
  include CurrencyHelper

  describe "#next_payout_period_data" do
    context "when the chargeback reserve leaves a positive payout" do
      let(:user) { create(:compliant_user, payment_address: "payout@example.com") }
      let(:period) { described_class.new(seller: user).next_payout_period_data }

      before do
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        user.comments.create!(content: "Payouts automatically paused due to chargeback rate.",
                              comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
                              author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate])
        4.times { |i| create(:balance, user:, amount_cents: 100_00, date: 3.weeks.ago.to_date + i) }
      end

      it "estimates the date for an eligible PayPal account" do
        create(:user_compliance_info, user:)

        expect(period).to include(payout_cents: 300_00, payout_method_type: "paypal", payout_date_formatted: formatted_payout_date(user.next_payout_date))
      end

      it "omits the date while a minor needs a guardian" do
        create(:user_compliance_info, user:, birthday: 15.years.ago.to_date, guardian: nil)

        expect(period).to include(payout_cents: 300_00, payout_date_formatted: "")
      end

      it "checks eligibility even when a cached period has a date" do
        create(:user_compliance_info, user:)
        cached = described_class.new(seller: user).next_payout_period_data
        expect(cached[:payout_date_formatted]).to be_present
        allow_any_instance_of(UserBalanceStatsService).to receive(:fetch_payout_periods).and_return(next_payout_period_data: cached)
        user.update!(user_risk_state: "not_reviewed")

        expect(period[:payout_date_formatted]).to eq("")
        expect(cached[:payout_date_formatted]).to be_present
      end

      it "omits the date when the cached schedule has expired" do
        create(:user_compliance_info, user:)
        cached = described_class.new(seller: user).next_payout_period_data.merge(payout_date_formatted: formatted_payout_date(Date.yesterday))
        allow_any_instance_of(UserBalanceStatsService).to receive(:fetch_payout_periods).and_return(next_payout_period_data: cached)

        expect(period[:payout_date_formatted]).to eq("")
      end

      it "does not call PayPal to verify a cached Connect address" do
        user.update!(payment_address: nil)
        create(:merchant_account_paypal, user:, charge_processor_merchant_id: "B66YJBBNCRW6L")
        cached = { payout_reserve_percent: 25, payout_cents: 300_00, payout_method_type: "paypal",
                   paypal_address: "cached@example.com", payout_date_formatted: formatted_payout_date(user.next_payout_date) }
        allow_any_instance_of(UserBalanceStatsService).to receive(:fetch_payout_periods).and_return(next_payout_period_data: cached)
        expect(user).not_to receive(:paypal_payout_email)

        expect(period[:payout_date_formatted]).to eq("")
      end

      it "omits the date when the live amount differs from a cached estimate" do
        create(:user_compliance_info, user:)
        cached = described_class.new(seller: user).next_payout_period_data
        allow_any_instance_of(UserBalanceStatsService).to receive(:fetch_payout_periods).and_return(next_payout_period_data: cached)
        create(:balance, user:, amount_cents: 200_00, date: 2.weeks.ago.to_date)

        expect(period[:payout_date_formatted]).to eq("")
      end

      it "does not estimate a PayPal payout for balances held by a former Stripe account" do
        create(:user_compliance_info, user:)
        account = create(:merchant_account, user:, charge_processor_alive_at: nil)
        user.balances.update_all(merchant_account_id: account.id)

        expect(period).to include(payout_cents: 300_00, payout_method_type: "paypal", payout_date_formatted: "")
      end

      it "omits the estimate when a bank changes after the period was cached" do
        create(:merchant_account, user:, charge_processor_merchant_id: "acct_reserve")
        create(:ach_account, user:, stripe_bank_account_id: "ba_example")
        cached = described_class.new(seller: user).next_payout_period_data
        expect(cached[:payout_date_formatted]).to be_present
        cached[:account_number] = "******9999"
        allow_any_instance_of(UserBalanceStatsService).to receive(:fetch_payout_periods).and_return(next_payout_period_data: cached)

        expect(period[:payout_date_formatted]).to eq("")
      end

      it "omits the estimate when a different Stripe currency group has a debt" do
        account = create(:merchant_account, user:, currency: Currency::USD, charge_processor_merchant_id: "acct_reserve")
        create(:ach_account, user:, stripe_bank_account_id: "ba_example")
        create(:balance, user:, merchant_account: account, date: 2.weeks.ago.to_date, holding_currency: "eur", amount_cents: -10_00)

        expect(period).to include(payout_cents: 200_00, payout_date_formatted: "")
      end

      it "omits the date for an unlinked bank" do
        create(:ach_account, user:, stripe_bank_account_id: nil)

        expect(period).to include(payout_cents: 300_00, payout_method_type: "bank", payout_date_formatted: "")
      end
    end

    it "returns not_payable status when user balance is below minimum" do
      user = create(:user, user_risk_state: "compliant")
      instance = described_class.new(seller: user)

      expect(instance.next_payout_period_data).to include(
        status: "not_payable",
        is_user_payable: false,
        stripe_connect_routing_active: false
      )
    end

    it "returns stripe_connect_routing_active set to false if the user is not stripe connect" do
      user = create(:user, user_risk_state: "compliant")
      instance = described_class.new(seller: user)

      expect(instance.next_payout_period_data).to include(stripe_connect_routing_active: false)
    end

    it "returns stripe_connect_routing_active set to false for a linked Stripe account that card sales are not routed to" do
      user = create(:user, user_risk_state: "compliant")
      create(:merchant_account_stripe_connect, user:)
      expect(user.has_stripe_account_connected?).to be false

      instance = described_class.new(seller: user)

      expect(instance.next_payout_period_data).to include(stripe_connect_routing_active: false)
    end

    it "returns stripe_connect_routing_active set to true if the user is stripe connect" do
      user = create(:user, user_risk_state: "compliant", check_merchant_account_is_linked: true)
      MerchantAccount.create!(
        user: user,
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        charge_processor_merchant_id: "acct_test123",
        charge_processor_verified_at: Time.current,
        charge_processor_alive_at: Time.current,
        json_data: { meta: { stripe_connect: "true" } }
      )
      instance = described_class.new(seller: user)

      expect(instance.next_payout_period_data).to include(stripe_connect_routing_active: true)
    end
  end

  describe "balance stats payload" do
    # The page reads two keys off the service and builds its past periods itself, so the
    # per-payout aggregates in the rest of the payload must not be built here.
    it "does not build the rest of the balance stats payload" do
      user = create(:user, user_risk_state: "compliant")
      3.times { |i| create(:payment_completed, user:, created_at: (i + 1).weeks.ago) }
      service = UserBalanceStatsService.new(user:)
      allow(UserBalanceStatsService).to receive(:new).with(user:).and_return(service)
      expect(service).not_to receive(:generate)

      instance = described_class.new(seller: user)

      expect(instance.next_payout_period_data).to be_present
      expect(instance.processing_payout_periods_data).to eq([])
    end
  end

  describe "#processing_payout_periods_data" do
    it "returns empty array when no processing payouts exist" do
      user = create(:user, user_risk_state: "compliant")
      instance = described_class.new(seller: user)

      expect(instance.processing_payout_periods_data).to eq([])
    end

    it "adds stripe_connect_routing_active to each processing payout period" do
      user = create(:user, user_risk_state: "compliant", check_merchant_account_is_linked: true)
      MerchantAccount.create!(
        user: user,
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        charge_processor_merchant_id: "acct_test123",
        charge_processor_verified_at: Time.current,
        charge_processor_alive_at: Time.current,
        json_data: { meta: { stripe_connect: "true" } }
      )
      instance = described_class.new(seller: user)

      instance.processing_payout_periods_data.each do |period|
        expect(period).to include(stripe_connect_routing_active: true)
      end
    end
  end

  describe "#instant_payout_data" do
    it "returns nil when instant payouts are not supported" do
      user = create(:user, user_risk_state: "compliant")
      instance = described_class.new(seller: user)

      expect(instance.instant_payout_data).to be_nil
    end

    it "enables the instant option and daily frequency only once a Connect-only seller is seasoned" do
      user = create(:compliant_user)
      create(:user_compliance_info, user:)
      create(:payment_completed, user:)
      # A migrated seller: Connect routing is what makes their connected account the payout
      # destination.
      Feature.activate_user(:merchant_migration, user)
      account = create(:merchant_account_stripe_connect, user:, created_at: 59.days.ago)
      bank_account = create(:ach_account, user:)
      allow(user).to receive(:active_bank_account).and_return(bank_account)
      allow(bank_account).to receive(:supports_instant_payouts?).and_return(true)
      allow(user).to receive(:instantly_payable_unpaid_balance_cents).and_return(1000)
      allow(user).to receive(:instant_payout_unsettled_balance_cents).and_return(0)
      allow(user).to receive(:instantly_payable_unpaid_balances).and_return([])
      payouts = described_class.new(seller: user)
      settings = SettingsPresenter.new(pundit_user: SellerContext.new(user:, seller: user))

      expect(user.stripe_account).to be_nil
      expect(payouts.instant_payout_data).to be_nil
      expect(settings.payments_props[:payout_frequency_daily_supported]).to eq(false)

      account.update!(created_at: 60.days.ago)
      user.reload

      expect(payouts.instant_payout_data).to include(payable_amount_cents: 1000)
      expect(settings.payments_props[:payout_frequency_daily_supported]).to eq(true)
    end

    it "returns instant payout details when supported" do
      user = create(:user, user_risk_state: "compliant")
      instance = described_class.new(seller: user)

      allow(user).to receive(:instant_payouts_supported?).and_return(true)
      allow(user).to receive(:instantly_payable_unpaid_balance_cents).and_return(1000)
      allow(user).to receive(:instant_payout_unsettled_balance_cents).and_return(0)
      allow(user).to receive(:instantly_payable_unpaid_balances).and_return([])
      allow(user).to receive_message_chain(:active_bank_account, :bank_account_type).and_return("checking")
      allow(user).to receive_message_chain(:active_bank_account, :bank_name).and_return("Test Bank")
      allow(user).to receive_message_chain(:active_bank_account, :routing_number).and_return("123456789")
      allow(user).to receive_message_chain(:active_bank_account, :account_number_visual).and_return("****1234")

      expect(instance.instant_payout_data).to eq(
        {
          instant_payout_fee_percent: StripePayoutProcessor::INSTANT_PAYOUT_FEE_PERCENT,
          payout_frequency: "weekly",
          standard_payout_frequency: "weekly",
          payable_amount_cents: 1000,
          unpaid_amount_cents: 0,
          payable_balances: [],
          bank_account_type: "checking",
          bank_name: "Test Bank",
          routing_number: "123456789",
          account_number: "****1234"
        }
      )
    end
  end

  describe "#early_payout_data" do
    let(:user) { create(:user, user_risk_state: "compliant") }
    let(:data) { described_class.new(seller: user).early_payout_data }

    def stub_quote(quote)
      allow(EarlyPayoutsService).to receive(:new).with(user).and_return(instance_double(EarlyPayoutsService, quote:))
    end

    it "is nil without a quote" do
      stub_quote(nil)

      expect(data).to be_nil
    end

    it "describes a bank payout and its minimum fee" do
      create(:philippines_bank_account, user:)
      stub_quote(EarlyPayoutsService::Quote.new(amount_cents: 40_00, fee_cents: 2_25, processor_type: PayoutProcessorType::STRIPE))

      expect(data).to eq(amount_cents: 40_00, fee_cents: 2_25, received_cents: 37_75, fee_percent: 3, minimum_fee_cents: 2_25, payout_currency: "php")
    end

    it "describes a PayPal payout, which has no minimum fee" do
      stub_quote(EarlyPayoutsService::Quote.new(amount_cents: 40_00, fee_cents: 1_20, processor_type: PayoutProcessorType::PAYPAL))

      expect(data).to eq(amount_cents: 40_00, fee_cents: 1_20, received_cents: 38_80, fee_percent: 3, minimum_fee_cents: nil, payout_currency: "usd")
    end
  end

  describe "#chargeback_rate_warning" do
    let(:seller) { create(:user) }
    let(:warning) { described_class.new(seller:).chargeback_rate_warning }

    def warn_seller!(at: Time.current)
      seller.comments.create!(
        content: "Warned by email: chargeback rate (1.3%)",
        comment_type: Comment::COMMENT_TYPE_NOTE,
        author_name: User::CHARGEBACK_RATE_WARNING_COMMENT_AUTHOR,
        created_at: at
      )
    end

    def stub_rate(volume)
      allow(seller).to receive(:lost_chargebacks_for_payout_gate).and_return({ volume:, count: "1.0%" })
    end

    it "gives a warned seller their rate, the limit and what a hold keeps back" do
      warn_seller!
      create(:purchase, chargeback_date: Time.current, link: create(:product, price_cents: 260, user: seller))
      create(:purchase, link: create(:product, price_cents: 19_740, user: seller))

      expect(warning).to eq(volume: "1.3%", window_days: 365, limit_percent: 1.5, reserve_percent: 25)
    end

    it "names no reserve while the reserve is switched off" do
      Feature.activate(:disable_chargeback_rate_payout_reserve)
      warn_seller!
      stub_rate("1.3%")

      expect(warning).to include(limit_percent: 1.5, reserve_percent: nil)
    end

    it "does not read the rate of a seller we have not warned in the window" do
      warn_seller!(at: (User::PAYOUT_CHARGEBACK_RATE_WINDOW + 1.day).ago)
      expect(seller).not_to receive(:lost_chargebacks_for_payout_gate)

      expect(warning).to be_nil
    end

    it "goes away once the rate is under the warning threshold or has no sales to count" do
      warn_seller!

      ["1.1%", "NA"].each do |volume|
        stub_rate(volume)
        expect(described_class.new(seller:).chargeback_rate_warning).to be_nil
      end
    end

    it "leaves the page to the notice of a hold that has started" do
      warn_seller!
      seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      expect(seller).not_to receive(:lost_chargebacks_for_payout_gate)

      expect(warning).to be_nil
    end

    it "is nil for a suspended seller and for one with Stripe Connect" do
      warn_seller!
      stub_rate("1.3%")
      allow(seller).to receive(:has_stripe_account_connected?).and_return(true)
      expect(described_class.new(seller:).chargeback_rate_warning).to be_nil

      allow(seller).to receive(:has_stripe_account_connected?).and_return(false)
      seller.update!(user_risk_state: "suspended_for_fraud")
      expect(described_class.new(seller:).chargeback_rate_warning).to be_nil
    end

    it "is nil when the rate query times out" do
      warn_seller!
      allow(seller).to receive(:lost_chargebacks_for_payout_gate).and_raise(WithMaxExecutionTime::QueryTimeoutError)

      expect(warning).to be_nil
    end
  end

  describe "#past_payout_period_data" do
    it "returns empty array when no past payouts exist" do
      user = create(:user, user_risk_state: "compliant")
      instance = described_class.new(seller: user)

      expect(instance.past_payout_period_data).to eq([])
    end

    it "transforms past payouts using payout_period_data helper" do
      user = create(:user, user_risk_state: "compliant")
      create(:payment_completed, user: user)
      instance = described_class.new(seller: user)

      result = instance.past_payout_period_data
      expect(result.length).to eq(1)
      expect(result.first).to include(:payout_displayed_amount)
    end
  end

  describe "#pagination_data" do
    it "returns pagination props" do
      user = create(:user, user_risk_state: "compliant")
      create_list(:payment_completed, 5, user: user)
      instance = described_class.new(seller: user)

      result = instance.pagination_data
      expect(result).to include(:pages)
    end

    [[{ page: ["2"] }, "an array"], [{ page: ActionController::Parameters.new(a: "2") }, "a hash"]].each do |extra_params, description|
      it "falls back to the first page when page arrives as #{description}" do
        user = create(:user, user_risk_state: "compliant")
        create_list(:payment_completed, 5, user: user)
        instance = described_class.new(seller: user, params: ActionController::Parameters.new(extra_params))

        result = instance.pagination_data

        expect(result).to include(page: 1)
      end
    end

    it "serves page 1 when the seller has no completed payouts and asks for page 2" do
      user = create(:user, user_risk_state: "compliant")
      instance = described_class.new(seller: user, params: ActionController::Parameters.new(page: "2"))

      result = instance.pagination_data

      expect(result).to include(page: 1)
    end

    it "keeps the requested page when the seller has enough payouts for it" do
      user = create(:user, user_risk_state: "compliant")
      create_list(:payment_completed, 5, user: user)
      instance = described_class.new(seller: user, params: ActionController::Parameters.new(page: "2"))

      result = instance.pagination_data

      expect(result).to include(page: 2, pages: 2)
    end
  end
end
