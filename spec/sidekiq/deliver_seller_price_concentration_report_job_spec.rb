# frozen_string_literal: true

require "spec_helper"

describe DeliverSellerPriceConcentrationReportJob do
  let(:seller) do
    { "seller_id" => 1, "email" => "seller@example.com", "share" => 0.9, "paid_sales" => 200, "concentrated_sales" => 180,
      "prices_cents" => [1999], "listings" => 1, "created_at" => "2020-01-01" }
  end
  let(:scanned_at) { 1.hour.ago }
  let(:report_key) { "risk:price_concentration:delivered:1" }

  def deliver(batch = [seller], at: scanned_at)
    described_class.new.perform(at.utc.iso8601(6), batch)
  end

  it "reports an exact five-point share increase and skips smaller increases" do
    deliver
    expect { deliver([seller.merge("share" => 0.9499)], at: scanned_at + 1.minute) }.not_to change { ActionMailer::Base.deliveries.size }
    expect { deliver([seller.merge("share" => 0.95)], at: scanned_at + 2.minutes) }.to change { ActionMailer::Base.deliveries.size }.by(1)
  end

  it "reports an increase of fifty sales and keeps the delivered state for 180 days" do
    deliver
    expect($redis.ttl(report_key)).to be_within(2).of(180.days.to_i)
    expect { deliver([seller.merge("paid_sales" => 249)], at: scanned_at + 1.minute) }.not_to change { ActionMailer::Base.deliveries.size }
    expect { deliver([seller.merge("paid_sales" => 250)], at: scanned_at + 2.minutes) }.to change { ActionMailer::Base.deliveries.size }.by(1)
  end

  it "reports a seller whose only previous marker came from queueing the old alert" do
    $redis.set("alert_on_sellers_with_concentrated_prices:1", { share: 1.0, paid_sales: 200 }.to_json)
    expect { deliver }.to change { ActionMailer::Base.deliveries.size }.by(1)
  end

  it "ignores an older retry even if its sales would qualify for a new alert" do
    deliver
    expect { deliver([seller.merge("paid_sales" => 500)], at: scanned_at - 1.minute) }.not_to change { ActionMailer::Base.deliveries.size }
  end

  it "repairs the seller state after a Redis write failure without sending the email again" do
    allow($redis).to receive(:multi).and_raise(Redis::CannotConnectError)
    expect { deliver }.to raise_error(Redis::CannotConnectError)
    expect($redis.get(report_key)).to be_nil
    expect(ActionMailer::Base.deliveries.last.subject).to include("Sellers whose sales concentrate")

    allow($redis).to receive(:multi).and_call_original
    expect { deliver(at: scanned_at + 1.day) }.not_to change { ActionMailer::Base.deliveries.size }
    expect(JSON.parse($redis.get(report_key)).fetch("paid_sales")).to eq(200)
  end

  it "retries a rejected email with the original sellers" do
    allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_raise(Net::SMTPFatalError.new(Net::SMTP::Response.parse("550 rejected")))

    expect { deliver }.to raise_error(Net::SMTPFatalError)
    expect($redis.get(report_key)).to be_nil

    allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_call_original
    expect { deliver }.to change { ActionMailer::Base.deliveries.size }.by(1)
    expect(JSON.parse($redis.get(report_key)).fetch("share")).to eq(0.9)
    expect { deliver }.not_to change { ActionMailer::Base.deliveries.size }
  end

  it "leaves the batch pending if the risk room has no recipient" do
    stub_const("CHAT_ROOMS", {})
    expect { deliver }.to raise_error("Risk notification was not delivered")
    expect($redis.get(report_key)).to be_nil
  end

  it "leaves the batch pending when deliveries are disabled" do
    allow(InternalNotificationMailer).to receive(:perform_deliveries).and_return(false)
    expect { deliver }.to raise_error("Risk notification was not delivered")
    expect($redis.get(report_key)).to be_nil
  end

  it "reschedules an overlapping batch and sends each seller once" do
    other = seller.merge("seller_id" => 2, "email" => "other@example.com")
    SidekiqUniqueJobs.use_config(enabled: true) do
      described_class.perform_async(scanned_at.utc.iso8601(6), [seller])
      described_class.perform_async((scanned_at + 1.minute).utc.iso8601(6), [seller, other])
      first, second = described_class.jobs.shift(2)

      SidekiqUniqueJobs::Middleware::Server.new.call(described_class.new, first, "low") do
        SidekiqUniqueJobs::Middleware::Server.new.call(described_class.new, second, "low") { raise "Overlapping delivery" }
        described_class.new.perform(*first.fetch("args"))
      end
      expect(described_class.jobs.sole.fetch("args")).to eq(second.fetch("args"))
      described_class.drain
    end

    messages = ActionMailer::Base.deliveries.last(2).map { |mail| mail.html_part.decoded }
    expect(messages.first).to include(seller.fetch("email"))
    expect(messages.last).to include(other.fetch("email"))
    expect(messages.last).not_to include(seller.fetch("email"))
  end
end
