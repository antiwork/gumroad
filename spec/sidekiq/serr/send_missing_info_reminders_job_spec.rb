# frozen_string_literal: true

require "spec_helper"

describe Serr::SendMissingInfoRemindersJob do
  let(:complete_seller) { create(:user) }
  let(:seller_without_phone) { create(:user) }

  def australian_seller(seller, phone:, sold_at:)
    create(:user_compliance_info, user: seller, country: "Australia", state: "Victoria", city: "Melbourne",
                                  zip_code: "3000", phone:)
    create(:australian_bank_account, user: seller)
    sale(seller, sold_at)
  end

  # Made free and then priced, so no card is charged in the factory.
  def sale(seller, sold_at, **attributes)
    product = create(:product, user: seller, price_cents: 0)
    create(:free_purchase, link: product, seller:, created_at: sold_at, **attributes).tap { |purchase| purchase.update_columns(price_cents: 2_000) }
  end

  before do
    travel_to Time.utc(2026, 11, 1, 10)
    australian_seller(complete_seller, phone: "0398765432", sold_at: Time.utc(2026, 2, 1))
    australian_seller(seller_without_phone, phone: nil, sold_at: Time.utc(2026, 2, 1))
    $redis.keys("serr_missing_info_reminder:*").each { |key| $redis.del(key) }
  end

  it "emails each seller with a missing field once, for the fields that would leave them out of a lodgment" do
    sale(seller_without_phone, Time.utc(2026, 8, 1))

    allow(ContactingCreatorMailer).to receive(:serr_missing_info).and_call_original

    Sidekiq::Testing.inline! { described_class.perform_async }

    expect(ContactingCreatorMailer).to have_received(:serr_missing_info).once
    expect(ContactingCreatorMailer).to have_received(:serr_missing_info).with(seller_without_phone.id, ["phone"])
  end

  it "stops asking for a missing phone once the seller supplies it after the period" do
    info = seller_without_phone.alive_user_compliance_info
    info.update_columns(created_at: Time.utc(2026, 1, 1))
    allow(ContactingCreatorMailer).to receive(:serr_missing_info).and_call_original

    described_class.new.perform("2026-01-01")
    expect(ContactingCreatorMailer).to have_received(:serr_missing_info).with(seller_without_phone.id, ["phone"]).once

    info.dup_and_save { |current| current.phone = "0412345678" }
    described_class.new.perform("2026-01-01")
    expect(ContactingCreatorMailer).to have_received(:serr_missing_info).once
  end

  it "does not email a seller again when the first job of a run is retried" do
    sale(seller_without_phone, Time.utc(2026, 8, 1))

    allow(ContactingCreatorMailer).to receive(:serr_missing_info).and_call_original

    2.times do
      job = described_class.new
      job.jid = "first-job-of-the-run"
      job.perform("2026-07-01")
    end

    expect(ContactingCreatorMailer).to have_received(:serr_missing_info).once
  end

  it "looks back one year by default, starting at the half-year that holds that date" do
    old_seller = create(:user)
    australian_seller(old_seller, phone: nil, sold_at: Time.utc(2025, 3, 1))
    allow(ContactingCreatorMailer).to receive(:serr_missing_info).and_call_original

    Sidekiq::Testing.inline! { described_class.perform_async }

    expect(ContactingCreatorMailer).not_to have_received(:serr_missing_info).with(old_seller.id, anything)
  end

  it "reaches earlier periods when given an earlier date" do
    old_seller = create(:user)
    australian_seller(old_seller, phone: nil, sold_at: Time.utc(2025, 3, 1))
    allow(ContactingCreatorMailer).to receive(:serr_missing_info).and_call_original

    Sidekiq::Testing.inline! { described_class.perform_async("2024-07-01") }

    expect(ContactingCreatorMailer).to have_received(:serr_missing_info).with(old_seller.id, ["phone"])
    expect(ContactingCreatorMailer).to have_received(:serr_missing_info).with(seller_without_phone.id, ["phone"])
  end

  context "in a period before July 2025, when the report also holds foreign sellers' sales to buyers in Australia" do
    let(:foreign_seller) { create(:user) }
    let(:old_australian_seller) { create(:user) }

    before do
      sale(foreign_seller, Time.utc(2024, 9, 1), country: "Australia")
      australian_seller(old_australian_seller, phone: nil, sold_at: Time.utc(2024, 9, 1))
      allow(ContactingCreatorMailer).to receive(:serr_missing_info).and_call_original
    end

    it "does not email a foreign seller who is reported only for sales to buyers in Australia" do
      Sidekiq::Testing.inline! { described_class.perform_async("2024-07-01") }

      expect(ContactingCreatorMailer).not_to have_received(:serr_missing_info).with(foreign_seller.id, anything)
    end

    it "still emails an Australian seller of that period" do
      Sidekiq::Testing.inline! { described_class.perform_async("2024-07-01") }

      expect(ContactingCreatorMailer).to have_received(:serr_missing_info).with(old_australian_seller.id, ["phone"])
    end

    it "leaves the report's sellers for that period as they were" do
      Sidekiq::Testing.inline! { described_class.perform_async("2024-07-01") }

      period_start = Date.new(2024, 7, 1)
      rates = { period_start => 1, Date.new(2024, 10, 1) => 1 }
      reported = Serr::SellerRecords.new(period_start:, aud_per_usd_by_quarter: rates).each.map(&:id)

      expect(reported).to contain_exactly(foreign_seller.external_id, old_australian_seller.external_id)
    end
  end

  it "walks a period in chunks and enqueues the next chunk with its cursor" do
    stub_const("#{described_class}::CHUNK_SIZE", 1)

    described_class.new.perform("2026-01-01", nil, nil, "run1")

    expect(described_class.jobs.size).to eq(1)
    since, period_start, cursor, run_id = described_class.jobs.last["args"]
    expect([since, period_start, run_id]).to eq(["2026-01-01", "2026-01-01", "run1"])
    expect(cursor).to eq(complete_seller.id)
  end

  it "stops after the current half-year" do
    described_class.new.perform("2026-01-01", "2027-01-01", nil, "run1")

    expect(described_class.jobs).to be_empty
  end
end
