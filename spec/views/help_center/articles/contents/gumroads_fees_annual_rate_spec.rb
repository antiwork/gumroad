# frozen_string_literal: true

require "spec_helper"

describe "help_center/articles/contents/_66-gumroads-fees", type: :view do
  let(:annual_rule) { "Once your paid sales in a calendar year reach $100,000" }

  it "describes the annual rate only while it is turned on" do
    render partial: "help_center/articles/contents/66-gumroads-fees"
    expect(rendered).to include("Once your paid sales in a calendar month reach $20,000")
    expect(rendered).not_to include(annual_rule)
  end

  it "describes the annual rate next to the monthly rule when it is on" do
    Feature.activate(:annual_high_volume_seller_fee)

    render partial: "help_center/articles/contents/66-gumroads-fees"
    expect(rendered).to include("Once your paid sales in a calendar month reach $20,000")
    expect(rendered).to include(annual_rule)
  end
end
