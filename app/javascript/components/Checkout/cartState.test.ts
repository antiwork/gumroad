import { describe, expect, it } from "vitest";

import type { Discount } from "$app/parsers/checkout";

import {
  cartItemsForRetry,
  freeTrialChanges,
  getDiscountedPrice,
  getRenewalPrice,
  getDiscountedRestartRenewal,
  hasUnsupportedRestartDiscount,
  noChargeToday,
  withSavedFreeTrialEligibility,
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

describe("withSavedFreeTrialEligibility", () => {
  const trial = { duration: { amount: 1, unit: "week" as const } };

  it("applies the server's answer without losing the buyer's choices or restart token", () => {
    const selected = {
      ...item,
      price: 1_500,
      restart_intent: "signed-intent",
      product: { ...product, free_trial: trial },
    };
    const cart = { items: [selected], discountCodes: [] };
    const savedCart = { items: [{ ...item, product: { ...product, free_trial: null } }], discountCodes: [] };

    const updated = withSavedFreeTrialEligibility(cart, savedCart);

    expect(updated.items[0]).toMatchObject({
      price: 1_500,
      restart_intent: "signed-intent",
      product: { free_trial: null },
    });
    expect(
      withSavedFreeTrialEligibility(updated, { ...savedCart, items: [selected] }).items.at(0)?.product.free_trial,
    ).toEqual(trial);
    expect(withSavedFreeTrialEligibility(updated, savedCart)).toBe(updated);
  });
});

describe("freeTrialChanges", () => {
  const trial = { duration: { amount: 1, unit: "week" as const } };
  const line = (permalink: string, freeTrial: typeof trial | null) => ({
    ...item,
    product: { ...product, permalink, free_trial: freeTrial },
  });

  it("applies restart credit only to today's price and never to a gift", () => {
    const paid = line("studio", null);
    const upgrade = { ...paid, price: 1000, quantity: 1, product: { ...paid.product, restart_credit_cents: 300 } };
    const cart = { items: [upgrade], discountCodes: [] };

    expect(getDiscountedPrice(cart, upgrade)).toMatchObject({ price: 700, planPrice: 1000 });
    expect(getDiscountedPrice({ ...cart, isGift: true }, upgrade).price).toBe(1000);
    expect(
      withSavedFreeTrialEligibility(cart, { ...cart, items: [paid] }).items[0]?.product.restart_credit_cents,
    ).toBeFalsy();
  });

  it("defers a change to a higher tier when a discount makes it cheaper than the current plan", () => {
    const changed = { ...item, product: { ...product, restart_credit_cents: 300, restart_previous_price_cents: 1000 } };
    const cart = { ...cartWith({ type: "percent", percents: 60, ...discountConditions }), items: [changed] };
    expect(getDiscountedPrice(cart, changed)).toMatchObject({ price: 800, withoutCharge: true });
    expect(noChargeToday(changed, cart)).toBe(true);
    expect(noChargeToday(changed, { ...cart, discountCodes: [] })).toBe(false);
    expect(noChargeToday(changed, { ...cart, isGift: true })).toBe(false);
  });

  it("uses the member's renewal price without changing the list price or gifts", () => {
    const covered = {
      ...item,
      product: {
        ...product,
        restart_without_charge: true,
        restart_schedule: {
          current_price_cents: 1200,
          payments_left: null,
          next_charge_at: "2026-04-23T12:00:00Z",
          last_charge_at: null,
        },
      },
    };
    const cart = { items: [covered], discountCodes: [] };
    const quote = getDiscountedPrice(cart, covered);
    expect(quote.price).toBe(1200);
    expect(getRenewalPrice(covered, quote)).toBe(1200);
    expect(getDiscountedPrice({ ...cart, isGift: true }, covered).price).toBe(2000);
  });

  it.each([
    { percent: 20, payments: null, expected: 1000 },
    { percent: 75, payments: null, expected: 500 },
    { percent: 75, payments: 2, expected: 1000 },
  ])(
    "keeps the better restart price for a $percent% cross-sell with $payments payments left",
    ({ percent, payments, expected }) => {
      const offered = {
        ...item,
        product: {
          ...product,
          restart_without_charge: true,
          restart_schedule: {
            current_price_cents: 1000,
            payments_left: payments,
            next_charge_at: null,
            last_charge_at: null,
          },
        },
        accepted_offer: {
          id: "offer",
          discount: { type: "percent" as const, percents: percent, ...discountConditions },
        },
      };
      const cart = { items: [offered], discountCodes: [] };
      const quote = getDiscountedPrice(cart, offered);
      expect(quote.price).toBe(expected);
      expect(quote.discount?.type).toBe(expected === 500 ? "cross-sell" : undefined);
      expect(getDiscountedPrice({ ...cart, isGift: true }, offered).price).toBe(2000 * (1 - percent / 100));
    },
  );

  it("compares a custom price after the discount only when restarting the same plan", () => {
    const schedule = { payments_left: null, next_charge_at: "2026-04-23T12:00:00Z", last_charge_at: null };
    const changed = {
      ...item,
      product: {
        ...product,
        restart_credit_cents: 300,
        restart_previous_price_cents: 1000,
        restart_schedule: { ...schedule, custom_price_cents: 1000 },
      },
    };
    const code = { ...discountConditions, type: "percent" as const, percents: 50, duration_in_billing_cycles: 1 };
    const cart = {
      items: [changed],
      discountCodes: [{ code: "HALF", automatic: true, fromUrl: true, products: { product: code } }],
    };
    const price = getDiscountedPrice(cart, changed);
    expect(price).toMatchObject({ price: 1000, withoutCharge: true });
    expect(noChargeToday(changed, cart)).toBe(true);
    expect(hasUnsupportedRestartDiscount(changed, price)).toBe(false);
    expect(getDiscountedRestartRenewal(changed, price)).toMatchObject({ price: 1000, count: 1 });
    expect(getDiscountedPrice({ ...cart, discountCodes: [] }, changed)).toMatchObject({ price: 1700, planPrice: 2000 });
    const higherTier = { ...changed, product: { ...changed.product, restart_schedule: schedule } };
    expect(getDiscountedPrice({ ...cart, items: [higherTier] }, higherTier)).toMatchObject({
      price: 700,
      planPrice: 1000,
    });
  });

  it.each([
    { remaining: 1, id: "used", count: 1, price: 1000 },
    { remaining: 0, id: "used", count: 0, price: 2000 },
    { remaining: 0, id: "new", count: 2, price: 1000 },
  ])(
    "counts only the remaining renewals for the same discount ($id, $remaining left)",
    ({ remaining, id, count, price }) => {
      const covered = {
        ...item,
        product: {
          ...product,
          restart_without_charge: true,
          restart_schedule: {
            previous_offer_id: "used",
            discount_payments_left: remaining,
            payments_left: null,
            next_charge_at: "2026-04-23T12:00:00Z",
            last_charge_at: null,
          },
        },
      };
      const cart = {
        ...cartWith({
          type: "percent",
          percents: 50,
          ...discountConditions,
          duration_in_billing_cycles: 2,
          duration_offer_code_id: id,
        }),
        items: [covered],
      };
      const discounted = getDiscountedPrice(cart, covered);
      expect(discounted.price).toBe(price);
      expect(getDiscountedRestartRenewal(covered, discounted)?.count ?? 0).toBe(count);
      expect(getRenewalPrice(covered, discounted)).toBe(2000);
      expect(getDiscountedPrice({ ...cart, isGift: true }, covered).price).toBe(1000);
    },
  );

  it("uses a one-cycle code at the next payment when a restart charges nothing today", () => {
    const covered = { ...item, product: { ...product, restart_without_charge: true } };
    const cart = {
      ...cartWith({ type: "percent", percents: 50, ...discountConditions, duration_in_billing_cycles: 1 }),
      items: [covered],
    };
    const discounted = getDiscountedPrice(cart, covered);
    expect(getDiscountedRestartRenewal(covered, discounted)).toMatchObject({ price: 1000, count: 1 });
    expect(getRenewalPrice(covered, discounted)).toBe(2000);
  });

  it("counts only payments after today and keeps upgrade credit out of the discount", () => {
    const changed = { ...item, product: { ...product, restart_credit_cents: 300, restart_previous_price_cents: 700 } };
    const cart = {
      ...cartWith({ type: "percent", percents: 50, ...discountConditions, duration_in_billing_cycles: 3 }),
      items: [changed],
    };
    const price = getDiscountedPrice(cart, changed);
    expect(price.price).toBe(700);
    expect(getDiscountedRestartRenewal(changed, price)).toMatchObject({ price: 1000, count: 2 });
    expect(getRenewalPrice(changed, price)).toBe(2000);
  });

  it("applies a one-cycle code and restart credit only to the upgrade charge", () => {
    const changed = { ...item, product: { ...product, restart_credit_cents: 300, restart_previous_price_cents: 700 } };
    const cart = {
      ...cartWith({ type: "percent", percents: 50, ...discountConditions, duration_in_billing_cycles: 1 }),
      items: [changed],
    };
    const price = getDiscountedPrice(cart, changed);
    expect(price).toMatchObject({ price: 700, planPrice: 1000 });
    expect(getRenewalPrice(changed, price)).toBe(2000);
  });

  it("shows no charge when a code covers the whole upgrade", () => {
    const changed = { ...item, product: { ...product, restart_credit_cents: 300, restart_previous_price_cents: 700 } };
    const cart = { ...cartWith({ type: "percent", percents: 100, ...discountConditions }), items: [changed] };
    expect(getDiscountedPrice(cart, changed)).toMatchObject({ price: 0, withoutCharge: true });
    expect(noChargeToday(changed, cart)).toBe(true);
  });

  it("asks before a covered restart becomes a paid restart", () => {
    const paid = line("studio", null);
    const covered = { ...paid, product: { ...paid.product, restart_without_charge: true } };
    const before = { items: [covered], discountCodes: [] };
    const after = withSavedFreeTrialEligibility(before, { items: [paid], discountCodes: [] });

    expect(after.items[0]?.product.restart_without_charge).toBeFalsy();
    expect(freeTrialChanges(before, after).withdrawn).toEqual(["studio"]);
  });

  it("names the lines that lost a trial and the ones that got it back, and no others", () => {
    const before = { items: [line("lost", trial), line("back", null), line("kept", trial)], discountCodes: [] };
    const after = {
      items: [line("lost", null), line("back", trial), line("kept", trial), line("new", null)],
      discountCodes: [],
    };
    expect(freeTrialChanges(before, after)).toEqual({ withdrawn: ["lost"], restored: ["back"] });
  });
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

  it("keeps a paid restart at its quoted price when a card fails", () => {
    const membership = {
      ...triggering,
      product: { ...triggering.product, free_trial_enabled: true, free_trial: null },
    };
    const updated = {
      ...membership,
      accepted_offer: null,
      product: {
        ...membership.product,
        name: "Studio pass",
        free_trial: { duration: { amount: 1, unit: "week" as const } },
      },
    };

    const [retry] = cartItemsForRetry([{ item: membership, result: { ...refused(), updated_product: updated } }]);

    expect(retry?.product).toMatchObject({ name: "Studio pass", free_trial: null });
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

  it("drops the accepted offer when the server refused the offer itself", () => {
    const retried = cartItemsForRetry([
      { item: triggering, result: refused() },
      { item: offered, result: refused("accepted_offer_unavailable") },
    ]);
    expect(retried[1]?.accepted_offer).toBeNull();
  });
});
