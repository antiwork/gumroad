# frozen_string_literal: true

require "spec_helper"

describe "help_center/articles/contents/_13-getting-paid", type: :view do
  it "leaves early payouts out while the feature is off" do
    render partial: "help_center/articles/contents/13-getting-paid"

    expect(rendered).not_to match(/early.payout/i)
    expect(rendered).to include('<h3 id="instant-payouts">', '<h3 id="paypal-connect">')
  end

  it "explains early payouts, with links to the section, while the feature is on" do
    Feature.activate(:early_payouts)
    render partial: "help_center/articles/contents/13-getting-paid"

    expect(rendered).to include('<li><a href="#early-payouts">', "you may be able to get an", '<h3 id="early-payouts">')
  end
end
