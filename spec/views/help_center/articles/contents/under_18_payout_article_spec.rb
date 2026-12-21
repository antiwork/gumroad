# frozen_string_literal: true

require "spec_helper"

describe "Filling out payout settings help article" do
  let(:text) { HelpCenter::ArticleText.plain_text(HelpCenter::Article.find_by!(slug: "260-your-payout-settings-page")).squish }

  it "does not tell a minor outside the US they can sell before they can save a payout method" do
    expect(text).not_to include("you can still sell in the meantime")
  end

  it "says a product can be published only once a payout method is saved and after 18 where no path exists" do
    expect(text).to include("In other countries, our payment partner can't verify sellers under 18, even with a legal guardian. We can't pay you out until you turn 18.")
    expect(text).to include("Once you turn 18, add a payout method in your own name to publish them.")
    expect(text).to include("You can create products now and keep them as drafts.")
  end
end
