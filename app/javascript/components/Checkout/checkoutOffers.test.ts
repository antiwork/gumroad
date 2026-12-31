import { describe, expect, it } from "vitest";

import type { CartItem, CartState, CrossSell, Product } from "$app/components/Checkout/cartState";
import { offersForCart } from "$app/components/Checkout/checkoutOffers";

const product = (permalink: string, overrides: Partial<Product> = {}): Product => ({
  id: `${permalink}-id`,
  permalink,
  name: permalink,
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
  ...overrides,
});

const item = (itemProduct: Product): CartItem => ({
  product: itemProduct,
  price: itemProduct.price_cents,
  quantity: 1,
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
});

const crossSell = (offered: Product, overrides: Partial<CrossSell> = {}): CrossSell => ({
  id: `offer-of-${offered.permalink}`,
  replace_selected_products: false,
  text: "Offer",
  description: "",
  offered_product: {
    product: offered,
    recurrence: null,
    price: offered.price_cents,
    option_id: null,
    rent: false,
    quantity: 1,
    affiliate_id: null,
    recommended_by: null,
    call_start_time: null,
    accepted_offer: null,
    pay_in_installments: false,
    force_new_subscription: false,
  },
  discount: null,
  ratings: null,
  ...overrides,
});

const offeredIn = (...products: Product[]) => {
  const cart: CartState = { items: products.map(item), discountCodes: [] };
  return offersForCart(cart, new Set()).map(({ id }) => id);
};

describe("offersForCart with a product that isn't sold on its own", () => {
  const workbook = (permalinks: string[]) => product("workbook", { sold_with: { any: false, permalinks } });
  const replacement = crossSell(product("deluxe"), { replace_selected_products: true });

  it("offers it with a product it is sold with", () => {
    expect(offeredIn(product("course", { cross_sells: [crossSell(workbook(["course"]))] }))).toEqual([
      "offer-of-workbook",
    ]);
  });

  it("skips a replacement that leaves it without a product it is sold with", () => {
    const course = product("course", { cross_sells: [replacement] });

    expect(offeredIn(course, workbook(["course"]))).toEqual([]);
  });

  it.each([
    ["the replacement is a product it is sold with", ["course", "deluxe"], []],
    ["another product it is sold with stays in the cart", ["course", "pro"], [product("pro")]],
  ])("keeps the replacement when %s", (_, permalinks, others) => {
    const course = product("course", { cross_sells: [replacement] });

    expect(offeredIn(course, workbook(permalinks), ...others)).toEqual(["offer-of-deluxe"]);
  });
});
