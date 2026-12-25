# frozen_string_literal: true

require "spec_helper"

describe "Connect refund fees in the help articles" do
  def article_text(slug)
    HelpCenter::ArticleText.plain_text(HelpCenter::Article.find_by!(slug:)).squish
  end

  it "says a PayPal Connect refund returns Gumroad's fee and VAT/GST through PayPal" do
    text = article_text("275-paypal-connect")

    expect(text).to include("Gumroad's fee and any VAT/GST collected on the refunded portion are returned to your PayPal account as part of the refund.")
    expect(text).to include("PayPal usually keeps the fee it charged on the sale, and sellers pay that fee, not Gumroad.")
    expect(text).not_to include("is not returned to you")
    expect(text).not_to include("The VAT/GST that Gumroad collected on the sale is credited back to your Gumroad balance")
  end

  it "separates PayPal Connect from Stripe Connect in the refund article" do
    text = article_text("47-how-to-refund-a-customer")

    expect(text.scan("Gumroad's fee on the refunded portion is returned to your PayPal account.").size).to eq(2)
    expect(text).to include("Stripe keeps its fees on the sale, and Gumroad's fee is not returned.")
    expect(text).not_to include("responsible for Gumroad and PayPal's fees")
    expect(text).not_to include("responsible for Gumroad's and the processor's fees")
  end
end
