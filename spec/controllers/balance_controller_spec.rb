# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe BalanceController, type: :controller, inertia: true do
  it_behaves_like "inherits from Sellers::BaseController"

  let(:seller) { create(:named_seller) }

  before do
    create_list(:payment_completed, 5, user: seller)
  end

  describe "GET index" do
    include_context "with user signed in as admin for seller"

    it_behaves_like "authorize called for action", :get, :index do
      let(:record) { :balance }
      let(:policy_method) { :index? }
    end

    it "assigns the correct instance variables and renders template" do
      expect(UserBalanceStatsService).to receive(:new).with(user: seller).and_call_original

      get :index
      expect(response).to be_successful
      expect(inertia.component).to eq("Payouts/Index")
      expect(inertia.props[:next_payout_period_data]).to eq({
                                                              should_be_shown_currencies_always: false,
                                                              minimum_payout_amount_cents: 10_000,
                                                              is_user_payable: false,
                                                              is_current_period: true,
                                                              status: "not_payable",
                                                              balance_cents: 0,
                                                              payout_note: nil,
                                                              stripe_connect_routing_active: false
                                                            })
      expect(inertia.props[:past_payout_period_data]).to be_present
      expect(inertia.props[:pagination]).to be_present
    end

    context "with an early payout on offer" do
      before { allow_any_instance_of(PayoutsPresenter).to receive(:early_payout_data).and_return({ amount_cents: 40_00 }) }

      it "offers it to an admin" do
        get :index

        expect(inertia.props[:early_payout]).to eq(amount_cents: 40_00)
      end

      it "leaves it out for a teammate who can't request it" do
        TeamMembership.find_by!(user: user_with_role_for_seller, seller:).update!(role: TeamMembership::ROLE_SUPPORT)

        get :index

        expect(response).to be_successful
        expect(inertia.props[:early_payout]).to be_nil
      end
    end

    context "with scheduled payout" do
      it "returns nil when seller is not suspended" do
        create(:scheduled_payout, user: seller, action: "payout", status: "pending")

        get :index

        expect(inertia.props[:scheduled_payout]).to be_nil
      end

      context "when seller is suspended" do
        before do
          seller.update!(user_risk_state: "suspended_for_fraud")
        end

        it "returns pending payout props" do
          sp = create(:scheduled_payout, user: seller, action: "payout", status: "pending", payout_amount_cents: 50_000)

          get :index

          expect(inertia.props[:scheduled_payout]).to eq({
                                                           action: "payout",
                                                           status: "pending",
                                                           scheduled_at: sp.scheduled_at,
                                                           payout_amount_cents: 50_000
                                                         })
        end

        it "returns executed payout props" do
          sp = create(:scheduled_payout, user: seller, action: "refund", status: "executed", executed_at: Time.current, payout_amount_cents: 30_000)

          get :index

          expect(inertia.props[:scheduled_payout]).to eq({
                                                           action: "refund",
                                                           status: "executed",
                                                           scheduled_at: sp.scheduled_at,
                                                           payout_amount_cents: 30_000
                                                         })
        end

        it "returns the most recent scheduled payout" do
          create(:scheduled_payout, user: seller, action: "refund", status: "executed", executed_at: Time.current)
          create(:scheduled_payout, user: seller, action: "payout", status: "pending", payout_amount_cents: 75_000)

          get :index

          expect(inertia.props[:scheduled_payout][:action]).to eq("payout")
          expect(inertia.props[:scheduled_payout][:payout_amount_cents]).to eq(75_000)
        end

        it "returns nil when no active scheduled payout exists" do
          create(:scheduled_payout, user: seller, action: "payout", status: "cancelled")

          get :index

          expect(inertia.props[:scheduled_payout]).to be_nil
        end
      end
    end

    describe "props that name the payout hold" do
      def pause_for_chargeback_rate!(user)
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        user.comments.create!(
          content: "Payouts automatically paused due to chargeback rate.",
          comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
          author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]
        )
      end

      it "names the chargeback-rate hold while the creator has not paused payouts themselves" do
        pause_for_chargeback_rate!(seller)

        get :index

        expect(inertia.props[:payouts_paused_by]).to eq("system")
        expect(inertia.props[:automatic_payout_hold]).to eq({ reason: "chargeback_rate", limit_percent: 1.5, reserve_percent: 25, progress: { volume: nil, window_days: 365 } })
        expect(inertia.props[:payouts_paused_by_user]).to be(false)
      end

      it "still names the chargeback-rate hold when the creator also paused their own payouts" do
        pause_for_chargeback_rate!(seller)
        seller.update!(payouts_paused_by_user: true)

        get :index

        expect(inertia.props[:automatic_payout_hold]).to eq({ reason: "chargeback_rate", limit_percent: 1.5, reserve_percent: 25, progress: { volume: nil, window_days: 365 } })
        expect(inertia.props[:payouts_paused_by_user]).to be(true)
      end

      it "reports the trailing volume percentage used by the hold check" do
        create(:purchase, chargeback_date: Time.current, link: create(:product, price_cents: 800, user: seller))
        create(:purchase, link: create(:product, price_cents: 19_200, user: seller))
        pause_for_chargeback_rate!(seller)

        get :index

        expect(inertia.props[:automatic_payout_hold][:progress]).to eq(volume: "4.0%", window_days: 365)
      end

      it "still renders the hold when the rate query times out" do
        pause_for_chargeback_rate!(seller)
        allow_any_instance_of(User).to receive(:lost_chargebacks_for_payout_gate).and_raise(WithMaxExecutionTime::QueryTimeoutError)

        get :index

        expect(response).to be_successful
        expect(inertia.props[:automatic_payout_hold]).to include(reason: "chargeback_rate", progress: nil)
      end

      it "warns a creator whose rate is close to the limit before any hold" do
        create(:purchase, chargeback_date: Time.current, link: create(:product, price_cents: 260, user: seller))
        create(:purchase, link: create(:product, price_cents: 19_740, user: seller))
        seller.comments.create!(
          content: "Warned by email: chargeback rate (1.3%)",
          comment_type: Comment::COMMENT_TYPE_NOTE,
          author_name: User::CHARGEBACK_RATE_WARNING_COMMENT_AUTHOR
        )

        get :index

        expect(inertia.props[:automatic_payout_hold]).to be_nil
        expect(inertia.props[:chargeback_rate_warning]).to eq({ volume: "1.3%", window_days: 365, limit_percent: 1.5, reserve_percent: 25 })
      end

      it "names a failed-payouts hold" do
        expect_any_instance_of(User).not_to receive(:lost_chargebacks_for_payout_gate)
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        seller.comments.create!(
          content: "Payouts automatically paused after repeated failures.",
          comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
          author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:repeated_failed_payouts]
        )

        get :index

        expect(inertia.props[:payouts_paused_by]).to eq("system")
        expect(inertia.props[:automatic_payout_hold]).to eq({ reason: "failed_payout" })
      end
    end

    context "with pagination" do
      let(:payments_per_page) { 2 }

      before do
        stub_const("PayoutsPresenter::PAST_PAYMENTS_PER_PAGE", payments_per_page)
      end

      it "returns correct payouts for subsequent pages" do
        get :index, params: { page: 2 }

        expect(response).to be_successful
        expect(inertia.props[:past_payout_period_data]).to be_an(Array)
        expect(inertia.props[:past_payout_period_data].length).to eq(payments_per_page)
      end
    end
  end
end
