# frozen_string_literal: true

require "spec_helper"

describe "Filling out payout settings help article" do
  let(:text) { HelpCenter::ArticleText.plain_text(HelpCenter::Article.find_by!(slug: "260-your-payout-settings-page")).squish }

  it "does not tell a minor outside the US they can sell before they can save a payout method" do
    expect(text).not_to include("you can still sell in the meantime")
  end

  it "says a product can be published only once a payout method is saved and after 18 where no path exists" do
    expect(text).to include("In other countries, our payment partner has no legal-guardian route there yet, so we cannot pay you out until you turn 18.")
    expect(text).to include("To publish a product, you must save a payout method in your own name.")
    expect(text).to include("keep your product as a draft and publish it once you turn 18.")
  end
end
