import { describe, expect, it } from "vitest";

import type { Discount } from "$app/parsers/checkout";

import {
  cartItemsForRetry,
  getDiscountedPrice,
  getLuluProductNames,
  getSupportsPaypal,
  hasFreeTrial,
} from "$app/components/Checkout/cartState";
import type { CartItem, CartState, Product } from "$app/components/Checkout/cartState";

const product: Product = {
  id: "product-id",
  permalink: "product",
  name: "Product",
  creator: { id: "seller-id", name: "Seller", profile_url: "#", avatar_url: "" },
  url: "#",
  thumbnail_url: null,
  currency_code: "usd",
  price_cents: 1_000,
  quantity_remaining: null,
  pwyw: null,
  installment_plan: null,
  is_preorder: false,
  is_tiered_membership: false,
  is_legacy_subscription: false,
  is_multiseat_license: false,
  is_quantity_enabled: false,
  free_trial: null,
  options: [],
  recurrences: null,
  duration_in_months: null,
  native_type: "digital",
  custom_fields: [],
  require_shipping: false,
  supports_paypal: null,
  paypal_card_funding_disabled: false,
  has_offer_codes: true,
  has_tipping_enabled: false,
  analytics: { google_analytics_id: null, facebook_pixel_id: null, tiktok_pixel_id: null, free_sales: false },
  exchange_rate: 1,
  rental: null,
  shippable_country_codes: [],
  ppp_details: null,
  upsell: null,
  cross_sells: [],
  archived: false,
  can_gift: false,
  bundle_products: [],
};

const item: CartItem = {
  price: 1_000,
  quantity: 2,
  product,
  recurrence: null,
  option_id: null,
  recommended_by: null,
  affiliate_id: null,
  rent: false,
  url_parameters: {},
  referrer: "",
  recommender_model_name: null,
  call_start_time: null,
  pay_in_installments: false,
  force_new_subscription: false,
};

const discountConditions = {
  product_ids: null,
  expires_at: null,
  minimum_quantity: null,
  duration_in_billing_cycles: null,
  minimum_amount_cents: null,
};

const cartWith = (discount: Discount): CartState => ({
  items: [item],
  discountCodes: [{ code: "SAVE", products: { product: discount }, fromUrl: false }],
});

describe("getDiscountedPrice", () => {
  it("uses the zero-month tier on gifts without replacing the owner's discount", () => {
    const cart = cartWith({ type: "percent", percents: 100, gift_percents: 50, ...discountConditions });
    expect(getDiscountedPrice({ ...cart, isGift: true }, item).price).toBe(1_000);
    expect(getDiscountedPrice(cart, item).price).toBe(0);
  });

  it("ignores an owner-only cross-sell when choosing the best gift price", () => {
    const cart = cartWith({ type: "percent", percents: 20, ...discountConditions });
    const accepted = {
      ...item,
      accepted_offer: {
        id: "offer",
        discount: { type: "fixed", cents: 800, existing_customers_only: true, ...discountConditions },
      },
    } satisfies CartItem;
    expect(getDiscountedPrice({ ...cart, items: [accepted], isGift: true }, accepted).price).toBe(1_600);
  });

  it("keeps the price when every scoped option has been deleted", () => {
    const cart = cartWith({
      type: "percent",
      percents: 100,
      ...discountConditions,
      option_ids_by_product: { [product.id]: ["deleted-option"] },
    });
    const selectedItem = { ...item, option_id: "remaining-option" };
    cart.items = [selectedItem];
    expect(getDiscountedPrice(cart, selectedItem).price).toBe(2_000);
    expect(getDiscountedPrice(cart, selectedItem).discount).toBeNull();
  });

  it("does not count ineligible options toward the minimum quantity", () => {
    const cart = cartWith({
      type: "percent",
      percents: 100,
      ...discountConditions,
      minimum_quantity: 2,
      option_ids_by_product: { [product.id]: ["basic"] },
    });
    const eligible = { ...item, quantity: 1, option_id: "basic" };
    cart.items = [eligible, { ...item, quantity: 1, option_id: "team" }];
    expect(getDiscountedPrice(cart, eligible).price).toBe(1_000);
  });

  it("does not count ineligible options toward the minimum amount", () => {
    const cart = cartWith({
      type: "percent",
      percents: 100,
      ...discountConditions,
      minimum_amount_cents: 2_000,
      option_ids_by_product: { [product.id]: ["basic"] },
    });
    const eligible = { ...item, quantity: 1, option_id: "basic" };
    cart.items = [eligible, { ...item, quantity: 1, option_id: "team" }];
    expect(getDiscountedPrice(cart, eligible).price).toBe(1_000);
    expect(getDiscountedPrice(cart, eligible).discount).toBeNull();
  });

  it("does not count another creator's lines toward a universal code's minimum amount", () => {
    const otherProduct: Product = {
      ...product,
      id: "other-product-id",
      permalink: "other-product",
      creator: { ...product.creator, id: "other-seller-id" },
    };
    const sellerLine = { ...item, price: 1_000, quantity: 1 };
    const otherLine = { ...item, product: otherProduct, price: 5_000, quantity: 1 };
    const universalDiscount = {
      type: "percent" as const,
      percents: 30,
      ...discountConditions,
      minimum_amount_cents: 4_100,
    };
    const cart: CartState = {
      items: [sellerLine, otherLine],
      discountCodes: [{ code: "SAVE", products: { product: universalDiscount }, fromUrl: false }],
    };

    expect(getDiscountedPrice(cart, sellerLine).discount).toBeNull();
    expect(getDiscountedPrice(cart, sellerLine).price).toBe(1_000);
  });

  it("allocates a cart discount in stable product order", () => {
    const firstItem = { ...item, price: 500, quantity: 1 };
    const secondProduct = { ...product, id: "second-product-id", permalink: "second-product" };
    const secondItem = { ...item, product: secondProduct, price: 2_000, quantity: 1 };
    const oncePerCartDiscount = { type: "fixed" as const, cents: 1_500, once_per_cart: true, ...discountConditions };
    const cart: CartState = {
      items: [secondItem, firstItem],
      discountCodes: [
        {
          code: "SAVE",
          products: { product: oncePerCartDiscount, "second-product": oncePerCartDiscount },
          fromUrl: false,
        },
      ],
    };

    expect(getDiscountedPrice(cart, firstItem).price).toBe(0);
    expect(getDiscountedPrice(cart, secondItem).price).toBe(1_000);
  });

  it("deducts an order-level fixed discount once across the line quantity", () => {
    const cart = cartWith({ type: "fixed", cents: 100, once_per_cart: true, ...discountConditions });

    expect(getDiscountedPrice(cart, item).price).toBe(1_900);
  });

  it("deducts the cart discount from a multi-quantity PWYW total", () => {
    const pwywItem = { ...item, product: { ...product, pwyw: { suggested_price_cents: null } } };
    const cart = cartWith({ type: "fixed", cents: 100, once_per_cart: true, ...discountConditions });
    cart.items = [pwywItem];

    const result = getDiscountedPrice(cart, pwywItem);

    expect(result.price).toBe(1_900);
    expect(result.discount?.type).toBe("code");
  });

  it("keeps legacy fixed discounts applying once per item", () => {
    const cart = cartWith({ type: "fixed", cents: 100, ...discountConditions });

    expect(getDiscountedPrice(cart, item).price).toBe(1_800);
  });

  it("allocates the discount to only the first line when products repeat", () => {
    const secondItem = { ...item };
    const cart = cartWith({ type: "fixed", cents: 100, once_per_cart: true, ...discountConditions });
    cart.items = [item, secondItem];

    expect(getDiscountedPrice(cart, item).price).toBe(1_900);
    expect(getDiscountedPrice(cart, secondItem).price).toBe(2_000);
  });

  it("combines repeated product quantities when checking the minimum", () => {
    const firstItem = { ...item, quantity: 1 };
    const secondItem = { ...item, quantity: 1 };
    const cart = cartWith({
      type: "fixed",
      cents: 100,
      once_per_cart: true,
      ...discountConditions,
      minimum_quantity: 2,
    });
    cart.items = [firstItem, secondItem];

    expect(getDiscountedPrice(cart, firstItem).price).toBe(900);
    expect(getDiscountedPrice(cart, secondItem).price).toBe(1_000);
  });

  it("allocates matching codes once for each seller", () => {
    const otherProduct = {
      ...product,
      id: "other-product-id",
      permalink: "other-product",
      creator: { ...product.creator, id: "other-seller-id" },
    };
    const otherItem = { ...item, product: otherProduct };
    const discount = {
      type: "fixed" as const,
      cents: 100,
      once_per_cart: true,
      once_per_cart_amount_cents: 100,
      ...discountConditions,
    };
    const cart: CartState = {
      items: [item, otherItem],
      discountCodes: [
        {
          code: "SAVE",
          products: { [product.permalink]: discount, [otherProduct.permalink]: discount },
          fromUrl: false,
        },
      ],
    };

    expect(getDiscountedPrice(cart, item).price).toBe(1_900);
    expect(getDiscountedPrice(cart, otherItem).price).toBe(1_900);
  });

  it("allocates separate product-scoped codes with the same text", () => {
    const secondProduct = { ...product, id: "second-id", permalink: "second" };
    const secondItem = { ...item, product: secondProduct };
    const firstDiscount = {
      type: "fixed" as const,
      cents: 100,
      once_per_cart: true,
      once_per_cart_id: "first-code",
      once_per_cart_amount_cents: 100,
      ...discountConditions,
    };
    const secondDiscount = { ...firstDiscount, once_per_cart_id: "second-code" };
    const cart: CartState = {
      items: [item, secondItem],
      discountCodes: [
        {
          code: "SAVE",
          products: { [product.permalink]: firstDiscount, [secondProduct.permalink]: secondDiscount },
          fromUrl: false,
        },
      ],
    };

    expect(getDiscountedPrice(cart, item).price).toBe(1_900);
    expect(getDiscountedPrice(cart, secondItem).price).toBe(1_900);
  });

  it("moves the configured amount when the original winning line is removed", () => {
    const remainingProduct = { ...product, id: "remaining-id", permalink: "remaining" };
    const remainingItem = { ...item, product: remainingProduct };
    const cart: CartState = {
      items: [remainingItem],
      discountCodes: [
        {
          code: "SAVE",
          products: {
            remaining: {
              type: "fixed",
              cents: 0,
              once_per_cart: true,
              once_per_cart_amount_cents: 100,
              ...discountConditions,
            },
          },
          fromUrl: false,
        },
      ],
    };

    const result = getDiscountedPrice(cart, remainingItem);
    const effectiveDiscount = result.discount?.type === "code" ? result.discount.value : null;

    expect(result.price).toBe(1_900);
    expect(effectiveDiscount?.type === "fixed" ? effectiveDiscount.cents : null).toBe(100);
  });

  it("carries a cart-level discount across lines when the first line cannot absorb it", () => {
    const secondProduct = { ...product, id: "second-id", permalink: "second" };
    const firstItem = { ...item, price: 1_000, quantity: 1 };
    const secondItem = { ...item, price: 1_000, quantity: 1, product: secondProduct };
    const discount = {
      type: "fixed" as const,
      cents: 1_500,
      once_per_cart: true,
      once_per_cart_amount_cents: 1_500,
      ...discountConditions,
    };
    const cart: CartState = {
      items: [firstItem, secondItem],
      discountCodes: [{ code: "SAVE", products: { product: discount, second: discount }, fromUrl: false }],
    };

    const firstResult = getDiscountedPrice(cart, firstItem);
    const secondResult = getDiscountedPrice(cart, secondItem);

    expect(firstResult.price).toBe(0);
    expect(secondResult.price).toBe(500);
    expect(
      firstResult.discount?.type === "code" && firstResult.discount.value.type === "fixed"
        ? firstResult.discount.value.cents
        : null,
    ).toBe(1_000);
    expect(
      secondResult.discount?.type === "code" && secondResult.discount.value.type === "fixed"
        ? secondResult.discount.value.cents
        : null,
    ).toBe(500);
  });

  it("does not submit the code from a covered line that received no allocation", () => {
    const secondProduct = { ...product, id: "second-id", permalink: "second" };
    const secondItem = { ...item, product: secondProduct };
    const cart: CartState = {
      items: [item, secondItem],
      discountCodes: [
        {
          code: "SAVE",
          products: {
            product: {
              type: "fixed",
              cents: 100,
              once_per_cart: true,
              once_per_cart_amount_cents: 100,
              ...discountConditions,
            },
            second: {
              type: "fixed",
              cents: 0,
              once_per_cart: true,
              once_per_cart_amount_cents: 100,
              ...discountConditions,
            },
          },
          fromUrl: false,
        },
      ],
    };

    expect(getDiscountedPrice(cart, secondItem)).toEqual({ discount: null, price: 2_000 });
  });

  it("moves the allocation when the first covered line no longer meets the minimum quantity", () => {
    const secondProduct = { ...product, id: "second-id", permalink: "second" };
    const firstItem = { ...item, quantity: 1 };
    const secondItem = { ...item, quantity: 2, product: secondProduct };
    const discount = {
      type: "fixed" as const,
      cents: 100,
      once_per_cart: true,
      once_per_cart_amount_cents: 100,
      ...discountConditions,
      minimum_quantity: 2,
    };
    const cart: CartState = {
      items: [firstItem, secondItem],
      discountCodes: [
        {
          code: "SAVE",
          products: { product: discount, second: { ...discount, cents: 0 } },
          fromUrl: false,
        },
      ],
    };

    expect(getDiscountedPrice(cart, firstItem)).toEqual({ discount: null, price: 1_000 });
    expect(getDiscountedPrice(cart, secondItem).price).toBe(1_900);
  });

  it("moves the allocation when a cross-sell discount wins on the first covered line", () => {
    const secondProduct = { ...product, id: "second-id", permalink: "second" };
    const firstItem = {
      ...item,
      accepted_offer: {
        id: "upsell",
        discount: { type: "fixed" as const, cents: 200, ...discountConditions },
      },
    };
    const secondItem = { ...item, product: secondProduct };
    const discount = {
      type: "fixed" as const,
      cents: 100,
      once_per_cart: true,
      once_per_cart_amount_cents: 100,
      ...discountConditions,
    };
    const cart: CartState = {
      items: [firstItem, secondItem],
      discountCodes: [{ code: "SAVE", products: { product: discount, second: discount }, fromUrl: false }],
    };

    expect(getDiscountedPrice(cart, firstItem).price).toBe(1_600);
    expect(getDiscountedPrice(cart, secondItem).price).toBe(1_900);
  });

  it("allocates the cart discount away from a smaller accepted-offer discount", () => {
    const secondProduct = { ...product, id: "second-id", permalink: "second" };
    const firstItem = {
      ...item,
      price: 1_000,
      quantity: 1,
      accepted_offer: {
        id: "upsell",
        discount: { type: "fixed" as const, cents: 200, ...discountConditions },
      },
    };
    const secondItem = { ...item, price: 1_000, quantity: 1, product: secondProduct };
    const discount = {
      type: "fixed" as const,
      cents: 500,
      once_per_cart: true,
      once_per_cart_amount_cents: 500,
      ...discountConditions,
    };
    const cart: CartState = {
      items: [firstItem, secondItem],
      discountCodes: [{ code: "SAVE", products: { product: discount, second: discount }, fromUrl: false }],
    };

    expect(getDiscountedPrice(cart, firstItem).price).toBe(800);
    expect(getDiscountedPrice(cart, secondItem).price).toBe(500);
  });

  it("moves the allocation when PPP wins on the first covered line", () => {
    const firstProduct = { ...product, ppp_details: { country: "US", factor: 0.5, minimum_price: 0 } };
    const secondProduct = { ...product, id: "second-id", permalink: "second" };
    const firstItem = { ...item, product: firstProduct };
    const secondItem = { ...item, product: secondProduct };
    const discount = {
      type: "fixed" as const,
      cents: 100,
      once_per_cart: true,
      once_per_cart_amount_cents: 100,
      ...discountConditions,
    };
    const cart: CartState = {
      items: [firstItem, secondItem],
      discountCodes: [{ code: "SAVE", products: { product: discount, second: discount }, fromUrl: false }],
    };

    expect(getDiscountedPrice(cart, firstItem).price).toBe(1_000);
    expect(getDiscountedPrice(cart, secondItem).price).toBe(1_900);
  });

  it("does not move the allocation for rejected PPP", () => {
    const firstProduct = { ...product, ppp_details: { country: "US", factor: 0.5, minimum_price: 0 } };
    const secondProduct = { ...product, id: "second-id", permalink: "second" };
    const firstItem = { ...item, price: 1_000, quantity: 1, product: firstProduct };
    const secondItem = { ...item, price: 1_000, quantity: 1, product: secondProduct };
    const discount = {
      type: "fixed" as const,
      cents: 100,
      once_per_cart: true,
      once_per_cart_amount_cents: 100,
      ...discountConditions,
    };
    const cart: CartState = {
      items: [firstItem, secondItem],
      discountCodes: [{ code: "SAVE", products: { product: discount, second: discount }, fromUrl: false }],
      rejectPppDiscount: true,
    };

    expect(getDiscountedPrice(cart, firstItem).price).toBe(900);
    expect(getDiscountedPrice(cart, secondItem).price).toBe(1_000);
  });

  it("allocates the cart discount where it saves more than PPP", () => {
    const firstProduct = { ...product, ppp_details: { country: "US", factor: 0.8, minimum_price: 0 } };
    const secondProduct = { ...product, id: "second-id", permalink: "second" };
    const firstItem = { ...item, price: 1_000, quantity: 1, product: firstProduct };
    const secondItem = { ...item, price: 1_000, quantity: 1, product: secondProduct };
    const discount = {
      type: "fixed" as const,
      cents: 500,
      once_per_cart: true,
      once_per_cart_amount_cents: 500,
      ...discountConditions,
    };
    const cart: CartState = {
      items: [firstItem, secondItem],
      discountCodes: [{ code: "SAVE", products: { product: discount, second: discount }, fromUrl: false }],
    };

    expect(getDiscountedPrice(cart, firstItem)).toEqual({ discount: { type: "ppp" }, price: 800 });
    expect(getDiscountedPrice(cart, secondItem).price).toBe(500);
  });

  it("moves the allocation when another code wins on the first covered line", () => {
    const secondProduct = { ...product, id: "second-id", permalink: "second" };
    const firstItem = { ...item, quantity: 1 };
    const secondItem = { ...item, quantity: 1, product: secondProduct };
    const cartDiscount = {
      type: "fixed" as const,
      cents: 500,
      once_per_cart: true,
      once_per_cart_amount_cents: 500,
      ...discountConditions,
    };
    const cart: CartState = {
      items: [firstItem, secondItem],
      discountCodes: [
        { code: "CART", products: { product: cartDiscount, second: cartDiscount }, fromUrl: false },
        {
          code: "PRODUCT",
          products: { product: { type: "fixed", cents: 800, ...discountConditions } },
          fromUrl: false,
        },
      ],
    };

    expect(getDiscountedPrice(cart, firstItem).price).toBe(200);
    expect(getDiscountedPrice(cart, secondItem).price).toBe(500);
  });

  it("carries the discount left by the currency minimum onto the next line", () => {
    const secondProduct = { ...product, id: "second-id", permalink: "second" };
    const firstItem = { ...item, price: 100, quantity: 2 };
    const secondItem = { ...item, price: 1_000, quantity: 1, product: secondProduct };
    const discount = {
      type: "fixed" as const,
      cents: 199,
      once_per_cart: true,
      once_per_cart_amount_cents: 199,
      ...discountConditions,
    };
    const cart: CartState = {
      items: [firstItem, secondItem],
      discountCodes: [{ code: "SAVE", products: { product: discount, second: discount }, fromUrl: false }],
    };

    expect(getDiscountedPrice(cart, firstItem).price).toBe(99);
    expect(getDiscountedPrice(cart, secondItem).price).toBe(902);
  });

  it("keeps the allocation when pricing a copied cart item", () => {
    const cart = cartWith({
      type: "fixed",
      cents: 100,
      once_per_cart: true,
      once_per_cart_amount_cents: 100,
      ...discountConditions,
    });
    const copiedItem = { ...item, option_id: "offered-option" };

    expect(getDiscountedPrice(cart, copiedItem, item).price).toBe(1_900);
  });

  it("uses the offered option price when pricing a copied cart item", () => {
    const currentItem = { ...item, price: 1_000, quantity: 1 };
    const cart: CartState = {
      items: [currentItem],
      discountCodes: [
        {
          code: "SAVE",
          products: {
            product: {
              type: "fixed",
              cents: 1_500,
              once_per_cart: true,
              once_per_cart_amount_cents: 1_500,
              ...discountConditions,
            },
          },
          fromUrl: false,
        },
      ],
    };
    const offeredItem = { ...currentItem, price: 2_000, option_id: "offered-option" };

    expect(getDiscountedPrice(cart, offeredItem, currentItem).price).toBe(500);
  });

  it("prices an additive cross-sell in stable product order", () => {
    const crossSellProduct = { ...product, id: "cross-sell-id", permalink: "cross-sell" };
    const currentItem = { ...item, price: 1_000, quantity: 1 };
    const crossSellItem = { ...item, price: 1_000, quantity: 1, product: crossSellProduct };
    const discount = {
      type: "fixed" as const,
      cents: 1_500,
      once_per_cart: true,
      once_per_cart_amount_cents: 1_500,
      ...discountConditions,
    };
    const cart: CartState = {
      items: [currentItem],
      discountCodes: [{ code: "SAVE", products: { product: discount, "cross-sell": discount }, fromUrl: false }],
    };

    expect(getDiscountedPrice(cart, crossSellItem).price).toBe(0);
  });

  it("keeps the source identity when pricing a copy of the second duplicate line", () => {
    const firstItem = {
      ...item,
      option_id: "first-option",
      accepted_offer: {
        id: "upsell",
        discount: { type: "fixed" as const, cents: 200, ...discountConditions },
      },
    };
    const secondItem = { ...item, option_id: "second-option" };
    const cart = cartWith({
      type: "fixed",
      cents: 100,
      once_per_cart: true,
      once_per_cart_amount_cents: 100,
      ...discountConditions,
    });
    cart.items = [firstItem, secondItem];
    const copiedItem = { ...secondItem, option_id: "offered-option" };

    expect(getDiscountedPrice(cart, copiedItem, secondItem).price).toBe(1_900);
  });
});

describe("cartItemsForRetry", () => {
  const triggering: CartItem = {
    ...item,
    quantity: 1,
    product: { ...product, id: "triggering", permalink: "triggering" },
  };
  const offered: CartItem = {
    ...item,
    quantity: 1,
    product: { ...product, id: "offered", permalink: "offered" },
    accepted_offer: { id: "cross-sell", original_product_id: "triggering" },
  };
  const refused = (error_code: string | null = null) => ({
    success: false as const,
    error_message: "Your card was declined.",
    name: null,
    formatted_price: null,
    error_code,
    is_tax_mismatch: false,
    card_country: null,
    ip_country: null,
    updated_product: null,
  });

  it("keeps the accepted offer when the line that triggered it is retried too", () => {
    const retried = cartItemsForRetry([
      { item: triggering, result: refused() },
      { item: offered, result: refused() },
    ]);
    expect(retried.map(({ accepted_offer }) => accepted_offer)).toEqual([null, offered.accepted_offer]);
  });

  it("keeps the accepted offer when the triggering product was not part of the payment", () => {
    expect(cartItemsForRetry([{ item: offered, result: refused() }])[0]?.accepted_offer).toEqual(
      offered.accepted_offer,
    );
  });

  it("keeps a version upsell, whose triggering product is the retried line itself", () => {
    const upgraded = { ...offered, accepted_offer: { id: "upsell", original_product_id: "offered" } };
    expect(cartItemsForRetry([{ item: upgraded, result: refused() }])[0]?.accepted_offer).toEqual(
      upgraded.accepted_offer,
    );
  });

  it("keeps the accepted offer when the line that triggered it was charged, until the server refuses it", () => {
    const retried = cartItemsForRetry([
      { item: triggering, result: undefined },
      { item: offered, result: refused() },
    ]);
    expect(retried).toEqual([
      expect.objectContaining({ product: offered.product, accepted_offer: offered.accepted_offer }),
    ]);
  });

  it("keeps the affiliate, which the server's rebuilt line leaves out", () => {
    const sold = { ...offered, affiliate_id: "123" };
    const retried = cartItemsForRetry([
      { item: sold, result: { ...refused(), updated_product: { ...sold, affiliate_id: null, accepted_offer: null } } },
    ]);
    expect(retried[0]?.affiliate_id).toBe("123");
  });

  it("drops the accepted offer when the server refused the offer itself", () => {
    const retried = cartItemsForRetry([
      { item: triggering, result: refused() },
      { item: offered, result: refused("accepted_offer_unavailable") },
    ]);
    expect(retried[1]?.accepted_offer).toBeNull();
  });

  describe("when the server sends the line back with its defaults", () => {
    const installmentProduct: Product = { ...product, installment_plan: { number_of_installments: 3 } };
    const chosen: CartItem = {
      ...item,
      product: installmentProduct,
      pay_in_installments: true,
      call_start_time: "2030-01-02T15:00:00Z",
      force_new_subscription: true,
      affiliate_id: "123",
      recommender_model_name: "sales",
    };
    const refusedWith = (updatedProduct: Product) => ({
      ...refused(),
      updated_product: {
        product: updatedProduct,
        price: 1_500,
        recurrence: null,
        option_id: null,
        rent: false,
        quantity: null,
        recommended_by: null,
        accepted_offer: null,
        pay_in_installments: false,
        call_start_time: null,
        force_new_subscription: false,
        affiliate_id: null,
        recommender_model_name: null,
      },
    });

    it("keeps what the buyer chose and who referred them, and takes the new price", () => {
      expect(cartItemsForRetry([{ item: chosen, result: refusedWith(installmentProduct) }])).toEqual([
        { ...chosen, price: 1_500, accepted_offer: null },
      ]);
    });

    it("drops the installments when the seller has turned them off", () => {
      const retried = cartItemsForRetry([{ item: chosen, result: refusedWith(product) }]);
      expect(retried[0]?.pay_in_installments).toBe(false);
    });

    it("does not add installments the buyer did not choose", () => {
      const retried = cartItemsForRetry([
        { item: { ...chosen, pay_in_installments: false }, result: refusedWith(installmentProduct) },
      ]);
      expect(retried[0]?.pay_in_installments).toBe(false);
    });
  });

  it.each([true, false])("keeps whether the buyer asked for a new membership (asked: %s)", (asked) => {
    const line = { ...triggering, force_new_subscription: asked };
    const refreshed = { ...triggering, accepted_offer: null, force_new_subscription: !asked };
    const result = { ...refused(), updated_product: refreshed };

    expect(cartItemsForRetry([{ item: line, result }])[0]?.force_new_subscription).toBe(asked);
  });
});

describe("hasFreeTrial", () => {
  const trialItem: CartItem = {
    ...item,
    product: { ...product, free_trial: { duration: { unit: "week", amount: 1 } } },
  };

  it("keeps the free trial for an eligible first-time buyer", () => {
    expect(hasFreeTrial(trialItem, false)).toBe(true);
  });

  it("drops the free trial when the line restarts a lapsed membership", () => {
    expect(
      hasFreeTrial({ ...trialItem, product: { ...trialItem.product, restarts_lapsed_membership: true } }, false),
    ).toBe(false);
  });

  it("keeps the free trial when the buyer explicitly starts a new subscription", () => {
    expect(
      hasFreeTrial(
        {
          ...trialItem,
          force_new_subscription: true,
          product: { ...trialItem.product, restarts_lapsed_membership: true },
        },
        false,
      ),
    ).toBe(true);
  });

  it("drops the free trial for a gift", () => {
    expect(hasFreeTrial(trialItem, true)).toBe(false);
  });
});

const option = (id: string, printedByLulu: boolean) => ({
  id,
  name: id,
  quantity_left: null,
  description: "",
  price_difference_cents: 0,
  recurrence_price_values: null,
  is_pwyw: false,
  duration_in_minutes: null,
  printed_by_lulu: printedByLulu,
  upsell_offered_variant_id: null,
});
const choosing = (optionId: string, supportsPaypal: Product["supports_paypal"] = null): CartItem => ({
  ...item,
  option_id: optionId,
  product: {
    ...product,
    supports_paypal: supportsPaypal,
    options: [option("printed-copy", true), option("ebook", false)],
  },
});

describe("getLuluProductNames", () => {
  it("names a product only when the buyer chose the copy that Lulu prints", () => {
    expect(getLuluProductNames(choosing("printed-copy"))).toEqual(["Product"]);
    expect(getLuluProductNames(choosing("ebook"))).toEqual([]);
  });

  it("names the books of a bundle that Lulu prints, and not the ones that the seller sends", () => {
    const book = (name: string, printedByLulu: boolean): Product["bundle_products"][number] => ({
      product_id: name,
      name,
      thumbnail_url: null,
      native_type: "ebook",
      url: "#",
      quantity: 1,
      variant: null,
      custom_fields: [],
      printed_by_lulu: printedByLulu,
    });
    const bundle = { ...product, bundle_products: [book("Field Notes", true), book("Signed Poster", false)] };

    expect(getLuluProductNames({ ...item, product: bundle })).toEqual(["Field Notes"]);
  });
});

describe("getSupportsPaypal", () => {
  it("is null for a copy that Lulu prints when the seller's own PayPal account would take the money", () => {
    expect(getSupportsPaypal(choosing("printed-copy", "native"))).toBeNull();
    expect(getSupportsPaypal(choosing("ebook", "native"))).toBe("native");
  });

  it("keeps our own PayPal for a copy that Lulu prints", () => {
    expect(getSupportsPaypal(choosing("printed-copy", "braintree"))).toBe("braintree");
  });
});
