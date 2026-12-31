# frozen_string_literal: true

require "spec_helper"

describe Checkout::LinkBuilder do
  let(:seller) { create(:user, :eligible_for_service_products) }
  let(:guide) { create(:product, user: seller) }
  let(:poster) { create(:product, user: seller) }
  let(:large) { create(:variant, name: "Large", variant_category: create(:variant_category, link: poster)) }

  def builder(products: [guide.external_id], **params) = described_class.new(seller:, products:, **params)

  # The link's query as pairs, in order.
  def query_for(**params)
    link = builder(**params)
    url = link.url
    expect(link.error).to be_nil
    URI.decode_www_form(URI(url).query)
  end

  def error_for(**params)
    link = builder(**params)
    expect(link.url).to be_nil
    link.error
  end

  def line(product, variant = nil, quantity: nil)
    { "product_id" => product.external_id, "variant_id" => variant&.external_id, "quantity" => quantity }.compact
  end

  def close_to_new_customers(*tiers)
    Feature.activate_user(BaseVariant::CLOSE_TO_NEW_BUYERS_FEATURE, seller)
    tiers.each { _1.update!(closed_to_new_purchases: true) }
  end

  describe "products" do
    it "lists the products in the given order, by ID or permalink" do
      club = create(:product, user: seller, custom_permalink: "club")

      expect(query_for(products: [poster.external_id, guide.unique_permalink, "Club"]))
        .to eq([poster, guide, club].map { ["product", _1.unique_permalink] })
      expect(query_for(products: guide.external_id)).to eq([["product", guide.unique_permalink]])
      expect(builder.url).to eq("#{UrlService.domain_with_protocol}/checkout?product=#{guide.unique_permalink}")
    end

    it "gives every product a version and a quantity as soon as one of them has it" do
      expect(query_for(products: [guide.external_id, line(poster, large, quantity: 2)]))
        .to eq([["product", guide.unique_permalink], ["option", ""], ["quantity", ""],
                ["product", poster.unique_permalink], ["option", large.external_id], ["quantity", "2"]])
      expect(query_for(products: [line(guide, quantity: "3"), poster.external_id]))
        .to eq([["product", guide.unique_permalink], ["quantity", "3"], ["product", poster.unique_permalink], ["quantity", ""]])
    end

    it "accepts a SKU, and several versions of one product" do
      shirt = create(:physical_product, user: seller, skus_enabled: true)
      sku = create(:sku, link: shirt)
      small = create(:variant, name: "Small", variant_category: large.variant_category)

      expect(query_for(products: [line(shirt, sku)])).to include(["option", sku.external_id])
      expect(query_for(products: [line(poster, small), line(poster, large)]))
        .to eq([small, large].flat_map { [["product", poster.unique_permalink], ["option", _1.external_id]] })
    end

    it "accepts a product that can only be rented" do
      rental = create(:product, user: seller, purchase_type: :rent_only, rental_price_cents: 3_00)

      expect(query_for(products: [rental.external_id])).to eq([["product", rental.unique_permalink]])
    end

    it "refuses a missing, overlong or malformed list" do
      [nil, "", [], {}].each { expect(error_for(products: _1)).to eq("products is required.") }
      expect(error_for(products: ["a"] * 51)).to eq("products can list at most 50 products.")
      expect(error_for(products: [guide.external_id, ""])).to eq("products: every product needs a product_id.")
      expect(error_for(products: [{ "quantity" => 2 }])).to eq("products: every product needs a product_id.")
      expect(error_for(products: [[guide.external_id]])).to start_with("products must be a list")
      expect(error_for(products: [line(guide).merge("price" => 100)])).to eq("products: price is not supported. Use product_id, variant_id, and quantity.")
      expect(error_for(products: [{ "product_id" => [guide.external_id] }])).to eq("products: product_id must be a single value, not a list or an object.")
    end

    it "refuses a product that is not the seller's" do
      deleted = create(:product, user: seller, deleted_at: Time.current)

      [create(:product).external_id, deleted.external_id, "nope"].each do |id|
        expect(error_for(products: [guide.external_id, id])).to eq("products: product #{id} was not found.")
      end
    end

    it "refuses a product that checkout cannot sell" do
      unpublished = create(:product, user: seller, purchase_disabled_at: Time.current)
      draft = create(:product, user: seller, draft: true)
      banned = create(:product, user: seller, banned_at: Time.current)
      call = create(:call_product, user: seller)

      [unpublished.external_id, draft.external_id, banned.unique_permalink].each do |id|
        expect(error_for(products: [id])).to eq("products: product #{id} is not published.")
      end
      expect(error_for(products: [line(call, call.alive_variants.first)])).to include("the buyer picks a time on its product page")
    end

    it "needs the amount of a coffee product" do
      coffee = create(:coffee_product, user: seller)
      amount = create(:variant, name: "", price_difference_cents: 3_00, variant_category: coffee.variant_categories.first)

      expect(error_for(products: [coffee.external_id])).to eq("products: product #{coffee.external_id} needs a variant_id, which sets the amount.")
      expect(query_for(products: [line(coffee, amount)])).to include(["option", amount.external_id])
    end

    it "refuses a version that is deleted or belongs to another product" do
      deleted = create(:variant, name: "Old", variant_category: large.variant_category, deleted_at: Time.current)

      expect(error_for(products: [line(poster, deleted)])).to eq("products: variant #{deleted.external_id} was not found in product #{poster.external_id}.")
      expect(error_for(products: [line(guide, large)])).to eq("products: variant #{large.external_id} was not found in product #{guide.external_id}.")
    end

    it "refuses a tier, or a whole membership, that is closed to new customers" do
      club = create(:membership_product_with_preset_tiered_pricing, user: seller)
      closed, open = club.tiers.to_a
      close_to_new_customers(closed)

      expect(error_for(products: [line(club, closed)])).to eq("products: variant #{closed.external_id} is closed to new customers.")
      expect(query_for(products: [line(club, open)])).to include(["option", open.external_id])
      expect(query_for(products: [club.external_id])).to eq([["product", club.unique_permalink]])

      close_to_new_customers(open)
      expect(error_for(products: [club.external_id])).to eq("products: product #{club.external_id} is closed to new customers.")
    end

    it "refuses a quantity that is not a positive whole number a cart can hold" do
      [0, -1, 1.5, "two", CartProduct::MAX_QUANTITY + 1].each do |quantity|
        expect(error_for(products: [line(guide, quantity:)])).to eq("products: quantity must be a whole number from 1 to #{CartProduct::MAX_QUANTITY}.")
      end
    end

    it "refuses products that would share one line in the cart" do
      club = create(:membership_product_with_preset_tiered_pricing, user: seller)

      [
        [guide.external_id, guide.unique_permalink],
        [line(poster, large), line(poster, large, quantity: 2)],
        [line(poster, large), line(poster)],
      ].each { expect(error_for(products: _1)).to include("is listed more than once") }
      expect(error_for(products: club.tiers.map { line(club, _1) })).to eq("products: product #{club.external_id} is a membership, so it can be listed only once.")
    end

    it "leaves stock to checkout" do
      poster.update!(max_purchase_count: 0)
      large.update!(max_purchase_count: 0)

      expect(query_for(products: [line(poster, large)])).to include(["option", large.external_id])
    end
  end

  describe "codes" do
    it "adds each code once, spelled as the seller saved it" do
      create(:offer_code, code: "Spring", products: [guide])
      create(:universal_offer_code, code: "WELCOME", user: seller)

      expect(query_for(codes: ["spring ", "SPRING", "welcome"]).drop(1)).to eq([["code", "Spring"], ["code", "WELCOME"]])
      expect(query_for(codes: "spring").drop(1)).to eq([["code", "Spring"]])
      expect(query_for(codes: [nil, ""]).drop(1)).to be_empty
    end

    it "refuses a code that does not exist" do
      create(:offer_code, code: "gone", products: [guide], deleted_at: Time.current)
      create(:universal_offer_code, code: "theirs")

      %w[gone theirs nope].each { |code| expect(error_for(codes: [code])).to eq("codes: #{code} was not found.") }
    end

    it "refuses a code that covers none of the products" do
      small = create(:variant, name: "Small", variant_category: large.variant_category)
      create(:offer_code, code: "posters", products: [poster], variants: [large])
      create(:universal_offer_code, code: "most", user: seller, excluded_products: [guide])

      expect(error_for(codes: ["posters"])).to eq("codes: posters does not apply to any of the products.")
      expect(error_for(codes: ["most"])).to eq("codes: most does not apply to any of the products.")
      expect(error_for(products: [line(poster, small)], codes: ["posters"])).to include("does not apply")
      expect(query_for(products: [guide.external_id, line(poster, large)], codes: ["posters"])).to include(["code", "posters"])
      expect(query_for(products: [guide.external_id, poster.external_id], codes: %w[posters most])).to include(["code", "posters"], ["code", "most"])
    end

    it "refuses more codes than checkout applies" do
      expect(error_for(codes: (1..11).map { "code#{_1}" })).to eq("codes can list at most 10 codes.")
      expect(error_for(codes: [["spring"]])).to eq("codes: a code must be a single value, not a list or an object.")
    end

    it "leaves a code's dates and uses left to checkout" do
      create(:offer_code, code: "ended", products: [guide], valid_at: 2.days.ago, expires_at: 1.day.ago)
      create(:offer_code, code: "used", products: [guide], max_purchase_count: 0)

      expect(query_for(codes: %w[ended used]).drop(1)).to eq([["code", "ended"], ["code", "used"]])
    end
  end

  describe "clear_cart" do
    it "is in the link only when it is true" do
      [true, "true", "1", 1].each { expect(query_for(clear_cart: _1).drop(1)).to eq([["clear_cart", "true"]]) }
      [nil, false, "false", "0", ""].each { expect(query_for(clear_cart: _1).drop(1)).to be_empty }
      ["yes", ["true"]].each { expect(error_for(clear_cart: _1)).to start_with("clear_cart must be") }
    end
  end

  describe "url_params" do
    it "adds each value under its own name" do
      url_params = { "email" => "a+b@example.com", "Your city?" => "Zürich & Bern", "source_id" => 7, "vip" => false, "referrer" => "", "country" => nil }

      expect(query_for(url_params:).drop(1)).to eq([["email", "a+b@example.com"], ["Your city?", "Zürich & Bern"], ["source_id", "7"], ["vip", "false"]])
    end

    it "refuses a name that the link sets itself or that checkout would not use" do
      %w[product code[] clear_cart option quantity price recurrence yearly cart_id format].each do |name|
        expect(error_for(url_params: { name => "x" })).to eq("url_params cannot set #{name}.")
      end
    end

    it "refuses anything but one value for each name" do
      expect(error_for(url_params: "email=a@example.com")).to eq("url_params must be an object with a value for each name.")
      expect(error_for(url_params: { "tags" => %w[a b] })).to eq("url_params: tags must be a single value, not a list or an object.")
    end

    it "refuses a link that is too long to open" do
      expect(error_for(url_params: { "note" => "x" * 8_000 })).to eq("The link is longer than 8000 characters. Shorten url_params.")
    end
  end
end
