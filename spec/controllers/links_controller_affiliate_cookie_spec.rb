# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:product) { create(:product) }
  let(:affiliate) { create(:direct_affiliate, seller: product.user, products: [product]) }

  before { @request.host = URI.parse(product.user.subdomain_with_protocol).host }

  it "remembers an affiliate's link, but not a click that the seller's website remembers" do
    get :show, params: { id: product.unique_permalink, affiliate_id: affiliate.external_id_numeric, affiliate_clicked_at: 31.days.ago.to_i }
    expect(response.cookies).not_to have_key(affiliate.cookie_key)

    get :show, params: { id: product.unique_permalink, affiliate_id: affiliate.external_id_numeric }
    expect(response.cookies).to have_key(affiliate.cookie_key)
  end
end
