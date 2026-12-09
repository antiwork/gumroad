# frozen_string_literal: true

require "spec_helper"

describe Api::Mobile::ProductsPresenter do
  let(:seller) { create(:user) }
  let(:pundit_user) { SellerContext.new(user: seller, seller:) }

  def props_for(products)
    described_class.new(products, pundit_user:).props
  end

  it "builds only the eight fields the mobile list carries" do
    product = create(:product, user: seller, name: "Brush pack", price_cents: 500)

    expect(props_for([product]).first.keys).to eq([:id, :name, :permalink, :price_formatted, :status, :thumbnail_url, :can_edit, :can_destroy])
    expect(props_for([product]).first).to include(
      id: product.unique_permalink,
      name: "Brush pack",
      permalink: product.unique_permalink,
      price_formatted: "$5",
      status: "published",
      can_edit: true,
      can_destroy: true,
    )
  end

  it "does not run the Elasticsearch revenue aggregation the list never returns" do
    product = create(:product, user: seller)

    expect(PurchaseSearchService).not_to receive(:search)
    expect(props_for([product]).first[:id]).to eq(product.unique_permalink)
  end

  it "does not check the policy for actions the mobile app cannot take" do
    product = create(:product, user: seller)
    allow(Pundit).to receive(:policy!).and_call_original

    props_for([product])

    expect(Pundit).to have_received(:policy!).with(pundit_user, product)
    expect(Pundit).not_to have_received(:policy!).with(pundit_user, [:product_duplicates, product])
    expect(Pundit).not_to have_received(:policy!).with(pundit_user, [:products, :archived, product])
    expect(Pundit).not_to have_received(:policy!).with(pundit_user, PiracyReport)
  end

  it "reads the thumbnail url off the alive thumbnail" do
    product = create(:product, user: seller)
    thumbnail = create(:thumbnail, product:)

    expect(props_for([product]).first[:thumbnail_url]).to eq(thumbnail.url)
  end

  it "leaves the thumbnail url nil when the product has no thumbnail" do
    expect(props_for([create(:product, user: seller)]).first[:thumbnail_url]).to be_nil
  end

  it "reports the dashboard's status wording for an unpublished, preorder and published product" do
    draft = create(:product, user: seller, draft: true)
    unpublished = create(:product, user: seller)
    unpublished.update!(purchase_disabled_at: Time.current)
    preorder = create(:product, user: seller, is_in_preorder_state: true)
    published = create(:product, user: seller)

    expect(props_for([draft, unpublished, preorder, published]).map { _1[:status] })
      .to eq(["unpublished", "unpublished", "preorder", "published"])
  end
end
