# frozen_string_literal: true

require "spec_helper"

describe AlertOnSellersWithConcentratedPricesJob do
  it "delivers a qualifying seller to the risk room" do
    stub_const("Radar::SellerPriceConcentrationScanService::MIN_PAID_SALES", 5)
    seller = create(:user)
    product = create(:product, user: seller)
    prices = [1399, 3399, 5599, 7799, 10999]
    prices.each { |price| create(:purchase, link: product, price_cents: price) }

    described_class.new.perform
    expect { DeliverSellerPriceConcentrationReportJob.drain }.to change { ActionMailer::Base.deliveries.size }.by(1)

    mail = ActionMailer::Base.deliveries.last
    expect(mail.to).to eq([CHAT_ROOMS.fetch(:risk).fetch(:email)])
    expect(mail.subject).to include("Sellers whose sales concentrate on a few fixed prices")
    expect(mail.html_part.decoded).to include(seller.email, "5 of 5 paid sales (100.0%)", "$13.99 / $33.99 / $55.99 / $77.99 / $109.99",
                                              "1 listing", "Nothing has been done to these accounts.")
  end

  it "keeps every seller in a delivery job when the scan exceeds one email" do
    sellers = (1..26).map { |id| { seller_id: id } }
    allow(Radar::SellerPriceConcentrationScanService).to receive(:call).and_return(sellers:)

    described_class.new.perform

    batches = DeliverSellerPriceConcentrationReportJob.jobs.map { |job| job.fetch("args").last }
    expect(batches.map(&:size)).to eq([25, 1])
    expect(batches.flatten.pluck("seller_id")).to eq((1..26).to_a)
  end

  it "queues nothing when no seller qualifies" do
    expect { described_class.new.perform }.not_to change { DeliverSellerPriceConcentrationReportJob.jobs.size }
  end
end
