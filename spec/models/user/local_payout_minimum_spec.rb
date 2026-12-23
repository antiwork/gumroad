# frozen_string_literal: true

require "spec_helper"

describe "User payout minimum by country" do
  let(:user) { create(:compliant_user, payment_address: "seller@example.com") }

  def set_rate(currency, rate) = Redis::Namespace.new(:currencies, redis: $redis).set(currency.upcase, rate)

  def seller_in(country) = create(:user_compliance_info_empty, user:, first_name: "Test", last_name: "Seller", country:)

  before do
    { "INR" => 92.82, "NGN" => 1398, "MXN" => 19.96, "EUR" => 0.934, "UZS" => 12_010 }.each { |currency, rate| set_rate(currency, rate) }
  end

  context "with the flag off" do
    it "keeps the $100 minimum, dollar wording and stored threshold everywhere" do
      seller_in("India")
      user.payout_threshold_cents = "10000"

      expect(user.minimum_payout_threshold_cents).to eq(100_00)
      expect(user.minimum_payout_amount_cents).to eq(100_00)
      expect(user.effective_payout_threshold_cents).to eq("10000")
      expect(user.formatted_payout_minimum).to eq("$100")
      expect(user.local_payout_minimum).to be_nil
    end
  end

  context "with the flag on" do
    before { Feature.activate_user(:local_payout_minimums, user) }

    { "India" => [10_00, "$10 (based on ₹1,000)"], "Nigeria" => [25_00, "$25 (based on 35,000 NGN)"], "Mexico" => [50_00, "$50 (based on MX$1,000)"], "Germany" => [96_00, "$96 (based on €90)"], "Ecuador" => [50_00, "$50"], "United States" => [100_00, "$100"] }.each do |country, (cents, formatted)|
      it "uses the minimum for #{country}" do
        seller_in(country)

        expect(user.minimum_payout_amount_cents).to eq(cents)
        expect(user.formatted_payout_minimum).to eq(formatted)
      end
    end

    it "falls back to $100 without a country or with one we have no amount for" do
      expect(user.minimum_payout_amount_cents).to eq(100_00)

      seller_in("Zambia")
      expect(User.find(user.id).minimum_payout_amount_cents).to eq(100_00)
      expect(User.find(user.id).formatted_payout_minimum).to eq("$100")
    end

    it "shows the USD cap when the local amount would require more than $100" do
      seller_in("Germany")
      set_rate("EUR", 0.75)
      expect(user.formatted_payout_minimum).to eq("$100")
    end

    it "uses Stripe's minimum where it is higher" do
      seller_in("Uzbekistan")

      expect(user.minimum_payout_amount_cents).to eq(28_56)
      expect(user.formatted_payout_minimum).to eq("$28.56 (based on 343,000 UZS)")
    end

    it "uses the business country, as the rest of the payout code does" do
      create(:user_compliance_info_business, user:, business_country: "India", country: "United States")

      expect(user.minimum_payout_amount_cents).to eq(10_00)
    end

    it "uses the bank amount for an Indian seller with a bank account" do
      seller_in("India")
      create(:indian_bank_account, user:)

      expect(user.formatted_payout_minimum).to eq("$26 (based on ₹2,500)")
    end

    it "keeps a higher threshold the seller set, shown in dollars" do
      seller_in("India")
      user.payout_threshold_cents = 40_00

      expect(user.minimum_payout_amount_cents).to eq(40_00)
      expect(user.formatted_payout_minimum).to eq("$40")
    end

    it "does not treat a stored $100 as the seller's choice unless it is marked as one" do
      seller_in("India")
      user.payout_threshold_cents = 100_00
      expect(user.minimum_payout_amount_cents).to eq(10_00)

      user.payout_threshold_chosen_by_seller = true
      expect(user.minimum_payout_amount_cents).to eq(100_00)
    end

    it "keeps the $1 floor for a rejected Stripe account" do
      seller_in("India")
      create(:merchant_account, user:, stripe_disabled_reason: "rejected.listed")

      expect(user.minimum_payout_amount_cents).to eq(1_00)
      expect(user.formatted_payout_minimum).to eq("$1")
    end
  end

  describe "the payout run" do
    before { seller_in("India") }

    it "picks a seller up at the new minimum and not below it" do
      balance = create(:balance, user:, amount_cents: 10_00, date: 3.weeks.ago.to_date)
      expect(user.next_payout_date).to be_nil
      expect(Payouts.is_user_payable(user, Date.yesterday, processor_type: PayoutProcessorType::PAYPAL)).to be(false)

      Feature.activate_user(:local_payout_minimums, user)
      expect(user.next_payout_date).to be_present
      expect(Payouts.is_user_payable(user, Date.yesterday, processor_type: PayoutProcessorType::PAYPAL)).to be(true)

      balance.update!(amount_cents: 9_99)
      expect(user.next_payout_date).to be_nil
      expect(Payouts.is_user_payable(user, Date.yesterday, processor_type: PayoutProcessorType::PAYPAL)).to be(false)
    end

    it "names the local minimum in the skipped-payout note, in the shape the note scans recognise" do
      Feature.activate_user(:local_payout_minimums, user)
      create(:balance, user:, amount_cents: 5_00, date: 3.weeks.ago.to_date)

      Payouts.is_user_payable(user, Date.yesterday, add_comment: true)

      content = user.latest_seller_visible_payout_note.content
      expect(content).to include("your balance of $5 was below the $10 (based on ₹1,000) minimum. You'll be paid out automatically once you reach it.")
      expect(content).to match(PayoutsHelper::BELOW_MINIMUM_PAYOUT_NOTE_REGEX)
      expect(Comment.where("content LIKE ?", Payouts::BELOW_MINIMUM_NOTE_LIKE).count).to eq(1)
    end
  end
end
