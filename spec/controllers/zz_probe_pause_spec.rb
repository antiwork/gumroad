# frozen_string_literal: true

require "spec_helper"
require "inertia_rails/rspec"

describe Settings::PaymentsController, type: :controller, inertia: true do
  let(:seller) { create(:named_user) }

  before do
    create(:user_compliance_info, country: "United States", user: seller)
    create(:ach_account_stripe_succeed, user: seller)
    seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
    seller.comments.create!(
      content: "Payouts automatically paused due to chargeback rate.",
      comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
      author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]
    )

    stripe_acct = double("stripe_account", id: "acct_probe_1", to_hash: { "id" => "acct_probe_1" })
    allow(Stripe::Account).to receive(:create).and_return(stripe_acct)
    allow(Stripe::Account).to receive(:create_person).and_return(true)
    allow(Stripe::Account).to receive(:retrieve).and_return(stripe_acct)
    allow(Stripe::Account).to receive(:update).and_return(stripe_acct)
    allow(Stripe::Account).to receive(:list_persons).and_return({ "data" => [] })
    allow(StripeMerchantAccountManager).to receive(:save_stripe_bank_account_info)

    sign_in seller
  end

  it "probe: persists payouts_paused_by_user under a chargeback hold" do
    params = {
      user: {
        is_business: false, first_name: "John", last_name: "Smith",
        street_address: "123 Main St", city: "San Francisco", state: "CA",
        country: "US", zip_code: "94105", phone: "+12025550123",
        dob_month: 12, dob_day: 4, dob_year: 2006,
      },
      payouts_paused_by_user: true,
      payout_threshold_cents: 10_000,
      payout_frequency: "weekly",
      disable_buyer_local_currency: false,
      disable_buyer_currency_rounding: false,
      bank_account: { account_holder_full_name: "Stripe Test Account", type: "AchAccount" },
    }

    writes = []
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |*_args, payload|
      sql = payload[:sql].to_s
      writes << sql if sql =~ /UPDATE\s+.users./i && sql =~ /flags/i
    end
    begin
      get :show
      seller.reload
      puts "AFTER_VISIT PAUSED_BY_USER=#{seller.payouts_paused_by_user?} FLAGS=#{seller.flags}"
      put :update, params: params
    ensure
      ActiveSupport::Notifications.unsubscribe(sub)
    end
    puts "STATUS=#{response.status} FLASH=#{flash[:notice].inspect}"
    puts "USER_FLAGS_WRITES=#{writes.size}"
    writes.each { |w| puts "  SQL: #{w[0, 220]}" }
    seller.reload
    puts "AFTER_PUT PAUSED_BY_USER=#{seller.payouts_paused_by_user?} FLAGS=#{seller.flags}"

    get :show
    seller.reload
    puts "AFTER_SHOW PAUSED_BY_USER=#{seller.payouts_paused_by_user?} FLAGS=#{seller.flags}"

    get :show
    seller.reload
    puts "AFTER_SHOW2 PAUSED_BY_USER=#{seller.payouts_paused_by_user?} FLAGS=#{seller.flags}"
  end
end
