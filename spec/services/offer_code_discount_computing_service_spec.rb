# frozen_string_literal: true

require "spec_helper"

describe OfferCodeDiscountComputingService do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller, price_cents: 2000, price_currency_type: "usd") }
  let(:product2) { create(:product, user: seller, price_cents: 2000, price_currency_type: "usd") }
  let(:universal_offer_code) { create(:universal_offer_code, user: seller, amount_percentage: 100, amount_cents: nil, currency_type: product.price_currency_type) }
  let(:offer_code) { create(:offer_code, user: seller, products: [product], amount_percentage: 100, amount_cents: nil, currency_type: product.price_currency_type) }
  let(:zero_percent_discount_code) { create(:offer_code, user: seller, products: [product], amount_percentage: 0, amount_cents: nil, currency_type: product.price_currency_type) }
  let(:zero_cents_discount_code) { create(:offer_code, user: seller, products: [product], amount_percentage: nil, amount_cents: 0, currency_type: product.price_currency_type) }
  let(:products_data) do
    {
      product.unique_permalink => { quantity: "3", permalink: product.unique_permalink },
      product2.unique_permalink => { quantity: "2", permalink: product2.unique_permalink }
    }
  end

  it "leaves out a product whose currency no longer matches a fixed code" do
    fixed = create(:offer_code, user: seller, products: [product, product2], amount_cents: 500, amount_percentage: nil, currency_type: "usd")
    product2.update!(price_currency_type: "eur", price_range: "20")

    result = OfferCodeDiscountComputingService.new(fixed.code, products_data).process

    expect(result[:products_data].keys).to eq([product.unique_permalink])
  end

  it "reads quantities from each entry, not from the caller's choice of hash key" do
    index_keyed = {
      "0" => { quantity: "3", permalink: product.unique_permalink },
      "1" => { quantity: "2", permalink: product2.unique_permalink }
    }

    result = OfferCodeDiscountComputingService.new(universal_offer_code.code, index_keyed).process

    expect(result[:error_code]).to be_nil
    expect(result[:products_data].keys).to match_array([product.unique_permalink, product2.unique_permalink])
  end

  it "sums duplicate lines of one product, so a capped code cannot over-apply" do
    universal_offer_code.update!(max_purchase_count: 2)
    duplicate_lines = {
      "0" => { quantity: "2", permalink: product.unique_permalink },
      "1" => { quantity: "1", permalink: product.unique_permalink }
    }

    result = OfferCodeDiscountComputingService.new(universal_offer_code.code, duplicate_lines).process

    expect(result[:products_data]).to eq({})
    expect(result[:error_code]).to eq(:insufficient_times_of_use)
  end

  it "keeps duplicate checkout lines separate after applying the aggregate cap" do
    universal_offer_code.update!(max_purchase_count: 3)
    duplicate_lines = {
      "first" => { quantity: "2", permalink: product.unique_permalink },
      "second" => { quantity: "1", permalink: product.unique_permalink }
    }

    result = OfferCodeDiscountComputingService.new(
      universal_offer_code.code,
      duplicate_lines,
      key_by_input: true
    ).process

    expect(result[:error_code]).to be_nil
    expect(result[:products_data].keys).to eq(["first", "second"])
  end

  it "sums duplicate lines of one product toward the code's minimum quantity" do
    offer_code.update!(minimum_quantity: 3)
    duplicate_lines = {
      "0" => { quantity: "2", permalink: product.unique_permalink },
      "1" => { quantity: "1", permalink: product.unique_permalink }
    }

    result = OfferCodeDiscountComputingService.new(offer_code.code, duplicate_lines).process

    expect(result[:error_code]).to be_nil
    expect(result[:products_data].keys).to eq([product.unique_permalink])
  end

  it "returns invalid error_code in result when offer code is invalid" do
    result = OfferCodeDiscountComputingService.new("invalid_offer_code", products_data).process

    expect(result[:error_code]).to eq(:invalid_offer)
  end

  it "matches a code submitted in decomposed unicode form, as checkout passes it unnormalized" do
    offer_code.update!(code: "caf\u00E9")

    result = OfferCodeDiscountComputingService.new("cafe\u0301", products_data).process

    expect(result[:error_code]).to be_nil
    expect(result[:products_data][product.unique_permalink][:discount]).to include(type: "percent", percents: 100)
  end

  it "returns invalid error_code in result when products is nil" do
    result = OfferCodeDiscountComputingService.new(offer_code.code, nil).process

    expect(result[:products_data]).to eq({})
    expect(result[:error_code]).to eq(:invalid_offer)
  end

  it "accepts controller parameters from the discount endpoint" do
    products = ActionController::Parameters.new(products_data)

    result = OfferCodeDiscountComputingService.new(offer_code.code, products).process

    expect(result[:products_data]).to have_key(product.unique_permalink)
    expect(result[:error_code]).to be_nil
  end

  it "does not return an invalid error_code in result when offer code amount is 0 cents" do
    result = OfferCodeDiscountComputingService.new(zero_cents_discount_code.code, products_data).process

    expect(result[:error_code]).to be_nil
  end

  it "does not return an invalid error_code in result when offer code amount is 0%" do
    result = OfferCodeDiscountComputingService.new(zero_percent_discount_code.code, products_data).process

    expect(result[:error_code]).to be_nil
  end

  describe "fixed-amount codes apply once per cart" do
    let(:fixed_code) do
      create(:universal_offer_code, user: seller, amount_percentage: nil, once_per_cart: true,
                                    amount_cents: 500, currency_type: product.price_currency_type)
    end

    # The flag is the whole compatibility story: every fixed-amount code that exists today
    # is off, so nothing an existing seller has configured changes behaviour on deploy.
    it "leaves an opted-out fixed-amount code deducting on every line" do
      opted_out = create(:universal_offer_code, user: seller, amount_percentage: nil,
                                                amount_cents: 500, currency_type: product.price_currency_type)
      expect(opted_out.once_per_cart?).to be(false)

      result = OfferCodeDiscountComputingService.new(opted_out.code, products_data).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data].values.count { _1[:discount][:cents].positive? }).to eq(2)
    end

    # Keep the configured amount with every covered line so a cart edit can move the allocation.
    # `cents` still marks the original winner for clients that have not learned that rule yet.
    it "charges the discount on one line but reports coverage for every eligible line" do
      result = OfferCodeDiscountComputingService.new(fixed_code.code, products_data).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data].size).to eq(2)
      expect(result[:products_data].values.count { _1[:discount][:cents].positive? }).to eq(1)
      expect(result[:products_data].values.count { _1[:discount][:cents].zero? }).to eq(1)
      expect(result[:products_data].values).to all(satisfy { _1[:discount][:once_per_cart] })
      expect(result[:products_data].values).to all(satisfy { _1[:discount][:once_per_cart_amount_cents] == 500 })
    end

    it "spends one use regardless of cart breadth, so a capped code survives a wide cart" do
      # The reported bug: cap 6, 18 cart lines -> whole cart rejected as "expired".
      fixed_code.update_attribute(:max_purchase_count, 1)

      result = OfferCodeDiscountComputingService.new(fixed_code.code, products_data).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data].values.count { _1[:discount][:cents].positive? }).to eq(1)
    end

    it "still reports sold_out when no uses remain at all" do
      fixed_code.update_attribute(:max_purchase_count, 0)

      result = OfferCodeDiscountComputingService.new(fixed_code.code, products_data).process

      expect(result[:error_code]).to eq(:sold_out)
    end

    it "leaves percentage codes applying per line" do
      result = OfferCodeDiscountComputingService.new(universal_offer_code.code, products_data).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data].size).to eq(2)
    end

    # The covered-at-zero branch must still walk cross-sells: an upsell hanging off the
    # skipped line would otherwise vanish from products_data and render at full price.
    it "surfaces cross-sells for lines covered at zero" do
      cross_sell_product1 = create(:product, user: seller, price_cents: 3000)
      cross_sell_product2 = create(:product, user: seller, price_cents: 4000)
      create(:upsell, seller:, product: cross_sell_product1, cross_sell: true, selected_products: [product])
      create(:upsell, seller:, product: cross_sell_product2, cross_sell: true, selected_products: [product2])

      result = OfferCodeDiscountComputingService.new(fixed_code.code, products_data).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data]).to include(cross_sell_product1.unique_permalink, cross_sell_product2.unique_permalink)
    end

    # The spent code covers cross-sells at zero too. Its allocation metadata lets checkout
    # move the amount if the original line leaves without deducting it twice while both remain.
    it "does not grant the fixed amount again on cross-sells once it is spent" do
      cross_sell_product1 = create(:product, user: seller, price_cents: 3000)
      cross_sell_product2 = create(:product, user: seller, price_cents: 4000)
      create(:upsell, seller:, product: cross_sell_product1, cross_sell: true, selected_products: [product])
      create(:upsell, seller:, product: cross_sell_product2, cross_sell: true, selected_products: [product2])

      result = OfferCodeDiscountComputingService.new(fixed_code.code, products_data).process

      expect(result[:products_data].size).to eq(4)
      expect(result[:products_data].values.count { _1[:discount][:cents].positive? }).to eq(1)
      expect(result[:products_data].values).to all(satisfy { _1[:discount][:once_per_cart_amount_cents] == 500 })
    end

    # The winning line can itself be a cross-sell of a later line. The later line's
    # cross-sell pass must not rewrite its allocation, or the cart loses the discount.
    it "keeps the winning line's discount when it is also a cross-sell of a later line" do
      cross_sell_line = create(:product, user: seller, price_cents: 3000)
      create(:upsell, seller:, product: cross_sell_line, cross_sell: true, selected_products: [product])
      products = {
        cross_sell_line.unique_permalink => { quantity: "1", permalink: cross_sell_line.unique_permalink },
        product.unique_permalink => { quantity: "1", permalink: product.unique_permalink },
      }

      result = OfferCodeDiscountComputingService.new(fixed_code.code, products).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data][cross_sell_line.unique_permalink][:discount][:cents]).to eq(500)
      expect(result[:products_data].values.count { _1[:discount][:cents].positive? }).to eq(1)
    end

    # Coverage at zero is not a free pass on line-level eligibility: a later line that
    # doesn't meet minimum_quantity must error as it would if the code weren't spent yet.
    it "enforces minimum quantity on lines covered at zero" do
      fixed_code.update!(minimum_quantity: 2)
      products = {
        product.unique_permalink => { quantity: "2", permalink: product.unique_permalink },
        product2.unique_permalink => { quantity: "1", permalink: product2.unique_permalink },
      }

      result = OfferCodeDiscountComputingService.new(fixed_code.code, products).process

      # A surviving line makes this a partial application, not a fatal error.
      expect(result[:error_code]).to be_nil
      expect(result[:partial_ineligibility_code]).to eq(:unmet_minimum_purchase_quantity)
      expect(result[:products_data].size).to eq(1)
      expect(result[:products_data][product.unique_permalink][:discount][:cents]).to eq(500)
    end

    it "carries the remainder when the first discounted line costs less than the code" do
      cheap = create(:product, user: seller, price_cents: 300)
      dearer = create(:product, user: seller, price_cents: 400)
      products = {
        cheap.unique_permalink => { quantity: "1", permalink: cheap.unique_permalink },
        dearer.unique_permalink => { quantity: "1", permalink: dearer.unique_permalink },
      }

      result = OfferCodeDiscountComputingService.new(fixed_code.code, products).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data].size).to eq(2)
      expect(result[:products_data].values.map { _1[:discount][:cents] }).to eq([300, 200])
      expect(result[:products_data].values).to all(satisfy { _1[:discount][:once_per_cart_amount_cents] == 500 })
    end

    it "carries the amount that would leave a line below the currency minimum" do
      fixed_code.update!(amount_cents: 199)
      cheap = create(:product, user: seller, price_cents: 100)
      dearer = create(:product, user: seller, price_cents: 1000)
      products = {
        cheap.unique_permalink => { quantity: "2", permalink: cheap.unique_permalink, price_cents: 200 },
        dearer.unique_permalink => { quantity: "1", permalink: dearer.unique_permalink, price_cents: 1000 },
      }

      result = OfferCodeDiscountComputingService.new(fixed_code.code, products).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data].values.map { _1[:discount][:cents] }).to eq([101, 98])
    end

    it "splits the amount across duplicate checkout lines after aggregate eligibility" do
      duplicate_lines = {
        "first" => { quantity: "1", permalink: product.unique_permalink, price_cents: 300 },
        "second" => { quantity: "1", permalink: product.unique_permalink, price_cents: 400 }
      }

      result = OfferCodeDiscountComputingService.new(
        fixed_code.code,
        duplicate_lines,
        key_by_input: true
      ).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data].transform_values { _1[:discount][:cents] }).to eq("first" => 300, "second" => 200)
    end

    it "allocates duplicate products in checkout input order" do
      fixed_code.update!(amount_cents: 700)
      interleaved_lines = {
        "first" => { quantity: "1", permalink: product.unique_permalink, price_cents: 300 },
        "middle" => { quantity: "1", permalink: product2.unique_permalink, price_cents: 400 },
        "last" => { quantity: "1", permalink: product.unique_permalink, price_cents: 500 }
      }

      result = OfferCodeDiscountComputingService.new(
        fixed_code.code,
        interleaved_lines,
        key_by_input: true
      ).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data].transform_values { _1[:discount][:cents] }).to eq(
        "first" => 300,
        "middle" => 400,
        "last" => 0
      )
    end
  end

  it "returns sold_out error_code in result when offer code is sold out" do
    universal_offer_code.update_attribute(:max_purchase_count, 0)
    result = OfferCodeDiscountComputingService.new(universal_offer_code.code, products_data).process

    expect(result[:error_code]).to eq(:sold_out)
  end

  it "applies offer code on multiple products when offer code is universal" do
    result = OfferCodeDiscountComputingService.new(universal_offer_code.code, products_data).process

    expect(result[:products_data]).to eq(
      product.unique_permalink => {
        discount: {
          type: "percent",
          percents: universal_offer_code.amount,
          product_ids: nil,
          expires_at: nil,
          minimum_quantity: nil,
          duration_in_billing_cycles: nil,
          minimum_amount_cents: nil,
        },
      },
      product2.unique_permalink => {
        discount: {
          type: "percent",
          percents: universal_offer_code.amount,
          product_ids: nil,
          expires_at: nil,
          minimum_quantity: nil,
          duration_in_billing_cycles: nil,
          minimum_amount_cents: nil,
        },
      },
    )
    expect(result[:error_code]).to eq(nil)
  end

  it "applies offer code on the other products when the offer code is universal with excluded products" do
    universal_offer_code.update!(excluded_products: [product2])
    result = OfferCodeDiscountComputingService.new(universal_offer_code.code, products_data).process

    expect(result[:products_data]).to eq(
      product.unique_permalink => {
        discount: {
          type: "percent",
          percents: universal_offer_code.amount,
          product_ids: nil,
          excluded_product_ids: [product2.external_id],
          expires_at: nil,
          minimum_quantity: nil,
          duration_in_billing_cycles: nil,
          minimum_amount_cents: nil,
        },
      },
    )
    expect(result[:error_code]).to eq(nil)
  end

  it "returns invalid error_code when the universal offer code excludes the only product" do
    universal_offer_code.update!(excluded_products: [product])
    result = OfferCodeDiscountComputingService.new(
      universal_offer_code.code,
      { product.unique_permalink => { quantity: "1", permalink: product.unique_permalink } }
    ).process

    expect(result[:products_data]).to eq({})
    expect(result[:error_code]).to eq(:invalid_offer)
  end

  it "rejects product with quantity greater than the offer code limit when offer code is universal" do
    universal_offer_code.update_attribute(:max_purchase_count, 2)
    result = OfferCodeDiscountComputingService.new(universal_offer_code.code, products_data).process

    expect(result[:products_data]).to eq(
      product2.unique_permalink => {
        discount: {
          type: "percent",
          percents: universal_offer_code.amount,
          product_ids: nil,
          expires_at: nil,
          minimum_quantity: nil,
          duration_in_billing_cycles: nil,
          minimum_amount_cents: nil,
        },
      },
    )
  end

  it "applies offer code on single product in bundle when offer code is not universal" do
    result = OfferCodeDiscountComputingService.new(offer_code.code, products_data).process

    expect(result[:products_data]).to eq(
      product.unique_permalink => {
        discount: {
          type: "percent",
          percents: offer_code.amount,
          product_ids: [product.external_id],
          expires_at: nil,
          minimum_quantity: nil,
          duration_in_billing_cycles: nil,
          minimum_amount_cents: nil,
        },
      },
    )
    expect(result[:error_code]).to eq(nil)
  end

  it "includes the expiration date in the result" do
    offer_code.update!(valid_at: 1.day.ago, expires_at: 1.day.from_now)
    result = OfferCodeDiscountComputingService.new(offer_code.code, products_data).process

    expect(result[:products_data]).to eq(
      product.unique_permalink => {
        discount: {
          type: "percent",
          percents: offer_code.amount,
          product_ids: [product.external_id],
          expires_at: offer_code.expires_at,
          minimum_quantity: nil,
          duration_in_billing_cycles: nil,
          minimum_amount_cents: nil,
        },
      },
    )
    expect(result[:error_code]).to eq(nil)
  end

  it "includes the minimum quantity in the result" do
    offer_code.update!(minimum_quantity: 2)
    result = OfferCodeDiscountComputingService.new(offer_code.code, products_data).process

    expect(result[:products_data]).to eq(
      product.unique_permalink => {
        discount: {
          type: "percent",
          percents: offer_code.amount,
          product_ids: [product.external_id],
          expires_at: offer_code.expires_at,
          minimum_quantity: 2,
          duration_in_billing_cycles: nil,
          minimum_amount_cents: nil,
        },
      },
    )
    expect(result[:error_code]).to eq(nil)
  end

  it "includes the duration in the result" do
    offer_code.update!(duration_in_billing_cycles: 1)
    result = OfferCodeDiscountComputingService.new(offer_code.code, products_data).process

    expect(result[:products_data]).to eq(
      product.unique_permalink => {
        discount: {
          type: "percent",
          percents: offer_code.amount,
          product_ids: [product.external_id],
          expires_at: offer_code.expires_at,
          minimum_quantity: nil,
          duration_in_billing_cycles: 1,
          duration_offer_code_id: offer_code.external_id,
          minimum_amount_cents: nil,
        },
      },
    )
    expect(result[:error_code]).to eq(nil)
  end

  it "rejects product with quantity greater than the offer code limit when offer code is not universal" do
    offer_code.update_attribute(:max_purchase_count, 2)
    result = OfferCodeDiscountComputingService.new(offer_code.code, products_data).process

    expect(result[:products_data]).to eq({})
    expect(result[:error_code]).to eq(:insufficient_times_of_use)
  end

  describe "partial application when the cart is wider than the remaining uses" do
    let(:products) { create_list(:product, 3, user: seller, price_cents: 2000, price_currency_type: "usd") }
    let(:one_each) do
      products.to_h { [it.unique_permalink, { quantity: "1", permalink: it.unique_permalink }] }
    end

    before { universal_offer_code.update!(max_purchase_count: 2) }

    it "discounts the lines that fit, reports the skipped reason, and does not error" do
      result = OfferCodeDiscountComputingService.new(universal_offer_code.code, one_each).process

      expect(result[:products_data].size).to eq(2)
      expect(result[:error_code]).to be_nil
      expect(result[:partial_ineligibility_code]).to eq(:sold_out)
    end

    it "consumes uses in cart order, leaving the later lines undiscounted" do
      result = OfferCodeDiscountComputingService.new(universal_offer_code.code, one_each).process

      expect(result[:products_data].keys).to eq(products.first(2).map(&:unique_permalink))
      expect(result[:error_code]).to be_nil
    end

    it "errors only when no line fits" do
      universal_offer_code.update!(max_purchase_count: 0)
      result = OfferCodeDiscountComputingService.new(universal_offer_code.code, one_each).process

      expect(result[:products_data]).to eq({})
      expect(result[:error_code]).to eq(:sold_out)
      expect(result).to have_key(:partial_ineligibility_code)
      expect(result[:partial_ineligibility_code]).to be_nil
    end

    it "reports no partial code when every line fits" do
      universal_offer_code.update!(max_purchase_count: 3)
      result = OfferCodeDiscountComputingService.new(universal_offer_code.code, one_each).process

      expect(result[:products_data].size).to eq(3)
      expect(result[:error_code]).to be_nil
      # have_key, not just nil: on the pre-fix service the key is absent entirely,
      # which would read as nil and let this example pass either way.
      expect(result).to have_key(:partial_ineligibility_code)
      expect(result[:partial_ineligibility_code]).to be_nil
    end

    it "honours cart order even when it differs from the products' creation order" do
      reversed = products.reverse.to_h { [it.unique_permalink, { quantity: "1", permalink: it.unique_permalink }] }

      result = OfferCodeDiscountComputingService.new(universal_offer_code.code, reversed).process

      expect(result[:products_data].keys).to eq(products.reverse.first(2).map(&:unique_permalink))
    end

    it "counts uses per unit, not per line, so one over-quantity line can exhaust the code" do
      universal_offer_code.update!(max_purchase_count: 2)
      three_of_one = { products.first.unique_permalink => { quantity: "3", permalink: products.first.unique_permalink } }

      result = OfferCodeDiscountComputingService.new(universal_offer_code.code, three_of_one).process

      expect(result[:products_data]).to eq({})
      expect(result[:error_code]).to eq(:insufficient_times_of_use)
    end

    it "never quotes more uses than the code has left, so the charge-time cross-line check agrees" do
      universal_offer_code.update!(max_purchase_count: 2)
      mixed = products.to_h { [it.unique_permalink, { quantity: "2", permalink: it.unique_permalink }] }

      result = OfferCodeDiscountComputingService.new(universal_offer_code.code, mixed).process

      # Purchase.validate_offer_code_usage_across_line_items fails the whole group when
      # the discounted lines' quantities exceed quantity_left. Keep this invariant or a
      # buyer sees a partial discount and then gets blocked at checkout.
      quoted_quantity = result[:products_data].keys.sum { mixed[it][:quantity].to_i }
      expect(quoted_quantity).to be <= universal_offer_code.quantity_left
    end

    it "keeps an unmet-minimum line from poisoning the lines that qualify" do
      universal_offer_code.update!(max_purchase_count: nil, minimum_quantity: 2)
      mixed = one_each.dup
      mixed[products.first.unique_permalink] = { quantity: "2", permalink: products.first.unique_permalink }

      result = OfferCodeDiscountComputingService.new(universal_offer_code.code, mixed).process

      expect(result[:products_data].keys).to eq([products.first.unique_permalink])
      expect(result[:error_code]).to be_nil
      expect(result[:partial_ineligibility_code]).to eq(:unmet_minimum_purchase_quantity)
    end
  end

  context "when offer code is not yet valid" do
    before do
      offer_code.update!(valid_at: 1.years.from_now)
    end

    it "returns inactive error code" do
      result = OfferCodeDiscountComputingService.new(offer_code.code, products_data).process

      expect(result[:error_code]).to eq(:inactive)
      expect(result[:products_data]).to eq({})
    end
  end

  context "when the user has multiple offer codes with the same name" do
    let(:shared_code_name) { "MULTIPRODUCT" }
    let!(:offer_code_for_product1) do
      create(
        :offer_code,
        user: seller,
        code: shared_code_name,
        products: [product],
        amount_percentage: 30,
        amount_cents: nil,
        currency_type: product.price_currency_type
      )
    end
    let!(:offer_code_for_product2) do
      create(
        :offer_code,
        user: seller,
        code: shared_code_name,
        products: [product2],
        amount_percentage: 50,
        amount_cents: nil,
        currency_type: product2.price_currency_type
        )
    end

    it "applies the correct offer code to each product based on product applicability" do
      result = OfferCodeDiscountComputingService.new(shared_code_name, products_data).process

      expect(result[:products_data]).to eq(
        product.unique_permalink => {
          discount: {
            product_ids: [product.external_id],
            **offer_code_for_product1.discount,
          },
        },
        product2.unique_permalink => {
          discount: {
            product_ids: [product2.external_id],
            **offer_code_for_product2.discount,
          },
        },
      )
      expect(result[:error_code]).to be_nil
    end
  end

  context "when the code exists but doesn't apply to this product" do
    let!(:offer_code_for_product2) do
      create(
        :offer_code,
        user: seller,
        code: "PRODUCT2",
        products: [product2],
        amount_percentage: 30,
        amount_cents: nil,
        currency_type: product.price_currency_type
      )
    end

    it "returns no discount" do
      result = OfferCodeDiscountComputingService
        .new(offer_code_for_product2.code, {
               product.unique_permalink => { quantity: "3", permalink: product.unique_permalink },
             })
        .process

      expect(result).to eq(error_code: :invalid_offer, products_data: {}, partial_ineligibility_code: nil)
    end
  end

  context "when offer code is expired" do
    before do
      offer_code.update!(valid_at: 2.years.ago, expires_at: 1.year.ago)
    end

    it "returns inactive error code" do
      result = OfferCodeDiscountComputingService.new(offer_code.code, products_data).process

      expect(result[:error_code]).to eq(:inactive)
      expect(result[:products_data]).to eq({})
    end
  end

  context "when an offer code's minimum quantity is unmet" do
    before do
      offer_code.update!(minimum_quantity: 5)
    end

    it "returns insufficient quantity error code" do
      result = OfferCodeDiscountComputingService.new(offer_code.code, products_data).process

      expect(result[:error_code]).to eq(:unmet_minimum_purchase_quantity)
      expect(result[:products_data]).to eq({})
    end
  end

  context "when product has cross-sells" do
    let(:cross_sell_product1) { create(:product, user: seller, price_cents: 3000) }
    let(:cross_sell_product2) { create(:product, user: seller, price_cents: 4000) }
    let(:additive_cross_sell_product) { create(:product, user: seller, price_cents: 5000) }
    let!(:replacement_cross_sell1) do
      create(:upsell,
             seller: seller,
             product: cross_sell_product1,
             cross_sell: true,
             replace_selected_products: true,
             selected_products: [product]
      )
    end
    let!(:replacement_cross_sell2) do
      create(:upsell,
             seller: seller,
             product: cross_sell_product2,
             cross_sell: true,
             replace_selected_products: true,
             selected_products: [product]
      )
    end
    let!(:additive_cross_sell) do
      create(:upsell,
             seller: seller,
             product: additive_cross_sell_product,
             cross_sell: true,
             replace_selected_products: false,
             selected_products: [product]
      )
    end

    context "universal offer code" do
      let(:universal_offer_code_for_cross_sells) { create(:universal_offer_code, user: seller, amount_percentage: 50, amount_cents: nil, currency_type: "usd") }

      it "keeps checkout allocations keyed only by submitted lines" do
        products = {
          "line-item" => { quantity: "1", permalink: product.unique_permalink },
        }

        result = OfferCodeDiscountComputingService.new(
          universal_offer_code_for_cross_sells.code,
          products,
          key_by_input: true
        ).process

        expect(result[:products_data].keys).to eq(["line-item"])
      end

      it "applies discount to main product and all applicable cross-sells" do
        result = OfferCodeDiscountComputingService.new(universal_offer_code_for_cross_sells.code, products_data).process

        expect(result[:products_data]).to include(
          product.unique_permalink => {
            discount: hash_including(
              type: "percent",
              percents: 50
            )
          },
          cross_sell_product1.unique_permalink => {
            discount: hash_including(
              type: "percent",
              percents: 50
            )
          },
          cross_sell_product2.unique_permalink => {
            discount: hash_including(
              type: "percent",
              percents: 50
            )
          }
        )
        expect(result[:products_data]).to include(
          additive_cross_sell.product.unique_permalink => {
            discount: hash_including(
              type: "percent",
              percents: 50
            )
          }
        )
        expect(result[:error_code]).to be_nil
      end
    end

    context "product-specific offer code" do
      let(:shared_code_name) { "SHAREDCODE" }
      let!(:offer_for_product) do
        create(
          :offer_code,
          user: seller,
          code: shared_code_name,
          products: [product],
          amount_percentage: 25,
          amount_cents: nil,
          currency_type: "usd"
        )
      end
      let!(:offer_for_cross_sell1) do
        create(
          :offer_code,
          user: seller,
          code: shared_code_name,
          products: [cross_sell_product1],
          amount_percentage: 50,
          amount_cents: nil,
          currency_type: "usd"
        )
      end

      it "applies corresponding offer code to applicable products including cross-sells" do
        result = OfferCodeDiscountComputingService.new(shared_code_name, products_data).process

        expect(result[:products_data]).to include(
          product.unique_permalink => {
            discount: hash_including(
              type: "percent",
              percents: 25
            )
          },
          cross_sell_product1.unique_permalink => {
            discount: hash_including(
              type: "percent",
              percents: 50
            )
          }
        )
        expect(result[:products_data]).not_to include(cross_sell_product2.unique_permalink)
        expect(result[:products_data]).not_to include(additive_cross_sell_product.unique_permalink)
        expect(result[:error_code]).to be_nil
      end
    end

    context "existing-customer-only cross-sell offer code" do
      let(:shared_code_name) { "EXISTINGCROSS" }
      let(:buyer) { create(:user) }
      let(:owned_product) { create(:product, user: seller) }
      let!(:offer_for_product) do
        create(
          :offer_code,
          user: seller,
          code: shared_code_name,
          products: [product],
          amount_percentage: 25,
          amount_cents: nil,
          currency_type: "usd"
        )
      end

      it "uses the buyer-resolved tier discount for applicable cross-sells" do
        create(:purchase, purchaser: buyer, link: owned_product, seller:, price_cents: owned_product.price_cents, created_at: 13.months.ago)
        create(
          :offer_code,
          user: seller,
          code: shared_code_name,
          products: [cross_sell_product1],
          ownership_products: [owned_product],
          existing_customers_only: true,
          amount_cents: nil,
          amount_percentage: 0,
          currency_type: nil,
          ownership_duration_tiers: [
            { "months" => 0, "amount_percentage" => 0 },
            { "months" => 12, "amount_percentage" => 50 },
          ]
        )

        result = OfferCodeDiscountComputingService.new(shared_code_name, products_data, buyer:).process

        expect(result[:products_data][product.unique_permalink][:discount]).to include(type: "percent", percents: 25)
        expect(result[:products_data][cross_sell_product1.unique_permalink][:discount]).to include(type: "percent", percents: 50)
        expect(result[:error_code]).to be_nil
      end

      it "skips cross-sell discounts when the buyer does not qualify" do
        create(
          :offer_code,
          user: seller,
          code: shared_code_name,
          products: [cross_sell_product1],
          ownership_products: [owned_product],
          existing_customers_only: true,
          amount_cents: nil,
          amount_percentage: 25,
          currency_type: nil
        )

        result = OfferCodeDiscountComputingService.new(shared_code_name, products_data, buyer:).process

        expect(result[:products_data]).to include(product.unique_permalink)
        expect(result[:products_data]).not_to include(cross_sell_product1.unique_permalink)
        expect(result[:error_code]).to be_nil
      end
    end
  end

  describe "existing-customer-only offer codes" do
    let(:owned_product) { product }
    let(:buyer) { create(:user) }
    let(:offer_code) do
      create(:offer_code,
             user: seller,
             products: [product],
             ownership_products: [owned_product],
             existing_customers_only: true,
             amount_cents: nil,
             amount_percentage: 25,
             currency_type: nil)
    end
    let(:products_data) do
      { product.unique_permalink => { quantity: "1", permalink: product.unique_permalink } }
    end

    it "rejects redemption with :not_existing_customer when the buyer has no qualifying purchase" do
      result = OfferCodeDiscountComputingService.new(offer_code.code, products_data, buyer:).process
      expect(result[:error_code]).to eq(:not_existing_customer)
    end

    it "rejects redemption with :not_existing_customer when buyer is nil" do
      result = OfferCodeDiscountComputingService.new(offer_code.code, products_data, buyer: nil).process
      expect(result[:error_code]).to eq(:not_existing_customer)
    end

    it "applies the discount when the buyer owns a required product" do
      create(:purchase, purchaser: buyer, link: owned_product, seller:, price_cents: owned_product.price_cents)
      result = OfferCodeDiscountComputingService.new(offer_code.code, products_data, buyer:).process
      expect(result[:error_code]).to be_nil
      expect(result[:products_data][product.unique_permalink][:discount]).to include(type: "percent", percents: 25, existing_customers_only: true)
    end

    it "includes the gift rate alongside the owner's rate" do
      offer_code.update!(
        existing_customers_only: false,
        ownership_duration_tiers: [
          { "months" => 0, "amount_percentage" => 10 },
          { "months" => 6, "amount_percentage" => 30 },
        ]
      )
      create(:purchase, purchaser: buyer, link: owned_product, seller:, created_at: 8.months.ago)

      result = described_class.new(offer_code.code, products_data, buyer:).process

      expect(result[:products_data][product.unique_permalink][:discount]).to include(percents: 30, gift_percents: 10)
    end

    it "resolves to the matching tier percentage when the code is tiered" do
      offer_code.update!(
        amount_percentage: 0,
        ownership_duration_tiers: [
          { "months" => 0, "amount_percentage" => 10 },
          { "months" => 6, "amount_percentage" => 30 },
        ],
      )
      create(:purchase, purchaser: buyer, link: owned_product, seller:, price_cents: owned_product.price_cents, created_at: 8.months.ago)

      result = OfferCodeDiscountComputingService.new(offer_code.code, products_data, buyer:).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data][product.unique_permalink][:discount]).to include(type: "percent", percents: 30)
    end
  end

  describe "new-customers-only offer codes" do
    let(:buyer) { create(:user) }
    let(:new_customers_code) do
      create(:offer_code,
             user: seller,
             products: [product],
             new_customers_only: true,
             amount_cents: nil,
             amount_percentage: 25,
             currency_type: nil)
    end
    let(:single_product_data) do
      { product.unique_permalink => { quantity: "1", permalink: product.unique_permalink } }
    end

    it "applies the discount for a buyer with no purchase history" do
      result = OfferCodeDiscountComputingService.new(new_customers_code.code, single_product_data, buyer:).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data][product.unique_permalink][:discount]).to include(type: "percent", percents: 25)
    end

    it "rejects redemption with :not_new_customer when the buyer already bought from the seller" do
      other_product = create(:product, user: seller, price_cents: 5_00)
      create(:purchase, purchaser: buyer, link: other_product, seller:, price_cents: 0)

      result = OfferCodeDiscountComputingService.new(new_customers_code.code, single_product_data, buyer:).process

      expect(result[:error_code]).to eq(:not_new_customer)
      expect(result[:products_data]).to be_empty
    end

    # Checkout decides on the email the buyer enters; before that the discount is only tentative.
    it "applies the discount while the buyer is anonymous" do
      create(:purchase, link: create(:product, user: seller), purchaser: nil, email: "repeat.buyer@example.com")

      result = OfferCodeDiscountComputingService.new(new_customers_code.code, single_product_data, buyer: nil).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data][product.unique_permalink][:discount]).to include(type: "percent", percents: 25)
    end

    it "rejects a buyer whose unconfirmed account email matches an earlier guest purchase" do
      unconfirmed_buyer = create(:unconfirmed_user, email: "guest.buyer@example.com")
      create(:purchase, link: create(:product, user: seller), purchaser: nil, email: "Guest.Buyer@Example.com")

      result = OfferCodeDiscountComputingService.new(new_customers_code.code, single_product_data, buyer: unconfirmed_buyer).process

      expect(result[:error_code]).to eq(:not_new_customer)
    end

    it "ignores the buyer's purchases from other sellers" do
      create(:purchase, link: create(:product), purchaser: buyer, email: buyer.email)

      result = OfferCodeDiscountComputingService.new(new_customers_code.code, single_product_data, buyer:).process

      expect(result[:error_code]).to be_nil
    end

    it "discounts every line of a first order from the seller" do
      new_customers_code.update!(products: [product, product2])
      cart = single_product_data.merge(product2.unique_permalink => { quantity: "2", permalink: product2.unique_permalink })

      result = OfferCodeDiscountComputingService.new(new_customers_code.code, cart, buyer:).process

      expect(result[:products_data].keys).to contain_exactly(product.unique_permalink, product2.unique_permalink)
    end
  end

  describe "option scope" do
    let(:category) { create(:variant_category, link: product) }
    let(:tier) { create(:variant, variant_category: category, name: "Basic") }
    let(:other_tier) { create(:variant, variant_category: category, name: "Pro") }
    let(:scoped_code) do
      create(
        :offer_code,
        user: seller,
        products: [product],
        code: "tieronly",
        amount_percentage: 50,
        amount_cents: nil,
        currency_type: product.price_currency_type,
        variants: [tier]
      )
    end

    it "returns the discount with option scope when the preview does not name an option" do
      expect(tier.link_id).to be_nil

      result = described_class.new(
        scoped_code.code,
        { product.unique_permalink => { quantity: "1", permalink: product.unique_permalink } }
      ).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data][product.unique_permalink][:discount][:option_ids_by_product]).to eq({ product.external_id => [tier.external_id] })
    end

    it "rejects a line that names an option outside the scope" do
      result = described_class.new(
        scoped_code.code,
        { "0" => { quantity: "1", permalink: product.unique_permalink, variant_external_id: other_tier.external_id } },
        key_by_input: true
      ).process

      expect(result[:products_data]).to eq({})
      expect(result[:error_code]).to eq(:option_not_eligible)
    end

    it "applies the discount when the line names the scoped option" do
      result = described_class.new(
        scoped_code.code,
        { "0" => { quantity: "1", permalink: product.unique_permalink, variant_external_id: tier.external_id } },
        key_by_input: true
      ).process

      expect(result[:error_code]).to be_nil
      expect(result[:products_data]).to have_key("0")
    end

    [false, true].each do |key_by_input|
      it "reports skipped options with key_by_input=#{key_by_input}" do
        result = described_class.new(
          scoped_code.code,
          {
            "0" => { quantity: "1", permalink: product.unique_permalink, variant_external_id: other_tier.external_id },
            "1" => { quantity: "1", permalink: product.unique_permalink, variant_external_id: tier.external_id },
          },
          key_by_input:
        ).process
        expect(result[:error_code]).to be_nil
        expect(result[:products_data].keys).to eq([key_by_input ? "1" : product.unique_permalink])
        expect(result[:partial_ineligibility_code]).to eq(:option_not_eligible)
      end
    end

    it "rejects an explicitly empty option but preserves unconfigured previews" do
      result = described_class.new(scoped_code.code, {
                                     "0" => { quantity: "1", permalink: product.unique_permalink, variant_external_id: "" }
                                   }).process
      expect(result[:error_code]).to eq(:option_not_eligible)
    end

    it "still limits a sku when the line names one" do
      sku = create(:sku, link: product)
      other_sku = create(:sku, link: product, name: "Small")
      code = create(
        :offer_code,
        user: seller,
        products: [product],
        code: "skuonly",
        amount_percentage: 50,
        amount_cents: nil,
        currency_type: product.price_currency_type,
        variants: [sku]
      )

      rejected = described_class.new(
        code.code,
        { "0" => { quantity: "1", permalink: product.unique_permalink, variant_external_id: other_sku.external_id } },
        key_by_input: true
      ).process
      expect(rejected[:error_code]).to eq(:option_not_eligible)

      applied = described_class.new(
        code.code,
        { "0" => { quantity: "1", permalink: product.unique_permalink, variant_external_id: sku.external_id } },
        key_by_input: true
      ).process
      expect(applied[:error_code]).to be_nil
    end

    it "keeps the product restricted after every scoped option is deleted" do
      scoped_code
      tier.mark_deleted!

      preview = described_class.new(
        scoped_code.code,
        { product.unique_permalink => { quantity: "1", permalink: product.unique_permalink } }
      ).process
      expect(preview[:error_code]).to be_nil
      expect(preview[:products_data][product.unique_permalink][:discount][:option_ids_by_product]).to eq({ product.external_id => [tier.external_id] })

      applied = described_class.new(
        scoped_code.code,
        { "0" => { quantity: "1", permalink: product.unique_permalink, variant_external_id: other_tier.external_id } },
        key_by_input: true
      ).process
      expect(applied[:error_code]).to eq(:option_not_eligible)
    end

    it "keeps the remaining live option limited after another scoped option is deleted" do
      scoped_code.variants << other_tier
      tier.mark_deleted!
      third = create(:variant, variant_category: category, name: "Team")

      preview = described_class.new(
        scoped_code.code,
        { product.unique_permalink => { quantity: "1", permalink: product.unique_permalink } }
      ).process
      expect(preview[:products_data][product.unique_permalink][:discount][:option_ids_by_product]).to eq({ product.external_id => [tier.external_id, other_tier.external_id] })

      rejected = described_class.new(
        scoped_code.code,
        { "0" => { quantity: "1", permalink: product.unique_permalink, variant_external_id: third.external_id } },
        key_by_input: true
      ).process
      expect(rejected[:error_code]).to eq(:option_not_eligible)
    end
  end
end
