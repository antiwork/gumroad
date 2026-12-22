# frozen_string_literal: true

require "spec_helper"

describe "Filling out payout settings help article" do
  let(:text) { HelpCenter::ArticleText.plain_text(HelpCenter::Article.find_by!(slug: "260-your-payout-settings-page")).squish }

  it "limits guardian verification to US sellers" do
    expect(text).to include("In the United States Ask your parent or legal guardian")
    expect(text).not_to include("Until then you can sell normally")
  end

  it "distinguishes publishing from getting paid outside the US" do
    expect(text).to include("Outside the United States Our payment partner can't verify sellers under 18, even with a legal guardian.")
    expect(text).to include("If you can already publish products, they stay published.")
    expect(text).to include("Customers can buy them unless our payment partner has paused card payments on your account.")
    expect(text).to include("If it has, customers can't pay by card until you turn 18 and our payment partner verifies you.")
    expect(text).not_to include("only affects payouts")
    expect(text).to include("If you can't publish yet, save your products as drafts.")
    expect(text).to include("To publish those drafts, add a payout method in your own name once you turn 18.")
  end
end
