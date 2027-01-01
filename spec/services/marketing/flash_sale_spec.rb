# frozen_string_literal: true

require "spec_helper"

RSpec.describe Marketing::FlashSale do
  let(:seller) { create(:named_seller) }
  let(:starts_at) { 2.hours.from_now.change(usec: 0) }

  before do
    create(:marketing_holdout_assignment, user: seller)
    Feature.activate_user(:flash_sale, seller)
    allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(true)
  end

  describe ".enabled_for?" do
    it "is off by default" do
      other = create(:user)
      expect(described_class.enabled_for?(other)).to eq(false)
    end

    it "is on for a treatment seller with the flag" do
      expect(described_class.enabled_for?(seller)).to eq(true)
    end

    it "is off for a holdout seller, even with the flag on for everyone" do
      holdout = create(:user)
      create(:marketing_holdout_assignment, user: holdout, marketing_holdout: true)
      Feature.activate(:flash_sale)
      expect(described_class.enabled_for?(holdout)).to eq(false)
    end
  end

  describe ".prefill" do
    it "builds a 48 hour window from the tier" do
      plan = described_class.prefill(seller, tier: "standard", starts_at:)
      expect(plan.percent_off).to eq(20)
      expect(plan.expires_at - plan.valid_at).to eq(48.hours)
      expect(Marketing::HoldoutAssignment.count).to eq(1)
      expect(OfferCode.count).to eq(0)
    end

    it "rejects an unknown tier" do
      expect { described_class.prefill(seller, tier: "huge") }.to raise_error(described_class::Error, "Unknown tier")
    end
  end

  describe ".launch!" do
    it "creates an auto-applied code and a scheduled blast" do
      expect do
        result = described_class.launch!(seller, tier: "standard", starts_at:)
        code = result[:offer_code]
        expect(code).to have_attributes(universal: true, auto_apply: true, amount_percentage: 20, max_purchase_count: 100, valid_at: starts_at, expires_at: starts_at + 48.hours)
        post = result[:installment]
        expect(post).to have_attributes(seller:, send_emails: true, ready_to_publish: true)
        expect(post.installment_rule.to_be_published_at).to eq(starts_at)
      end.to change(OfferCode, :count).by(1).and change(Installment, :count).by(1)
    end

    it "refuses when the flag is off" do
      Feature.deactivate_user(:flash_sale, seller)
      expect { described_class.launch!(seller, tier: "standard", starts_at:) }.to raise_error(described_class::Error)
      expect(OfferCode.count).to eq(0)
    end

    it "refuses a holdout seller" do
      holdout = create(:user)
      create(:marketing_holdout_assignment, user: holdout, marketing_holdout: true)
      Feature.activate_user(:flash_sale, holdout)
      expect { described_class.launch!(holdout, tier: "standard", starts_at:) }.to raise_error(described_class::Error)
      expect(OfferCode.count).to eq(0)
    end

    it "refuses a start in the past or too soon" do
      expect { described_class.launch!(seller, tier: "light", starts_at: 1.minute.from_now) }.to raise_error(described_class::Error, /5 minutes/)
      expect { described_class.launch!(seller, tier: "light", starts_at: 1.hour.ago) }.to raise_error(described_class::Error, /5 minutes/)
    end

    it "refuses a start too far out" do
      expect { described_class.launch!(seller, tier: "light", starts_at: 30.days.from_now) }.to raise_error(described_class::Error, /14 days/)
    end

    it "caps the purchase limit" do
      expect { described_class.launch!(seller, tier: "light", starts_at:, max_purchase_count: 5000) }.to raise_error(described_class::Error, /Purchase limit/)
      expect { described_class.launch!(seller, tier: "light", starts_at:, max_purchase_count: 0) }.to raise_error(described_class::Error, /Purchase limit/)
    end

    it "always takes the percent from the tier, never above the cap" do
      expect(described_class::TIERS.values.map { _1[:percent_off] }.max).to be <= described_class::MAX_PERCENT_OFF
    end

    it "leaves no code behind when scheduling the email fails" do
      allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(false)
      expect { described_class.launch!(seller, tier: "light", starts_at:) }.to raise_error(described_class::Error, /not eligible/)
      expect(OfferCode.count).to eq(0)
      expect(Installment.count).to eq(0)
    end

    it "refuses when another auto-applied code overlaps the window" do
      create(:offer_code, user: seller, universal: true, auto_apply: true, products: [], valid_at: starts_at, expires_at: starts_at + 1.day)
      expect { described_class.launch!(seller, tier: "light", starts_at:) }.to raise_error(described_class::Error, /already applied automatically/)
      expect(Installment.count).to eq(0)
    end

    it "limits the discount to the first billing cycle so a membership does not renew at the sale price" do
      membership = create(:membership_product_with_preset_tiered_pricing, user: seller)
      code = described_class.launch!(seller, tier: "standard", starts_at:)[:offer_code]

      expect(code.duration_in_billing_cycles).to eq(1)

      purchase = build(:membership_purchase, link: membership, offer_code: code)
      purchase.set_price_and_rate
      expect(purchase.purchase_offer_code_discount.duration_in_billing_cycles).to eq(1)
    end

    it "launches a sale on a store that has a profile posts section" do
      section = create(:seller_profile_posts_section, seller:, shown_posts: [2000])

      result = described_class.launch!(seller, tier: "standard", starts_at:)

      expect(result[:installment]).to be_persisted
      expect(section.reload.shown_posts).to eq([2000])
    end

    it "launches a sale on a store whose membership has an already-free tier" do
      membership = create(:membership_product_with_preset_tiered_pricing, user: seller)
      membership.tiers.last.save_recurring_prices!({ "monthly": { enabled: true, price_cents: 0 } })

      expect { described_class.launch!(seller, tier: "light", starts_at:) }.to change(OfferCode, :count).by(1)
    end
  end
end
