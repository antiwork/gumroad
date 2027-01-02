# frozen_string_literal: true

require "spec_helper"

describe "Stripe Connect help article" do
  let(:text) { HelpCenter::ArticleText.plain_text(HelpCenter::Article.find_by!(slug: "330-stripe-connect")).squish }

  it "says we handle disputes and respond through the connected account" do
    expect(text).not_to include("Gumroad will no longer fight disputes on your behalf")
    expect(text).to include("We handle disputes on your Stripe Connect sales the same way as on other card sales, and submit any response through your connected Stripe account.")
    expect(text).to include("rather than responding in your Stripe dashboard: our payment processor accepts only one response per dispute.")
  end

  it "gives both direct rates and the sales that start the lower one" do
    expect(text).to include("we still keep our fee (10% + $0.50 on direct sales, or 5% + $0.50 after $20,000 in a month)")
  end

  it "describes the Brazilian connected account terms in both fee sections" do
    brazil = "For sales through a Brazilian connected Stripe account, Gumroad charges a 0% fee and does not collect or remit sales tax, VAT, or GST. You still pay Stripe’s card processing fees."
    expect(text.scan(brazil).size).to eq(2)
    expect(text.scan("For other connected accounts, we").size).to eq(2)
  end
end
