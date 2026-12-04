# frozen_string_literal: true

require "spec_helper"

describe CreatorMailer, ".high_volume_fee_activated" do
  let(:seller) { create(:user, currency_type: "usd") }

  it "names both rates, the threshold and the help article" do
    mail = described_class.high_volume_fee_activated(seller.id)

    expect(mail.subject).to eq("Your high-volume rate is on")
    expect(mail.to).to eq([seller.form_email])
    body = mail.body.encoded
    expect(body).to include("5% + $0.50")
    expect(body).to include("10% + $0.50")
    expect(body).to include("$20,000")
    expect(body).to include("/help/article/66-gumroads-fees")
    expect(body).to include("Discover sales stay at 30%")
  end

  it "returns nothing when the seller does not exist" do
    expect { described_class.high_volume_fee_activated(0) }.not_to raise_error
  end
end
