// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import type { SurchargesResponse } from "$app/data/customer_surcharge";
import { computeOfferDiscount } from "$app/data/offer_code";
import type { CardProduct } from "$app/parsers/product";

import { parseAppearance } from "$app/components/Checkout/appearance";
import {
  getDiscountedPrice,
  type CartItem,
  type CartState,
  type Product as CartProduct,
} from "$app/components/Checkout/cartState";
import { CheckoutThemeProvider } from "$app/components/Checkout/checkoutTheme";
import { type CompletedPurchase } from "$app/components/Checkout/completedPurchaseStore";
import { EmbeddedCheckoutFrame } from "$app/components/Checkout/EmbeddedCheckoutFrame";
import { Checkout } from "$app/components/Checkout/index";
import { StateContext, type CheckoutPaymentConfig, type State } from "$app/components/Checkout/payment";
import { showAlert } from "$app/components/server-components/Alert";

vi.stubGlobal("Routes", new Proxy({}, { get: () => () => "#" }));

// Subtrees that talk to Stripe/network or need browser APIs irrelevant to the amounts
// being asserted.
// The stub exposes the pay recap the summary hands the real form, so tests can assert the button amount.
vi.mock("$app/components/Checkout/PaymentForm", async () => {
  const { PayRecapContext } = await vi.importActual<typeof import("$app/components/Checkout/payment")>(
    "$app/components/Checkout/payment",
  );
  return {
    PaymentForm: ({ refusal }: { refusal?: string | null }) => (
      <div aria-label="Payment form" data-pay-recap={JSON.stringify(React.useContext(PayRecapContext))}>
        {refusal}
      </div>
    ),
  };
});
vi.mock("@inertiajs/react", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@inertiajs/react")>()),
  Head: () => null,
}));
vi.mock("$app/data/offer_code", () => ({ computeOfferDiscount: vi.fn() }));
vi.mock("$app/components/Product/Card", () => ({
  Card: ({ product }: { product: { name: string } }) => <article>{product.name}</article>,
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn(), dismissAlert: vi.fn() }));
// Pulls in vendor analytics scripts ($vendor/facebook_pixel) that vitest cannot resolve.
vi.mock("$app/utils/user_analytics", () => ({ trackUserProductAction: vi.fn(), startTrackingForSeller: vi.fn() }));
// Needs the logged-in-user context (for lazy loading), irrelevant to the amounts asserted.
vi.mock("$app/components/Product/Thumbnail", () => ({ Thumbnail: () => null }));
vi.mock("$app/components/useIsAboveBreakpoint", () => ({ useIsAboveBreakpoint: () => true }));
vi.mock("$app/components/useOriginalLocation", () => ({
  useOriginalLocation: () => "https://gumroad.com/checkout",
}));

const paymentElementConfig: CheckoutPaymentConfig = {
  integration: "payment_element",
  fallback_reason: null,
  disable_wallets: true,
  request_apple_pay_merchant_tokens: false,
  payment_element_wallets: false,
  flat_payment_methods: true,
  elements_options: {
    stripe_elements_mode: "payment",
    currency: "usd",
    buyer_currency_presentment: true,
    payment_method_types: ["card"],
    payment_method_creation: "manual",
    stripe_link_enabled: true,
  },
};

const cartProduct = (overrides: Partial<CartProduct> = {}): CartProduct => ({
  id: "product-id",
  permalink: "prod",
  name: "Product",
  creator: { id: "seller-a", name: "Seller A", profile_url: "#", avatar_url: "" },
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
  has_offer_codes: false,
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

const cartItem = (overrides: Partial<CartItem> = {}): CartItem => ({
  product: cartProduct(),
  price: 1_000,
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
  ...overrides,
});

const stateProduct = (overrides: Partial<State["products"][number]> = {}): State["products"][number] => ({
  permalink: "prod",
  name: "Product",
  creator: { id: "seller-a", name: "Seller A", profile_url: "#", avatar_url: "" },
  quantity: 1,
  price: 1_000,
  payInInstallments: false,
  requireShipping: false,
  customFields: [],
  bundleProductCustomFields: [],
  supportsPaypal: null,
  paypalCardFundingDisabled: false,
  testPurchase: false,
  requirePayment: true,
  hasFreeTrial: false,
  hasTippingEnabled: false,
  isPreorder: false,
  canGift: false,
  nativeType: "digital",
  recurrence: null,
  shippableCountryCodes: [],
  ...overrides,
});

const buildState = (overrides: Partial<State> = {}): State => ({
  products: [stateProduct()],
  countries: { US: "United States" },
  usStates: [],
  caProvinces: [],
  tipOptions: [],
  country: "US",
  email: "buyer@example.com",
  vatId: "",
  fullName: "Buyer",
  address: "",
  city: "",
  state: "",
  zipCode: "10001",
  buyerCurrency: null,
  buyerCurrencyRemint: null,
  unavailableBuyerCurrency: null,
  saveAddress: false,
  gift: null,
  customFieldValues: {},
  surcharges: {
    type: "loaded",
    result: {
      vat_id_valid: false,
      has_vat_id_input: false,
      shipping_rate_cents: 0,
      tax_cents: 0,
      tax_included_cents: 0,
      subtotal: 1_000,
      buyer_currency_quote: null,
    },
  },
  availablePaymentMethods: [],
  paymentMethod: "card",
  paymentElementType: "card",
  willSaveCard: false,
  usingSavedCard: false,
  savedCreditCard: null,
  checkoutPayment: paymentElementConfig,
  status: { type: "input", errors: new Set() },
  recaptchaKey: null,
  recaptchaScoreBased: false,
  recaptchaChallengeKey: null,
  paypalClientId: "",
  tip: { type: "percentage", percentage: 0 },
  emailTypoSuggestion: null,
  acknowledgedEmails: new Set(),
  requireEmailTypoAcknowledgment: false,
  checkoutPaymentStale: false,
  resumeSubmitAfterCheckoutPayment: false,
  validationFailedCount: 0,
  awaitingBuyerConfirmation: false,
  paymentFailedCount: 0,
  ...overrides,
});

const renderCheckout = (state: State, cart: CartState, dispatch = vi.fn()) =>
  render(
    <StateContext.Provider value={[state, dispatch]}>
      <Checkout discoverUrl="#" cart={cart} updateCart={vi.fn()} />
    </StateContext.Provider>,
  );

const percent = (percents: number) => ({
  type: "percent" as const,
  percents,
  product_ids: null,
  expires_at: null,
  minimum_quantity: null,
  duration_in_billing_cycles: null,
  minimum_amount_cents: null,
});

afterEach(cleanup);

describe("Checkout with an empty cart", () => {
  const renderEmpty = (completedPurchase: CompletedPurchase | null) =>
    render(
      <StateContext.Provider value={[buildState({ products: [] }), vi.fn()]}>
        <Checkout
          discoverUrl="https://example.com/discover"
          cart={{ items: [], discountCodes: [] }}
          updateCart={vi.fn()}
          completedPurchase={completedPurchase}
        />
      </StateContext.Provider>,
    );
  const guide = { id: "sale-1", name: "Guide", thumbnailUrl: null, contentUrl: "https://example.com/d/guide" };

  it("leads back to the purchase and its seller instead of to Discover", () => {
    const view = renderEmpty({
      free: false,
      items: [guide, { id: "sale-2", name: "Mug", thumbnailUrl: null, contentUrl: null }],
      store: { name: "Example Studio", url: "https://studio.example.com", avatarUrl: "" },
    });

    expect(view.getByRole("heading", { name: "Your purchase was successful!" })).toBeTruthy();
    expect(view.getByText("Mug")).toBeTruthy();
    expect(view.getAllByRole("link").map((link) => link.getAttribute("href"))).toEqual([
      "https://example.com/d/guide",
      "https://studio.example.com",
    ]);
    expect(view.queryByText("Discover products")).toBeNull();
  });

  it("tells two copies of one product apart for a screen reader", () => {
    const view = renderEmpty({ free: false, items: [guide, { ...guide, id: "sale-2" }], store: null });

    expect(view.getByRole("link", { name: "View content: Guide (item 1)" })).toBeTruthy();
    expect(view.getByRole("link", { name: "View content: Guide (item 2)" })).toBeTruthy();
    expect(view.queryByRole("link", { name: "Visit store" })).toBeNull();
  });

  it("calls a free order a signup, as the receipt does", () => {
    const store = { name: "Example Studio", url: "https://studio.example.com", avatarUrl: "" };
    const view = renderEmpty({ free: true, items: [guide], store });
    expect(view.getByRole("heading", { name: "You signed up with Example Studio for free" })).toBeTruthy();
  });

  it("keeps a way to go on shopping on a phone when several sellers sold the products", () => {
    const view = renderEmpty({ free: false, items: [guide], store: null });
    const links = view.getAllByRole("link", { name: "Continue shopping" });
    // One in the header for wide screens, one below the card for narrow ones.
    expect(links.map((link) => link.getAttribute("href"))).toEqual(Array(2).fill("https://example.com/discover"));
  });

  it("offers Discover when nothing was bought", () => {
    const view = renderEmpty(null);

    expect(view.getByRole("link", { name: "Discover products" }).getAttribute("href")).toBe(
      "https://example.com/discover",
    );
    expect(view.queryByText("Your purchase was successful!")).toBeNull();
  });
});

describe("Checkout cart editing", () => {
  it("previews each option with its candidate cart-discount allocation", () => {
    const basicOption: CartProduct["options"][number] = {
      id: "basic",
      name: "Basic",
      quantity_left: null,
      description: "",
      price_difference_cents: 0,
      recurrence_price_values: null,
      is_pwyw: false,
      duration_in_minutes: null,
      upsell_offered_variant_id: null,
    };
    const premiumOption = { ...basicOption, id: "premium", name: "Premium", price_difference_cents: 1_000 };
    const firstProduct = cartProduct({
      id: "first-product",
      permalink: "first",
      name: "First",
      options: [basicOption, premiumOption],
      has_offer_codes: true,
    });
    const secondProduct = cartProduct({
      id: "second-product",
      permalink: "second",
      name: "Second",
      has_offer_codes: true,
    });
    const discount = {
      type: "fixed" as const,
      cents: 1_500,
      once_per_cart: true,
      once_per_cart_id: "cart-discount",
      once_per_cart_amount_cents: 1_500,
      product_ids: null,
      expires_at: null,
      minimum_quantity: null,
      duration_in_billing_cycles: null,
      minimum_amount_cents: null,
    };
    const cart: CartState = {
      items: [cartItem({ product: firstProduct, option_id: basicOption.id }), cartItem({ product: secondProduct })],
      discountCodes: [{ code: "SAVE", products: { first: discount, second: discount }, fromUrl: false }],
    };
    const state = buildState({
      products: [stateProduct({ permalink: "first", price: 0 }), stateProduct({ permalink: "second", price: 500 })],
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 0,
          tax_included_cents: 0,
          subtotal: 500,
          buyer_currency_quote: null,
        },
      },
    });

    const view = renderCheckout(state, cart);
    const [editButton] = view.getAllByText("Edit");
    if (!editButton) throw new Error("Expected an edit button");
    fireEvent.click(editButton);

    const premium = view.getByRole("radio", { name: "Premium" });
    expect(premium.textContent).toContain("$5");
    expect(premium.textContent).not.toContain("$10");
  });
});

describe("Checkout PWYW edit hint with a discount code", () => {
  it("hints the suggested amount before the code, since the cart stores that amount", () => {
    const product = cartProduct({ price_cents: 2_400, pwyw: { suggested_price_cents: 2_400 }, has_offer_codes: true });
    const discount = {
      type: "percent" as const,
      percents: 30,
      product_ids: null,
      expires_at: null,
      minimum_quantity: null,
      duration_in_billing_cycles: null,
      minimum_amount_cents: null,
    };
    const cart: CartState = {
      items: [cartItem({ product, price: 2_400 })],
      discountCodes: [{ code: "SAVE30", products: { prod: discount }, fromUrl: false }],
    };

    const view = renderCheckout(buildState({ products: [stateProduct({ price: 2_400 })] }), cart);
    const [editButton] = view.getAllByText("Edit");
    if (!editButton) throw new Error("Expected an edit button");
    fireEvent.click(editButton);

    expect(view.getByLabelText("Name a fair price:").getAttribute("placeholder")).toBe("24+");
  });
});

describe("Checkout discounted cart line", () => {
  const loaded = (subtotal: number, quote: SurchargesResponse["buyer_currency_quote"] = null): State["surcharges"] => ({
    type: "loaded",
    result: {
      vat_id_valid: false,
      has_vat_id_input: false,
      shipping_rate_cents: 0,
      tax_cents: 0,
      tax_included_cents: 0,
      subtotal,
      buyer_currency_quote: quote,
    },
  });
  const discountedCart = (): CartState => ({
    items: [cartItem({ product: cartProduct({ has_offer_codes: true }), price: 2_000 })],
    discountCodes: [{ code: "SAVE25", products: { prod: percent(25) }, fromUrl: false }],
  });

  it("strikes the listed price beside the discounted price", () => {
    const view = renderCheckout(
      buildState({ products: [stateProduct({ price: 2_000 })], surcharges: loaded(1_500) }),
      discountedCart(),
    );

    expect(view.getByLabelText("Original price").textContent).toBe("US$20");
    expect(view.getByLabelText("Original price").tagName).toBe("S");
    expect(view.getByLabelText("Price").textContent).toBe("US$15");
  });

  it("shows only the listed price when no discount applies", () => {
    const view = renderCheckout(buildState({ products: [stateProduct({ price: 2_000 })] }), {
      items: [cartItem({ price: 2_000 })],
      discountCodes: [],
    });

    expect(view.queryByLabelText("Original price")).toBeNull();
    expect(view.getByLabelText("Price").textContent).toBe("US$20");
  });

  it("renders both prices from the server allocation in the buyer currency", () => {
    const view = renderCheckout(
      buildState({
        products: [stateProduct({ price: 2_000 })],
        surcharges: loaded(1_500, {
          token: "quote-token",
          currency: "cad",
          canonical_total_cents: 1_500,
          presentment_total_cents: 1_875,
          rate: 1.25,
          subunit_to_unit: 100,
          expires_at: "2999-01-01T00:00:00Z",
          line_allocations: [
            {
              permalink: "prod",
              price_cents: 1_875,
              tip_cents: 0,
              tax_cents: 0,
              shipping_cents: 0,
              total_cents: 1_875,
            },
          ],
        }),
      }),
      discountedCart(),
    );

    expect(view.getByLabelText("Original price").textContent).toBe("CA$25.00");
    expect(view.getByLabelText("Price").textContent).toBe("CA$18.75");
  });
});

describe("Checkout buyer-currency line amounts", () => {
  // The PR's odd-cent example: 334 + 667 cents at a 1.25 CAD rate. Rounding each line in
  // the browser renders CA$4.18 + CA$8.34 = CA$12.52 while the locked/charged total is
  // CA$12.51 and persistence records [417, 834]. The page must render the server's
  // allocation so the visible lines sum to — and match — what the buyer is charged.
  const oddCentState = () =>
    buildState({
      products: [stateProduct({ permalink: "first", price: 334 }), stateProduct({ permalink: "second", price: 667 })],
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 0,
          tax_included_cents: 0,
          subtotal: 1_001,
          buyer_currency_quote: {
            token: "quote-token",
            currency: "cad",
            canonical_total_cents: 1_001,
            presentment_total_cents: 1_251,
            rate: 1.25,
            subunit_to_unit: 100,
            expires_at: "2999-01-01T00:00:00Z",
            line_allocations: [
              { permalink: "first", price_cents: 417, tip_cents: 0, tax_cents: 0, shipping_cents: 0, total_cents: 417 },
              {
                permalink: "second",
                price_cents: 834,
                tip_cents: 0,
                tax_cents: 0,
                shipping_cents: 0,
                total_cents: 834,
              },
            ],
          },
        },
      },
    });

  const oddCentCart = (): CartState => ({
    items: [
      cartItem({ product: cartProduct({ id: "p1", permalink: "first", name: "First" }), price: 334 }),
      cartItem({ product: cartProduct({ id: "p2", permalink: "second", name: "Second" }), price: 667 }),
    ],
    discountCodes: [],
  });

  const renderInstallmentCheckout = (surcharges: Partial<SurchargesResponse>) =>
    renderCheckout(
      buildState({
        products: [
          stateProduct({
            price: 1_000,
            payInInstallments: true,
            installmentPlan: { numberOfInstallments: 3 },
          }),
        ],
        surcharges: {
          type: "loaded",
          result: {
            vat_id_valid: false,
            has_vat_id_input: false,
            shipping_rate_cents: 0,
            tax_cents: 0,
            tax_included_cents: 0,
            subtotal: 1_000,
            buyer_currency_quote: null,
            ...surcharges,
          },
        },
      }),
      {
        items: [
          cartItem({
            product: cartProduct({ installment_plan: { number_of_installments: 3 } }),
            pay_in_installments: true,
          }),
        ],
        discountCodes: [],
      },
    );

  it("renders each line from the server allocation so the visible lines sum exactly to the locked total", () => {
    const { getAllByLabelText, getAllByText } = renderCheckout(oddCentState(), oddCentCart());

    const linePrices = getAllByLabelText("Price").map((node) => node.textContent);
    // Independent per-line rounding would render CA$4.18 for the first item — one cent
    // above what the receipt will show for it.
    expect(linePrices).toEqual(["CA$4.17", "CA$8.34"]);
    // Both the Subtotal and Total rows show the locked amount (this cart has no tax,
    // shipping, or tip), never the CA$12.52 the rounded lines would imply.
    expect(getAllByText("CA$12.51")).toHaveLength(2);
  });

  it("falls back to canonical currency when the allocation does not match the cart", () => {
    const cart = oddCentCart();
    // Simulate a stale surcharge response for a different cart shape: the allocation no
    // longer lines up, so the page must suppress both the local-currency display and token.
    const state = oddCentState();
    if (state.surcharges.type === "loaded" && state.surcharges.result.buyer_currency_quote?.line_allocations) {
      state.surcharges.result.buyer_currency_quote.line_allocations =
        state.surcharges.result.buyer_currency_quote.line_allocations.slice(0, 1);
    }

    const { getAllByLabelText } = renderCheckout(state, cart);

    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["US$3.34", "US$6.67"]);
  });

  it("renders the signed current-charge amount for an installment checkout", () => {
    const { getByText } = renderInstallmentCheckout({
      buyer_currency_quote: {
        token: "quote-token",
        currency: "cad",
        canonical_total_cents: 1_000,
        presentment_total_cents: 1_250,
        charge_presentment_total_cents: 418,
        rate: 1.25,
        subunit_to_unit: 100,
        expires_at: "2999-01-01T00:00:00Z",
        line_allocations: [
          {
            permalink: "prod",
            price_cents: 1_250,
            tip_cents: 0,
            tax_cents: 0,
            shipping_cents: 0,
            total_cents: 1_250,
          },
        ],
      },
    });

    expect(getByText("Payment today")).toBeTruthy();
    expect(getByText("CA$4.18")).toBeTruthy();
    expect(getByText("Future installments")).toBeTruthy();
    expect(getByText("CA$8.32")).toBeTruthy();
  });

  it("shows each installment amount with its own tax", () => {
    const taxed = { tax_cents: 55, charge_canonical_total_cents: 352 };

    const canonical = renderInstallmentCheckout(taxed);
    expect(canonical.getByText("US$3.52")).toBeTruthy();
    expect(canonical.getByText("US$7.03")).toBeTruthy();
    canonical.unmount();

    const quoted = renderInstallmentCheckout({
      ...taxed,
      buyer_currency_quote: {
        token: "quote-token",
        currency: "cad",
        canonical_total_cents: 1_055,
        presentment_total_cents: 1_319,
        charge_presentment_total_cents: 441,
        rate: 1.25,
        subunit_to_unit: 100,
        expires_at: "2999-01-01T00:00:00Z",
        line_allocations: [
          {
            permalink: "prod",
            price_cents: 1_250,
            tip_cents: 0,
            tax_cents: 69,
            shipping_cents: 0,
            total_cents: 1_319,
          },
        ],
      },
    });
    expect(quoted.getByText("CA$4.41")).toBeTruthy();
    expect(quoted.getByText("CA$8.78")).toBeTruthy();
  });
});

describe("Checkout method-forced listed-currency amounts", () => {
  // A BRL product paid with Pix (the reported case): the Payment Element mounts in BRL and the
  // charge bills the listed R$49.90 directly, with no FX quote in the response. Before this
  // was fixed every row divided the listed price by the product's stored USD rate, so the
  // buyer saw a US$9.15 cart summary and was then charged R$49.90 by the sheet beside it.
  const brlProduct = () =>
    cartProduct({ id: "brl-product", permalink: "brl", name: "Curso", currency_code: "brl", exchange_rate: 5.45 });

  const listedCurrencyPayment = (): CheckoutPaymentConfig => ({
    integration: "payment_element_client_confirm",
    fallback_reason: null,
    recurring_upi_registration: false,
    save_card_available: false,
    disable_wallets: true,
    request_apple_pay_merchant_tokens: false,
    payment_element_wallets: false,
    flat_payment_methods: true,
    elements_options: {
      stripe_elements_mode: "payment",
      currency: "brl",
      buyer_currency_presentment: false,
      presentment_amount_cents: 4_990,
      listed_currency_display: { currency: "brl", subunit_to_unit: 100 },
      payment_method_types: ["card", "pix"],
      payment_method_list_token: null,
      stripe_link_enabled: false,
      stripe_connect_account_id: null,
    },
  });

  // `getProducts` always converts cart prices to canonical USD before they land in checkout state
  // (`price: convertToUSD(item, price)`), so state carries 915 for a R$49.90 product at rate 5.45
  // while the cart item carries the listed 4 990. Using the realistic USD value here matters: the
  // percentage tip is computed off state, so a fixture holding listed units in state would hide a
  // tip that is displayed in the wrong currency.
  const brlState = (overrides: Partial<State> = {}): State =>
    buildState({
      products: [stateProduct({ permalink: "brl", price: 915 })],
      checkoutPayment: listedCurrencyPayment(),
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 0,
          tax_included_cents: 0,
          subtotal: 915,
          buyer_currency_quote: null,
        },
      },
      ...overrides,
    });

  const brlCart = (): CartState => ({
    items: [cartItem({ product: brlProduct(), price: 4_990 })],
    discountCodes: [],
  });

  it("renders the listed price the buyer is actually charged, not a USD conversion of it", () => {
    const { getAllByLabelText, getAllByText, queryByText } = renderCheckout(brlState(), brlCart());

    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["R$49.90"]);
    // Subtotal and Total rows both show the listed amount, which is what the Stripe sheet
    // next to them and the charge itself use.
    expect(getAllByText("R$49.90")).toHaveLength(3);
    // The old rendering: 4990 / 5.45 ≈ 915 canonical cents, labelled US$.
    expect(queryByText("US$9.15")).toBeNull();
  });

  it("converts the USD-side tax and shipping rows at the product's stored rate", () => {
    // The surcharge endpoint answers in USD, and Charge::MethodForcedPresentment converts those
    // same two figures back with this same stored rate, so display and charge agree.
    const { getByText } = renderCheckout(
      brlState({
        surcharges: {
          type: "loaded",
          result: {
            vat_id_valid: false,
            has_vat_id_input: false,
            shipping_rate_cents: 545,
            tax_cents: 109,
            tax_included_cents: 0,
            subtotal: 4_990,
            buyer_currency_quote: null,
          },
        },
      }),
      brlCart(),
    );

    expect(getByText("R$5.94")).toBeTruthy();
    expect(getByText("R$29.70")).toBeTruthy();
    // 4990 + 594 + 2970
    expect(getByText("R$85.54")).toBeTruthy();
  });

  it("stays in canonical USD when the cart no longer matches the forced-currency lane", () => {
    // A second item means the server would no longer mount a forced-currency element, so the
    // listed-currency display must not be shown for a charge that will be canonical USD.
    const cart: CartState = {
      items: [
        cartItem({ product: brlProduct(), price: 4_990 }),
        cartItem({ product: cartProduct({ id: "second", permalink: "second", name: "Second" }), price: 1_000 }),
      ],
      discountCodes: [],
    };

    const { getAllByLabelText } = renderCheckout(
      brlState({ products: [stateProduct({ permalink: "brl", price: 915 }), stateProduct({ permalink: "second" })] }),
      cart,
    );

    // The first line is not a whole dollar, so the second one shows its cents too rather than
    // sitting next to it as US$10.
    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["US$9.15", "US$10.00"]);
  });

  // The tip is canonical USD cents in state on every lane (`computeTip` takes its percentage of
  // `getTotalPriceFromProducts`, which holds converted USD), and the submission path converts it
  // into listed minor units. Displaying it verbatim under an R$ label therefore understates what
  // the buyer is about to be charged — a 20% tip on R$49.90 rendered as R$1.83 instead of R$9.98.
  const tippingProduct = () => ({ ...brlProduct(), has_tipping_enabled: true });

  const tippingCart = (): CartState => ({
    items: [cartItem({ product: tippingProduct(), price: 4_990 })],
    discountCodes: [],
  });

  it("shows the percentage tip the order actually submits, not a double-rounded conversion", () => {
    const { getAllByText, queryByText } = renderCheckout(
      brlState({
        products: [stateProduct({ permalink: "brl", price: 915, hasTippingEnabled: true })],
        tip: { type: "percentage", percentage: 20 },
      }),
      tippingCart(),
    );

    // The order submits 20% of the LISTED price: computeTipsForLines gets getDiscountedPrice(...) =
    // 4 990, so tip_cents is 998 and the charge bills R$9.98. Routing the display through the
    // canonical figure instead (20% of 915 = 183, then 183 * 5.45 = 997) shows R$9.97 — a centavo
    // under what is charged, which is the display/charge mismatch this change exists to remove.
    expect(getAllByText("R$9.98").length).toBeGreaterThan(0);
    expect(queryByText("R$9.97")).toBeNull();
    // The unconverted USD figure must not appear under an R$ label either.
    expect(queryByText("R$1.83")).toBeNull();
    // Total is the listed price plus that same tip: 4990 + 998.
    expect(getAllByText("R$59.88").length).toBeGreaterThan(0);
  });

  it("charges and shows the fixed tip exactly as the buyer typed it", () => {
    // The buyer typed R$54.53 into the tip box, so `listedAmount` holds 5 453 and `amount` holds
    // the canonical rounding of it. The lane bills the listed figure directly, so both the summary
    // and the charge are R$54.53 — no arithmetic between what was typed and what is billed.
    const { getAllByText, queryByText } = renderCheckout(
      brlState({
        products: [stateProduct({ permalink: "brl", price: 915, hasTippingEnabled: true })],
        tip: { type: "fixed", amount: 1_000, listedAmount: 5_453 },
      }),
      tippingCart(),
    );

    expect(getAllByText("R$54.53").length).toBeGreaterThan(0);
    // Converting the canonical figure at the stored rate lands three centavos under.
    expect(queryByText("R$54.50")).toBeNull();
    // Displaying the canonical figure verbatim under an R$ label would under-quote by the whole rate.
    expect(queryByText("R$10")).toBeNull();
    // 4990 + 5453
    expect(getAllByText("R$104.43").length).toBeGreaterThan(0);
  });

  it("shows the typed tip unchanged inside the custom-tip box", () => {
    // gumroad-private#1376: the box the buyer types into used to re-derive its own value from the
    // stored canonical cents, so typing R$10.00 redisplayed as R$9.97 and billed R$9.96 — the
    // buyer's own choice drifted underneath them. The typed amount is now what is kept and billed.
    const { getByLabelText, getAllByText, queryByText } = renderCheckout(
      brlState({
        products: [stateProduct({ permalink: "brl", price: 915, hasTippingEnabled: true })],
        tip: { type: "fixed", amount: 183, listedAmount: 1_000 },
      }),
      tippingCart(),
    );

    expect(getByLabelText("Tip").getAttribute("value")).toBe("10");
    expect(getAllByText("R$10.00").length).toBeGreaterThan(0);
    expect(queryByText("R$9.97")).toBeNull();
    expect(queryByText("R$9.96")).toBeNull();
  });

  it("keeps the listed currency while the save-card box is checked, because the checkbox does not change the charge", () => {
    // Unlike the FX-quoted lane, where saving a card reroutes the charge to the canonical path,
    // the client-confirm submit branch ignores the checkbox and the payload never carries
    // `save_card` — the ConfirmationToken still charges the listed amount. The checkbox defaults
    // to checked for logged-in buyers, so gating on it would re-show the wrong USD summary for
    // every logged-in buyer entering a new card.
    const { getAllByLabelText } = renderCheckout(brlState({ willSaveCard: true }), brlCart());

    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["R$49.90"]);
  });

  it("hides the picker while checkout presents the listed currency", () => {
    const state = brlState();
    if (state.surcharges.type !== "loaded") throw new Error("Expected loaded surcharges");
    state.surcharges.result = {
      ...state.surcharges.result,
      detected_buyer_currency: "brl",
      available_buyer_currencies: [
        { code: "usd", label: "$ (US Dollars)" },
        { code: "eur", label: "€ (Euro)" },
      ],
    };

    const { queryByLabelText } = renderCheckout(state, brlCart());

    expect(queryByLabelText("Currency")).toBeNull();
  });

  it("stays in canonical USD while a saved card is selected, because that charge is not in the listed currency", () => {
    // Saved cards stay on the server-confirm path, which never reaches
    // Charge::MethodForcedPresentment — and `usingSavedCard` defaults true for any buyer with a
    // card on file, so this is the DEFAULT render for a returning buyer, not an edge case.
    const { getAllByLabelText } = renderCheckout(brlState({ usingSavedCard: true }), brlCart());

    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["US$9.15"]);
  });

  it("stays in canonical USD while PayPal is selected", () => {
    // PayPal charges USD (or the merchant-account currency at PayPal's own rate), never the listed
    // price, so the summary must show the USD totals that charge will use.
    const { getAllByLabelText } = renderCheckout(brlState({ paymentMethod: "paypal" }), brlCart());

    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["US$9.15"]);
  });

  it("stays in canonical USD when the loaded total falls below the Payment Element minimum", () => {
    // PaymentForm re-checks canUseStripePaymentElementClientConfirm after surcharges load: a
    // discount can drop the canonical total below Stripe's Payment Element minimum, at which
    // point the form falls back to the CardElement and charges canonical USD. The summary must
    // follow the same predicate, or it would show listed-currency totals for a USD charge.
    const { getAllByLabelText } = renderCheckout(
      brlState({
        products: [stateProduct({ permalink: "brl", price: 40 })],
        surcharges: {
          type: "loaded",
          result: {
            vat_id_valid: false,
            has_vat_id_input: false,
            shipping_rate_cents: 0,
            tax_cents: 0,
            tax_included_cents: 0,
            subtotal: 40,
            buyer_currency_quote: null,
          },
        },
      }),
      brlCart(),
    );

    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["US$9.15"]);
  });

  it("stays in canonical USD when the buyer toggles pay-in-installments after the page rendered", () => {
    // `checkoutPayment` is an Inertia prop that does not refresh on cart edits, so the client has to
    // re-check this itself: the element silently drops to a canonical-USD CardElement.
    const cart: CartState = {
      items: [cartItem({ product: brlProduct(), price: 4_990, pay_in_installments: true })],
      discountCodes: [],
    };

    const { getAllByLabelText } = renderCheckout(brlState(), cart);

    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["US$9.15"]);
  });

  it("uses a later FX quote on an otherwise unmarked client-confirm surface", () => {
    // A total-affecting edit can acquire a signed quote after the initial payment configuration.
    // Prepare verifies that quote against the final purchases, so the summary and Element follow it.
    const { getAllByLabelText, queryByText } = renderCheckout(
      brlState({
        surcharges: {
          type: "loaded",
          result: {
            vat_id_valid: false,
            has_vat_id_input: false,
            shipping_rate_cents: 0,
            tax_cents: 0,
            tax_included_cents: 0,
            subtotal: 915,
            buyer_currency_quote: {
              token: "quote-token",
              currency: "cad",
              canonical_total_cents: 915,
              presentment_total_cents: 1_144,
              rate: 1.25,
              subunit_to_unit: 100,
              expires_at: "2126-07-01T00:00:00Z",
              line_allocations: [
                {
                  permalink: "brl",
                  price_cents: 1_144,
                  tip_cents: 0,
                  tax_cents: 0,
                  shipping_cents: 0,
                  total_cents: 1_144,
                },
              ],
            },
          },
        },
      }),
      brlCart(),
    );

    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["CA$11.44"]);
    expect(queryByText("R$49.90")).toBeNull();
  });
});

describe("Checkout same-currency membership amounts", () => {
  // The case from gp#2502 (seller lumoria8): a €20/month plan, buyer in Belgium, so the server
  // mounts the Payment Element in EUR at the listed 2 000 cents. The cart is recurring, so it can
  // never reach client-confirm; before this the summary above that EUR sheet divided the listed
  // price by the plan's stored rate and printed US$21.73 / US$4.56 / US$26.29 beside it.
  const membershipPayment: CheckoutPaymentConfig = {
    integration: "payment_element",
    fallback_reason: null,
    disable_wallets: true,
    request_apple_pay_merchant_tokens: false,
    payment_element_wallets: false,
    flat_payment_methods: true,
    elements_options: {
      stripe_elements_mode: "payment",
      currency: "eur",
      buyer_currency_presentment: false,
      direct_listed_membership: true,
      presentment_amount_cents: 2_000,
      listed_currency_display: { currency: "eur", subunit_to_unit: 100 },
      direct_listed_currency_rate: 0.920513,
      payment_method_types: ["card"],
      payment_method_creation: "manual",
      payment_method_list_token: "signed-token",
      stripe_link_enabled: false,
    },
  };

  const eurProduct = (overrides: Partial<CartProduct> = {}) =>
    cartProduct({
      id: "test2",
      permalink: "test2",
      name: "test2",
      currency_code: "eur",
      exchange_rate: 0.920513,
      ...overrides,
    });

  // The surcharge response is canonical USD: €20.00 is US$21.73 at the plan's stored rate, and
  // Belgian VAT on it is US$4.56.
  const membershipState = (overrides: Partial<State> = {}): State =>
    buildState({
      checkoutPayment: membershipPayment,
      products: [stateProduct({ permalink: "test2", name: "test2", price: 2_173, recurrence: "monthly" })],
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 456,
          tax_included_cents: 0,
          subtotal: 2_173,
          buyer_currency_quote: null,
        },
      },
      ...overrides,
    });

  const membershipCart = (): CartState => ({
    items: [cartItem({ product: eurProduct(), price: 2_000, recurrence: "monthly" })],
    discountCodes: [],
  });

  it("shows the listed EUR amounts the sheet beside it charges, not a USD conversion", () => {
    const { getAllByText, queryByText } = renderCheckout(membershipState(), membershipCart());

    expect(getAllByText("€20.00")).toHaveLength(2); // the cart line and the Subtotal row
    expect(getAllByText("€24.20")).toHaveLength(1); // 2 000 + VAT 420
    expect(getAllByText("€4.20")).toHaveLength(1);
    // The reported rendering: the canonical USD figures for the same cart.
    expect(queryByText("US$21.73")).toBeNull();
    expect(queryByText("US$26.29")).toBeNull();
  });

  it("shows what the membership costs after a first-payment code in the listed currency", () => {
    const { queryByText } = renderCheckout(membershipState(), {
      items: [cartItem({ product: eurProduct({ has_offer_codes: true }), price: 2_000, recurrence: "monthly" })],
      discountCodes: [
        { code: "HALF", products: { test2: { ...percent(50), duration_in_billing_cycles: 1 } }, fromUrl: false },
      ],
    });

    expect(queryByText("€20.00 monthly after")).not.toBeNull();
  });

  it("falls back to canonical USD when the buyer switches to a saved card", () => {
    const { getAllByLabelText } = renderCheckout(membershipState({ usingSavedCard: true }), membershipCart());

    // The canonical USD charge for the same plan: 2 000 listed cents at the stored rate.
    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["US$21.72"]);
  });
});

describe("Checkout recurring UPI registration amounts", () => {
  // The server-selected INR registration lane: the Payment Element mounts INR for ₹730/month
  // (getStripePaymentElementAmount pins the server-rendered amount), so the summary must show
  // the same ₹730 no matter what currency preference or FX quote is lying around in state.
  const recurringUpiPayment: CheckoutPaymentConfig = {
    integration: "payment_element_client_confirm",
    fallback_reason: null,
    recurring_upi_registration: true,
    save_card_available: false,
    disable_wallets: true,
    request_apple_pay_merchant_tokens: false,
    payment_element_wallets: false,
    flat_payment_methods: true,
    elements_options: {
      stripe_elements_mode: "payment",
      currency: "inr",
      buyer_currency_presentment: false,
      presentment_amount_cents: 73_000,
      listed_currency_display: { currency: "inr", subunit_to_unit: 100 },
      payment_method_types: ["card", "upi"],
      payment_method_list_token: null,
      stripe_link_enabled: false,
      stripe_connect_account_id: null,
    },
  };

  // A stored USD preference AND a usable CAD quote at once: either one repainting the INR
  // summary is the bug, so the fixture carries both.
  const upiSurcharges: SurchargesResponse = {
    vat_id_valid: false,
    has_vat_id_input: false,
    shipping_rate_cents: 0,
    tax_cents: 0,
    tax_included_cents: 0,
    subtotal: 1_000,
    detected_buyer_currency: "cad",
    available_buyer_currencies: [
      { code: "usd", label: "$ (US Dollars)" },
      { code: "cad", label: "CA$ (Canadian Dollars)" },
    ],
    buyer_currency_quote: {
      token: "quote-token",
      currency: "cad",
      canonical_total_cents: 1_000,
      presentment_total_cents: 1_250,
      rate: 1.25,
      subunit_to_unit: 100,
      expires_at: "2999-01-01T00:00:00Z",
      line_allocations: [
        { permalink: "upi", price_cents: 1_250, tip_cents: 0, tax_cents: 0, shipping_cents: 0, total_cents: 1_250 },
      ],
    },
  };

  const upiState = (): State =>
    buildState({
      products: [stateProduct({ permalink: "upi", price: 1_000, recurrence: "monthly", listedPriceCents: 73_000 })],
      checkoutPayment: recurringUpiPayment,
      buyerCurrency: "usd",
      surcharges: { type: "loaded", result: upiSurcharges },
    });

  const upiCart = (): CartState => ({
    items: [
      cartItem({
        product: cartProduct({ id: "upi-product", permalink: "upi", currency_code: "inr", exchange_rate: 73 }),
        price: 73_000,
        recurrence: "monthly",
      }),
    ],
    discountCodes: [],
  });

  it("keeps the summary on the listed INR amounts despite a stored USD preference and a usable quote", () => {
    const { getAllByLabelText, getAllByText, queryByText } = renderCheckout(upiState(), upiCart());

    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["₹730"]);
    // Subtotal and Total show the same listed amount the Element beside them mounts with.
    expect(getAllByText("₹730")).toHaveLength(3);
    // Neither the canonical figure the stored USD preference would paint...
    expect(queryByText("US$10")).toBeNull();
    // ...nor the FX quote's CAD total may replace the INR the buyer is charged.
    expect(queryByText("CA$12.50")).toBeNull();
  });

  it("hides the currency picker so the stored USD preference cannot be re-offered", () => {
    const { queryByLabelText } = renderCheckout(upiState(), upiCart());

    expect(queryByLabelText("Currency")).toBeNull();
  });
});

describe("Checkout direct-listed currency picker", () => {
  const directListedPayment: CheckoutPaymentConfig = {
    integration: "payment_element_client_confirm",
    fallback_reason: null,
    recurring_upi_registration: false,
    save_card_available: false,
    disable_wallets: true,
    request_apple_pay_merchant_tokens: false,
    payment_element_wallets: false,
    flat_payment_methods: true,
    elements_options: {
      stripe_elements_mode: "payment",
      currency: "cad",
      buyer_currency_presentment: false,
      presentment_amount_cents: 1_500,
      listed_currency_display: { currency: "cad", subunit_to_unit: 100 },
      direct_listed_card: true,
      payment_method_types: ["card"],
      payment_method_list_token: null,
      stripe_link_enabled: false,
      stripe_connect_account_id: null,
    },
  };
  const directListedSurcharges: SurchargesResponse = {
    vat_id_valid: false,
    has_vat_id_input: false,
    shipping_rate_cents: 0,
    tax_cents: 0,
    tax_included_cents: 0,
    subtotal: 1_000,
    detected_buyer_currency: "cad",
    available_buyer_currencies: [
      { code: "usd", label: "$ (US Dollars)" },
      { code: "cad", label: "CA$ (Canadian Dollars)" },
      { code: "gbp", label: "£ (British Pounds)" },
    ],
    buyer_currency_quote: null,
  };
  const directListedState = (overrides: Partial<State> = {}) =>
    buildState({
      checkoutPayment: directListedPayment,
      products: [stateProduct({ price: 1_000 })],
      surcharges: { type: "loaded", result: directListedSurcharges },
      ...overrides,
    });
  const directListedCart: CartState = {
    items: [
      cartItem({
        product: cartProduct({ currency_code: "cad", exchange_rate: 1.5 }),
        price: 1_500,
      }),
    ],
    discountCodes: [],
  };

  it("renders a USD and listed-currency control on the direct-listed card lane", () => {
    const dispatch = vi.fn();
    const { getAllByLabelText, getByLabelText } = renderCheckout(directListedState(), directListedCart, dispatch);
    const picker = getByLabelText("Currency");

    expect(Array.from(picker.querySelectorAll("option"), (option) => option.value)).toEqual(["usd", "cad"]);
    expect(picker).toHaveProperty("value", "cad");
    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["CA$15"]);

    fireEvent.change(picker, { target: { value: "usd" } });
    expect(dispatch).toHaveBeenCalledWith({ type: "set-value", buyerCurrency: "usd" });
  });

  it("stays on the listed currency when buyerCurrency is unset and GeoIP is not listed", () => {
    // The mount treats null buyerCurrency as listed (null !== "usd"). The picker used to prefer
    // detected / options[0], so a USD or GBP GeoIP painted USD next to a CAD total and CAD Element.
    const { getAllByLabelText, getByLabelText } = renderCheckout(
      directListedState({
        surcharges: {
          type: "loaded",
          result: { ...directListedSurcharges, detected_buyer_currency: "gbp" },
        },
      }),
      directListedCart,
    );

    expect(getByLabelText("Currency")).toHaveProperty("value", "cad");
    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["CA$15"]);
  });

  it("keeps the direct-listed control available while Save card is checked", () => {
    const { getByLabelText } = renderCheckout(directListedState({ willSaveCard: true }), directListedCart);

    expect(getByLabelText("Currency")).toBeTruthy();
  });

  it("renders canonical totals when USD is selected without losing the listed option", () => {
    const { getAllByLabelText, getByLabelText } = renderCheckout(
      directListedState({ buyerCurrency: "usd" }),
      directListedCart,
    );
    const picker = getByLabelText("Currency");

    expect(picker).toHaveProperty("value", "usd");
    expect(Array.from(picker.querySelectorAll("option"), (option) => option.value)).toEqual(["usd", "cad"]);
    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["US$10"]);
  });

  it("keeps explicit USD selected after a tip while preserving the listed option", () => {
    const { getAllByLabelText, getByLabelText } = renderCheckout(
      directListedState({
        buyerCurrency: "usd",
        products: [stateProduct({ price: 1_000, hasTippingEnabled: true })],
        tip: { type: "fixed", amount: 350, presentmentAmount: 437, presentmentCurrency: "cad" },
      }),
      {
        ...directListedCart,
        items: [
          cartItem({
            product: cartProduct({ currency_code: "cad", exchange_rate: 1.5, has_tipping_enabled: true }),
            price: 1_500,
          }),
        ],
      },
    );
    const picker = getByLabelText("Currency");

    expect(picker).toHaveProperty("value", "usd");
    expect(Array.from(picker.querySelectorAll<HTMLOptionElement>("option"), (option) => option.value)).toEqual([
      "usd",
      "cad",
    ]);
    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["US$10.00"]);
    expect(getByLabelText("Tip").getAttribute("value")).toBe("3.50");
  });

  it("keeps the listed total while a switch to the saved card is being re-quoted", () => {
    // The held quote was minted for a new card, which charges the listed currency. Reading the
    // display off the surface being switched TO flips the same held amounts to USD for the length
    // of the round trip, so the total changes twice under the buyer. Paying stays blocked on the
    // live `surcharges`, which is pending here.
    const { getAllByLabelText } = renderCheckout(
      directListedState({
        buyerCurrency: "cad",
        usingSavedCard: true,
        surcharges: { type: "pending" },
        buyerCurrencyRemint: {
          surcharges: directListedSurcharges,
          previousCurrency: "cad",
          surfaceSwitch: true,
          previousUsingSavedCard: false,
        },
      }),
      directListedCart,
    );

    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["CA$15"]);
  });

  it("keeps the listed option after a percentage tip without exposing quote-backed currencies", () => {
    const { getAllByLabelText, getByLabelText } = renderCheckout(
      directListedState({
        products: [stateProduct({ price: 1_000, hasTippingEnabled: true })],
        tip: { type: "percentage", percentage: 10 },
      }),
      {
        ...directListedCart,
        items: [
          cartItem({
            product: cartProduct({ currency_code: "cad", exchange_rate: 1.5, has_tipping_enabled: true }),
            price: 1_500,
          }),
        ],
      },
    );
    const picker = getByLabelText("Currency");

    expect(Array.from(picker.querySelectorAll<HTMLOptionElement>("option"), (option) => option.value)).toEqual([
      "usd",
      "cad",
    ]);
    expect(picker).toHaveProperty("value", "cad");
    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["CA$15.00"]);
  });
});

describe("Checkout order summary decimals", () => {
  const cart: CartState = { items: [cartItem()], discountCodes: [] };
  const surchargesWithTax = (taxCents: number): SurchargesResponse => ({
    vat_id_valid: false,
    has_vat_id_input: false,
    shipping_rate_cents: 0,
    tax_cents: taxCents,
    tax_included_cents: 0,
    subtotal: 1_000,
    buyer_currency_quote: null,
  });

  it("keeps the whole-unit look when every amount in the summary is whole", () => {
    const { getAllByLabelText, getAllByText, queryByText } = renderCheckout(buildState(), cart);

    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["US$10"]);
    // The item price, Subtotal and Total.
    expect(getAllByText("US$10")).toHaveLength(3);
    expect(queryByText("US$10.00")).toBeNull();
  });

  it("shows cents on every amount once one of them has them", () => {
    const { getAllByText } = renderCheckout(
      buildState({ surcharges: { type: "loaded", result: surchargesWithTax(210) } }),
      cart,
    );

    // The item price and Subtotal are whole dollars and the tax line is not, so the column shows
    // cents throughout instead of US$10 beside US$2.10.
    expect(getAllByText("US$10.00")).toHaveLength(2);
    expect(getAllByText("US$2.10").length).toBeGreaterThan(0);
    expect(getAllByText("US$12.10").length).toBeGreaterThan(0);
  });

  it("leaves a zero-decimal currency whole even when another amount is fractional", () => {
    // KRW is stored in 100 subunits but has no fractional unit to show, so the column's cents
    // decision cannot put decimals on it.
    const krwQuote: NonNullable<SurchargesResponse["buyer_currency_quote"]> = {
      token: "quote-token",
      currency: "krw",
      canonical_total_cents: 100_000,
      presentment_total_cents: 1_000_005,
      rate: 10,
      subunit_to_unit: 100,
      expires_at: "2999-01-01T00:00:00Z",
      line_allocations: [
        {
          permalink: "prod",
          price_cents: 1_000_000,
          tip_cents: 5,
          tax_cents: 0,
          shipping_cents: 0,
          total_cents: 1_000_005,
        },
      ],
    };
    const { getAllByText, queryByText } = renderCheckout(
      buildState({
        products: [stateProduct({ hasTippingEnabled: true })],
        tip: { type: "fixed", amount: 1 },
        surcharges: {
          type: "loaded",
          result: {
            ...surchargesWithTax(0),
            subtotal: 100_000,
            detected_buyer_currency: "krw",
            buyer_currency_quote: krwQuote,
          },
        },
      }),
      cart,
    );

    // Item price, Subtotal and Total.
    expect(getAllByText("₩10,000").length).toBeGreaterThanOrEqual(3);
    expect(queryByText(/₩10,000\./u)).toBeNull();
  });

  it("shows cents on the whole rows when a free trial's renewal price has them", () => {
    const trialCart: CartState = {
      items: [
        cartItem({
          price: 999,
          recurrence: "monthly",
          product: cartProduct({ price_cents: 999, free_trial: { duration: { amount: 1, unit: "week" } } }),
        }),
      ],
      discountCodes: [],
    };
    const { getAllByLabelText, getAllByText } = renderCheckout(buildState(), trialCart);

    // Nothing is charged today, so the line price and the summary are whole. The renewal price the
    // trial prints under the line price is in the same column and is not, so the column shows cents.
    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["US$0.00"]);
    expect(getAllByText(/US\$9\.99/u).length).toBeGreaterThan(0);
  });
});

describe("Checkout order summary with the tax in the listed price", () => {
  const cart: CartState = { items: [cartItem()], discountCodes: [] };
  const germanBuyer = { country: "DE", countries: { DE: "Germany", US: "United States" } };
  const surcharges = (overrides: Partial<SurchargesResponse> = {}): SurchargesResponse => ({
    vat_id_valid: false,
    has_vat_id_input: false,
    shipping_rate_cents: 0,
    tax_cents: 0,
    tax_included_cents: 0,
    subtotal: 1_000,
    buyer_currency_quote: null,
    ...overrides,
  });
  const summaryRows = (container: HTMLElement) =>
    Array.from(container.querySelectorAll("h4"), (title) => [
      title.textContent,
      title.nextElementSibling?.textContent ?? null,
    ]).filter(([title]) => title !== "Product");
  const cadQuote = (
    allocation: Partial<
      NonNullable<NonNullable<SurchargesResponse["buyer_currency_quote"]>["line_allocations"]>[number]
    >,
    totals: { canonical: number; presentment: number },
  ): NonNullable<SurchargesResponse["buyer_currency_quote"]> => ({
    token: "quote-token",
    currency: "cad",
    canonical_total_cents: totals.canonical,
    presentment_total_cents: totals.presentment,
    rate: 1.25,
    subunit_to_unit: 100,
    expires_at: "2999-01-01T00:00:00Z",
    line_allocations: [
      {
        permalink: "prod",
        price_cents: 1_250,
        tip_cents: 0,
        tax_cents: 0,
        shipping_cents: 0,
        total_cents: totals.presentment,
        ...allocation,
      },
    ],
  });

  it("names the tax inside the price and leaves the total at the listed price", () => {
    const { container } = renderCheckout(
      buildState({ ...germanBuyer, surcharges: { type: "loaded", result: surcharges({ tax_included_cents: 167 }) } }),
      cart,
    );

    expect(summaryRows(container)).toEqual([
      ["Subtotal", "US$10.00"],
      ["VAT (included)", "US$1.67"],
      ["Total", "US$10.00"],
    ]);
  });

  it("tells the tax inside one seller's price from the tax added to another's", () => {
    const { container } = renderCheckout(
      buildState({
        ...germanBuyer,
        surcharges: {
          type: "loaded",
          result: surcharges({ subtotal: 2_000, tax_included_cents: 167, tax_cents: 200 }),
        },
      }),
      {
        items: [cartItem(), cartItem({ product: cartProduct({ id: "other-product-id", permalink: "other" }) })],
        discountCodes: [],
      },
    );

    expect(summaryRows(container)).toEqual([
      ["Subtotal", "US$20.00"],
      ["VAT (included)", "US$1.67"],
      ["VAT (added)", "US$2.00"],
      ["Total", "US$22.00"],
    ]);
  });

  it("takes the tax off the listed price when a business tax ID removes it", () => {
    const { container } = renderCheckout(
      buildState({
        ...germanBuyer,
        surcharges: {
          type: "loaded",
          result: surcharges({ vat_id_valid: true, subtotal: 833, tax_removed_cents: 167 }),
        },
      }),
      cart,
    );

    expect(summaryRows(container)).toEqual([
      ["Subtotal", "US$10.00"],
      ["VAT removed", "-US$1.67"],
      ["Total", "US$8.33"],
    ]);
  });

  it("shows no tax row when no tax is collected in the buyer's country", () => {
    const { container } = renderCheckout(
      buildState({
        country: "BR",
        countries: { BR: "Brazil" },
        surcharges: { type: "loaded", result: surcharges() },
      }),
      cart,
    );

    expect(summaryRows(container)).toEqual([
      ["Subtotal", "US$10"],
      ["Total", "US$10"],
    ]);
  });

  it("shows the server's split of the included tax in the buyer's currency", () => {
    const { container } = renderCheckout(
      buildState({
        ...germanBuyer,
        buyerCurrency: "cad",
        surcharges: {
          type: "loaded",
          result: surcharges({
            tax_included_cents: 167,
            detected_buyer_currency: "cad",
            buyer_currency_quote: cadQuote({ tax_included_cents: 208 }, { canonical: 1_000, presentment: 1_250 }),
          }),
        },
      }),
      cart,
    );

    // Converting the US$1.67 again would show CA$2.09.
    expect(summaryRows(container)).toEqual([
      ["Subtotal", "CA$12.50"],
      ["VAT (included)", "CA$2.08"],
      ["Total", "CA$12.50"],
    ]);
  });

  it("takes the server's split of the removed tax off the total in the buyer's currency", () => {
    const { container } = renderCheckout(
      buildState({
        ...germanBuyer,
        buyerCurrency: "cad",
        surcharges: {
          type: "loaded",
          result: surcharges({
            vat_id_valid: true,
            subtotal: 833,
            tax_removed_cents: 167,
            detected_buyer_currency: "cad",
            buyer_currency_quote: cadQuote({ tax_removed_cents: 208 }, { canonical: 833, presentment: 1_042 }),
          }),
        },
      }),
      cart,
    );

    expect(summaryRows(container)).toEqual([
      ["Subtotal", "CA$12.50"],
      ["VAT removed", "-CA$2.08"],
      ["Total", "CA$10.42"],
    ]);
  });
});

describe("Checkout currency picker", () => {
  const quotedSurcharges: SurchargesResponse = {
    vat_id_valid: false,
    has_vat_id_input: false,
    shipping_rate_cents: 0,
    tax_cents: 0,
    tax_included_cents: 0,
    subtotal: 1_000,
    detected_buyer_currency: "cad",
    available_buyer_currencies: [
      { code: "usd", label: "$ (US Dollars)" },
      { code: "cad", label: "CA$ (Canadian Dollars)" },
    ],
    buyer_currency_quote: {
      token: "quote-token",
      currency: "cad",
      canonical_total_cents: 1_000,
      presentment_total_cents: 1_250,
      charge_presentment_total_cents: 1_250,
      rate: 1.25,
      subunit_to_unit: 100,
      expires_at: "2999-01-01T00:00:00Z",
      line_allocations: [
        {
          permalink: "prod",
          price_cents: 1_250,
          tip_cents: 0,
          tax_cents: 0,
          shipping_cents: 0,
          total_cents: 1_250,
        },
      ],
    },
  };
  const cart: CartState = { items: [cartItem()], discountCodes: [] };

  it("shows the picker on a card checkout that can settle more than one currency", () => {
    const { getByLabelText } = renderCheckout(
      buildState({ surcharges: { type: "loaded", result: quotedSurcharges } }),
      cart,
    );
    expect(getByLabelText("Currency")).toBeTruthy();
  });

  it("hides the picker when the server says this cart cannot present a buyer currency", () => {
    const checkoutPayment: CheckoutPaymentConfig = {
      ...paymentElementConfig,
      elements_options: { ...paymentElementConfig.elements_options, buyer_currency_presentment: false },
    };

    const { queryByLabelText } = renderCheckout(
      buildState({ checkoutPayment, surcharges: { type: "loaded", result: quotedSurcharges } }),
      cart,
    );

    expect(queryByLabelText("Currency")).toBeNull();
  });

  it("shows USD when a stale non-USD preference has no matching quote", () => {
    const { getAllByLabelText, getByLabelText } = renderCheckout(
      buildState({
        buyerCurrency: "cad",
        surcharges: {
          type: "loaded",
          result: { ...quotedSurcharges, buyer_currency_quote: null },
        },
      }),
      cart,
    );

    expect(getByLabelText("Currency")).toHaveProperty("value", "usd");
    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["US$10"]);
  });

  it("renders the picker directly below the Total row", () => {
    const { getByLabelText, getByText } = renderCheckout(
      buildState({ surcharges: { type: "loaded", result: quotedSurcharges } }),
      cart,
    );
    const picker = getByLabelText("Currency");
    const total = getByText("Total");
    expect(total.compareDocumentPosition(picker) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  });

  it("hides the picker but keeps the buyer-currency totals when Apple Pay is selected", () => {
    // The picker stays hidden so a currency switch cannot silently deselect the wallet, but
    // the totals stay in the quote currency the wallet sheet presents.
    const { queryByLabelText, getAllByText, queryByText } = renderCheckout(
      buildState({
        paymentElementType: "apple_pay",
        surcharges: { type: "loaded", result: quotedSurcharges },
      }),
      cart,
    );
    expect(queryByLabelText("Currency")).toBeNull();
    expect(getAllByText("CA$12.50").length).toBeGreaterThan(0);
    expect(queryByText("US$10")).toBeNull();
  });

  it("hides the picker when PayPal is selected", () => {
    const { queryByLabelText } = renderCheckout(
      buildState({
        paymentMethod: "paypal",
        surcharges: { type: "loaded", result: quotedSurcharges },
      }),
      cart,
    );
    expect(queryByLabelText("Currency")).toBeNull();
  });

  it("hides the picker when a new card will be saved", () => {
    const { queryByLabelText } = renderCheckout(
      buildState({
        willSaveCard: true,
        surcharges: { type: "loaded", result: quotedSurcharges },
      }),
      cart,
    );

    expect(queryByLabelText("Currency")).toBeNull();
  });

  it("keeps the picker on a client-confirm checkout while the save-card box is checked", () => {
    // The client-confirm payload never sends `save_card`, so the box cannot change the charge and
    // must not take the local-currency choice (and its forced-currency methods, UPI included) away.
    const checkoutPayment: CheckoutPaymentConfig = {
      integration: "payment_element_client_confirm",
      fallback_reason: null,
      recurring_upi_registration: false,
      save_card_available: false,
      disable_wallets: true,
      request_apple_pay_merchant_tokens: false,
      payment_element_wallets: false,
      flat_payment_methods: true,
      elements_options: {
        stripe_elements_mode: "payment",
        currency: "usd",
        buyer_currency_presentment: false,
        presentment_amount_cents: null,
        listed_currency_display: null,
        payment_method_types: ["card"],
        payment_method_list_token: null,
        stripe_link_enabled: false,
        stripe_connect_account_id: null,
      },
    };
    const { getByLabelText, getAllByLabelText } = renderCheckout(
      buildState({
        checkoutPayment,
        willSaveCard: true,
        surcharges: { type: "loaded", result: quotedSurcharges },
      }),
      cart,
    );

    expect(getByLabelText("Currency")).toBeTruthy();
    expect(getAllByLabelText("Price").map((node) => node.textContent)).toEqual(["CA$12.50"]);
  });

  it("keeps the picker and the summary in place while the chosen currency is re-quoted", () => {
    const { getByLabelText, getByText } = renderCheckout(
      buildState({
        buyerCurrency: "usd",
        surcharges: { type: "pending" },
        buyerCurrencyRemint: { surcharges: quotedSurcharges, previousCurrency: "cad" },
      }),
      cart,
    );

    expect(getByLabelText("Currency")).toBeTruthy();
    expect(getByText("Total")).toBeTruthy();
    expect(getByText("Subtotal")).toBeTruthy();
    expect(getByText("Updating total…")).toBeTruthy();
  });

  it("holds skeletons over the held quote's amounts while the new currency is quoted", () => {
    renderCheckout(
      buildState({
        buyerCurrency: "usd",
        surcharges: { type: "pending" },
        buyerCurrencyRemint: { surcharges: quotedSurcharges, previousCurrency: "cad" },
      }),
      cart,
    );

    // The price rows and the Total footer, the two blocks that carry the amounts still on screen.
    const busy = Array.from(document.querySelectorAll('[aria-busy="true"]'));
    expect(busy).toHaveLength(2);
    for (const block of busy) {
      // Those amounts belong to the currency the buyer just left, and a dimmed wrong-currency
      // number reads as the new price — so the amount is replaced, not faded.
      expect(block.textContent).not.toContain("CA$12.50");
      expect(block.querySelectorAll('[data-slot="skeleton"]').length).toBeGreaterThan(0);
      expect(block.className).not.toContain("opacity-50");
    }
  });

  it("leaves the focused select in the document across the re-quote", () => {
    const loaded = buildState({ surcharges: { type: "loaded", result: quotedSurcharges } });
    const { getByLabelText, rerender } = renderCheckout(loaded, cart);
    const select = getByLabelText("Currency");
    select.focus();

    rerender(
      <StateContext.Provider
        value={[
          buildState({
            buyerCurrency: "usd",
            surcharges: { type: "pending" },
            buyerCurrencyRemint: { surcharges: quotedSurcharges, previousCurrency: "cad" },
          }),
          vi.fn(),
        ]}
      >
        <Checkout discoverUrl="#" cart={cart} updateCart={vi.fn()} />
      </StateContext.Provider>,
    );

    expect(getByLabelText("Currency")).toBe(select);
    expect(document.activeElement).toBe(select);
  });

  it("keeps a custom buyer-currency tip as typed while the quote remints around canonical rounding", () => {
    const state = buildState({
      products: [stateProduct({ hasTippingEnabled: true })],
      tip: { type: "fixed", amount: 350, presentmentAmount: 437, presentmentCurrency: "cad" },
      surcharges: {
        type: "loaded",
        result: {
          ...quotedSurcharges,
          subtotal: 1_350,
          buyer_currency_quote: quotedSurcharges.buyer_currency_quote
            ? {
                ...quotedSurcharges.buyer_currency_quote,
                canonical_total_cents: 1_350,
                presentment_total_cents: 1_688,
                charge_presentment_total_cents: 1_688,
                line_allocations: [
                  {
                    permalink: "prod",
                    price_cents: 1_250,
                    tip_cents: 438,
                    tax_cents: 0,
                    shipping_cents: 0,
                    total_cents: 1_688,
                  },
                ],
              }
            : null,
        },
      },
    });
    const { getByLabelText } = renderCheckout(state, {
      items: [cartItem({ product: cartProduct({ has_tipping_enabled: true }) })],
      discountCodes: [],
    });

    expect(getByLabelText("Tip").getAttribute("value")).toBe("4.37");
  });

  it("names the currency the server refused instead of switching the total quietly", () => {
    const { getByText } = renderCheckout(
      buildState({
        buyerCurrency: "cad",
        unavailableBuyerCurrency: "gbp",
        surcharges: { type: "loaded", result: quotedSurcharges },
      }),
      cart,
    );

    expect(getByText(/We can't charge this cart in £ \(British Pounds\)/u)).toBeTruthy();
  });

  it("still names the refused currency when only one currency is left to offer", () => {
    // Refusing a currency usually withdraws it from the menu, which can leave a single option and
    // unmount the picker — exactly when the buyer needs to be told why their choice did not take.
    const usdOnly: SurchargesResponse = {
      ...quotedSurcharges,
      detected_buyer_currency: "usd",
      available_buyer_currencies: [{ code: "usd", label: "$ (US Dollars)" }],
      buyer_currency_quote: null,
    };
    const { getByText, queryByLabelText } = renderCheckout(
      buildState({
        buyerCurrency: null,
        unavailableBuyerCurrency: "gbp",
        surcharges: { type: "loaded", result: usdOnly },
      }),
      cart,
    );

    expect(queryByLabelText("Currency")).toBeNull();
    expect(getByText(/We can't charge this cart in £ \(British Pounds\)/u)).toBeTruthy();
  });

  it("stops saying the total is updating once the re-quote has failed", () => {
    const { queryByText, getByText } = renderCheckout(
      buildState({
        buyerCurrency: "usd",
        surcharges: { type: "error" },
        buyerCurrencyRemint: { surcharges: quotedSurcharges, previousCurrency: "cad" },
      }),
      cart,
    );

    expect(queryByText("Updating total…")).toBeNull();
    expect(getByText("Total")).toBeTruthy();
  });

  it("replaces an unavailable saved currency with the resolved picker value", () => {
    const dispatch = vi.fn();
    const { getByLabelText } = renderCheckout(
      buildState({
        buyerCurrency: "gbp",
        surcharges: { type: "loaded", result: quotedSurcharges },
      }),
      cart,
      dispatch,
    );

    expect(getByLabelText("Currency")).toBeTruthy();
    expect(dispatch).toHaveBeenCalledWith({ type: "set-value", buyerCurrency: "cad" });
  });
});

describe("Checkout layout while content loads", () => {
  const recommendation: CardProduct = {
    id: "rec-1",
    permalink: "rec",
    name: "Recommended thing",
    seller: { id: "seller-a", name: "Seller A", profile_url: "#", avatar_url: null, is_verified: false },
    ratings: null,
    price_cents: 500,
    currency_code: "usd",
    thumbnail_url: null,
    native_type: "digital",
    url: "#",
    is_pay_what_you_want: false,
    quantity_remaining: null,
    is_sales_limited: false,
    duration_in_months: null,
    recurrence: null,
  };
  const cart: CartState = { items: [cartItem()], discountCodes: [] };
  const layout = (state: State) => (
    <StateContext.Provider value={[state, vi.fn()]}>
      <Checkout discoverUrl="#" cart={cart} updateCart={vi.fn()} recommendedProducts={[recommendation]} />
    </StateContext.Provider>
  );
  const renderLayout = (state: State) => render(layout(state));
  const followsPaymentForm = (view: ReturnType<typeof render>, text: string) =>
    !!(
      view.getByLabelText("Payment form").compareDocumentPosition(view.getByText(text)) &
      Node.DOCUMENT_POSITION_FOLLOWING
    );

  it("holds the Subtotal and Total rows while the first quote loads", () => {
    const view = renderLayout(buildState({ surcharges: { type: "pending" } }));
    expect(view.getByText("Subtotal")).toBeTruthy();
    expect(view.getByText("Total")).toBeTruthy();
  });

  it("is not ready in a frame before the total is there", () => {
    vi.useFakeTimers();
    const messages = vi.spyOn(window.parent, "postMessage").mockImplementation(() => {});
    const saysReady = () => {
      act(() => vi.advanceTimersByTime(1_000));
      return messages.mock.calls.some(([message]) => message.type === "ready");
    };
    const { rerender } = render(
      <EmbeddedCheckoutFrame>{layout(buildState({ surcharges: { type: "pending" } }))}</EmbeddedCheckoutFrame>,
    );
    expect(saysReady()).toBe(false);

    rerender(<EmbeddedCheckoutFrame>{layout(buildState())}</EmbeddedCheckoutFrame>);
    expect(saysReady()).toBe(true);
    messages.mockRestore();
    vi.useRealTimers();
  });

  it("puts recommendations after the payment form, so their arrival cannot move it", () => {
    const view = renderLayout(buildState());
    expect(followsPaymentForm(view, "Recommended thing")).toBe(true);
  });
});

describe("Checkout summary when an item ships nowhere", () => {
  it("shows how to correct a shipment without showing a total", () => {
    const message = "Please lower the quantity to 2.";
    const view = renderCheckout(buildState({ surcharges: { type: "shipping-unavailable", message } }), {
      items: [cartItem()],
      discountCodes: [],
    });
    expect(view.getByText(message)).toBeTruthy();
    expect(view.queryByText("Total")).toBeNull();
  });

  it("asks for the unshippable item to be removed while the country is still set", () => {
    const cart: CartState = {
      items: [cartItem(), cartItem({ product: cartProduct({ id: "lantern", permalink: "lantern", name: "Lantern" }) })],
      discountCodes: [],
    };
    const view = renderCheckout(
      buildState({
        products: [
          stateProduct({ requireShipping: true, nativeType: "physical", shippableCountryCodes: ["US"] }),
          stateProduct({
            permalink: "lantern",
            requireShipping: true,
            nativeType: "physical",
            shipsNowhere: true,
            shippableCountryCodes: [],
          }),
        ],
        country: "US",
      }),
      cart,
    );

    expect(view.getByText("Remove the item that can't be shipped to see your total.")).toBeTruthy();
    // The quote on screen is for a cart that cannot be paid for, so no amounts may be shown.
    expect(view.queryByText("Subtotal")).toBeNull();
    expect(view.queryByText("Total")).toBeNull();
  });
});

describe("Checkout renewal reminder notice", () => {
  const recurrences = (
    renewalReminderDays: { monthly: number[]; yearly: number[] },
    freeTrialReminderDays: number | null = null,
  ) => ({
    default: "yearly" as const,
    enabled: [
      {
        recurrence: "monthly" as const,
        price_cents: 1_000,
        id: "monthly",
        renewal_reminder_days: renewalReminderDays.monthly,
      },
      {
        recurrence: "yearly" as const,
        price_cents: 10_000,
        id: "yearly",
        renewal_reminder_days: renewalReminderDays.yearly,
      },
    ],
    free_trial_reminder_days: freeTrialReminderDays,
  });
  const reminderDays = { monthly: [1], yearly: [30, 7] };
  const membershipCart = (item: Partial<CartItem> = {}, product: Partial<CartProduct> = {}): CartState => ({
    items: [
      cartItem({
        price: 10_000,
        recurrence: "yearly",
        product: cartProduct({
          native_type: "membership",
          price_cents: 10_000,
          recurrences: recurrences(reminderDays),
          ...product,
        }),
        ...item,
      }),
    ],
    discountCodes: [],
  });
  const tier: CartProduct["options"][number] = {
    id: "studio",
    name: "Studio",
    quantity_left: null,
    description: "",
    price_difference_cents: 0,
    recurrence_price_values: null,
    is_pwyw: false,
    duration_in_minutes: null,
    upsell_offered_variant_id: null,
  };
  const yearlyNotice = "We'll email you a reminder 30 days and 7 days before each renewal.";

  it("states the lead times of the item's recurrence and follows a recurrence change", () => {
    const view = renderCheckout(buildState(), membershipCart());

    expect(view.queryByText(yearlyNotice)).not.toBeNull();

    view.rerender(
      <StateContext.Provider value={[buildState(), vi.fn()]}>
        <Checkout discoverUrl="#" cart={membershipCart({ price: 1_000, recurrence: "monthly" })} updateCart={vi.fn()} />
      </StateContext.Provider>,
    );

    expect(view.queryByText(yearlyNotice)).toBeNull();
    expect(view.queryByText("We'll email you a reminder 1 day before each renewal.")).not.toBeNull();
  });

  it("hides the length choice while editing a gift and restores the buyer's choice after switching back", async () => {
    const cart = membershipCart(
      { renews_after_duration: true, option_id: tier.id },
      { duration_in_months: 12, membership_length_choice: { renews_by_default: true }, options: [tier] },
    );
    const view = renderCheckout(
      buildState({ gift: { type: "normal", email: "recipient@example.com", note: "" } }),
      cart,
    );
    fireEvent.click(view.getByRole("button", { name: "Edit" }));
    expect(await view.findByText("Save changes")).toBeTruthy();
    expect(view.queryByText("Length:")).toBeNull();
    expect(view.queryByRole("radiogroup", { name: "Membership length" })).toBeNull();
    expect(view.getByText(/for 1 year$/u)).toBeTruthy();
    expect(view.getByRole("option", { name: "1 year" })).toBeTruthy();

    view.rerender(
      <StateContext.Provider value={[buildState(), vi.fn()]}>
        <Checkout discoverUrl="#" cart={cart} updateCart={vi.fn()} />
      </StateContext.Provider>,
    );
    expect(view.getByRole("radio", { name: /Renews automatically/u }).getAttribute("aria-checked")).toBe("true");
    expect(view.getByText(/a year$/u)).toBeTruthy();
    expect(view.getByRole("option", { name: "Yearly" })).toBeTruthy();

    fireEvent.click(view.getByRole("radio", { name: /Ends after 12 months/u }));
    expect(view.getByText(/once$/u)).toBeTruthy();
  });

  it("says how long a membership with a length choice lasts, and reminds only a renewing buyer", () => {
    const choice = { duration_in_months: 12, membership_length_choice: { renews_by_default: false } };

    const view = renderCheckout(buildState(), membershipCart({ renews_after_duration: false }, choice));
    expect(view.queryByText(/Ends after 12 months/u)).not.toBeNull();
    expect(view.queryByText(yearlyNotice)).toBeNull();
    view.unmount();

    const renewing = renderCheckout(buildState(), membershipCart({ renews_after_duration: true }, choice));
    expect(renewing.queryByText(/Renews automatically/u)).not.toBeNull();
    expect(renewing.queryByText(yearlyNotice)).not.toBeNull();
    renewing.unmount();

    const fixed = renderCheckout(buildState(), membershipCart({}, { duration_in_months: 12 }));
    expect(fixed.queryByText("Length:")).toBeNull();
  });

  it("shows the renewal price when the code only covers the first payment", () => {
    const cart = (duration_in_billing_cycles: 1 | null, percents = 50): CartState => ({
      ...membershipCart({ price: 5_000, recurrence: "monthly" }, { has_offer_codes: true }),
      discountCodes: [
        { code: "HALF", products: { prod: { ...percent(percents), duration_in_billing_cycles } }, fromUrl: false },
      ],
    });
    const view = renderCheckout(buildState(), cart(1));

    expect(view.getByLabelText("Price").textContent).toBe("US$25");
    expect(view.queryByText("First payment")).not.toBeNull();
    expect(view.queryByText("US$50 monthly after")).not.toBeNull();
    view.unmount();

    const unlimited = renderCheckout(buildState(), cart(null));
    expect(unlimited.queryByText("Monthly")).not.toBeNull();
    expect(unlimited.queryByText(/after$/u)).toBeNull();
    unlimited.unmount();

    expect(renderCheckout(buildState(), cart(1, 100)).queryByText(/after$/u)).toBeNull();
  });

  it("shows the full amount for an overdue restart without a trial reminder", () => {
    const cart = membershipCart(
      {},
      { restarts_lapsed_membership: true, free_trial: { duration: { amount: 1, unit: "week" } } },
    );
    const view = renderCheckout(buildState(), cart);
    expect(view.getByLabelText("Price").textContent).toBe("US$100");
    expect(view.queryByText(/free trial/iu)).toBeNull();
    expect(view.queryByRole("link", { name: "Review membership" })).toBeNull();
  });

  it("shows the overdue price when this tab restores the restart intent", () => {
    const cart = membershipCart(
      { restart_intent: "signed" },
      {
        restart_url: "/subscriptions/123/manage",
        restarts_lapsed_membership: true,
        free_trial: { duration: { amount: 1, unit: "week" } },
      },
    );
    const view = renderCheckout(buildState(), cart);
    expect(view.queryByRole("link", { name: "Review membership" })).toBeNull();
    expect(view.getByLabelText("Price").textContent).toBe("US$100");
  });

  it("keeps a new subscription at checkout even if the offered product has a restart link", () => {
    const cart = membershipCart(
      { force_new_subscription: true },
      { restart_url: "/subscriptions/123/manage", free_trial: { duration: { amount: 1, unit: "week" } } },
    );
    const view = renderCheckout(buildState(), cart);
    expect(view.queryByRole("link", { name: "Review membership" })).toBeNull();
    expect(view.getByLabelText("Price").textContent).toContain("US$0");
  });

  it("offers a restart review before showing a trial or asking for payment", () => {
    const cart = membershipCart(
      {},
      {
        restart_url: "/subscriptions/123/manage",
        free_trial: { duration: { amount: 1, unit: "week" } },
        restarts_lapsed_membership: true,
      },
    );
    const view = renderCheckout(buildState(), cart);
    expect(view.getByRole("link", { name: "Review membership" }).getAttribute("href")).toBe(
      "/subscriptions/123/manage",
    );
    expect(view.queryByText(/free trial/iu)).toBeNull();
    expect(view.queryByText("Email address")).toBeNull();
  });

  it("lets a buyer remove the membership and pay for the other items", () => {
    const cart = membershipCart(
      {},
      { restart_url: "/subscriptions/123/manage", free_trial: { duration: { amount: 1, unit: "week" } } },
    );
    const other = cartItem({ product: cartProduct({ permalink: "other" }) });
    cart.items.push(other);
    const updateCart = vi.fn();
    const view = render(
      <StateContext.Provider value={[buildState(), vi.fn()]}>
        <Checkout discoverUrl="#" cart={cart} updateCart={updateCart} />
      </StateContext.Provider>,
    );
    fireEvent.click(view.getByRole("button", { name: "Remove from cart" }));
    expect(updateCart).toHaveBeenCalledWith(
      expect.objectContaining({ items: [expect.objectContaining({ product: other.product })] }),
    );
  });

  it("lets returning members give the membership as a gift", () => {
    const view = renderCheckout(
      buildState({ gift: { type: "normal", email: "giftee@example.com", note: "" } }),
      membershipCart(
        {},
        { restart_url: "/subscriptions/123/manage", free_trial: { duration: { amount: 1, unit: "week" } } },
      ),
    );
    expect(view.queryByRole("link", { name: "Review membership" })).toBeNull();
    expect(view.getByText("Remove")).toBeTruthy();
  });

  it("names the trial-ending email when the item starts with a free trial", () => {
    const view = renderCheckout(
      buildState(),
      membershipCart(
        {},
        { free_trial: { duration: { amount: 1, unit: "week" } }, recurrences: recurrences(reminderDays, 2) },
      ),
    );

    expect(
      view.queryByText(
        "If this purchase starts your free trial, we'll email you a reminder 2 days before it ends. We'll also email you 30 days and 7 days before each renewal after your first payment.",
      ),
    ).not.toBeNull();
    expect(view.queryByText(yearlyNotice)).toBeNull();
  });

  // The cart cannot tell before checkout whether a trial line restarts a lapsed membership, which is
  // charged at once with no new trial, so the trial email is promised only for a purchase that starts one.
  it("does not promise the trial-ending email unconditionally, since a restarted membership gets no trial", () => {
    const view = renderCheckout(
      buildState(),
      membershipCart(
        {},
        { free_trial: { duration: { amount: 1, unit: "week" } }, recurrences: recurrences(reminderDays, 2) },
      ),
    );

    expect(view.queryByText(/^We'll email you a reminder 2 days before your free trial ends/u)).toBeNull();
    expect(view.queryByText(/^If this purchase starts your free trial, /u)).not.toBeNull();
  });

  it("renders the notice across the line below the row, after Edit and Remove", () => {
    const view = renderCheckout(buildState(), membershipCart({ option_id: tier.id }, { options: [tier] }));

    // Source order, not compareDocumentPosition: happy-dom does not report it reliably.
    const nodes = Array.from(view.container.querySelectorAll("*"));
    const tierLine = nodes.findIndex((node) => node.tagName === "SPAN" && node.textContent === "Tier: Studio");
    const actions = nodes.findIndex((node) => node.tagName === "BUTTON" && node.textContent === "Remove");
    const notice = nodes.findIndex((node) => node.tagName === "SPAN" && node.textContent === yearlyNotice);
    expect(tierLine).toBeGreaterThan(-1);
    expect(actions).toBeGreaterThan(tierLine);
    expect(notice).toBeGreaterThan(actions);
    // The notice sits in its own section under the row, so it is not squeezed into the details column.
    const row = nodes[actions]?.closest("section");
    expect(row?.contains(nodes[tierLine] ?? null)).toBe(true);
    expect(row?.contains(nodes[notice] ?? null)).toBe(false);
    expect(nodes[notice]?.closest("[role=listitem]")).toBe(nodes[actions]?.closest("[role=listitem]"));
  });

  it("shows nothing for a gift", () => {
    const view = renderCheckout(
      buildState({ gift: { type: "normal", email: "giftee@example.com", note: "" } }),
      membershipCart(),
    );

    expect(view.queryByText(/before each renewal/u)).toBeNull();
  });

  it("shows nothing for a fixed-length membership that charges only once", () => {
    const view = renderCheckout(buildState(), membershipCart({}, { duration_in_months: 12 }));

    expect(view.queryByText(/before each renewal/u)).toBeNull();
  });

  it("shows nothing when renewal reminders are off for the seller", () => {
    const view = renderCheckout(
      buildState(),
      membershipCart({}, { recurrences: recurrences({ monthly: [], yearly: [] }, 2) }),
    );

    expect(view.queryByText(/before each renewal|free trial ends/u)).toBeNull();
  });
});

describe("Checkout pay recap", () => {
  const surcharges = (subtotal: number): State["surcharges"] => ({
    type: "loaded",
    result: {
      vat_id_valid: false,
      has_vat_id_input: false,
      shipping_rate_cents: 0,
      tax_cents: 0,
      tax_included_cents: 0,
      subtotal,
      buyer_currency_quote: null,
    },
  });
  const freeProduct = cartProduct({ id: "free", permalink: "free", name: "Free guide", price_cents: 0 });
  const paidProduct = cartProduct({ id: "paid", permalink: "paid", name: "Course", price_cents: 4_900 });
  const mixedCart = (): CartState => ({
    items: [cartItem({ product: freeProduct, price: 0 }), cartItem({ product: paidProduct, price: 4_900 })],
    discountCodes: [],
  });
  const mixedState = (overrides: Partial<State> = {}) =>
    buildState({
      products: [stateProduct({ permalink: "free", price: 0 }), stateProduct({ permalink: "paid", price: 4_900 })],
      surcharges: surcharges(4_900),
      ...overrides,
    });
  const recapOf = (view: ReturnType<typeof renderCheckout>): unknown =>
    JSON.parse(view.getByLabelText("Payment form").getAttribute("data-pay-recap") ?? "null");

  it("restates the total and names the paid item of a mixed cart", () => {
    expect(recapOf(renderCheckout(mixedState(), mixedCart()))).toEqual({
      amount: "US$49",
      paidLines: [{ name: "Course", price: "US$49" }],
    });
  });

  it("uses post-discount prices and treats an item discounted to zero as free", () => {
    const first = cartProduct({ id: "a", permalink: "a", name: "Ebook", price_cents: 1_000, has_offer_codes: true });
    const second = cartProduct({ id: "b", permalink: "b", name: "Course", price_cents: 4_000, has_offer_codes: true });
    const cart: CartState = {
      items: [cartItem({ product: first, price: 1_000 }), cartItem({ product: second, price: 4_000 })],
      discountCodes: [{ code: "SAVE", products: { a: percent(100), b: percent(25) }, fromUrl: false }],
    };
    const state = buildState({
      products: [stateProduct({ permalink: "a", price: 0 }), stateProduct({ permalink: "b", price: 3_000 })],
      surcharges: surcharges(3_000),
    });

    expect(recapOf(renderCheckout(state, cart))).toEqual({
      amount: "US$30",
      paidLines: [{ name: "Course", price: "US$30" }],
    });
  });

  it("names paid lines in the buyer's currency from the server allocation", () => {
    const state = mixedState({
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 0,
          tax_included_cents: 0,
          subtotal: 4_900,
          buyer_currency_quote: {
            token: "quote-token",
            currency: "cad",
            canonical_total_cents: 4_900,
            presentment_total_cents: 6_713,
            rate: 1.37,
            subunit_to_unit: 100,
            expires_at: "2999-01-01T00:00:00Z",
            line_allocations: [
              { permalink: "free", price_cents: 0, tip_cents: 0, tax_cents: 0, shipping_cents: 0, total_cents: 0 },
              {
                permalink: "paid",
                price_cents: 6_713,
                tip_cents: 0,
                tax_cents: 0,
                shipping_cents: 0,
                total_cents: 6_713,
              },
            ],
          },
        },
      },
    });

    expect(recapOf(renderCheckout(state, mixedCart()))).toEqual({
      amount: "CA$67.13",
      paidLines: [{ name: "Course", price: "CA$67.13" }],
    });
  });

  it("keeps the plain label for a pre-order, which charges nothing today", () => {
    const state = mixedState({
      products: [
        stateProduct({ permalink: "free", price: 0 }),
        stateProduct({ permalink: "paid", price: 4_900, isPreorder: true }),
      ],
    });

    expect(recapOf(renderCheckout(state, mixedCart()))).toBeNull();
  });

  it("keeps the plain label for a test purchase, which charges nothing", () => {
    const state = mixedState({
      products: [
        stateProduct({ permalink: "free", price: 0 }),
        stateProduct({ permalink: "paid", price: 4_900, testPurchase: true }),
      ],
    });

    expect(recapOf(renderCheckout(state, mixedCart()))).toBeNull();
  });

  const pendingRecap = { amount: null, paidLines: [{ name: "Course", price: null }] };

  it("keeps the plain label and drops the line while a failed requote still shows the previous quote", () => {
    const loaded = surcharges(4_900);
    if (loaded.type !== "loaded") throw new Error("expected a loaded quote");
    const state = mixedState({
      surcharges: { type: "error" },
      buyerCurrencyRemint: { previousCurrency: null, surcharges: loaded.result },
    });

    expect(recapOf(renderCheckout(state, mixedCart()))).toBeNull();
  });

  it("keeps the plain label and pending prices while the payment setup is being refreshed", () => {
    expect(recapOf(renderCheckout(mixedState({ checkoutPaymentStale: true }), mixedCart()))).toEqual(pendingRecap);
  });

  it("keeps naming the paid item, without its old price, while the cart is requoted", () => {
    const loaded = surcharges(4_900);
    if (loaded.type !== "loaded") throw new Error("expected a loaded quote");
    const state = mixedState({
      surcharges: { type: "pending" },
      buyerCurrencyRemint: { previousCurrency: null, surcharges: loaded.result },
    });

    expect(recapOf(renderCheckout(state, mixedCart()))).toEqual(pendingRecap);
  });

  it("drops an item from the line as soon as a discount makes it free, before the requote lands", () => {
    const loaded = surcharges(4_900);
    if (loaded.type !== "loaded") throw new Error("expected a loaded quote");
    const cart: CartState = {
      ...mixedCart(),
      discountCodes: [
        {
          code: "FREE",
          products: {
            paid: {
              type: "percent",
              percents: 100,
              product_ids: null,
              expires_at: null,
              minimum_quantity: null,
              duration_in_billing_cycles: null,
              minimum_amount_cents: null,
            },
          },
          fromUrl: false,
        },
      ],
    };
    const state = mixedState({
      surcharges: { type: "pending" },
      buyerCurrencyRemint: { previousCurrency: null, surcharges: loaded.result },
    });

    expect(recapOf(renderCheckout(state, cart))).toBeNull();
  });

  it("lists shipping, which a free physical item can carry", () => {
    const loaded = surcharges(4_900);
    if (loaded.type !== "loaded") throw new Error("expected a loaded quote");
    const state = mixedState({
      surcharges: { type: "loaded", result: { ...loaded.result, shipping_rate_cents: 500 } },
    });

    expect(recapOf(renderCheckout(state, mixedCart()))).toEqual({
      amount: "US$54",
      paidLines: [
        { name: "Course", price: "US$49" },
        { name: "Shipping", price: "US$5" },
      ],
    });
  });
});

describe("Checkout already-owned warning", () => {
  const ownedCart = (names: string[], discountCodes: CartState["discountCodes"] = []): CartState => ({
    items: names.map((name) =>
      cartItem({ product: cartProduct({ id: name, permalink: name, name, has_offer_codes: true }) }),
    ),
    discountCodes,
  });
  const renderOwnedCart = (
    cart: CartState,
    ownedInCart: { permalink: string; option_id: string | null; name: string }[],
  ) =>
    render(
      <StateContext.Provider value={[buildState(), vi.fn()]}>
        <Checkout discoverUrl="#" cart={cart} updateCart={vi.fn()} ownedInCart={ownedInCart} />
      </StateContext.Provider>,
    );
  const ownedByName = (names: string[]) => names.map((name) => ({ permalink: name, option_id: null, name }));
  const renderOwned = (names: string[], ownedNames: string[]) =>
    renderOwnedCart(ownedCart(names), ownedByName(ownedNames));

  it("leads with the second charge and joins several names with 'and'", () => {
    const view = renderOwned(["A", "B", "C"], ["A", "B", "C"]);
    expect(
      view.getByText(
        "You already own A, B, and C. Checking out charges you again. Remove them from your cart if you don't want to buy again.",
      ),
    ).toBeTruthy();
  });

  it("joins two names without a comma and notes only the owned line", () => {
    const view = renderOwned(["A", "B", "C"], ["A", "B"]);
    expect(view.getByText(/You already own A and B\. Checking out charges you again\./u)).toBeTruthy();
    expect(view.getAllByText("You already own this. Checking out charges you again.")).toHaveLength(2);
  });

  it("does not claim a second charge for an owned line a discount code makes free", () => {
    const view = renderOwnedCart(
      ownedCart(["A", "B"], [{ code: "FREE", products: { A: percent(100) }, fromUrl: false }]),
      ownedByName(["A", "B"]),
    );
    expect(view.getAllByText("You already own this.")).toHaveLength(1);
    expect(view.getAllByText("You already own this. Checking out charges you again.")).toHaveLength(1);
    expect(
      view.getByText(
        "You already own A and B. Checking out charges you again for B. Remove them from your cart if you don't want to buy again.",
      ),
    ).toBeTruthy();
  });

  it("does not mention a second charge when every owned line is free", () => {
    const view = renderOwnedCart(
      ownedCart(["A", "B"], [{ code: "FREE", products: { A: percent(100), B: percent(100) }, fromUrl: false }]),
      ownedByName(["A", "B"]),
    );
    expect(
      view.getByText("You already own A and B. Remove them from your cart if you don't want to buy again."),
    ).toBeTruthy();
    expect(view.queryByText(/charges you again/u)).toBeNull();
  });

  it("notes only the owned version when another version of the same product is in the cart", () => {
    const option = (id: string): CartProduct["options"][number] => ({
      id,
      name: id,
      quantity_left: null,
      description: "",
      price_difference_cents: 0,
      recurrence_price_values: null,
      is_pwyw: false,
      duration_in_minutes: null,
      upsell_offered_variant_id: null,
    });
    const product = cartProduct({ options: [option("owned"), option("other")] });
    const view = renderOwnedCart(
      {
        items: [cartItem({ product, option_id: "owned" }), cartItem({ product, option_id: "other" })],
        discountCodes: [],
      },
      [{ permalink: product.permalink, option_id: "owned", name: product.name }],
    );
    expect(view.getAllByText("You already own this. Checking out charges you again.")).toHaveLength(1);
  });
});

describe("Checkout in a frame on the seller's site", () => {
  const renderFramed = (
    cart: CartState,
    props: Partial<React.ComponentProps<typeof Checkout>> = {},
    embedded = true,
    state = buildState(),
  ) =>
    render(
      <StateContext.Provider value={[state, vi.fn()]}>
        <Checkout discoverUrl="#" cart={cart} updateCart={vi.fn()} embedded={embedded} {...props} />
      </StateContext.Provider>,
    );
  const one: CartState = { items: [cartItem()], discountCodes: [] };
  const two: CartState = {
    items: [cartItem(), cartItem({ product: cartProduct({ id: "other-id", permalink: "other" }) })],
    discountCodes: [],
  };

  it("leaves the header and the way back to shopping to the seller's site", () => {
    expect(renderFramed(one, {}, false).getAllByRole("link", { name: "Continue shopping" })).toHaveLength(2);
    cleanup();

    const view = renderFramed(one);
    expect(view.queryByRole("link", { name: "Continue shopping" })).toBeNull();
    expect(view.getByRole("heading", { name: "Checkout", level: 1 }).className).toBe("sr-only");
    expect(view.getByLabelText("Payment form")).toBeTruthy();
  });

  it("offers to remove a product only while another one is left to pay for", () => {
    expect(renderFramed(two).getAllByRole("button", { name: "Remove" })).toHaveLength(2);
    cleanup();
    expect(renderFramed(one).queryByRole("button", { name: "Remove" })).toBeNull();
    cleanup();
    expect(renderFramed(one, {}, false).getByRole("button", { name: "Remove" })).toBeTruthy();
  });

  it("does not send the buyer to a cart they cannot empty", () => {
    const owned = { ownedInCart: [{ permalink: "prod", option_id: null, name: "Product" }] };

    expect(renderFramed(one, owned).getByText("You already own Product. Checking out charges you again.")).toBeTruthy();
    cleanup();
    expect(
      renderFramed(two, owned).getByText(/Remove it from your cart if you don't want to buy again\./u),
    ).toBeTruthy();
  });

  it("offers a returning member the review of their membership without a removal", () => {
    const membership: CartState = {
      items: [cartItem({ product: cartProduct({ restart_url: "/subscriptions/123/manage" }) })],
      discountCodes: [],
    };

    const view = renderFramed(membership);
    expect(view.getByRole("link", { name: "Review membership" })).toBeTruthy();
    expect(view.queryByRole("button", { name: "Remove from cart" })).toBeNull();
    cleanup();
    expect(renderFramed(membership, {}, false).getByRole("button", { name: "Remove from cart" })).toBeTruthy();
  });

  it("says that the product isn't available instead of offering other shops", () => {
    const nothing: CartState = { items: [], discountCodes: [] };
    const view = renderFramed(nothing);
    expect(view.getByText("This product isn't available right now.")).toBeTruthy();
    expect(view.queryByText(/Discover/u)).toBeNull();
    cleanup();

    const soldOut = renderFramed(nothing, { soldOutArrival: { message: "Product is sold out.", url: "#" } });
    expect(soldOut.getByText(/Product is sold out\./u)).toBeTruthy();
    expect(soldOut.queryByText("This product isn't available right now.")).toBeNull();
  });

  it("says the same for a sold-out product, unless another option of it is left", () => {
    const none = (...quantitiesLeft: (number | null)[]): CartState => ({
      items: [cartItem({ quantity: 0, product: cartProduct({ options: quantitiesLeft.map(option) }) })],
      discountCodes: [],
    });
    const option = (quantity_left: number | null) => ({
      id: String(quantity_left),
      name: "Tier",
      quantity_left,
      description: "",
      price_difference_cents: null,
      recurrence_price_values: null,
      is_pwyw: false,
      duration_in_minutes: null,
      upsell_offered_variant_id: null,
    });

    for (const soldOut of [none(), none(0)]) {
      const view = renderFramed(soldOut);
      expect(view.getByText("This product isn't available right now.")).toBeTruthy();
      expect(view.queryByLabelText("Payment form")).toBeNull();
      cleanup();
    }
    for (const left of [none(0, 3), none(0, null)]) {
      expect(renderFramed(left).getByLabelText("Payment form")).toBeTruthy();
      cleanup();
    }
    expect(renderFramed(none(), {}, false).getByLabelText("Payment form")).toBeTruthy();
  });

  it("offers no gift of seats, which the seller's app gives to people", () => {
    const state = buildState({ products: [stateProduct({ canGift: true })] });
    const sold = (is_multiseat_license: boolean): CartState => ({
      items: [cartItem({ product: cartProduct({ is_multiseat_license }) })],
      discountCodes: [],
    });

    expect(renderFramed(sold(true), {}, true, state).queryByText("Give as a gift?")).toBeNull();
    cleanup();
    expect(renderFramed(sold(false), {}, true, state).getByText("Give as a gift?")).toBeTruthy();
    cleanup();
    expect(renderFramed(sold(true), {}, false, state).getByText("Give as a gift?")).toBeTruthy();
  });

  it("hands the reason of a refused payment to the form", () => {
    const view = renderFramed(one, { refusal: "Your card was declined." });
    expect(view.getByLabelText("Payment form").textContent).toBe("Your card was declined.");
  });

  it("applies the code of the link and keeps it in the address, so a reload applies it again", () => {
    vi.mocked(computeOfferDiscount).mockReturnValue(new Promise(() => {}));
    window.history.replaceState({}, "", "/checkout?product=prod&embed=true&code=SAVE");
    renderFramed(one);
    expect(vi.mocked(computeOfferDiscount)).toHaveBeenCalledWith(expect.objectContaining({ code: "SAVE" }));
    expect(window.location.search).toBe("?product=prod&embed=true&code=SAVE");
    cleanup();

    renderFramed(one, {}, false);
    expect(window.location.search).toBe("?product=prod&embed=true");
    window.history.replaceState({}, "", "/");
  });
});

describe("Checkout link with several discount codes", () => {
  const covers = (products: Record<string, ReturnType<typeof percent>>) => ({
    valid: true as const,
    products_data: products,
  });
  const refused = { valid: false as const, error_code: "invalid_offer" as const, error_message: "Sorry, not valid." };
  const cart: CartState = {
    items: [cartItem(), cartItem({ product: cartProduct({ id: "other-id", permalink: "other" }) })],
    discountCodes: [],
  };
  const open = async (
    query: string,
    answers: Record<string, Awaited<ReturnType<typeof computeOfferDiscount>>>,
    { several = true, ...props }: Partial<React.ComponentProps<typeof Checkout>> & { several?: boolean } = {},
  ) => {
    const updateCart = vi.fn<(updated: Partial<CartState>) => void>();
    vi.mocked(showAlert).mockClear();
    vi.mocked(computeOfferDiscount).mockClear();
    vi.mocked(computeOfferDiscount).mockImplementation(({ code }) => Promise.resolve(answers[code] ?? refused));
    window.history.replaceState({}, "", `/checkout?product=prod&product=other&${query}`);
    const view = render(
      <StateContext.Provider value={[buildState(), vi.fn()]}>
        <Checkout discoverUrl="#" cart={cart} updateCart={updateCart} severalLinkCodes={several} {...props} />
      </StateContext.Provider>,
    );
    await act(() => Promise.resolve());
    return { view, updateCart };
  };
  const requestedCodes = () => vi.mocked(computeOfferDiscount).mock.calls.map(([{ code }]) => code);
  const answers = { ONE: covers({ prod: percent(10) }), TWO: covers({ other: percent(20) }) };

  afterEach(() => window.history.replaceState({}, "", "/"));

  it("applies each code to its own product in one cart update", async () => {
    const { updateCart } = await open("code=ONE&code=TWO", answers);
    expect(updateCart).toHaveBeenCalledTimes(1);
    expect(updateCart).toHaveBeenCalledWith({
      discountCodes: [
        { code: "ONE", products: { prod: percent(10) }, fromUrl: true },
        { code: "TWO", products: { other: percent(20) }, fromUrl: true },
      ],
    });
    expect(showAlert).not.toHaveBeenCalled();
    expect(window.location.search).toBe("?product=prod&product=other");
  });

  it("uses only the first code while the feature is off", async () => {
    const { updateCart } = await open("code=ONE&code=TWO", answers, { several: false });
    expect(requestedCodes()).toEqual(["ONE"]);
    expect(updateCart).toHaveBeenCalledWith({
      discountCodes: [{ code: "ONE", products: { prod: percent(10) }, fromUrl: true }],
    });
  });

  it("applies the valid codes and names the one that is refused", async () => {
    const { updateCart } = await open("code=BAD&code=TWO", answers);
    expect(updateCart).toHaveBeenCalledWith({
      discountCodes: [{ code: "TWO", products: { other: percent(20) }, fromUrl: true }],
    });
    expect(showAlert).toHaveBeenCalledTimes(1);
    expect(showAlert).toHaveBeenCalledWith("BAD: Sorry, not valid.", "warning");
  });

  it("says a shared reason once for all the codes it is about", async () => {
    const { updateCart } = await open("code=BAD&code=WORSE", answers);
    expect(updateCart).not.toHaveBeenCalled();
    expect(showAlert).toHaveBeenCalledTimes(1);
    expect(showAlert).toHaveBeenCalledWith("BAD and WORSE: Sorry, not valid.", "error");
  });

  it("keeps every code that covers the same product, so the larger discount can win", async () => {
    const { updateCart } = await open("code=BIG&code=ALL", {
      BIG: covers({ prod: percent(50) }),
      ALL: covers({ prod: percent(10), other: percent(10) }),
    });
    expect(updateCart).toHaveBeenCalledWith({
      discountCodes: [
        { code: "BIG", products: { prod: percent(50) }, fromUrl: true },
        { code: "ALL", products: { prod: percent(10), other: percent(10) }, fromUrl: true },
      ],
    });
  });

  it.each(["code=BIG&code=ALL", "code=ALL&code=BIG"])("uses the larger discount on each line for %s", async (query) => {
    const { updateCart } = await open(query, {
      BIG: covers({ prod: percent(50) }),
      ALL: covers({ prod: percent(10), other: percent(10) }),
    });
    const updated = { ...cart, ...updateCart.mock.calls[0]?.[0] };
    expect(updated.items.map((item) => getDiscountedPrice(updated, item))).toMatchObject([
      { price: 500, discount: { code: "BIG" } },
      { price: 900, discount: { code: "ALL" } },
    ]);
  });

  it("asks once for a repeated code, skips an empty one and stops at ten", async () => {
    const many = Array.from({ length: 12 }, (_, i) => `C${i}`);
    await open(`code=C0&code=c0&code=&${many.map((code) => `code=${code}`).join("&")}`, {});
    expect(requestedCodes()).toEqual(many.slice(0, 10));
  });

  it("shows the plain message and keeps what the buyer typed when a single code is refused", async () => {
    const withField: CartState = {
      ...cart,
      items: cart.items.map((item) => ({ ...item, product: { ...item.product, has_offer_codes: true } })),
    };
    const { view, updateCart } = await open("", {}, { cart: withField });
    const input = view.getByPlaceholderText("Discount code");
    fireEvent.change(input, { target: { value: "BAD" } });
    fireEvent.click(view.getByRole("button", { name: "Apply" }));
    await act(() => Promise.resolve());
    expect(showAlert).toHaveBeenCalledWith("Sorry, not valid.", "error");
    expect(updateCart).not.toHaveBeenCalled();
    expect(input).toHaveProperty("value", "BAD");
  });
});

describe("Checkout in the look of the page around its frame", () => {
  const seat: CartProduct["options"][number] = {
    id: "seat",
    name: "Seat on our server",
    quantity_left: null,
    description: "",
    price_difference_cents: 0,
    recurrence_price_values: null,
    is_pwyw: false,
    duration_in_minutes: null,
    upsell_offered_variant_id: null,
  };
  const membership = cartProduct({ name: "Harbor Tools", is_multiseat_license: true, options: [seat] });
  const three = cartItem({ product: membership, option_id: seat.id, quantity: 3 });
  const cartOf = (...items: CartItem[]): CartState => ({ items, discountCodes: [] });
  const loaded = (tax_cents = 0, subtotal = 3_000): State["surcharges"] => ({
    type: "loaded",
    result: {
      vat_id_valid: false,
      has_vat_id_input: false,
      shipping_rate_cents: 0,
      tax_cents,
      tax_included_cents: 0,
      subtotal,
      buyer_currency_quote: null,
    },
  });
  const renderLook = (
    appearance: unknown,
    cart = cartOf(three),
    state = buildState({ products: [stateProduct({ price: 3_000, quantity: 3 })], surcharges: loaded() }),
  ) =>
    render(
      <CheckoutThemeProvider
        value={{ theme: null, stripe_fonts_css_source: "", appearance: parseAppearance(appearance) }}
      >
        <StateContext.Provider value={[state, vi.fn()]}>
          <Checkout discoverUrl="#" cart={cart} updateCart={vi.fn()} embedded />
        </StateContext.Provider>
      </CheckoutThemeProvider>,
    );

  it("only says what is bought in the compact layout, since the page around it asked for it", () => {
    const today = renderLook({});
    expect(today.getByRole("link", { name: "Harbor Tools" })).toBeTruthy();
    expect(today.getByRole("link", { name: "Seller A" })).toBeTruthy();
    expect(today.getByRole("button", { name: "Edit" })).toBeTruthy();
    expect(today.getByText("Qty: 3")).toBeTruthy();
    expect(today.container.querySelector("figure")).toBeTruthy();
    cleanup();

    const compact = renderLook({ layout: "compact" });
    expect(compact.getByText("Harbor Tools")).toBeTruthy();
    expect(compact.getByText("3 × Seat on our server")).toBeTruthy();
    expect(compact.getByLabelText("Price").textContent).toBe("US$30");
    expect(compact.queryByRole("link")).toBeNull();
    expect(compact.queryByRole("button", { name: "Edit" })).toBeNull();
    expect(compact.queryByText("Seller A")).toBeNull();
    expect(compact.container.querySelector("figure")).toBeNull();
  });

  it("names the quantity in the compact layout only when more than one is bought", () => {
    expect(
      renderLook({ layout: "compact" }, cartOf(cartItem({ ...three, quantity: 1 }))).getByText("Seat on our server"),
    ).toBeTruthy();
    cleanup();

    expect(renderLook({ layout: "compact" }, cartOf(cartItem({ quantity: 2 }))).getByText("Qty: 2")).toBeTruthy();
    cleanup();

    expect(renderLook({ layout: "compact" }, cartOf(cartItem())).queryByText(/Qty/u)).toBeNull();
  });

  it("still lets the buyer remove one of two products in the compact layout", () => {
    const cart = cartOf(three, cartItem({ product: cartProduct({ id: "other-id", permalink: "other" }) }));
    expect(renderLook({ layout: "compact" }, cart).getAllByRole("button", { name: "Remove" })).toHaveLength(2);
  });

  const other = cartItem({ product: cartProduct({ id: "other-id", permalink: "other" }) });

  it.each<[string, CartItem[], { tax?: number; tip?: number; quoted?: boolean }, string[], string[]]>([
    ["one line", [three], {}, ["Subtotal", "Total"], []],
    ["one line and a tax", [three], { tax: 250 }, ["Subtotal", "Sales tax", "Total"], ["Sales tax", "Total"]],
    ["one line and a tip", [three], { tip: 300 }, ["Subtotal", "Total"], ["Total"]],
    ["one line before its quote", [three], { quoted: false }, ["Subtotal", "Total"], []],
    ["two lines", [three, other], {}, ["Subtotal", "Total"], ["Total"]],
    ["two lines before their quote", [three, other], { quoted: false }, ["Subtotal", "Total"], ["Total"]],
    [
      "two lines and a tax",
      [three, other],
      { tax: 250 },
      ["Subtotal", "Sales tax", "Total"],
      ["Subtotal", "Sales tax", "Total"],
    ],
  ])(
    "sums up %s, and says no amount twice in the compact layout",
    (_, items, { tax = 0, tip = 0, quoted = true }, withBoxes, compact) => {
      const products = items.map(({ price, quantity }) =>
        stateProduct({ price: price * quantity, quantity, hasTippingEnabled: true }),
      );
      const subtotal = products.reduce((sum, { price }) => sum + price, tip);
      const state = buildState({
        products,
        surcharges: quoted ? loaded(tax, subtotal) : { type: "pending" },
        tip: { type: "fixed", amount: tip },
      });
      const rows = (appearance: unknown) => {
        const { container } = renderLook(appearance, cartOf(...items), state);
        const titles = [...container.querySelectorAll("h4")].map((title) => title.textContent);
        cleanup();
        return titles.filter((title) => ["Subtotal", "Sales tax", "Total"].includes(title));
      };

      expect(rows({})).toEqual(withBoxes);
      expect(rows({ layout: "compact" })).toEqual(compact);
    },
  );

  it("says under the tip what is wrong with it", () => {
    const cart = cartOf(cartItem({ product: cartProduct({ has_tipping_enabled: true }) }));
    const state = buildState({
      products: [stateProduct({ hasTippingEnabled: true })],
      surcharges: loaded(),
      tip: { type: "fixed", amount: null },
      status: { type: "input", errors: new Set(["tip"]) },
    });

    for (const appearance of [null, {}]) {
      const checkout = renderLook(appearance, cart, state);
      const tip = checkout.getByLabelText("Tip");
      expect(tip.getAttribute("aria-invalid")).toBe("true");
      expect(tip.getAttribute("aria-describedby")).toBe(checkout.getByText("Enter a tip amount.").id);
      cleanup();
    }
  });
});

describe("Checkout emptied cart", () => {
  const storeA = {
    id: "seller-a",
    name: "Seller A",
    profile_url: "https://a.test/",
    avatar_url: "https://a.test/a.png",
  };
  const storeB = { ...storeA, id: "seller-b", name: "Seller B", profile_url: "https://b.test/" };
  const lineFrom = (creator: CartProduct["creator"]) =>
    cartItem({ product: cartProduct({ id: creator.id, permalink: creator.id, name: creator.name, creator }) });

  const state: React.ContextType<typeof StateContext> = [buildState(), vi.fn()];
  const Page = ({ initial, storeLink = true }: { initial: CartState; storeLink?: boolean }) => {
    const [cart, setCart] = React.useState(initial);
    return (
      <StateContext.Provider value={state}>
        <Checkout
          discoverUrl="https://discover.test/"
          cart={cart}
          updateCart={(updated) => setCart((prev) => ({ ...prev, ...updated }))}
          emptyCartStoreLink={storeLink}
        />
      </StateContext.Provider>
    );
  };
  const removeAll = (view: ReturnType<typeof render>) => {
    for (let button = view.queryAllByText("Remove")[0]; button; button = view.queryAllByText("Remove")[0])
      fireEvent.click(button);
  };
  const href = (element: HTMLElement) => element.closest("a")?.getAttribute("href");

  it("leads back to the store of the only seller", () => {
    const view = render(<Page initial={{ items: [lineFrom(storeA)], discountCodes: [], returnUrl: "" }} />);
    removeAll(view);

    expect(view.getByRole("heading", { name: "Seller A" })).toBeTruthy();
    expect(href(view.getByText("Visit store"))).toBe("https://a.test/");
    expect(href(view.getByText("Continue shopping"))).toBe("https://a.test/");
    expect(view.queryByText("Discover products")).toBeNull();
  });

  it("keeps the way back to the page the buyer came from", () => {
    const initial = { items: [lineFrom(storeA)], discountCodes: [], returnUrl: "https://site.test/" };
    const view = render(<Page initial={initial} />);
    removeAll(view);

    expect(view.getAllByText("Continue shopping").map(href)).toEqual(["https://site.test/", "https://site.test/"]);
  });

  it("leads to Discover after products of several sellers, on an empty arrival, or with the feature off", () => {
    const several = render(<Page initial={{ items: [lineFrom(storeA), lineFrom(storeB)], discountCodes: [] }} />);
    removeAll(several);
    expect(href(several.getByText("Discover products"))).toBe("https://discover.test/");
    cleanup();

    const arrival = render(<Page initial={{ items: [], discountCodes: [], returnUrl: "" }} />);
    expect(href(arrival.getByText("Discover products"))).toBe("https://discover.test/");
    expect(href(arrival.getByText("Continue shopping"))).toBe("https://discover.test/");
    cleanup();

    const off = render(<Page initial={{ items: [lineFrom(storeA)], discountCodes: [] }} storeLink={false} />);
    removeAll(off);
    expect(href(off.getByText("Discover products"))).toBe("https://discover.test/");
    expect(off.queryByText("Visit store")).toBeNull();
  });
});
