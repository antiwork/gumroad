# frozen_string_literal: true

require "spec_helper"

describe Onetime::EmailPastHighVolumeSellers do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller, price_cents: 500_000) }
  let(:cc) { ["founder@example.com"] }

  before { $redis.del(described_class::EMAILED_KEY) }

  # Products cap at $5,000, so a $20,000 month is several sales.
  def paid_sale(at:, price_cents: 2_500_000)
    purchase = create(:purchase, link: product, seller:, created_at: at)
    purchase.update_columns(price_cents:)
    purchase
  end

  describe ".candidate_seller_ids" do
    it "returns sellers whose paid sales reached $20,000 inside one calendar month" do
      paid_sale(at: Time.utc(2025, 3, 10))
      spread_out = create(:user)
      spread_product = create(:product, user: spread_out, price_cents: 500_000)
      [Time.utc(2025, 3, 10), Time.utc(2025, 4, 10)].each do |at|
        create(:purchase, link: spread_product, seller: spread_out, created_at: at).update_columns(price_cents: 1_500_000)
      end

      expect(described_class.candidate_seller_ids(from: Date.new(2025, 1, 1), to: Date.new(2025, 6, 30))).to eq [seller.id]
    end

    it "ignores months outside the range" do
      paid_sale(at: Time.utc(2025, 3, 10))

      expect(described_class.candidate_seller_ids(from: Date.new(2025, 4, 1), to: Date.new(2025, 6, 30))).to eq []
    end
  end

  describe ".process" do
    before { paid_sale(at: 1.year.ago) }

    it "only counts on a dry run, which is the default" do
      expect do
        expect(described_class.process(seller_ids: [seller.id], cc:)).to eq(would_email: 1)
      end.not_to have_enqueued_mail(ContactingCreatorMailer, :high_volume_fee_reactivation)

      expect($redis.sismember(described_class::EMAILED_KEY, seller.id)).to be(false)
    end

    it "emails an inactive past seller once, with the cc, however often it runs" do
      expect do
        expect(described_class.process(seller_ids: [seller.id], cc:, dry_run: false)).to eq(emailed: 1)
      end.to have_enqueued_mail(ContactingCreatorMailer, :high_volume_fee_reactivation).with(seller.id, cc)

      expect do
        expect(described_class.process(seller_ids: [seller.id], cc:, dry_run: false)).to eq(skipped_already_emailed: 1)
      end.not_to have_enqueued_mail(ContactingCreatorMailer, :high_volume_fee_reactivation)
    end

    it "skips a seller with a paid sale in the last 90 days" do
      paid_sale(at: 10.days.ago, price_cents: 500)

      expect do
        expect(described_class.process(seller_ids: [seller.id], cc:, dry_run: false)).to eq(skipped_still_selling: 1)
      end.not_to have_enqueued_mail(ContactingCreatorMailer, :high_volume_fee_reactivation)
    end

    it "skips a suspended seller" do
      seller.update!(user_risk_state: "suspended_for_fraud")

      expect(described_class.process(seller_ids: [seller.id], cc:, dry_run: false)).to eq(skipped_account_not_active: 1)
    end

    it "gives the claim back when the email cannot be queued" do
      allow(ContactingCreatorMailer).to receive(:high_volume_fee_reactivation).and_raise(StandardError, "queue down")
      allow(ErrorNotifier).to receive(:notify)

      expect(described_class.process(seller_ids: [seller.id], cc:, dry_run: false)).to eq(failed_to_queue: 1)
      expect($redis.sismember(described_class::EMAILED_KEY, seller.id)).to be(false)
    end
  end
end
