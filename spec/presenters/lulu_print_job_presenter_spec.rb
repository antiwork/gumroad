# frozen_string_literal: true

require "spec_helper"

describe LuluPrintJobPresenter do
  let(:job) { create(:lulu_print_job, :sent, submitted_at: Time.utc(2027, 1, 30, 12), quantity: 2) }

  def props = described_class.new(job).props

  def status_for(status, **attributes)
    job.update!(status:, **attributes)
    props[:status]
  end

  before { stub_const("GUMROAD_ADMIN_ID", create(:admin_user).id) }

  it "says what the copy costs and until when a refund cancels it" do
    expect(props).to eq(
      id: job.external_id, name: nil, quantity: 2, status: "waiting", prints_at: "2027-01-31T12:00:00Z", tracking_url: nil, cost: "$14.84"
    )
  end

  it "has no time of printing before the copy is at Lulu" do
    expect(described_class.new(create(:lulu_print_job)).props).to include(status: "waiting", prints_at: nil)
  end

  it "turns Lulu's statuses into the ones that matter to the seller" do
    travel_to(job.submitted_at + 1.hour) do
      %w[pending submitting unpaid created production_delayed].each { expect(status_for(_1)).to eq("waiting") }
      %w[payment_in_progress production_ready in_production].each { expect(status_for(_1)).to eq("printing") }
      %w[shipped delivered].each { expect(status_for(_1, tracking_url: "https://track.example.com/1")).to eq("shipped") }
      expect(props[:tracking_url]).to eq("https://track.example.com/1")
      %w[refused rejected canceled].each { expect(status_for(_1)).to eq("not_printed") }
      expect(status_for("error")).to eq("delayed")
    end
  end

  it "calls a copy delayed when Lulu has waited days for our payment" do
    travel_to(job.submitted_at + 3.days + 1.minute) do
      expect(status_for("unpaid")).to eq("delayed")
      expect(status_for("production_delayed")).to eq("waiting")
    end
  end

  it "names the book when the sale is a bundle" do
    job.purchase.update!(is_bundle_purchase: true)

    expect(props[:name]).to eq(job.base_variant.owning_product.name)
  end
end
