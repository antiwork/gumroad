# frozen_string_literal: true

require "spec_helper"

describe PayoutsHelper do
  def verify_balance(user, expected_balance)
    expect(user.unpaid_balance_cents).to eq expected_balance
  end

  describe "formatted_payout_date" do
    before do
      @user = create(:singaporean_user_with_compliance_info, payment_address: "balance@gumroad.com")
      WebMock.stub_request(:post, PAYPAL_ENDPOINT)
             .to_return(body: "TIMESTAMP=2012%2d10%2d26T20%3a29%3a14Z&CORRELATIONID=c51c5e0cecbce&ACK=Success&VERSION=90%2e0&BUILD=4072860")
    end

    it "returns the proper date for the current payout period given balance of 0" do
      payout_period_data = helper.payout_period_data(@user)
      expect(payout_period_data[:is_user_payable]).to be(false)
    end

    it "show proper date" do
      travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do
        expect(formatted_payout_date(Date.current)).to eq("March 1st, 2015")
      end
    end

    it "returns the proper date for the current payout period given sales that span 2 payout periods" do
      @user = create(:singaporean_user_with_compliance_info, payment_address: "balance@gumroad.com")
      link = create(:product, user: @user, price_cents: 20_00)

      (0..13).each do |days_count|
        travel_to(Date.parse("2013-08-14") - days_count.days) do
          create(:purchase_with_balance, link:)
        end
      end

      travel_to(Date.parse("2013-08-14")) do
        payout_period_data = helper.payout_period_data(@user)
        expect(payout_period_data[:is_user_payable]).to be(true)
        expect(payout_period_data[:displayable_payout_period_range])
          .to eq "Activity up to #{formatted_payout_date(Date.parse("2013-08-09"))}"
        expect(payout_period_data[:payout_cents]).to eq 149_58
        expect(payout_period_data[:payout_date_formatted]).to eq formatted_payout_date(@user.next_payout_date)
        expect(payout_period_data[:paypal_address]).to eq @user.payment_address
        expect(payout_period_data[:arrival_date]).to be nil
      end
    end

    it "returns the proper sales amount for the current payout period given sales that span 2 payout periods" do
      @user = create(:singaporean_user_with_compliance_info, payment_address: "balance@gumroad.com")
      link = create(:product, user: @user, price_cents: 120_00)


      (0..1).each do |days_count|
        travel_to(Date.parse("2013-09-7") - days_count.days) do
          create(:purchase_with_balance, link:)
        end
      end

      travel_to(Date.parse("2013-09-7")) do
        payout_period_data = helper.payout_period_data(@user)
        expect(payout_period_data[:is_user_payable]).to be(true)
        expect(payout_period_data[:displayable_payout_period_range])
          .to eq "Activity up to #{formatted_payout_date(Date.parse("2013-09-06"))}"
        expect(payout_period_data[:payout_cents]).to eq 10_372
        expect(payout_period_data[:payout_displayed_amount]).to eq("$103.72")
        expect(payout_period_data[:sales_cents]).to eq 12_000
        expect(payout_period_data[:payout_date_formatted]).to eq formatted_payout_date(@user.next_payout_date)
        expect(payout_period_data[:paypal_address]).to eq @user.payment_address
      end
    end

    it "returns the proper data for the current payout period given sales that span 2 payout periods and one old payment" do
      @user = create(:singaporean_user_with_compliance_info, user_risk_state: "compliant", payment_address: "balance@gumroad.com")
      link = create(:product, user: @user, price_cents: 120_00)

      # 8/16 is a payout friday
      (0..13).each do |days_count|
        travel_to(Date.parse("2013-08-20") - days_count.days) do
          create(:purchase_with_balance, link:)
        end
      end
      travel_to(Date.parse("2013-08-16")) do
        Payouts.create_payments_for_balances_up_to_date_for_users(Date.parse("2013-08-09"), PayoutProcessorType::PAYPAL, [@user])
        payment = Payment.last
        payment.update!(processor_fee_cents: 10, txn_id: "test")
        payment.mark_completed!
      end

      travel_to(Date.parse("2013-08-20")) do
        payout_period_data = helper.payout_period_data(@user)
        expect(payout_period_data[:is_user_payable]).to be(true)
        expect(payout_period_data[:displayable_payout_period_range])
        expect(payout_period_data[:displayable_payout_period_range]).to eq "Activity from #{formatted_payout_date(Date.parse("2013-08-10"))} to #{formatted_payout_date(Date.parse("2013-08-16"))}"
        expect(payout_period_data[:payout_cents]).to eq 72_604
        expect(payout_period_data[:payout_date_formatted]).to eq formatted_payout_date(@user.next_payout_date)
        expect(payout_period_data[:paypal_address]).to eq @user.payment_address
      end
    end

    it "returns the proper date for the current payout period given sales that span 2 payout periods \
        given that today falls after the latest unpaid payout period" do
      @user = create(:singaporean_user_with_compliance_info, user_risk_state: "compliant", payment_address: "balance@gumroad.com")
      link = create(:product, user: @user, price_cents: 120_00)

      # 8/16 is a payout friday

      (0..20).each do |days_count|
        travel_to(Date.parse("2013-08-25") - days_count.days) do
          create(:purchase_with_balance, link:)
        end
      end
      travel_to(Date.parse("2013-08-16")) do
        Payouts.create_payments_for_balances_up_to_date_for_users(Date.parse("2013-08-09"), PayoutProcessorType::PAYPAL, [@user])
        payment = Payment.last
        payment.update!(processor_fee_cents: 10, txn_id: "test")
        payment.mark_completed!
      end

      travel_to(Date.parse("2013-08-25")) do
        payout_period_data = helper.payout_period_data(@user)
        expect(payout_period_data[:is_user_payable]).to be(true)
        expect(payout_period_data[:displayable_payout_period_range]) .to eq "Activity from #{formatted_payout_date(Date.parse("2013-08-10"))} to #{formatted_payout_date(Date.parse("2013-08-23"))}"
        expect(payout_period_data[:payout_cents]).to eq 145_208
        expect(payout_period_data[:payout_date_formatted]).to eq formatted_payout_date(@user.next_payout_date)
        expect(payout_period_data[:paypal_address]).to eq @user.payment_address
      end
    end

    it "returns the proper date for an old payment" do
      @user = create(:singaporean_user_with_compliance_info, payment_address: "balance@gumroad.com")
      link = create(:product, user: @user, price_cents: 120_00)

      # 8/16 is a payout friday
      (0..20).each do |days_count|
        travel_to(Date.parse("2013-08-25") - days_count.days) do
          create(:purchase_with_balance, link:)
        end
      end

      travel_to(Date.parse("2013-08-16")) do
        Payouts.create_payments_for_balances_up_to_date_for_users(Date.parse("2013-08-09"), PayoutProcessorType::PAYPAL, [@user])
        payment = Payment.last
        payment.update!(processor_fee_cents: 10, txn_id: "test")
        payment.mark_completed!
      end


      travel_to(Date.parse("2013-08-25")) do
        payment = Payment.last
        payout_period_data = helper.payout_period_data(@user, payment)
        expect(payout_period_data[:displayable_payout_period_range]).to eq "Activity up to #{formatted_payout_date(Date.parse("2013-08-09"))}"
        expect(payout_period_data[:payout_currency]).to eq Currency::USD
        expect(payout_period_data[:payout_cents]).to eq 50_822
        expect(payout_period_data[:payout_displayed_amount]).to eq "$508.22"
        expect(payout_period_data[:payout_date_formatted]).to eq formatted_payout_date(payment.created_at)
        expect(payout_period_data[:paypal_address]).to eq @user.payment_address
      end
    end

    describe "displayable_payout_period_range" do
      let(:seller) { create(:compliant_user, unpaid_balance_cents: 100_01) }
      let!(:merchant_account) { create(:merchant_account_stripe_connect, user: seller) }
      let(:stripe_connect_account_id) { merchant_account.charge_processor_merchant_id }

      before do
        create(:ach_account, user: seller, stripe_bank_account_id: stripe_connect_account_id)
        create(:user_compliance_info, user: seller)
      end

      it "renders the correct displayable_payout_period_range when 2 payouts have the same date" do
        travel_to(Date.parse("2024-11-22")) do
          instant_payout = create(:payment,
                                  user: seller,
                                  processor: PayoutProcessorType::STRIPE,
                                  state: "processing",
                                  stripe_connect_account_id:,
                                  json_data: {
                                    payout_type: Payouts::PAYOUT_TYPE_INSTANT,
                                    gumroad_fee_cents: 125
                                  })
          standard_payout = create(:payment,
                                   user: seller,
                                   processor: PayoutProcessorType::STRIPE,
                                   state: "processing",
                                   stripe_connect_account_id:)

          instant_payout_period_data = helper.payout_period_data(seller, instant_payout)
          expect(instant_payout_period_data[:displayable_payout_period_range]).to eq("Activity up to November 21st, 2024")
          expect(instant_payout_period_data[:fees_cents]).to eq(125)

          standard_payout_period_data = helper.payout_period_data(seller, standard_payout)
          expect(standard_payout_period_data[:displayable_payout_period_range]).to eq("Activity on November 21st, 2024")
        end
      end
    end
  end

  describe "refund for affiliate credits" do
    it "makes sure that balances are correct for seller and affiliate user when an affiliate credit \
        is paid out in one pay period and then refunded in the next", :vcr do
      @seller = create(:singaporean_user_with_compliance_info, payment_address: "sahil@gumroad.com")
      link = create(:product, user: @seller, price_cents: 100_000)
      @affiliate_user = create(:singaporean_user_with_compliance_info, payment_address: "balance@gumroad.com")
      @direct_affiliate = create(:direct_affiliate, affiliate_user: @affiliate_user, seller: @seller, affiliate_basis_points: 1500, products: [link])

      travel_to(1.week.ago) do
        @purchase = create(:purchase_in_progress, link:, affiliate: @direct_affiliate)
        @purchase.process!
        @purchase.update_balance_and_mark_successful!
      end

      Payouts.create_payments_for_balances_up_to_date_for_users(Date.current.yesterday, PayoutProcessorType::PAYPAL, User.holding_balance)

      @purchase_refund_flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, @purchase.total_transaction_cents)
      @purchase.refund_purchase!(@purchase_refund_flow_of_funds, @seller.id)
      @affiliate_user.reload
      @seller.reload
      verify_balance(@affiliate_user, @affiliate_user.affiliate_credits.last.affiliate_credit_refund_balance.amount_cents)
      expect(@affiliate_user.balances.count).to eq 2
      expect(@affiliate_user.balances.first.amount_cents).to eq @purchase.affiliate_credit_cents
      expect(@affiliate_user.balances.first.state).to eq "processing"
      expect(@affiliate_user.balances.last.amount_cents).to eq(-@purchase.affiliate_credit_cents)
      expect(@affiliate_user.balances.last.state).to eq "unpaid"
      fully_refunded_sale = @seller.sales.successful.where("purchases.price_cents > 0 AND purchases.stripe_refunded = 1").last
      verify_balance(@seller, fully_refunded_sale.purchase_refund_balance.amount_cents)
      expect(@seller.balances.count).to eq 2
      expect(@seller.balances.first.amount_cents).to eq Purchase.sum("price_cents - fee_cents - affiliate_credit_cents")
      expect(@seller.balances.first.state).to eq "processing"
      retained_fee_cents = (@purchase.price_cents * Purchase::PROCESSOR_FEE_PER_THOUSAND / 1000.0).round + Purchase::PROCESSOR_FIXED_FEE_CENTS
      expect(@seller.balances.last.amount_cents).to eq(-@purchase.price_cents + @purchase.affiliate_credit_cents + @purchase.fee_cents - retained_fee_cents)
      expect(@seller.balances.last.state).to eq "unpaid"
    end
  end

  describe "current_payout_end_date" do
    it "covers the payout cycle's period rather than a week before the seller's own payout day" do
      # A US bank account is paid on the Thursday of the payout week, one day before the
      # cycle's Friday, but the payout still covers everything up to the cycle's period end.
      # Subtracting a fixed week from the seller's Thursday instead would cut a day off the
      # period and leave that day's balance out of the amount shown.
      travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do # Sunday
        user = create(:user)
        create(:ach_account, user:)
        create(:balance, user:, amount_cents: 100_00, date: Date.new(2015, 3, 6))

        expect(user.next_payout_date).to eq Date.new(2015, 3, 12) # Thursday
        expect(self.current_payout_end_date(user)).to eq Date.new(2015, 3, 6)
        expect(self.payout_period_data(user)[:payout_cents]).to eq(10_000)
      end
    end
  end

  describe "payout period data" do
    it "shows minimum payout volume for user without enough balance" do
      user = create(:user)
      expect(self.payout_period_data(user)[:is_user_payable]).to eq(false)
      expect(self.payout_period_data(user)[:minimum_payout_amount_cents]).to eq(10000)
    end

    it "flags the current period so its destination line reads in the future tense" do
      user = create(:user)
      create(:balance, user:, amount_cents: 100_00, date: Date.current)

      expect(self.payout_period_data(user)[:is_current_period]).to eq(true)
    end

    it "keeps the current period flagged while payouts are paused" do
      user = create(:user)
      create(:balance, user:, amount_cents: 100_00, date: Date.current)
      user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)

      data = self.payout_period_data(user)
      expect(data[:status]).to eq("paused")
      expect(data[:is_current_period]).to eq(true)
    end

    it "does not flag a period that already has a payment" do
      user = create(:user)
      payment = create(:payment, user:, amount_cents: 10_00)

      expect(self.payout_period_data(user, payment)[:is_current_period]).to eq(false)
    end

    describe "settlement window" do
      let(:user) { create(:user) }
      let(:cutoff) { Date.new(2015, 3, 6) }

      before do
        travel_to(Time.find_zone("UTC").local(2015, 3, 1))
        create(:ach_account, user:)
      end

      it "is not payable when only balances after the run's cut-off date push the total over the minimum" do
        create(:balance, user:, amount_cents: 69_74, date: cutoff)
        create(:balance, user:, amount_cents: 360_21, date: cutoff + 3.days)

        data = self.payout_period_data(user)
        expect(user.unpaid_balance_cents).to eq(429_95)
        expect(data[:is_user_payable]).to eq(false)
        expect(data[:status]).to eq("not_payable")
      end

      it "is payable when settled balances alone reach the minimum" do
        create(:balance, user:, amount_cents: 100_00, date: cutoff)
        create(:balance, user:, amount_cents: 20_00, date: cutoff + 3.days)

        data = self.payout_period_data(user)
        expect(data[:is_user_payable]).to eq(true)
        expect(data[:payout_cents]).to eq(100_00)
      end

      it "reports the settled amount so the page can explain a below-minimum settled balance" do
        create(:balance, user:, amount_cents: 69_74, date: cutoff)
        create(:balance, user:, amount_cents: 360_21, date: cutoff + 3.days)

        data = self.payout_period_data(user)
        # The page reads balance_cents for its below-minimum notice; the total clears the minimum,
        # so without the settled figure it told the seller to reach a balance they already had.
        expect(data[:balance_cents]).to eq(429_95)
        expect(data[:settled_balance_cents]).to eq(69_74)
      end

      it "leaves the settled amount out when the whole balance is already below the minimum" do
        create(:balance, user:, amount_cents: 50_00, date: cutoff)

        data = self.payout_period_data(user)
        expect(data[:balance_cents]).to eq(50_00)
        expect(data).not_to have_key(:settled_balance_cents)
      end
    end

    it "adds the formatted local minimum only with the flag on" do
      seller = create(:user)
      Redis::Namespace.new(:currencies, redis: $redis).set("INR", "92.82")
      create(:user_compliance_info_empty, user: seller, country: "India")
      expect(payout_period_data(seller)).to include(minimum_payout_amount_cents: 100_00)
      expect(payout_period_data(seller)).not_to have_key(:formatted_minimum_payout_amount)

      Feature.activate_user(:local_payout_minimums, seller)
      expect(payout_period_data(seller)).to include(minimum_payout_amount_cents: 10_00, formatted_minimum_payout_amount: "$10 (based on ₹1,000)")
    end

    describe "below-minimum payout notes" do
      let(:user) { create(:user) }

      it "stops showing the old minimum once settled funds clear the new threshold" do
        create(:ach_account, user:)
        create(:balance, user:, amount_cents: 150_00, date: 3.weeks.ago.to_date)
        user.update!(payout_threshold_cents: 200_00)
        Payouts.is_user_payable(user, Date.yesterday, add_comment: true)
        note = user.latest_seller_visible_payout_note
        expect(note.content).to include("below the $200 minimum")

        user.update!(payout_threshold_cents: 100_00)
        data = self.payout_period_data(user.reload)
        expect(data[:is_user_payable]).to be(true)
        expect(data[:payout_note]).to be_nil
        expect(data[:skipped_payout_date]).to be_nil
        expect(user.latest_seller_visible_payout_note).to eq(note)
      end

      it "retires the seller switch note even when the chargeback reserve stays in place" do
        user.update!(user_risk_state: "compliant", payouts_paused_by_user: true, payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        user.comments.create!(content: "Payouts automatically paused due to chargeback rate.",
                              comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
                              author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate])
        create(:ach_account, user:)
        create(:balance, user:, amount_cents: 150_00, date: 3.weeks.ago.to_date)
        Payouts.is_user_payable(user, Date.yesterday, add_comment: true)
        note = user.latest_seller_visible_payout_note
        expect(note.content).to include("Pause payouts")
        data = self.payout_period_data(user)
        expect(data).to include(payout_note: note.content, pause_checked_on: Time.current.to_fs(:formatted_date_full_month))
        expect(data[:skipped_payout_date]).to be_nil

        user.update!(payouts_paused_by_user: false, payout_threshold_cents: 200_00)
        data = self.payout_period_data(user.reload)
        expect(data[:status]).to eq("not_payable")
        expect(data[:payout_note]).to be_nil
        expect(user).to be_payouts_paused_internally
        expect(user.latest_seller_visible_payout_note).to eq(note)
      end

      it "hides the reserve note when the reserve ends before the seller resumes payouts" do
        user.update!(user_risk_state: "compliant", payouts_paused_by_user: true, payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        user.comments.create!(content: "Payouts automatically paused due to chargeback rate.",
                              comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
                              author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate])
        create(:balance, user:, amount_cents: 150_00, date: 3.weeks.ago.to_date)
        Payouts.is_user_payable(user, Date.yesterday, add_comment: true)
        expect(self.payout_period_data(user)[:payout_note]).to include("chargeback reserve")

        user.update!(payouts_paused_internally: false, payouts_paused_by: nil)
        expect(self.payout_period_data(user.reload)[:payout_note]).to be_nil
        expect(user).to be_payouts_paused_by_user
      end

      it "hides the processor note when an admin replaces the hold" do
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
        user.add_payout_note(content: "Payout on June 19, 2026 was skipped because payouts on the account were paused by the payout processor.")
        expect(self.payout_period_data(user)[:payout_note]).to end_with("paused by the payout processor.")

        user.update!(payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_ADMIN)
        expect(self.payout_period_data(user.reload)[:payout_note]).to be_nil
      end

      it "hides legacy minimum notes and resolved pause notes but keeps other explanations" do
        create(:ach_account, user:)
        create(:balance, user:, amount_cents: 150_00, date: 3.weeks.ago.to_date)
        user.add_payout_note(content: "Payout on June 12, 2026 was skipped because the account balance $59.72 USD was less than the minimum payout amount of $100 USD.")
        expect(self.payout_period_data(user)[:payout_note]).to be_nil

        user.add_payout_note(content: "Payout on June 19, 2026 was skipped because payouts on the account were paused by the system.")
        expect(self.payout_period_data(user)[:payout_note]).to be_nil

        user.add_payout_note(content: "Check the payout method in Settings.")
        expect(self.payout_period_data(user)[:payout_note]).to eq("Check the payout method in Settings.")
      end

      it "uses the live settled amount when the minimum changed but the seller is still short" do
        travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do
          create(:ach_account, user:)
          create(:balance, user:, amount_cents: 50_00, date: Date.new(2015, 3, 6))
          create(:balance, user:, amount_cents: 182_68, date: Date.new(2015, 3, 9))
          user.add_payout_note(content: "Your payout on March 12, 2015 was skipped because your balance of $50 was below the $200 minimum. You'll be paid out automatically once your balance reaches $200.")

          data = self.payout_period_data(user)
          expect(data[:settled_balance_cents]).to eq(50_00)
          expect(data[:minimum_payout_amount_cents]).to eq(100_00)
          expect(data[:payout_note]).to be_nil
          expect(data[:skipped_payout_date]).to be_nil
        end
      end

      it "does not keep a resolved internal pause note just because the seller has since paused" do
        user.update!(payouts_paused_by_user: true)
        user.add_payout_note(content: "Payout on June 19, 2026 was skipped because payouts on the account were paused by the system.")
        expect(self.payout_period_data(user)[:payout_note]).to be_nil
        user.add_payout_note(content: "Payout on June 26, 2026 was skipped because payouts on the account were paused by the user.")
        expect(self.payout_period_data(user)[:payout_note]).to end_with("paused by the user.")
      end

      it "keeps the stored note when the total clears the minimum but the settled amount does not" do
        # The note explains the skip in the settled figure, and the below-minimum notice that
        # normally absorbs it never fires for a seller whose total is above the minimum.
        travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do
          create(:ach_account, user:)
          create(:balance, user:, amount_cents: 50_00, date: Date.new(2015, 3, 6))
          create(:balance, user:, amount_cents: 182_68, date: Date.new(2015, 3, 9))
          user.add_payout_note(content: "Your payout on March 12, 2015 was skipped because your balance of $50 was below the $100 minimum. You'll be paid out automatically once your balance reaches $100.")

          data = self.payout_period_data(user)
          expect(data[:settled_balance_cents]).to eq(50_00)
          expect(data[:payout_note]).to include("balance of $50 was below the $100 minimum")
          expect(data[:skipped_payout_date]).to be_nil
        end
      end

      it "folds the current below-minimum note into skipped_payout_date instead of payout_note" do
        user.add_payout_note(content: "Your payout on June 12, 2026 was skipped because your balance of $59.72 was below the $100 minimum. You'll be paid out automatically once your balance reaches $100.")

        data = self.payout_period_data(user)
        expect(data[:status]).to eq("not_payable")
        expect(data[:payout_note]).to be_nil
        expect(data[:skipped_payout_date]).to eq("June 12, 2026")
      end

      it "folds the legacy below-minimum note into skipped_payout_date instead of payout_note" do
        user.add_payout_note(content: "Payout on June 12, 2026 was skipped because the account balance $59.72 USD was less than the minimum payout amount of $100 USD.")

        data = self.payout_period_data(user)
        expect(data[:payout_note]).to be_nil
        expect(data[:skipped_payout_date]).to eq("June 12, 2026")
      end

      it "hides a stale under-review note when the user is not reviewed, without claiming a balance skip" do
        user.add_payout_note(content: "Payout on June 12, 2026 was skipped because the account was under review.")

        data = self.payout_period_data(user)
        expect(data[:payout_note]).to be_nil
        # The stale note doesn't record the balance at the time of the skip, so
        # we don't attribute the old skip to the current below-minimum balance.
        expect(data[:skipped_payout_date]).to be_nil
      end

      it "keeps the under-review note verbatim when the account is under an actual review" do
        user.update!(user_risk_state: "flagged_for_fraud")
        user.add_payout_note(content: "Payout on June 12, 2026 was skipped because the account was under review.")

        data = self.payout_period_data(user)
        expect(data[:payout_note]).to eq("Payout on June 12, 2026 was skipped because the account was under review.")
        expect(data[:skipped_payout_date]).to be_nil
      end

      it "keeps other payout notes verbatim" do
        user.add_payout_note(content: "Payout on June 12, 2026 was skipped because a bank account wasn't added at the time.")

        data = self.payout_period_data(user)
        expect(data[:payout_note]).to eq("Payout on June 12, 2026 was skipped because a bank account wasn't added at the time.")
        expect(data[:skipped_payout_date]).to be_nil
      end
    end

    describe "internal payout notes" do
      let(:user) { create(:user) }
      let(:seller_facing_note) { "Payout on June 12, 2026 was skipped because a bank account wasn't added at the time." }

      it "does not show a note that was recorded as internal" do
        user.add_payout_note(content: "Something only support should read.", seller_visible: false)

        expect(self.payout_period_data(user)[:payout_note]).to be_nil
      end

      it "does not show the notes the automated payout-setup retry writes" do
        [
          RetryStripeRejectedPayoutSetupForSellerJob::RESOLVED_NOTE,
          RetryStripeRejectedPayoutSetupForSellerJob::GAVE_UP_NOTE,
          RetryStripeRejectedPayoutSetupForSellerJob::SWITCHED_OFF_STRIPE_NOTE,
          RetryStripeRejectedPayoutSetupForSellerJob::CONNECTED_STRIPE_NOTE,
          RetryStripeRejectedPayoutSetupForSellerJob::ACCOUNT_BLOCKED_NOTE,
          RetryStripeRejectedPayoutSetupForSellerJob::BANK_FORMAT_REJECTION_NOTE,
        ].each do |content|
          note = user.add_payout_note(content:, seller_visible: false)

          expect(self.payout_period_data(user)[:payout_note]).to be_nil, "expected #{content.inspect} not to be shown"

          note.mark_deleted!
        end
      end

      it "does not show legacy internal notes that predate the seller_visible flag" do
        # Notes written before the flag existed have no value stored, so visibility falls back to
        # recognising the internal note shapes we used to write.
        note = user.add_payout_note(content: RetryStripeRejectedPayoutSetupForSellerJob::BANK_FORMAT_REJECTION_NOTE)
        note.update!(json_data: {})

        expect(note.reload.json_data[PayoutNoteVisibility::SELLER_VISIBLE_FLAG]).to be_nil
        expect(self.payout_period_data(user)[:payout_note]).to be_nil
      end

      it "shows the newest seller-facing note even when internal notes were written after it" do
        user.add_payout_note(content: seller_facing_note)
        user.add_payout_note(content: RetryStripeRejectedPayoutSetupForSellerJob::ACCOUNT_BLOCKED_NOTE, seller_visible: false)

        expect(self.payout_period_data(user)[:payout_note]).to eq(seller_facing_note)
      end

      it "stops looking once the seller-facing note is buried under too many internal notes" do
        user.add_payout_note(content: seller_facing_note)
        (PayoutsHelper::MAX_PAYOUT_NOTES_SCANNED_FOR_BANNER + 1).times do
          user.add_payout_note(content: "Stripe bank sync failed: routing_number_invalid — nope", seller_visible: false)
        end

        expect(self.payout_period_data(user)[:payout_note]).to be_nil
      end
    end

    it "shows payout data without payout given and no previous payouts" do
      travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do
        user = create(:user)
        create(:ach_account, user:)
        create(:balance, user:, amount_cents: 100_00, date: Date.current)
        create(:bank, routing_number: "110000000", name: "Bank of America")
        expect(self.payout_period_data(user)[:is_user_payable]).to eq(true)
        expect(self.payout_period_data(user)[:displayable_payout_period_range]).to eq("Activity up to now")
        # A US bank account is paid by the Thursday payout run, so the seller's date is the
        # Thursday of the payout week rather than its Friday.
        expect(self.payout_period_data(user)[:payout_date_formatted]).to eq("March 12th, 2015")
        expect(self.payout_period_data(user)[:payout_cents]).to eq(10000)
        expect(self.payout_period_data(user)[:bank_number]).to eq("110000000")
        expect(self.payout_period_data(user)[:account_number]).to eq("******1234")
        expect(self.payout_period_data(user)[:bank_account_type]).to eq("ACH")
        expect(self.payout_period_data(user)[:bank_name]).to eq("Bank of America")
      end
    end

    describe "payout method for the upcoming payout" do
      let(:user) { create(:user, payment_address: "") }

      before { create(:balance, user:, amount_cents: 200_00, date: 1.month.ago) }

      it "is none only when the seller has no payout method" do
        expect(payout_period_data(user)[:payout_method_type]).to eq("none")
      end

      it "is none for a saved account that belongs to the bank itself, which no payout goes to" do
        bank_account = create(:azerbaijan_bank_account, user:)
        bank_account.update_column(:account_number, "AZ03NABZ01350100000000002944")
        payment = create(:payment_completed, user:, bank_account:)

        expect(payout_period_data(user)).to include(payout_method_type: "none", payout_currency: Currency::USD)
        expect(payout_period_data(user, payment)).to include(payout_method_type: "bank", account_number: bank_account.account_number_visual)
      end

      it "is not none for a connected PayPal account whose details PayPal does not return" do
        create(:merchant_account_paypal, user:)
        allow_any_instance_of(MerchantAccount).to receive(:paypal_account_details).and_return(nil)

        expect(payout_period_data(user)[:payout_method_type]).to eq("legacy-na")
      end

      it "is not none for a connected Stripe account that payouts do not use" do
        create(:merchant_account_stripe_connect, user:)

        expect(payout_period_data(user)[:payout_method_type]).to eq("legacy-na")
      end
    end

    describe "payout currency for the upcoming payout" do
      # Regression coverage: the upcoming payout's currency must come from the
      # payout destination, not from the seller's selling currency. A seller
      # who sells in USD but is paid to a European bank still gets converted
      # to EUR, so the "Will be converted to EUR" notice must stay visible.
      it "uses the bank account's local currency even when the seller sells in USD" do
        user = create(:user, currency_type: Currency::USD)
        create(:european_bank_account, user:)
        create(:balance, user:, amount_cents: 100_00, date: Date.current)

        expect(self.payout_period_data(user)[:payout_currency]).to eq(Currency::EUR)
      end

      it "stays USD for a US bank account regardless of the selling currency" do
        user = create(:user, currency_type: Currency::GBP)
        create(:ach_account, user:)
        create(:balance, user:, amount_cents: 100_00, date: Date.current)
        create(:bank, routing_number: "110000000", name: "Bank of America")

        expect(self.payout_period_data(user)[:payout_currency]).to eq(Currency::USD)
      end

      it "uses USD for PayPal payouts, which are always sent in USD" do
        user = create(:user, currency_type: Currency::EUR, payment_address: "seller-paypal@example.com")
        create(:balance, user:, amount_cents: 100_00, date: Date.current)

        expect(self.payout_period_data(user)[:payout_currency]).to eq(Currency::USD)
      end

      it "uses the connected Stripe account's default currency for Stripe Connect payouts" do
        user = create(:user, currency_type: Currency::USD, check_merchant_account_is_linked: true)
        create(:merchant_account_stripe_connect, user:, currency: Currency::CAD)
        create(:balance, user:, amount_cents: 100_00, date: Date.current)

        expect(self.payout_period_data(user)[:payout_currency]).to eq(Currency::CAD)
      end

      it "falls back to USD when the connected Stripe account has no currency recorded" do
        user = create(:user, currency_type: Currency::USD, check_merchant_account_is_linked: true)
        merchant_account = create(:merchant_account_stripe_connect, user:)
        merchant_account.update_column(:currency, nil)
        create(:balance, user:, amount_cents: 100_00, date: Date.current)

        expect(self.payout_period_data(user)[:payout_currency]).to eq(Currency::USD)
      end
    end

    it "shows payout data without payout given and previous payouts" do
      travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do
        user = create(:user)
        create(:ach_account, user:)
        payment = create(:payment, user:, amount_cents: 10_00)
        balance = create(:balance, user:, amount_cents: 10_00, date: Date.current - 30.days, state: "paid")
        payment.balances << balance
        create(:balance, user:, amount_cents: 100_00, date: Date.current)
        create(:bank, routing_number: "110000000", name: "Bank of America")
        expect(self.payout_period_data(user)[:is_user_payable]).to eq(true)
        expect(self.payout_period_data(user)[:displayable_payout_period_range]).to eq("Activity since March 1st, 2015")
        # A US bank account is paid by the Thursday payout run, so the seller's date is the
        # Thursday of the payout week rather than its Friday.
        expect(self.payout_period_data(user)[:payout_date_formatted]).to eq("March 12th, 2015")
        expect(self.payout_period_data(user)[:payout_cents]).to eq(10000)
        expect(self.payout_period_data(user)[:bank_number]).to eq("110000000")
        expect(self.payout_period_data(user)[:account_number]).to eq("******1234")
        expect(self.payout_period_data(user)[:bank_name]).to eq("Bank of America")
      end
    end

    it "shows user's payout data with payout given and previous payouts" do
      travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do
        user = create(:user)
        payment = create(:payment, user:, amount_cents: 10_00, arrival_date: 1.week.ago.to_i)
        balance = create(:balance, user:, amount_cents: 10_00, date: 30.days.ago, state: "paid")
        payment.balances << balance
        bank_account = create(:ach_account)
        bank_account.payments << payment
        create(:balance, user:, amount_cents: 10_00, date: Date.current)
        create(:bank, routing_number: "110000000", name: "Bank of America")
        expect(self.payout_period_data(user, payment)[:is_user_payable]).to eq(nil)
        expect(self.payout_period_data(user, payment)[:displayable_payout_period_range]).to eq("Activity up to February 28th, 2015")
        expect(self.payout_period_data(user, payment)[:payout_date_formatted]).to eq("March 1st, 2015")
        expect(self.payout_period_data(user, payment)[:payout_currency]).to eq(Currency::USD)
        expect(self.payout_period_data(user, payment)[:payout_cents]).to eq(1000)
        expect(self.payout_period_data(user, payment)[:payout_displayed_amount]).to eq("$10.00")
        expect(self.payout_period_data(user, payment)[:bank_number]).to eq("110000000")
        expect(self.payout_period_data(user, payment)[:account_number]).to eq("******1234")
        expect(self.payout_period_data(user, payment)[:bank_account_type]).to eq("ACH")
        expect(self.payout_period_data(user, payment)[:bank_name]).to eq("Bank of America")
        expect(self.payout_period_data(user, payment)[:arrival_date]).to eq(1.week.ago.strftime("%B #{1.week.ago.day.ordinalize}, %Y"))
      end
    end

    it "shows user's affiliate credits and fees separately", :vcr do
      user, seller, affiliate_user = 3.times.map { create(:singaporean_user_with_compliance_info) }

      product = create(:product, user:, price_cents: 20_000)
      affiliate_product = create(:product, user: seller, price_cents: 50_000)

      affiliate_owed = create(:direct_affiliate, affiliate_user:, seller: user, affiliate_basis_points: 1500)
      affiliate_owed.products << product
      affiliate = create(:direct_affiliate, affiliate_user: user, seller:, affiliate_basis_points: 1000, products: [affiliate_product])

      product_purchase = create(:purchase_in_progress, link: product, affiliate: affiliate_owed)
      affiliate_purchase = create(:purchase_in_progress, link: affiliate_product, affiliate:)
      [product_purchase, affiliate_purchase].each do |purchase|
        purchase.process!
        purchase.update_balance_and_mark_successful!
      end

      travel_to(1.week.from_now) do
        Payouts.create_payments_for_balances_up_to_date_for_users(Date.current - 1, PayoutProcessorType::PAYPAL, User.holding_balance)

        period_data = self.payout_period_data(user, user.payments.last)
        expect(period_data[:affiliate_credits_cents]).to eq(43_47)
        expect(period_data[:affiliate_fees_cents]).to eq(26_01)
      end
    end

    it "includes the payout fee for instant payout under the fees head" do
      travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do
        user = create(:user)
        payment = create(:payment,
                         user:,
                         amount_cents: 10_00,
                         arrival_date: 1.week.ago.to_i,
                         payout_type: Payouts::PAYOUT_TYPE_INSTANT,
                         gumroad_fee_cents: 30)
        balance = create(:balance, user:, amount_cents: 10_00, date: 30.days.ago, state: "paid")
        purchase = create(:purchase, link: create(:product, user:), purchase_success_balance_id: balance.id)
        payment.balances << balance
        bank_account = create(:ach_account)
        bank_account.payments << payment
        create(:bank, routing_number: "110000000", name: "Bank of America")

        payout_data = self.payout_period_data(user, payment)
        expect(payout_data[:is_user_payable]).to eq(nil)
        expect(payout_data[:displayable_payout_period_range]).to eq("Activity up to February 28th, 2015")
        expect(payout_data[:payout_date_formatted]).to eq("March 1st, 2015")
        expect(payout_data[:payout_currency]).to eq(Currency::USD)
        expect(payout_data[:payout_cents]).to eq(1000)
        expect(payout_data[:payout_displayed_amount]).to eq("$10.00")
        expect(payout_data[:bank_number]).to eq("110000000")
        expect(payout_data[:account_number]).to eq("******1234")
        expect(payout_data[:bank_account_type]).to eq("ACH")
        expect(payout_data[:bank_name]).to eq("Bank of America")
        expect(payout_data[:arrival_date]).to eq(1.week.ago.strftime("%B #{1.week.ago.day.ordinalize}, %Y"))
        expect(purchase.fee_cents).to eq(93)
        expect(payment.gumroad_fee_cents).to eq(30)
        expect(payout_data[:fees_cents]).to eq(123) # 93 cents fee on purchase + 30 cents on instant payout
        expect(payout_data[:direct_fees_cents]).to eq(123) # 93 cents fee on purchase + 30 cents on instant payout
        expect(payout_data[:discover_fees_cents]).to eq(0)
      end
    end

    it "shows the payout fee for instant payout under the direct fees head even if there is no other fee" do
      travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do
        user = create(:user)
        payment = create(:payment,
                         user:,
                         amount_cents: 10_00,
                         arrival_date: 1.week.ago.to_i,
                         payout_type: Payouts::PAYOUT_TYPE_INSTANT,
                         gumroad_fee_cents: 30)
        balance = create(:balance, user:, amount_cents: 10_00, date: 30.days.ago, state: "paid")
        payment.balances << balance
        bank_account = create(:ach_account)
        bank_account.payments << payment
        create(:bank, routing_number: "110000000", name: "Bank of America")

        payout_data = self.payout_period_data(user, payment)
        expect(payout_data[:is_user_payable]).to eq(nil)
        expect(payout_data[:displayable_payout_period_range]).to eq("Activity up to February 28th, 2015")
        expect(payout_data[:payout_date_formatted]).to eq("March 1st, 2015")
        expect(payout_data[:payout_currency]).to eq(Currency::USD)
        expect(payout_data[:payout_cents]).to eq(1000)
        expect(payout_data[:payout_displayed_amount]).to eq("$10.00")
        expect(payout_data[:bank_number]).to eq("110000000")
        expect(payout_data[:account_number]).to eq("******1234")
        expect(payout_data[:bank_account_type]).to eq("ACH")
        expect(payout_data[:bank_name]).to eq("Bank of America")
        expect(payout_data[:arrival_date]).to eq(1.week.ago.strftime("%B #{1.week.ago.day.ordinalize}, %Y"))
        expect(payment.gumroad_fee_cents).to eq(30)
        expect(payout_data[:fees_cents]).to eq(30) # 30 cents on instant payout
        expect(payout_data[:direct_fees_cents]).to eq(30) # 30 cents on instant payout
        expect(payout_data[:discover_fees_cents]).to eq(0)
      end
    end

    it "includes the held reserve amount and percent on the current period when the chargeback-rate reserve is active" do
      travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do
        user = create(:user_with_compliance_info, user_risk_state: "compliant")
        create(:ach_account, user:)
        create(:merchant_account, user:)
        # Four $100 rows so a whole-row prefix fits under the $300 (75%) cap.
        4.times { |i| create(:balance, user:, amount_cents: 100_00, date: Date.new(2015, 2, 24) + i.days) }

        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        user.comments.create!(
          content: "Payouts automatically paused due to chargeback rate.",
          comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
          author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]
        )

        data = self.payout_period_data(user)
        expect(data[:payout_reserve_percent]).to eq(User::CHARGEBACK_RATE_PAYOUT_RESERVE_PERCENT)
        expect(data[:payout_reserve_cents]).to eq(100_00)
        expect(data[:payout_waiting_cents]).to eq(0)
        expect(data[:payout_cents]).to eq(300_00)
      end
    end

    it "puts the whole-row leftovers on the waiting line instead of inflating the 25% reserve" do
      travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do
        user = create(:user_with_compliance_info, user_risk_state: "compliant")
        create(:ach_account, user:)
        create(:merchant_account, user:)
        # Three $100 rows: 25% of $300 is $75 (cap $225), so only two rows pay => $25 waits.
        3.times { |i| create(:balance, user:, amount_cents: 100_00, date: Date.new(2015, 2, 24) + i.days) }

        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        user.comments.create!(
          content: "Payouts automatically paused due to chargeback rate.",
          comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
          author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]
        )

        data = self.payout_period_data(user)
        expect(data[:payout_cents]).to eq(200_00)
        expect(data[:payout_reserve_cents]).to eq(75_00)
        expect(data[:payout_waiting_cents]).to eq(25_00)
        expect(data[:payout_reserve_percent]).to eq(25)
      end
    end

    it "keeps the reserve at 25% on a cycle that pays nothing because the fitting rows are below the minimum" do
      travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do
        user = create(:user_with_compliance_info, user_risk_state: "compliant")
        create(:ach_account, user:)
        create(:merchant_account, user:)
        # $60 + $70 = $130 is payable, but 25% of it is $32.50 (cap $97.50), so only the $60 row
        # fits and the whole-row prefix misses the $100 minimum.
        create(:balance, user:, amount_cents: 60_00, date: Date.new(2015, 2, 24))
        create(:balance, user:, amount_cents: 70_00, date: Date.new(2015, 2, 25))

        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        user.comments.create!(
          content: "Payouts automatically paused due to chargeback rate.",
          comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
          author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]
        )

        data = self.payout_period_data(user)
        expect(data[:payout_cents]).to eq(0)
        expect(data[:payout_reserve_cents]).to eq(32_50)
        expect(data[:payout_waiting_cents]).to eq(97_50)
      end
    end

    it "keeps the waiting line whole when the oldest row does not fit under the reserve at all" do
      travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do
        user = create(:user_with_compliance_info, user_risk_state: "compliant")
        create(:ach_account, user:)
        create(:merchant_account, user:)
        # $60 + $200 = $260: 25% is $65 (cap $195), so only the $60 row fits and the prefix misses
        # the $100 minimum. The waiting line carries $195, well above the minimum — the page must
        # not describe the waiting amount as the thing below the minimum.
        create(:balance, user:, amount_cents: 60_00, date: Date.new(2015, 2, 24))
        create(:balance, user:, amount_cents: 200_00, date: Date.new(2015, 2, 25))

        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        user.comments.create!(
          content: "Payouts automatically paused due to chargeback rate.",
          comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
          author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]
        )

        data = self.payout_period_data(user)
        expect(data[:payout_cents]).to eq(0)
        expect(data[:payout_reserve_cents]).to eq(65_00)
        expect(data[:payout_waiting_cents]).to eq(195_00)
      end
    end

    it "omits the reserve breakdown fields when the chargeback-rate reserve is not active" do
      travel_to(Time.find_zone("UTC").local(2015, 3, 1)) do
        user = create(:user)
        create(:ach_account, user:)
        create(:balance, user:, amount_cents: 100_00, date: Date.new(2015, 3, 6))

        data = self.payout_period_data(user)
        expect(data[:payout_reserve_cents]).to be_nil
        expect(data[:payout_reserve_percent]).to be_nil
        expect(data[:payout_waiting_cents]).to be_nil
        expect(data[:payout_cents]).to eq(100_00)
      end
    end
  end
end
