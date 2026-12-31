# frozen_string_literal: true

require "spec_helper"

describe WidgetPresenter do
  include Rails.application.routes.url_helpers

  let!(:demo_product) { create(:product, unique_permalink: "demo") }

  def widget_product_props(product, url: product.long_url, gumroad_domain_url: url)
    {
      name: product.name,
      url:,
      gumroad_domain_url:,
      script_base_url: UrlService.root_domain_with_protocol,
      analytics_script_token: product.analytics_script_token,
      checkout_url: nil
    }
  end

  describe "#widget_props" do
    describe "the checkout on the seller's website" do
      let(:seller) { create(:user, :eligible_for_service_products, embedded_checkout_sites: ["https://example.com"]) }
      let!(:product) { create(:product, user: seller) }
      let(:props) { described_class.new(seller:).widget_props }
      let(:checkout_urls) { props[:products].to_h { [_1[:name], _1[:checkout_url]] } }

      before { Feature.activate_user(:embedded_checkout, seller) }

      it "has a link for each product that can open there" do
        create(:product, user: seller, name: "Coffee", native_type: Link::NATIVE_TYPE_COFFEE)
        create(:direct_affiliate, affiliate_user: seller, products: [create(:product)])

        expect(props[:has_checkout_website]).to be(true)
        expect(checkout_urls).to eq(product.name => product.long_url, "Coffee" => nil)
        expect(props[:affiliated_products].sole[:checkout_url]).to be_nil
      end

      it "puts a price in the link of a product with pay what you want pricing" do
        create(:product, user: seller, name: "Suggested", customizable_price: true, price_cents: 500, suggested_price_cents: 1250)
        create(:product, user: seller, name: "Free", customizable_price: true, price_cents: 0)
        create(:product, user: seller, name: "Yen", customizable_price: true, price_cents: 700, price_currency_type: "jpy")

        expect(checkout_urls.except(product.name).transform_values { _1.split("?").last })
          .to eq("Suggested" => "price=12.50", "Free" => "price=0", "Yen" => "price=700")
      end

      it "has no link without the feature, and none for the demo product" do
        expect(described_class.new(seller: create(:user)).widget_props[:products].sole[:checkout_url]).to be_nil

        Feature.deactivate_user(:embedded_checkout, seller)
        expect(checkout_urls).to eq(product.name => nil)
      end
    end

    context "when user is signed in" do
      let(:user) { create(:user) }

      subject { described_class.new(seller: user) }

      context "when user doesn't have own products" do
        it "returns a demo product" do
          expect(subject.widget_props).to eq(
            {
              display_product_select: true,
              default_product: widget_product_props(demo_product),
              products: [widget_product_props(demo_product)],
              affiliated_products: [],
              has_checkout_website: false,
            })
        end
      end

      context "when user has own products" do
        let!(:product) { create(:product, user:) }

        it "returns user's own products" do
          expect(subject.widget_props).to eq(
            {
              display_product_select: true,
              default_product: widget_product_props(product),
              products: [widget_product_props(product)],
              affiliated_products: [],
              has_checkout_website: false,
            })
        end
      end

      context "when user has affiliated products" do
        let(:affiliate_product) { create(:product) }
        let!(:direct_affiliate) { create(:direct_affiliate, affiliate_user: user, products: [affiliate_product]) }

        it "returns demo product and affiliated products" do
          referral_url = affiliate_product_url(affiliate_id: direct_affiliate.external_id_numeric,
                                               unique_permalink: affiliate_product.unique_permalink,
                                               host: UrlService.root_domain_with_protocol)
          expect(subject.widget_props).to eq(
            {
              display_product_select: true,
              default_product: widget_product_props(demo_product),
              products: [widget_product_props(demo_product)],
              affiliated_products: [
                widget_product_props(affiliate_product, url: referral_url)
              ],
              has_checkout_website: false,
            })
        end
      end

      context "when user has multiple products" do
        let!(:new_product) { create(:product, user:, name: "New Product", created_at: DateTime.current - 1.hour) }
        let!(:old_product) { create(:product, user:, name: "Old Product", created_at: DateTime.current - 2.hours) }

        context "when product argument is provided" do
          subject { described_class.new(seller: user, product: old_product) }

          it "returns the default_product as the provided product" do
            expect(subject.widget_props).to eq(
              {
                display_product_select: false,
                default_product: widget_product_props(old_product),
                products: [
                  widget_product_props(new_product),
                  widget_product_props(old_product)
                ],
                affiliated_products: [],
                has_checkout_website: false,
              })
          end
        end

        context "when product argument is not provided" do
          subject { described_class.new(seller: user) }

          it "returns the default_product as the newest user product" do
            expect(subject.widget_props).to eq(
              {
                display_product_select: true,
                default_product: widget_product_props(new_product),
                products: [
                  widget_product_props(new_product),
                  widget_product_props(old_product)
                ],
                affiliated_products: [],
                has_checkout_website: false,
              })
          end
        end
      end
    end

    context "when user is not signed in" do
      subject { described_class.new(seller: nil) }

      it "returns a demo product" do
        expect(subject.widget_props).to eq(
          {
            display_product_select: false,
            default_product: widget_product_props(demo_product),
            products: [widget_product_props(demo_product)],
            affiliated_products: [],
            has_checkout_website: false,
          })
      end
    end
  end
end
