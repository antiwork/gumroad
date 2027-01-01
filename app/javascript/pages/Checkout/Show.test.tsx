// @vitest-environment happy-dom
import { router } from "@inertiajs/react";
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { type GetSurchargesRequest, type SurchargesResponse } from "$app/data/customer_surcharge";
import { PaymentConfirmedError } from "$app/data/order";
import { type StartCartPurchaseRequestPayload } from "$app/data/purchase";
import CheckoutPage from "$app/pages/Checkout/Show";
import { PLACEHOLDER_CART_ITEM } from "$app/utils/cart";
import { cast } from "$app/utils/cast";

import { type CartItem, type CartState } from "$app/components/Checkout/cartState";
import { type CartSaveCallbacks } from "$app/components/Checkout/checkoutPaymentRefresh";
import {
  useCheckoutAppearance,
  useCheckoutStripeFonts,
  useCheckoutTheme,
} from "$app/components/Checkout/checkoutTheme";
import { type CompletedPurchase } from "$app/components/Checkout/completedPurchaseStore";
import { type CheckoutPaymentConfig, useState } from "$app/components/Checkout/payment";
import { showAlert } from "$app/components/server-components/Alert";

type CartSaveVisit = CartSaveCallbacks & { onStart?: () => void };

const mocks = vi.hoisted(() => {
  const props: Record<string, unknown> = {};
  const savedCarts: CartState[] = [];
  const saveUrls: string[] = [];
  const saveVisits: CartSaveVisit[] = [];
  const loggedIn: { user: { id: string } | null } = { user: null };
  return {
    loggedIn,
    props,
    savedCarts,
    saveUrls,
    saveVisits,
    surcharges: vi.fn(),
    order: vi.fn(),
    clientOrder: vi.fn(),
    analytics: vi.fn(),
    checkout: vi.fn(),
    recaptchaExecutions: 0,
  };
});
vi.mock("$app/data/customer_surcharge", () => ({ getSurcharges: mocks.surcharges }));
vi.mock("$app/data/order", () => ({
  startOrderCreation: mocks.order,
  startClientConfirmOrderCreation: mocks.clientOrder,
  PaymentConfirmedError: class extends Error {},
}));
vi.mock("$app/data/user_action_event", () => ({
  trackUserActionEvent: mocks.analytics,
  trackUserProductAction: vi.fn(),
  getPlugins: () => "",
}));
vi.mock("$app/utils/user_analytics", () => ({ startTrackingForSeller: vi.fn(), trackProductEvent: vi.fn() }));
vi.mock("$app/components/LoggedInUser", () => ({ useLoggedInUser: () => mocks.loggedIn.user }));
vi.mock("$app/components/useAddThirdPartyAnalytics", () => ({ useAddThirdPartyAnalytics: () => vi.fn() }));
// Before the window is measured the real hook goes by the user agent, here that of a computer.
vi.mock("$app/components/useIsAboveBreakpoint", async () => {
  const { useWindowDimensions } = await import("$app/components/useWindowDimensions");
  return { useIsAboveBreakpoint: () => (useWindowDimensions()?.width ?? 1280) >= 640 };
});
vi.mock("$app/components/Checkout/Receipt", () => ({
  Receipt: ({
    discoverUrl,
    canBuyerSignUp,
    onRetry,
  }: {
    discoverUrl: string | null;
    canBuyerSignUp: boolean;
    onRetry?: (() => void) | null;
  }) => (
    <section aria-label="Receipt" data-discover-url={discoverUrl}>
      {canBuyerSignUp ? <button>Sign up</button> : null}
      {onRetry ? <button onClick={onRetry}>Try again</button> : null}
    </section>
  ),
}));
vi.mock("$app/components/Checkout/TemporaryLibrary", () => ({
  TemporaryLibrary: () => <section aria-label="Temporary library" />,
}));
vi.mock("$app/components/Checkout/CrossSellModal", () => ({
  CrossSellModal: ({
    crossSell,
    cart,
    accept,
    decline,
  }: {
    crossSell: { id: string };
    cart: CartState;
    accept: () => void;
    decline: () => void;
  }) => (
    <>
      <p aria-label="current offer">{crossSell.id}</p>
      <button onClick={decline}>Decline cross-sell</button>
      <output data-testid="cross-sell-force">{String(cart.items.at(-1)?.force_new_subscription)}</output>
      <button onClick={accept}>Accept cross-sell</button>
    </>
  ),
}));
vi.mock("$app/components/Checkout/UpsellModal", () => ({
  UpsellModal: ({ accept }: { accept: () => void }) => <button onClick={accept}>Accept upsell</button>,
}));
vi.mock("$app/components/Modal", () => ({
  Modal: ({ open, children, footer }: { open?: boolean; children?: React.ReactNode; footer?: React.ReactNode }) =>
    open ? (
      <div>
        {children}
        {footer}
      </div>
    ) : null,
}));
vi.mock("$app/components/Product/ConfigurationSelector", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/components/Product/ConfigurationSelector")>()),
  computeOptionPrice: vi.fn(),
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn(), dismissAlert: vi.fn() }));
vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  router: { reload: vi.fn(), replace: vi.fn() },
  usePage: () => ({ props: mocks.props }),
  useForm: (initial: { cart: CartState }) => {
    const [data, setData] = React.useState(initial);
    const patch = vi.fn((url: string, visit: CartSaveVisit) => {
      mocks.saveUrls.push(url);
      mocks.savedCarts.push(data.cart);
      mocks.saveVisits.push(visit);
    });
    return { data, setData, patch, cancel: vi.fn() };
  },
}));
// Replace only collection of payment credentials. Show's real pay(), reducer, quote fetch,
// and choice of order endpoint remain in the test; no processor or payment is contacted.
vi.mock("$app/components/Checkout", () => ({
  Checkout: ({
    cart,
    updateCart,
    embedded,
    refusal,
    recommendationsAbovePaymentForm,
    completedPurchase,
  }: {
    cart: CartState;
    updateCart: (updated: Partial<CartState>) => void;
    embedded: boolean;
    refusal: string | null;
    recommendationsAbovePaymentForm: boolean;
    completedPurchase: CompletedPurchase | null;
  }) => {
    const [state, dispatch] = useState();
    mocks.checkout({ embedded, recommendationsAbovePaymentForm });
    React.useEffect(() => {
      if (state.status.type === "validating") dispatch({ type: "start-payment" });
      if (state.status.type === "starting")
        dispatch({
          type: "set-payment-method",
          paymentMethod:
            state.checkoutPayment.integration === "payment_element_client_confirm"
              ? {
                  type: "payment-element-client-confirm",
                  confirmationTokenId: "ct_test",
                  selectedMethodType: "card",
                  keepOnFile: false,
                  cardCountry: "US",
                  walletType: null,
                  mountCurrency: state.checkoutPayment.elements_options.currency,
                  methodListToken: null,
                }
              : { type: "saved" },
        });
      // Each pass through the CAPTCHA step mints its own token, like a real reCAPTCHA execution:
      // a token is single-use, so the retry after a confirmation has to carry a different one from
      // the attempt that was refused.
      if (state.status.type === "captcha") {
        mocks.recaptchaExecutions += 1;
        dispatch({ type: "set-recaptcha-response", recaptchaResponse: `token-${mocks.recaptchaExecutions}` });
      }
    }, [state.status]);
    return (
      <>
        <button
          disabled={state.surcharges.type !== "loaded" || state.status.type !== "input"}
          onClick={() => dispatch({ type: "validate" })}
        >
          Pay
        </button>
        <button onClick={() => dispatch({ type: "offer" })}>Offer</button>
        {["ideal", "link"].map((paymentElementType) => (
          <button key={paymentElementType} onClick={() => dispatch({ type: "set-value", paymentElementType })}>
            Pick {paymentElementType}
          </button>
        ))}
        <output>
          {state.surcharges.type === "loaded"
            ? (state.surcharges.result.direct_listed_line_allocations?.[0]?.total_cents ??
              state.surcharges.result.buyer_currency_quote?.presentment_total_cents)
            : "Updating"}
        </output>
        <p>{state.warning}</p>
        <p aria-label="refusal">{refusal}</p>
        <p aria-label="completed purchase">{completedPurchase?.items.map(({ name }) => name).join(", ")}</p>
        <p aria-label="buyer currency">{state.buyerCurrency}</p>
        <p aria-label="accent color">{useCheckoutTheme()?.accent_color}</p>
        <p aria-label="compact">{String(useCheckoutAppearance()?.compact)}</p>
        <p aria-label="fonts of the card fields">
          {useCheckoutStripeFonts({ name: "Ours", url: "ours.woff2" })
            .map((font) => ("cssSrc" in font ? font.cssSrc : font.family))
            .join(", ")}
        </p>
        <button
          onClick={() =>
            dispatch({
              type: "set-value",
              gift: state.gift ? null : { type: "normal", email: "gift@example.com", note: "", hideGifter: false },
            })
          }
        >
          Toggle gift
        </button>
        <button onClick={() => updateCart({ discountCodes: [{ code: "SHOP5", products: {}, fromUrl: true }] })}>
          Apply code
        </button>
        <button onClick={() => updateCart({ email: "other@example.com" })}>Change email</button>
        {[1, 2, 3].map((quantity) => (
          <button
            key={quantity}
            onClick={() => updateCart({ items: cart.items.map((item) => ({ ...item, quantity })) })}
          >
            Quantity {quantity}
          </button>
        ))}
        <p aria-label="payment stale">{String(state.checkoutPaymentStale)}</p>
      </>
    );
  },
}));

const quote = (expiresAt: string, amount = 1400): SurchargesResponse => ({
  vat_id_valid: false,
  has_vat_id_input: false,
  shipping_rate_cents: 0,
  tax_cents: 0,
  tax_included_cents: 0,
  subtotal: 1000,
  buyer_currency_quote: {
    token: `quote-${amount}`,
    currency: "cad",
    canonical_total_cents: 1000,
    presentment_total_cents: amount,
    rate: amount / 1000,
    subunit_to_unit: 100,
    expires_at: expiresAt,
    line_allocations: [
      {
        permalink: "test-product",
        price_cents: amount,
        tip_cents: 0,
        tax_cents: 0,
        shipping_cents: 0,
        total_cents: amount,
      },
    ],
  },
});

const config = (client: boolean): CheckoutPaymentConfig => {
  const shared = {
    fallback_reason: null,
    disable_wallets: true,
    request_apple_pay_merchant_tokens: false,
    payment_element_wallets: false,
    flat_payment_methods: true,
  };
  const paymentMethodTypes: ["card"] = ["card"];
  const options = {
    stripe_elements_mode: "payment" as const,
    currency: "usd" as const,
    buyer_currency_presentment: true,
    payment_method_types: paymentMethodTypes,
    stripe_link_enabled: false,
  };
  return client
    ? {
        ...shared,
        integration: "payment_element_client_confirm",
        recurring_upi_registration: false,
        save_card_available: false,
        elements_options: {
          ...options,
          presentment_amount_cents: null,
          listed_currency_display: null,
          payment_method_list_token: null,
          stripe_connect_account_id: null,
        },
      }
    : {
        ...shared,
        integration: "payment_element",
        elements_options: { ...options, payment_method_creation: "manual" },
      };
};

beforeEach(() => {
  mocks.loggedIn.user = null;
  vi.stubGlobal("SSR", false);
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-09-08T12:00:00Z"));
  vi.stubGlobal("Routes", {
    checkout_path: (params: { embed?: boolean } = {}) => (params.embed ? "/checkout?embed=true" : "/checkout"),
  });
  mocks.analytics.mockResolvedValue(undefined);
  mocks.order.mockImplementation(() => new Promise(() => {}));
  mocks.clientOrder.mockImplementation(() => new Promise(() => {}));
  const item = {
    ...PLACEHOLDER_CART_ITEM,
    price: 1000,
    product: {
      ...PLACEHOLDER_CART_ITEM.product,
      id: "product",
      permalink: "test-product",
      price_cents: 1000,
      has_tipping_enabled: false,
    },
  };
  mocks.props = {
    cart: { items: [item], email: "buyer@example.com", discountCodes: [], rejectPppDiscount: false },
    stripe_fonts_css_source: "",
    checkout: {
      add_products: [],
      address: { street: "", city: "", zip: "10001" },
      ca_provinces: [],
      cart_save_debounce_ms: 1000,
      clear_cart: false,
      countries: { US: "United States" },
      country: "US",
      default_tip_option: 0,
      discover_url: "https://example.com",
      gift: null,
      max_allowed_cart_products: 50,
      paypal_client_id: "",
      recaptcha_key: null,
      recaptcha_score_based: false,
      recaptcha_challenge_key: null,
      saved_credit_card: null,
      state: "NY",
      tip_options: [],
      us_states: ["NY"],
    },
  };
});
afterEach(() => {
  mocks.savedCarts.length = 0;
  mocks.saveUrls.length = 0;
  mocks.saveVisits.length = 0;
  mocks.recaptchaExecutions = 0;
  cleanup();
  vi.useRealTimers();
  vi.resetAllMocks();
  document.cookie = "gumroad_buyer_currency=; path=/; max-age=0";
});

it.each([
  ["a phone", 390, 2],
  ["a computer", 1280, 6],
])("asks once for the recommendations that fit on %s", async (_, width, limit) => {
  vi.spyOn(window, "innerWidth", "get").mockReturnValue(width);
  mocks.props.checkout_payment = config(false);
  mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
  render(<CheckoutPage />);
  await act(() => vi.advanceTimersByTimeAsync(1000));

  expect(vi.mocked(router.reload).mock.calls.map(([visit]) => visit?.data)).toEqual([
    { cart_product_ids: ["product"], limit },
  ]);
});

it("starts a new hour only when the buyer chooses a new membership again", async () => {
  mocks.props.checkout_payment = config(false);
  mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
  const cart = cast<CartState>(mocks.props.cart);
  const item = cast<CartItem>(cart.items[0]);
  const membership = {
    ...item,
    product: {
      ...item.product,
      recurrences: { default: "monthly", enabled: [{ recurrence: "monthly", price_cents: 1000, id: "m" }] },
    },
    recurrence: "monthly",
  };
  const checkout = mocks.props.checkout;
  const open = async (time: string, newChoice: boolean) => {
    vi.setSystemTime(new Date(`2026-09-08T${time}:00Z`));
    mocks.props.cart = { ...cart, items: [{ ...membership }] };
    mocks.props.checkout = {
      ...cast<object>(checkout),
      add_products: newChoice ? [{ ...membership, force_new_subscription: true }] : [],
    };
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(1000));
    cleanup();
    return mocks.savedCarts.at(-1)?.items[0]?.force_new_subscription;
  };

  expect(await open("12:00", true)).toBe(true);
  expect(await open("12:55", true)).toBe(true);
  expect(await open("13:05", false)).toBe(true);
  expect(await open("13:55", false)).toBe(false);
});

it.each([false, true])("keeps the trial choice on the same product (same product: %s)", async (sameProduct) => {
  mocks.props.checkout_payment = config(false);
  const cart = cast<CartState>(mocks.props.cart);
  const original = cast<CartItem>(cart.items[0]);
  const offered = {
    ...original,
    option_id: "another-tier",
    product: {
      ...original.product,
      id: sameProduct ? original.product.id : "offered-product",
      permalink: sameProduct ? original.product.permalink : "offered-product",
      free_trial: { duration: { unit: "week" as const, amount: 1 } },
      restarts_lapsed_membership: true,
      cross_sells: [],
    },
  };
  mocks.props.cart = {
    ...cart,
    items: [
      {
        ...original,
        force_new_subscription: true,
        product: {
          ...original.product,
          cross_sells: [
            {
              id: "offer",
              position: null,
              replace_selected_products: sameProduct,
              text: "Try another membership",
              description: "",
              offered_product: offered,
              offered_product_cross_sell_ids: [],
              discount: null,
              ratings: null,
            },
          ],
        },
      },
    ],
  };
  mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));

  render(<CheckoutPage />);
  await act(() => vi.advanceTimersByTimeAsync(400));
  fireEvent.click(screen.getByRole("button", { name: "Offer" }));
  await act(() => vi.advanceTimersByTimeAsync(400));

  expect(screen.getByTestId("cross-sell-force").textContent).toBe(String(sameProduct));
  expect(mocks.surcharges.mock.lastCall?.[0]).toMatchObject({
    products: sameProduct
      ? [expect.objectContaining({ permalink: original.product.permalink })]
      : [expect.anything(), expect.objectContaining({ permalink: "offered-product" })],
  });
  fireEvent.click(screen.getByRole("button", { name: "Accept cross-sell" }));
  await act(() => vi.advanceTimersByTimeAsync(1000));
  expect(mocks.savedCarts.at(-1)?.items.at(-1)).toMatchObject({
    force_new_subscription: sameProduct,
    product: { permalink: offered.product.permalink, restarts_lapsed_membership: true },
  });
});

it.each([
  { offer: "a replacement", replace: true, picked: false, sellerDefault: true, expected: false },
  { offer: "a replacement", replace: true, picked: true, sellerDefault: false, expected: true },
  { offer: "an addition", replace: false, picked: false, sellerDefault: true, expected: true },
])(
  "accepting $offer after picking renews=$picked gives renews=$expected",
  async ({ replace, picked, sellerDefault, expected }) => {
    mocks.props.checkout_payment = config(false);
    const cart = cast<CartState>(mocks.props.cart);
    const original = cast<CartItem>(cart.items[0]);
    const membership = {
      ...original.product,
      native_type: "membership" as const,
      duration_in_months: 2,
      membership_length_choice: { renews_by_default: sellerDefault },
      cross_sells: [],
    };
    const offer = {
      id: "offer",
      position: null,
      replace_selected_products: replace,
      text: "Upgrade",
      description: "",
      offered_product: {
        ...original,
        renews_after_duration: sellerDefault,
        product: { ...membership, id: "bigger-membership", permalink: "bigger-membership" },
      },
      offered_product_cross_sell_ids: [],
      discount: null,
      ratings: null,
    };
    mocks.props.cart = {
      ...cart,
      items: [{ ...original, renews_after_duration: picked, product: { ...membership, cross_sells: [offer] } }],
    };
    mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));

    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    fireEvent.click(screen.getByRole("button", { name: "Offer" }));
    await act(() => vi.advanceTimersByTimeAsync(400));
    fireEvent.click(screen.getByRole("button", { name: "Accept cross-sell" }));
    await act(() => vi.advanceTimersByTimeAsync(1000));

    expect(mocks.savedCarts.at(-1)?.items.at(-1)).toMatchObject({
      renews_after_duration: expected,
      product: { permalink: "bigger-membership" },
    });
  },
);

it("omits the renewal choice when the buyer switches to a gift", async () => {
  mocks.props.checkout_payment = config(false);
  const cart = cast<CartState>(mocks.props.cart);
  const item = cast<CartItem>(cart.items[0]);
  item.renews_after_duration = true;
  item.recurrence = "yearly";
  item.product.native_type = "membership";
  item.product.recurrences = {
    default: "yearly",
    enabled: [{ recurrence: "yearly", price_cents: 1000, id: "yearly" }],
  };
  item.product.duration_in_months = 12;
  item.product.membership_length_choice = { renews_by_default: true };
  mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));

  render(<CheckoutPage />);
  await act(() => vi.advanceTimersByTimeAsync(400));
  fireEvent.click(screen.getByText("Toggle gift"));
  await act(() => vi.advanceTimersByTimeAsync(400));
  fireEvent.click(screen.getByRole("button", { name: "Pay" }));
  await act(() => vi.advanceTimersByTimeAsync(0));

  expect(mocks.order.mock.lastCall?.[0]).toMatchObject({
    giftInfo: { gifteeEmail: "gift@example.com" },
    lineItems: [{ renewsAfterDuration: undefined }],
  });
});

it.each([true, false])("copies the URL parameters to a cross-sell of the same seller only (%s)", async (sameSeller) => {
  mocks.props.checkout_payment = config(false);
  const cart = cast<CartState>(mocks.props.cart);
  const original = cast<CartItem>(cart.items[0]);
  const offered = {
    ...original,
    product: {
      ...original.product,
      id: "offered-product",
      permalink: "offered-product",
      creator: { ...original.product.creator, id: sameSeller ? original.product.creator.id : "other-seller" },
      cross_sells: [],
    },
  };
  mocks.props.cart = {
    ...cart,
    items: [
      {
        ...original,
        url_parameters: { customer_id: "123" },
        product: {
          ...original.product,
          cross_sells: [
            {
              id: "offer",
              position: null,
              replace_selected_products: false,
              text: "Add this",
              description: "",
              offered_product: offered,
              offered_product_cross_sell_ids: [],
              discount: null,
              ratings: null,
            },
          ],
        },
      },
    ],
  };
  mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));

  render(<CheckoutPage />);
  await act(() => vi.advanceTimersByTimeAsync(400));
  fireEvent.click(screen.getByRole("button", { name: "Offer" }));
  await act(() => vi.advanceTimersByTimeAsync(400));
  fireEvent.click(screen.getByRole("button", { name: "Accept cross-sell" }));
  await act(() => vi.advanceTimersByTimeAsync(1000));

  expect(mocks.savedCarts.at(-1)?.items.map((item) => item.url_parameters)).toEqual([
    { customer_id: "123" },
    sameSeller ? { customer_id: "123" } : {},
  ]);
});

describe("queued offers", () => {
  const setUp = async ({
    order = cast<string[]>([]),
    acceptedAddOn = false,
    versionUpsell = false,
    sameOfferedProduct = false,
    bundledAddOn = false,
    laterAddOn = false,
    sharedAddOn = false,
    addOnIsStarterVersion = false,
    addOnSeller = "",
    paymentElementType = "card",
    checkoutPayment = config(false),
    surcharges = quote("2999-01-01T00:00:00Z"),
  } = {}) => {
    mocks.props.checkout_payment = checkoutPayment;
    const cart = cast<CartState>(mocks.props.cart);
    const starter = cast<CartItem>(cart.items[0]);
    const offered = (id: string): CartItem => ({
      ...starter,
      product: {
        ...starter.product,
        id,
        permalink: id,
        cross_sells: [],
        ...(addOnSeller && id === "add-on" ? { creator: { ...starter.product.creator, id: addOnSeller } } : {}),
      },
    });
    const position = (id: string) => (order.includes(id) ? order.indexOf(id) : null);
    const crossSell = (id: string, product: string, replace: boolean) => ({
      id,
      position: position(id),
      replace_selected_products: replace,
      text: id,
      description: "",
      offered_product: {
        ...offered(product),
        product: {
          ...offered(product).product,
          bundle_products:
            bundledAddOn && replace
              ? [
                  {
                    product_id: "add-on",
                    name: "",
                    thumbnail_url: null,
                    native_type: "digital" as const,
                    url: "",
                    quantity: 1,
                    variant: null,
                    custom_fields: [],
                  },
                ]
              : [],
        },
        accepted_offer: null,
      },
      offered_product_cross_sell_ids: replace && sharedAddOn ? ["add-on-offer"] : [],
      discount: null,
      ratings: null,
    });
    const addOnOffer = {
      ...crossSell("add-on-offer", sameOfferedProduct ? "complete" : "add-on", false),
      ...(addOnIsStarterVersion ? { offered_product: { ...starter, option_id: "pro", accepted_offer: null } } : {}),
    };
    const option = cast<CartItem["product"]["options"][number]>({ id: "basic", upsell_offered_variant_id: "pro" });
    const item: CartItem = {
      ...starter,
      ...(versionUpsell ? { option_id: "basic" } : {}),
      product: {
        ...starter.product,
        ...(versionUpsell
          ? {
              options: [option, { ...option, id: "pro", upsell_offered_variant_id: null }],
              upsell: { id: "version-offer", position: position("version-offer"), text: "", description: "" },
            }
          : {}),
        cross_sells: [
          addOnOffer,
          crossSell("replacement-offer", "complete", true),
          ...(laterAddOn ? [crossSell("later-offer", "later", false)] : []),
        ],
      },
    };
    mocks.props.cart = {
      ...cart,
      items: [
        item,
        ...(bundledAddOn
          ? [
              {
                ...offered("second"),
                product: { ...offered("second").product, cross_sells: [crossSell("add-on-offer", "add-on", false)] },
              },
            ]
          : []),
        ...(acceptedAddOn
          ? [
              {
                ...offered("add-on"),
                accepted_offer: { id: "add-on-offer", original_product_id: starter.product.id, discount: null },
              },
            ]
          : []),
      ],
    };
    mocks.surcharges.mockResolvedValue(surcharges);
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    if (paymentElementType !== "card") await click(`Pick ${paymentElementType}`);
    await click("Offer");
  };
  const click = async (name: string) => {
    fireEvent.click(screen.getByRole("button", { name }));
    await act(() => vi.advanceTimersByTimeAsync(1000));
  };
  const currentOffer = () => screen.queryByLabelText("current offer")?.textContent;
  const savedPermalinks = () => mocks.savedCarts.at(-1)?.items.map(({ product }) => product.permalink);

  it("offers the replacement first and drops the add-on when it is accepted", async () => {
    await setUp();
    expect(currentOffer()).toBe("replacement-offer");
    await click("Accept cross-sell");
    expect(currentOffer()).toBeUndefined();
    expect(savedPermalinks()).toEqual(["complete"]);
  });

  it("offers an add-on that goes with the replacement too after the replacement is accepted", async () => {
    await setUp({ sharedAddOn: true });
    await click("Accept cross-sell");
    expect(currentOffer()).toBe("add-on-offer");
    await click("Accept cross-sell");
    expect(currentOffer()).toBeUndefined();
    expect(savedPermalinks()).toEqual(["complete", "add-on"]);
    expect(mocks.savedCarts.at(-1)?.items[1]?.accepted_offer).toMatchObject({
      id: "add-on-offer",
      original_product_id: "complete",
    });
  });

  it("does not offer an add-on that the accepted bundle already contains", async () => {
    await setUp({ sharedAddOn: true, bundledAddOn: true });
    expect(currentOffer()).toBe("replacement-offer");
    await click("Accept cross-sell");
    expect(currentOffer()).toBeUndefined();
    expect(savedPermalinks()).toEqual(["second", "complete"]);
  });

  it("moves an add-on already in the cart to the replacement it goes with too", async () => {
    await setUp({ acceptedAddOn: true, sharedAddOn: true });
    expect(currentOffer()).toBe("replacement-offer");
    await click("Accept cross-sell");
    expect(currentOffer()).toBeUndefined();
    expect(savedPermalinks()).toEqual(["add-on", "complete"]);
    expect(mocks.savedCarts.at(-1)?.items[0]?.accepted_offer).toMatchObject({
      id: "add-on-offer",
      original_product_id: "complete",
    });
  });

  it("does not offer another version of the product that the buyer just replaced", async () => {
    await setUp({ sharedAddOn: true, addOnIsStarterVersion: true });
    expect(currentOffer()).toBe("replacement-offer");
    await click("Accept cross-sell");
    expect(currentOffer()).toBeUndefined();
    expect(savedPermalinks()).toEqual(["complete"]);
  });

  it.each([
    { picked: "ideal", shown: undefined },
    { picked: "link", shown: "add-on-offer" },
  ])("shows another seller's offer to a buyer who picked $picked: $shown", async ({ picked, shown }) => {
    await setUp({ addOnSeller: "other-seller", paymentElementType: picked });
    expect(currentOffer()).toBe("replacement-offer");
    await click("Decline cross-sell");
    expect(currentOffer()).toBe(shown);
  });

  it("leaves another seller's product out when a seller tests their own checkout", async () => {
    mocks.loggedIn.user = { id: cast<CartState>(mocks.props.cart).items[0]?.product.creator.id ?? "" };
    await setUp({ addOnSeller: "other-seller" });
    await click("Decline cross-sell");
    expect(currentOffer()).toBe("add-on-offer");
    await click("Accept cross-sell");
    expect(currentOffer()).toBeUndefined();
    expect(savedPermalinks()).toEqual(["test-product"]);
    expect(showAlert).toHaveBeenCalledWith(expect.stringContaining("because this is a test purchase"), "info");
  });

  it.each([
    { from: "usd", asksAgain: false },
    { from: "cad", asksAgain: true },
  ])("asks for another Pay click after the charge moves from $from to usd: $asksAgain", async ({ from, asksAgain }) => {
    const server = config(false);
    if (server.integration !== "payment_element") throw new Error("wrong integration");
    server.elements_options.buyer_currency_presentment = false;
    await setUp({
      addOnSeller: "other-seller",
      checkoutPayment: config(true),
      surcharges: { ...quote("2999-01-01T00:00:00Z"), ...(from === "usd" ? { buyer_currency_quote: null } : {}) },
    });
    await click("Decline cross-sell");
    await click("Accept cross-sell");
    const save = cast<CartSaveVisit>(mocks.saveVisits.at(-1));
    act(() => {
      save.onStart?.();
      save.onSuccess({ props: { checkout_payment: server } });
      save.onFinish({});
    });
    await act(() => vi.advanceTimersByTimeAsync(1000));

    expect(savedPermalinks()).toEqual(["test-product", "add-on"]);
    expect(mocks.clientOrder).not.toHaveBeenCalled();
    expect(mocks.order).toHaveBeenCalledTimes(asksAgain ? 0 : 1);
    expect(screen.queryByText(/Your cart changed/u) !== null).toBe(asksAgain);
  });

  it.each(["Accept", "Decline"])(
    "asks for another Pay click when the cart save answers before the buyer picks %s on a later offer",
    async (answer) => {
      const server = config(false);
      if (server.integration !== "payment_element") throw new Error("wrong integration");
      server.elements_options.buyer_currency_presentment = false;
      const answerSave = async () => {
        const save = cast<CartSaveVisit>(mocks.saveVisits.at(-1));
        act(() => {
          save.onStart?.();
          save.onSuccess({ props: { checkout_payment: server } });
          save.onFinish({});
        });
        await act(() => vi.advanceTimersByTimeAsync(1000));
      };
      await setUp({ addOnSeller: "other-seller", laterAddOn: true, checkoutPayment: config(true) });
      await click("Decline cross-sell");
      expect(currentOffer()).toBe("add-on-offer");
      await click("Accept cross-sell");
      expect(currentOffer()).toBe("later-offer");
      await answerSave();
      expect(screen.getByLabelText("payment stale").textContent).toBe("true");
      const savesBefore = mocks.saveVisits.length;

      await click(`${answer} cross-sell`);
      expect(currentOffer()).toBeUndefined();
      expect(mocks.saveVisits.length).toBeGreaterThan(savesBefore);
      await answerSave();

      expect(savedPermalinks()).toEqual(["test-product", "add-on", ...(answer === "Accept" ? ["later"] : [])]);
      expect(mocks.clientOrder).not.toHaveBeenCalled();
      expect(mocks.order).not.toHaveBeenCalled();
      expect(screen.queryByText(/Your cart changed/u)).not.toBeNull();
    },
  );

  it("still offers the add-on when the replacement is declined", async () => {
    await setUp();
    await click("Decline cross-sell");
    expect(currentOffer()).toBe("add-on-offer");
    await click("Accept cross-sell");
    expect(currentOffer()).toBeUndefined();
    expect(savedPermalinks()).toEqual(["test-product", "add-on"]);
  });

  it("does not bring a replaced product back through its version upsell", async () => {
    await setUp({ versionUpsell: true });
    await click("Accept cross-sell");
    expect(screen.queryByRole("button", { name: "Accept upsell" })).toBeNull();
    expect(savedPermalinks()).toEqual(["complete"]);
  });

  it("still offers the version upsell after an add-on is accepted", async () => {
    await setUp({ versionUpsell: true });
    await click("Decline cross-sell");
    await click("Accept cross-sell");
    await click("Accept upsell");
    expect(mocks.savedCarts.at(-1)?.items.map(({ option_id }) => option_id)).toContain("pro");
  });

  it("starts with the offers that the seller placed, then goes back to the default order", async () => {
    await setUp({ versionUpsell: true, laterAddOn: true, order: ["version-offer", "later-offer"] });
    await click("Accept upsell");
    expect(currentOffer()).toBe("later-offer");
    await click("Decline cross-sell");
    expect(currentOffer()).toBe("replacement-offer");
    await click("Decline cross-sell");
    expect(currentOffer()).toBe("add-on-offer");
    await click("Decline cross-sell");
    expect(mocks.savedCarts.at(-1)?.items.map(({ option_id }) => option_id)).toEqual(["pro"]);
  });

  it("skips a replacement that the seller placed after an add-on once the add-on is accepted", async () => {
    await setUp({ order: ["add-on-offer", "replacement-offer"] });
    expect(currentOffer()).toBe("add-on-offer");
    await click("Accept cross-sell");
    expect(currentOffer()).toBeUndefined();
    expect(savedPermalinks()).toEqual(["test-product", "add-on"]);
  });

  it("still offers that replacement when the accepted add-on goes with it too", async () => {
    await setUp({ sharedAddOn: true, order: ["add-on-offer", "replacement-offer"] });
    await click("Accept cross-sell");
    expect(currentOffer()).toBe("replacement-offer");
    await click("Accept cross-sell");
    expect(currentOffer()).toBeUndefined();
    expect(savedPermalinks()).toEqual(["add-on", "complete"]);
  });

  it("does not offer a product an accepted offer already added", async () => {
    await setUp({ sameOfferedProduct: true });
    await click("Accept cross-sell");
    expect(currentOffer()).toBeUndefined();
    expect(savedPermalinks()).toEqual(["complete"]);
  });

  it("does not offer an add-on that the accepted bundle already contains", async () => {
    await setUp({ bundledAddOn: true });
    expect(currentOffer()).toBe("replacement-offer");
    await click("Accept cross-sell");
    expect(currentOffer()).toBeUndefined();
    expect(savedPermalinks()).toEqual(["second", "complete"]);
  });

  it("does not offer a replacement that would strand an add-on already in the cart", async () => {
    await setUp({ acceptedAddOn: true });
    expect(currentOffer()).toBeUndefined();
  });
});

it("keeps the automatic owner discount off a gift through submission and quote recovery", async () => {
  mocks.props.checkout_payment = config(false);
  const cart = cast<CartState>(mocks.props.cart);
  cart.discountCodes = [
    {
      code: "OWNER",
      fromUrl: true,
      automatic: true,
      products: {
        "test-product": {
          type: "percent",
          percents: 100,
          existing_customers_only: true,
          minimum_amount_cents: null,
          minimum_quantity: null,
          duration_in_billing_cycles: null,
          expires_at: null,
          product_ids: null,
        },
      },
    },
  ];
  mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
  render(<CheckoutPage />);
  await act(() => vi.advanceTimersByTimeAsync(400));
  expect(mocks.surcharges.mock.lastCall?.[0]).toMatchObject({ products: [{ price: 0 }] });
  fireEvent.click(screen.getByText("Toggle gift"));
  await act(() => vi.advanceTimersByTimeAsync(400));
  expect(mocks.surcharges.mock.lastCall?.[0]).toMatchObject({ products: [{ price: 1000 }] });
  mocks.surcharges.mockClear();
  mocks.order.mockResolvedValueOnce({
    lineItems: { "test-product ": { success: false, error_code: "buyer_currency_quote_invalid" } },
    offerCodes: [],
  });
  fireEvent.click(screen.getByRole("button", { name: "Pay" }));
  await act(() => vi.advanceTimersByTimeAsync(0));
  expect(mocks.order.mock.lastCall?.[0]).toMatchObject({
    lineItems: [{ perceivedPriceCents: 1000, discountCode: null }],
  });
  await act(() => vi.advanceTimersByTimeAsync(400));
  expect(mocks.surcharges.mock.lastCall?.[0]).toMatchObject({ products: [{ price: 1000 }] });
});

it.each([false, true])(
  "loads the new total when the server refuses an order whose tax was inside the price (client-confirm=%s)",
  async (client) => {
    mocks.props.checkout_payment = config(client);
    const included = quote("2999-01-01T00:00:00Z");
    mocks.surcharges.mockResolvedValueOnce({
      ...included,
      tax_included_cents: 167,
      tax_inclusive_line_uids: ["test-product "],
    });
    mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z", 1500));
    const order = client ? mocks.clientOrder : mocks.order;
    order.mockResolvedValueOnce({
      lineItems: { "test-product ": { success: false, error_code: "checkout_total_changed" } },
      offerCodes: [],
    });
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(order.mock.lastCall?.[0]).toMatchObject({ lineItems: [{ taxIncludedInPrice: true }] });
    expect(showAlert).toHaveBeenLastCalledWith("The total just changed. Please review it and try again.", "warning");

    await act(() => vi.advanceTimersByTimeAsync(400));
    expect(screen.getByText("1500")).toBeTruthy();
    expect(order).toHaveBeenCalledOnce();
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(order.mock.lastCall?.[0]).toMatchObject({ lineItems: [{ taxIncludedInPrice: false }] });
  },
);

it.each([false, true])("sends the CAPTCHA offer back with the second try (client-confirm=%s)", async (client) => {
  mocks.props.checkout_payment = config(client);
  mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
  const order = client ? mocks.clientOrder : mocks.order;
  order.mockResolvedValueOnce({
    lineItems: { "test-product ": { success: false } },
    offerCodes: [],
    recaptchaChallengeOffer: "an-offer",
  });
  render(<CheckoutPage />);
  await act(() => vi.advanceTimersByTimeAsync(400));
  fireEvent.click(screen.getByRole("button", { name: "Pay" }));
  await act(() => vi.advanceTimersByTimeAsync(0));

  expect(order.mock.calls.map(([request]) => request)).toMatchObject([
    { recaptchaResponse: "token-1", recaptchaChallengeOffer: null },
    { recaptchaResponse: "token-2", recaptchaChallengeOffer: "an-offer" },
  ]);
});

describe.each([false, true])("checkout expired quote (client-confirm=%s)", (client) => {
  it("refreshes before order creation and only submits the changed quote after another buyer click", async () => {
    mocks.props.checkout_payment = config(client);
    mocks.surcharges
      .mockResolvedValueOnce(quote("2026-09-08T12:00:01Z"))
      .mockResolvedValue(quote("2999-01-01T00:00:00Z", 1500));
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    expect(screen.getByText("1400")).toBeTruthy();
    vi.setSystemTime(new Date("2026-09-08T12:00:02Z"));
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(400));
    expect(mocks.order).not.toHaveBeenCalled();
    expect(mocks.clientOrder).not.toHaveBeenCalled();
    expect(screen.getByText("1500")).toBeTruthy();
    expect(screen.getByText(/Please review the updated total/u)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(client ? mocks.clientOrder : mocks.order).toHaveBeenCalledOnce();
    expect((client ? mocks.clientOrder : mocks.order).mock.calls[0]?.[0].buyerCurrencyQuote).toBe("quote-1500");
    expect(client ? mocks.order : mocks.clientOrder).not.toHaveBeenCalled();
  });

  it("rechecks expiry after awaited analytics before either order consumer", async () => {
    mocks.props.checkout_payment = config(client);
    mocks.surcharges
      .mockResolvedValueOnce(quote("2026-09-08T12:00:01Z"))
      .mockResolvedValue(quote("2999-01-01T00:00:00Z", 1500));
    let finishAnalytics: (() => void) | undefined;
    mocks.analytics.mockImplementation(
      () =>
        new Promise<void>((resolve) => {
          finishAnalytics = resolve;
        }),
    );
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(finishAnalytics).toBeTypeOf("function");
    vi.setSystemTime(new Date("2026-09-08T12:00:02Z"));
    await act(async () => finishAnalytics?.());
    await act(() => vi.advanceTimersByTimeAsync(400));
    expect(mocks.order).not.toHaveBeenCalled();
    expect(mocks.clientOrder).not.toHaveBeenCalled();
    expect(screen.getByText("1500")).toBeTruthy();
    expect(screen.getByRole("button", { name: "Pay" }).hasAttribute("disabled")).toBe(false);
  });
});

const listed = (expiresAt: string, amount = 1500): SurchargesResponse => ({
  vat_id_valid: false,
  has_vat_id_input: false,
  shipping_rate_cents: 0,
  tax_cents: 0,
  tax_included_cents: 0,
  subtotal: 1000,
  buyer_currency_quote: null,
  direct_listed_amount_token: `listed-${amount}`,
  direct_listed_amount_token_expires_at: expiresAt,
  direct_listed_line_allocations: [
    {
      permalink: "test-product",
      price_cents: amount,
      tip_cents: 0,
      tax_cents: 0,
      shipping_cents: 0,
      total_cents: amount,
    },
  ],
});

const listedConfig = (forced: boolean): CheckoutPaymentConfig => ({
  fallback_reason: null,
  disable_wallets: true,
  request_apple_pay_merchant_tokens: false,
  payment_element_wallets: false,
  flat_payment_methods: true,
  integration: "payment_element_client_confirm",
  recurring_upi_registration: false,
  save_card_available: false,
  elements_options: {
    stripe_elements_mode: "payment",
    currency: "eur",
    buyer_currency_presentment: false,
    presentment_amount_cents: 1500,
    listed_currency_display: { currency: "eur", subunit_to_unit: 100 },
    payment_method_types: forced ? ["card", "ideal"] : ["card"],
    payment_method_list_token: null,
    stripe_link_enabled: false,
    stripe_connect_account_id: null,
    direct_listed_card: !forced,
  },
});

describe.each([false, true])("checkout expired listed amount token (method-forced=%s)", (forced) => {
  it("refreshes before order creation and only submits after another Pay click", async () => {
    mocks.props.checkout_payment = listedConfig(forced);
    mocks.surcharges
      .mockResolvedValueOnce(listed("2026-09-08T12:00:01Z"))
      .mockResolvedValue(listed("2999-01-01T00:00:00Z", 1600));
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    expect(screen.getByText("1500")).toBeTruthy();
    vi.setSystemTime(new Date("2026-09-08T12:00:02Z"));
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(400));
    expect(mocks.order).not.toHaveBeenCalled();
    expect(mocks.clientOrder).not.toHaveBeenCalled();
    expect(screen.getByText("1600")).toBeTruthy();
    expect(screen.getByText(/Please review the updated total/u)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(mocks.clientOrder).toHaveBeenCalledOnce();
    expect(mocks.clientOrder.mock.calls[0]?.[0].directListedAmountToken).toBe("listed-1600");
    expect(mocks.order).not.toHaveBeenCalled();
  });

  it("still requires another Pay click when the refreshed listed total is unchanged", async () => {
    mocks.props.checkout_payment = listedConfig(forced);
    mocks.surcharges
      .mockResolvedValueOnce(listed("2026-09-08T12:00:01Z"))
      .mockResolvedValue({ ...listed("2999-01-01T00:00:00Z"), direct_listed_amount_token: "listed-fresh" });
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    vi.setSystemTime(new Date("2026-09-08T12:00:02Z"));
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(400));
    expect(mocks.clientOrder).not.toHaveBeenCalled();
    expect(screen.getByText(/Please review the updated total/u)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(mocks.clientOrder).toHaveBeenCalledOnce();
    expect(mocks.clientOrder.mock.calls[0]?.[0].directListedAmountToken).toBe("listed-fresh");
  });

  it("rechecks listed-token expiry after awaited analytics before either order consumer", async () => {
    mocks.props.checkout_payment = listedConfig(forced);
    mocks.surcharges
      .mockResolvedValueOnce(listed("2026-09-08T12:00:01Z"))
      .mockResolvedValue(listed("2999-01-01T00:00:00Z", 1600));
    let finishAnalytics: (() => void) | undefined;
    mocks.analytics.mockImplementation(
      () =>
        new Promise<void>((resolve) => {
          finishAnalytics = resolve;
        }),
    );
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(finishAnalytics).toBeTypeOf("function");
    vi.setSystemTime(new Date("2026-09-08T12:00:02Z"));
    await act(async () => finishAnalytics?.());
    await act(() => vi.advanceTimersByTimeAsync(400));
    expect(mocks.order).not.toHaveBeenCalled();
    expect(mocks.clientOrder).not.toHaveBeenCalled();
    expect(screen.getByText("1600")).toBeTruthy();
  });
});

it("keeps a method-forced listed currency when a matching preference is persisted", async () => {
  document.cookie = "gumroad_buyer_currency=eur; path=/";
  mocks.props.checkout_payment = listedConfig(true);
  const offered = [
    { code: "usd", label: "$ (US Dollars)" },
    { code: "eur", label: "€ (Euros)" },
  ];
  mocks.surcharges
    .mockResolvedValueOnce({ ...listed("2026-09-08T12:00:01Z"), available_buyer_currencies: offered })
    .mockResolvedValue({
      ...listed("2999-01-01T00:00:00Z", 1600),
      available_buyer_currencies: offered,
    });
  render(<CheckoutPage />);
  await act(() => vi.advanceTimersByTimeAsync(400));
  expect(screen.getByLabelText("buyer currency").textContent).toBe("eur");
  vi.setSystemTime(new Date("2026-09-08T12:00:02Z"));
  fireEvent.click(screen.getByRole("button", { name: "Pay" }));
  await act(() => vi.advanceTimersByTimeAsync(400));
  expect(mocks.surcharges).toHaveBeenCalledTimes(2);
  expect(screen.getByLabelText("buyer currency").textContent).toBe("eur");
  expect(screen.getByText("1600")).toBeTruthy();
  expect(screen.getByText(/Please review the updated total/u)).toBeTruthy();
  expect(mocks.clientOrder).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole("button", { name: "Pay" }));
  await act(() => vi.advanceTimersByTimeAsync(0));
  expect(mocks.clientOrder).toHaveBeenCalledOnce();
  expect(mocks.clientOrder.mock.calls[0]?.[0].directListedAmountToken).toBe("listed-1600");
  expect(screen.getByLabelText("buyer currency").textContent).toBe("eur");
});

it("holds a cart save until the one in flight finishes, then sends the cart as it stands", async () => {
  mocks.props.checkout_payment = config(false);
  mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
  render(<CheckoutPage />);
  await act(() => vi.advanceTimersByTimeAsync(1000));
  expect(mocks.savedCarts.map(({ discountCodes }) => discountCodes)).toEqual([[]]);
  const inFlight = cast<CartSaveVisit>(mocks.saveVisits[0]);
  inFlight.onStart?.();

  fireEvent.click(screen.getByRole("button", { name: "Apply code" }));
  await act(() => vi.advanceTimersByTimeAsync(1000));
  expect(mocks.savedCarts).toHaveLength(1);

  act(() => {
    inFlight.onSuccess({ props: { checkout_payment: config(false) } });
    inFlight.onFinish({});
  });
  expect(mocks.savedCarts.map(({ discountCodes }) => discountCodes.map(({ code }) => code))).toEqual([[], ["SHOP5"]]);
});

it("drops the queued cart save when the save in flight is interrupted", async () => {
  mocks.props.checkout_payment = config(false);
  mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
  render(<CheckoutPage />);
  await act(() => vi.advanceTimersByTimeAsync(1000));
  const inFlight = cast<CartSaveVisit>(mocks.saveVisits[0]);
  inFlight.onStart?.();

  fireEvent.click(screen.getByRole("button", { name: "Quantity 2" }));
  await act(() => vi.advanceTimersByTimeAsync(1000));
  act(() => inFlight.onFinish(cast({ interrupted: true })));
  await act(() => vi.advanceTimersByTimeAsync(1000));

  expect(mocks.savedCarts).toHaveLength(1);
});

it("resumes an armed Pay only after the totals reflect the codes a save quoted", async () => {
  mocks.props.checkout_payment = config(false);
  const events: string[] = [];
  mocks.surcharges.mockImplementation(() => {
    events.push("quote");
    return Promise.resolve(quote("2999-01-01T00:00:00Z"));
  });
  mocks.order.mockImplementation(() => {
    events.push("order");
    return new Promise(() => {});
  });
  render(<CheckoutPage />);
  await act(() => vi.advanceTimersByTimeAsync(1000));
  const initial = cast<CartSaveVisit>(mocks.saveVisits[0]);
  act(() => {
    initial.onStart?.();
    initial.onSuccess({ props: { checkout_payment: config(false) } });
    initial.onFinish({});
  });

  fireEvent.click(screen.getByRole("button", { name: "Quantity 2" }));
  await act(() => vi.advanceTimersByTimeAsync(400));
  fireEvent.click(screen.getByRole("button", { name: "Pay" }));
  await act(() => vi.advanceTimersByTimeAsync(1000));
  expect(mocks.order).not.toHaveBeenCalled();

  const save = cast<CartSaveVisit>(mocks.saveVisits.at(-1));
  events.length = 0;
  act(() => {
    save.onStart?.();
    save.onSuccess({
      props: {
        checkout_payment: config(false),
        cart: { discountCodes: [{ code: "SHOP5", products: {}, fromUrl: true }] },
      },
    });
    save.onFinish({});
  });
  await act(() => vi.advanceTimersByTimeAsync(400));

  expect(events).toEqual(["quote", "order"]);
});

it.each([
  { answer: "the same codes", discountCodes: [], prices: [1000, 1000] },
  {
    answer: "requoted codes",
    discountCodes: [
      {
        code: "SHOP5",
        fromUrl: true,
        products: {
          "offered-first": {
            type: "fixed" as const,
            cents: 500,
            product_ids: null,
            expires_at: null,
            minimum_quantity: null,
            duration_in_billing_cycles: null,
            minimum_amount_cents: null,
          },
        },
      },
    ],
    prices: [1000, 500],
  },
])("finishes Pay when a save answers with $answer while another offer is open", async ({ discountCodes, prices }) => {
  mocks.props.checkout_payment = config(false);
  const cart = cast<CartState>(mocks.props.cart);
  const original = cast<CartItem>(cart.items[0]);
  const crossSell = (id: string) => ({
    id,
    position: null,
    replace_selected_products: false,
    text: id,
    description: "",
    offered_product: {
      ...original,
      product: { ...original.product, id: `offered-${id}`, permalink: `offered-${id}`, cross_sells: [] },
    },
    offered_product_cross_sell_ids: [],
    discount: null,
    ratings: null,
  });
  mocks.props.cart = {
    ...cart,
    items: [{ ...original, product: { ...original.product, cross_sells: [crossSell("first"), crossSell("second")] } }],
  };
  mocks.surcharges.mockImplementation(({ products }: GetSurchargesRequest) => {
    const total = products.reduce((sum, { price }) => sum + price, 0);
    const result = quote("2999-01-01T00:00:00Z", total);
    if (result.buyer_currency_quote)
      result.buyer_currency_quote.line_allocations = products.map(({ permalink, price }) => ({
        permalink,
        price_cents: price,
        tip_cents: 0,
        tax_cents: 0,
        shipping_cents: 0,
        total_cents: price,
      }));
    return Promise.resolve(result);
  });
  const answerLastSave = () => {
    const save = cast<CartSaveVisit>(mocks.saveVisits.at(-1));
    act(() => {
      save.onStart?.();
      save.onSuccess({ props: { checkout_payment: config(false), cart: { discountCodes } } });
      save.onFinish({});
    });
  };
  render(<CheckoutPage />);
  await act(() => vi.advanceTimersByTimeAsync(1000));

  fireEvent.click(screen.getByRole("button", { name: "Offer" }));
  await act(() => vi.advanceTimersByTimeAsync(400));
  fireEvent.click(screen.getByRole("button", { name: "Accept cross-sell" }));
  await act(() => vi.advanceTimersByTimeAsync(1000));
  answerLastSave();
  await act(() => vi.advanceTimersByTimeAsync(1000));

  const savesBeforeDecline = mocks.saveVisits.length;
  fireEvent.click(screen.getByRole("button", { name: "Decline cross-sell" }));
  expect(screen.getByLabelText("payment stale").textContent).toBe("true");
  await act(() => vi.advanceTimersByTimeAsync(1000));
  expect(mocks.order).not.toHaveBeenCalled();
  expect(mocks.saveVisits).toHaveLength(savesBeforeDecline + 1);
  answerLastSave();
  await act(() => vi.advanceTimersByTimeAsync(1000));

  expect(mocks.order).toHaveBeenCalledOnce();
  expect(mocks.order.mock.lastCall?.[0]).toMatchObject({
    buyerCurrencyQuote: `quote-${prices.reduce((sum, price) => sum + price, 0)}`,
    lineItems: [
      { permalink: "test-product", perceivedPriceCents: prices[0] },
      { permalink: "offered-first", perceivedPriceCents: prices[1] },
    ],
  });
});

it("does not let a queued save's answer lift the hold for a cart it did not send", async () => {
  mocks.props.checkout_payment = config(false);
  mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
  render(<CheckoutPage />);
  await act(() => vi.advanceTimersByTimeAsync(1000));
  const first = cast<CartSaveVisit>(mocks.saveVisits[0]);
  first.onStart?.();

  fireEvent.click(screen.getByRole("button", { name: "Quantity 2" }));
  await act(() => vi.advanceTimersByTimeAsync(1000));
  fireEvent.click(screen.getByRole("button", { name: "Quantity 3" }));
  act(() => {
    first.onSuccess({ props: { checkout_payment: config(false) } });
    first.onFinish({});
  });
  expect(mocks.savedCarts.map(({ items }) => items[0]?.quantity)).toEqual([1, 3]);
  const queued = cast<CartSaveVisit>(mocks.saveVisits[1]);
  queued.onStart?.();

  fireEvent.click(screen.getByRole("button", { name: "Quantity 2" }));
  expect(screen.getByLabelText("payment stale").textContent).toBe("true");
  act(() => {
    queued.onSuccess({ props: { checkout_payment: config(false) } });
    queued.onFinish({});
  });

  expect(screen.getByLabelText("payment stale").textContent).toBe("true");
});

describe.each([false, true])("a press on Pay while the price loads (client-confirm=%s)", (client) => {
  const open = async (nextAmount = 1400) => {
    const next = quote("2999-01-01T00:00:00Z", nextAmount);
    if (next.buyer_currency_quote) next.buyer_currency_quote.token = "quote-new";
    mocks.props.checkout_payment = config(client);
    mocks.surcharges.mockResolvedValueOnce(quote("2999-01-01T00:00:00Z")).mockResolvedValue(next);
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(1000));
    return client ? mocks.clientOrder : mocks.order;
  };
  const press = () => fireEvent.click(screen.getByRole("button", { name: "Offer" }));
  const answerLastSave = (props: Record<string, unknown>) => {
    const save = cast<CartSaveVisit>(mocks.saveVisits.at(-1));
    act(() => {
      save.onStart?.();
      save.onSuccess({ props });
      save.onFinish({});
    });
  };

  it("places one order, with the new quote, when the price is the same", async () => {
    const order = await open();
    fireEvent.click(screen.getByRole("button", { name: "Change email" }));
    press();
    expect(screen.getByText("Updating")).toBeTruthy();
    expect(order).not.toHaveBeenCalled();
    await act(() => vi.advanceTimersByTimeAsync(400));

    expect(order).toHaveBeenCalledOnce();
    expect(order.mock.lastCall?.[0]).toMatchObject({ buyerCurrencyQuote: "quote-new" });
  });

  it("places no order at another price before the buyer presses again", async () => {
    const order = await open(1500);
    fireEvent.click(screen.getByRole("button", { name: "Change email" }));
    press();
    await act(() => vi.advanceTimersByTimeAsync(1000));
    expect(screen.getByText("1500")).toBeTruthy();
    expect(order).not.toHaveBeenCalled();

    press();
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(order).toHaveBeenCalledOnce();
  });

  it("waits for the way to pay for an edited cart, too", async () => {
    const order = await open();
    answerLastSave({ checkout_payment: config(client) });
    fireEvent.click(screen.getByRole("button", { name: "Quantity 2" }));
    press();
    await act(() => vi.advanceTimersByTimeAsync(1000));
    expect(order).not.toHaveBeenCalled();

    answerLastSave({ checkout_payment: config(client) });
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(order).toHaveBeenCalledOnce();
  });

  it("goes on at the new price of an edited cart when the buyer pressed with it on screen", async () => {
    const order = await open(1500);
    answerLastSave({ checkout_payment: config(client) });
    fireEvent.click(screen.getByRole("button", { name: "Quantity 2" }));
    await act(() => vi.advanceTimersByTimeAsync(400));
    expect(screen.getByText("1500")).toBeTruthy();
    press();
    await act(() => vi.advanceTimersByTimeAsync(1000));
    expect(order).not.toHaveBeenCalled();

    answerLastSave({ checkout_payment: config(client) });
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(order).toHaveBeenCalledOnce();
  });

  it("forgets the press when the server does not say how to pay for an edited cart", async () => {
    const order = await open();
    answerLastSave({ checkout_payment: config(client) });
    fireEvent.click(screen.getByRole("button", { name: "Quantity 2" }));
    press();
    await act(() => vi.advanceTimersByTimeAsync(1000));
    answerLastSave({});
    answerLastSave({});
    expect(showAlert).toHaveBeenCalledOnce();

    fireEvent.click(screen.getByRole("button", { name: "Change email" }));
    await act(() => vi.advanceTimersByTimeAsync(1000));
    answerLastSave({ checkout_payment: config(client) });
    await act(() => vi.advanceTimersByTimeAsync(1000));
    expect(screen.getByLabelText("payment stale").textContent).toBe("false");
    expect(order).not.toHaveBeenCalled();
  });
});

const acceptedOffer = {
  id: "cross-sell",
  original_product_id: "original-product",
  discount: { type: "percent" as const, percents: 90, product_ids: null, expires_at: null, minimum_quantity: null },
};

const refusal = (item: CartItem, errorCode: string | null) => ({
  success: false,
  error_message: "Your card was declined.",
  name: "Test product",
  formatted_price: "$10",
  error_code: errorCode,
  is_tax_mismatch: false,
  card_country: null,
  ip_country: null,
  updated_product: { ...item, accepted_offer: null },
});

describe.each([false, true])("checkout refused line with an accepted offer (client-confirm=%s)", (client) => {
  it.each([
    ["a declined card", null],
    ["a duplicate purchase awaiting confirmation", "duplicate_purchase_confirmation_required"],
  ])("keeps the accepted offer on the line saved for retry after %s", async (_, errorCode) => {
    mocks.props.checkout_payment = config(client);
    const cart = cast<CartState>(mocks.props.cart);
    const item = cast<CartItem>(cart.items[0]);
    mocks.props.cart = { ...cart, items: [{ ...item, accepted_offer: acceptedOffer }] };
    mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z", 140));
    (client ? mocks.clientOrder : mocks.order).mockResolvedValue({
      lineItems: { "test-product ": { ...refusal(item, errorCode), permalink: "test-product" } },
      canBuyerSignUp: false,
      offerCodes: [],
    });
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    const [request] = cast<[StartCartPurchaseRequestPayload]>((client ? mocks.clientOrder : mocks.order).mock.calls[0]);
    expect(request.lineItems[0]?.acceptedOffer).toEqual(acceptedOffer);
    mocks.savedCarts.length = 0;
    await act(() => vi.advanceTimersByTimeAsync(1000));

    expect(mocks.savedCarts.at(-1)?.items).toEqual([expect.objectContaining({ accepted_offer: acceptedOffer })]);
  });

  it("keeps the accepted offer on an uncharged line left in the cart after a partly processed payment", async () => {
    mocks.props.checkout_payment = config(client);
    const cart = cast<CartState>(mocks.props.cart);
    const item = cast<CartItem>(cart.items[0]);
    mocks.props.cart = { ...cart, items: [{ ...item, accepted_offer: acceptedOffer }] };
    mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z", 140));
    (client ? mocks.clientOrder : mocks.order).mockRejectedValue(
      Object.assign(new PaymentConfirmedError(), {
        retryable: { lineItems: { "test-product ": refusal(item, null) }, offerCodes: [] },
      }),
    );
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    mocks.savedCarts.length = 0;
    await act(() => vi.advanceTimersByTimeAsync(1000));

    expect(mocks.savedCarts.at(-1)?.items).toEqual([expect.objectContaining({ accepted_offer: acceptedOffer })]);
  });
});

describe("checkout duplicate purchase confirmation", () => {
  it("retries a confirmed duplicate with a fresh reCAPTCHA token instead of the spent one", async () => {
    mocks.props.checkout_payment = config(false);
    mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
    const cart = cast<CartState>(mocks.props.cart);
    const item = cast<CartItem>(cart.items[0]);
    mocks.order
      .mockResolvedValueOnce({
        lineItems: {
          "test-product ": { ...refusal(item, "duplicate_purchase_confirmation_required"), permalink: "test-product" },
        },
        canBuyerSignUp: false,
        offerCodes: [],
      })
      .mockImplementation(() => new Promise(() => {}));

    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));

    expect(mocks.order).toHaveBeenCalledOnce();
    const [first] = cast<[StartCartPurchaseRequestPayload]>(mocks.order.mock.calls[0]);
    expect(first.recaptchaResponse).toBe("token-1");
    expect(first.lineItems[0]?.confirmedDuplicatePurchase).toBe(false);

    fireEvent.click(screen.getByRole("button", { name: "Buy again" }));
    await act(() => vi.advanceTimersByTimeAsync(0));

    expect(mocks.order).toHaveBeenCalledTimes(2);
    const [second] = cast<[StartCartPurchaseRequestPayload]>(mocks.order.mock.calls[1]);
    expect(second.recaptchaResponse).toBe("token-2");
    expect(second.lineItems[0]?.confirmedDuplicatePurchase).toBe(true);
  });
});

describe("checkout in a frame on the seller's site", () => {
  const link = "/checkout?product=test-product&option=tier&embed=true&company=acme";
  const second = (item: CartItem): CartItem => ({
    ...item,
    product: { ...item.product, id: "second", permalink: "second-product" },
  });
  const sale = (permalink: string) => ({
    success: true,
    id: `sale-of-${permalink}`,
    permalink,
    quantity: 3,
    name: "Test product",
    currency_type: "usd",
    non_formatted_price: 1000,
    content_url: "https://gumroad.com/d/content",
  });
  const item = () => cast<CartItem>(cast<CartState>(mocks.props.cart).items[0]);
  const messages = vi.fn();
  const scrollTo = vi.fn();
  const orderRequest = (index: number) => cast<[StartCartPurchaseRequestPayload]>(mocks.order.mock.calls[index])[0];

  const pay = async () => {
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
  };
  const openAndPay = async () => {
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    await pay();
  };
  const askForLook = (appearance: unknown) => {
    window.location.hash = `appearance=${encodeURIComponent(JSON.stringify(appearance))}`;
  };
  const styles = () => Array.from(document.body.querySelectorAll("style"), (style) => style.textContent);
  const answerCartSave = async () => {
    await act(() => vi.advanceTimersByTimeAsync(1000));
    // Taken off the list: each answer needs a save of its own.
    const save = cast<CartSaveVisit>(mocks.saveVisits.pop());
    act(() => {
      save.onStart?.();
      save.onSuccess({ props: { checkout_payment: config(false) } });
      save.onFinish({});
    });
    await act(() => vi.advanceTimersByTimeAsync(400));
  };

  beforeEach(() => {
    window.history.replaceState({}, "", link);
    vi.spyOn(window.parent, "postMessage").mockImplementation(messages);
    vi.spyOn(window, "scrollTo").mockImplementation(scrollTo);
    mocks.props = { ...mocks.props, embed: true, checkout_payment: config(false) };
    mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
  });

  afterEach(() => {
    messages.mockReset();
    scrollTo.mockReset();
    vi.stubGlobal("parent", window);
    window.history.replaceState({}, "", "/");
  });

  it("tells the seller's page what was bought and stays in the frame", async () => {
    mocks.order.mockResolvedValue({
      lineItems: { "test-product ": sale("test-product") },
      canBuyerSignUp: true,
      offerCodes: [],
    });
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    expect(scrollTo).not.toHaveBeenCalled();
    await pay();

    expect(scrollTo).toHaveBeenCalledExactlyOnceWith(0, 0);
    expect(messages).toHaveBeenNthCalledWith(1, { type: "loaded" }, "*");
    expect(messages.mock.calls.slice(-2)).toEqual([
      [{ type: "purchase", sales: [{ id: "sale-of-test-product", permalink: "test-product", quantity: 3 }] }, "*"],
      [{ type: "scroll-into-view", top: 0, bottom: 0 }, "*"],
    ]);
    expect(screen.getByRole("region", { name: "Receipt" }).getAttribute("data-discover-url")).toBeNull();
    expect(screen.queryByRole("button", { name: "Sign up" })).toBeNull();
    expect(screen.queryByRole("region", { name: "Temporary library" })).toBeNull();
    expect(screen.queryByRole("button", { name: "Try again" })).toBeNull();
    expect(window.location.href).toMatch(/\/checkout\?product=test-product&option=tier&embed=true&company=acme$/u);
  });

  it("marks the order and the cart save, and keeps its own mark out of the seller's link parameters", async () => {
    mocks.props = {
      ...mocks.props,
      cart: { ...cast<CartState>(mocks.props.cart), items: [] },
      checkout: {
        ...cast<Record<string, unknown>>(mocks.props.checkout),
        add_products: [{ ...item(), product: item().product, referrer: "" }],
      },
    };
    render(<CheckoutPage />);
    await answerCartSave();
    await pay();

    expect(mocks.saveUrls).toEqual(["/checkout?embed=true"]);
    const { embed, lineItems } = orderRequest(0);
    expect(embed).toBe(true);
    expect(lineItems[0]?.urlParameters).toEqual({ company: "acme" });
  });

  it("keeps its address, so a reload opens the same checkout, and asks for no recommendations", async () => {
    mocks.props.recommendations_above_payment_form = true;
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(1000));

    expect(window.location.search).toBe("?product=test-product&option=tier&embed=true&company=acme");
    expect(router.replace).not.toHaveBeenCalled();
    expect(router.reload).not.toHaveBeenCalled();
    expect(mocks.checkout).toHaveBeenLastCalledWith({ embedded: true, recommendationsAbovePaymentForm: false });
  });

  it("stays on the form and says why, once, when nothing was bought", async () => {
    mocks.props.cart = { ...cast<CartState>(mocks.props.cart), items: [item(), second(item())] };
    const declined = { ...refusal(item(), null), error_message: "Your card was declined." };
    mocks.order.mockResolvedValueOnce({
      lineItems: {
        "test-product ": { ...declined, permalink: "test-product" },
        "second-product ": { ...declined, permalink: "second-product" },
      },
      canBuyerSignUp: false,
      offerCodes: [],
    });
    await openAndPay();

    expect(screen.getByLabelText("refusal").textContent).toBe("Your card was declined.");
    expect(showAlert).not.toHaveBeenCalled();
    expect(screen.queryByRole("region", { name: "Receipt" })).toBeNull();
    expect(messages).not.toHaveBeenCalledWith(expect.objectContaining({ type: "purchase" }), "*");

    // The next try takes the old message away while the card is charged.
    mocks.order.mockReturnValueOnce(new Promise(() => {}));
    await answerCartSave();
    await pay();
    expect(mocks.order).toHaveBeenCalledTimes(2);
    expect(screen.getByLabelText("refusal").textContent).toBe("");
  });

  it("offers another try for the line that a partly refused payment left", async () => {
    mocks.props.cart = { ...cast<CartState>(mocks.props.cart), items: [item(), second(item())] };
    mocks.order.mockResolvedValueOnce({
      lineItems: {
        "test-product ": sale("test-product"),
        "second-product ": { ...refusal(second(item()), null), permalink: "second-product" },
      },
      canBuyerSignUp: false,
      offerCodes: [],
    });
    await openAndPay();

    expect(messages).toHaveBeenCalledWith(
      { type: "purchase", sales: [{ id: "sale-of-test-product", permalink: "test-product", quantity: 3 }] },
      "*",
    );
    // The save of the smaller cart is answered while the buyer still reads the receipt.
    await answerCartSave();
    fireEvent.click(screen.getByRole("button", { name: "Try again" }));
    expect(screen.queryByRole("region", { name: "Receipt" })).toBeNull();
    await answerCartSave();
    expect(screen.getByRole("button", { name: "Pay" })).toHaveProperty("disabled", false);
    const [quoted] = cast<[GetSurchargesRequest]>(mocks.surcharges.mock.lastCall);
    expect(quoted.products.map(({ permalink }) => permalink)).toEqual(["second-product"]);
    await pay();
    expect(orderRequest(1).lineItems.map(({ permalink }) => permalink)).toEqual(["second-product"]);
  });

  it.each([
    ["a declined card", null, "Pay"],
    ["a question about a second purchase", "duplicate_purchase_confirmation_required", "Buy again"],
    ["a partly processed payment", "processing", "Pay"],
  ])("asks for a new membership again after %s", async (_, errorCode, button) => {
    // The server's refreshed line asks for nothing.
    const lineItems = { "test-product ": { ...refusal(item(), errorCode), permalink: "test-product" } };
    const asked = { ...item(), force_new_subscription: true };
    mocks.props.cart = { ...cast<CartState>(mocks.props.cart), items: [asked] };
    if (errorCode === "processing")
      mocks.order.mockRejectedValueOnce(
        Object.assign(new PaymentConfirmedError(), { retryable: { lineItems, offerCodes: [] } }),
      );
    else mocks.order.mockResolvedValueOnce({ lineItems, canBuyerSignUp: false, offerCodes: [] });
    await openAndPay();
    if (button === "Pay") await answerCartSave();
    fireEvent.click(screen.getByRole("button", { name: button }));
    await act(() => vi.advanceTimersByTimeAsync(0));

    expect(mocks.order).toHaveBeenCalledTimes(2);
    expect([0, 1].map((index) => orderRequest(index).lineItems[0]?.forceNewSubscription)).toEqual([true, true]);
  });

  it("wears the look of the page around it, up to the receipt, over the seller's own", async () => {
    mocks.props.checkout_style = {
      css: "",
      seller_id: item().product.creator.id,
      theme: {
        accent_color: "#0000ff",
        indicator_color: "#0000ff",
        background_color: "#ffffff",
        text_color: "#000000",
        danger_color: "#dc341e",
        font_family: "serif",
        border_radius: "4px",
      },
    };
    mocks.props.stripe_fonts_css_source = "profile-fonts.css";
    vi.stubGlobal("parent", { postMessage: messages });
    render(<CheckoutPage />);
    expect(screen.getByLabelText("accent color").textContent).toBe("#0000ff");
    expect(screen.getByLabelText("compact").textContent).toBe("undefined");
    expect(screen.getByLabelText("fonts of the card fields").textContent).toBe("Ours, profile-fonts.css");
    expect(styles()).toEqual([]);
    cleanup();

    askForLook({ layout: "compact", variables: { colorPrimary: "#ff0000" } });
    mocks.order.mockResolvedValue({
      lineItems: { "test-product ": sale("test-product") },
      canBuyerSignUp: false,
      offerCodes: [],
    });
    render(<CheckoutPage />);
    expect(screen.getByLabelText("accent color").textContent).toBe("#ff0000");
    expect(screen.getByLabelText("compact").textContent).toBe("true");
    expect(screen.getByLabelText("fonts of the card fields").textContent).toBe("Ours");
    expect(styles()).toEqual([expect.stringContaining("--colorPrimary:#ff0000")]);

    await act(() => vi.advanceTimersByTimeAsync(400));
    await pay();
    expect(screen.getByRole("region", { name: "Receipt" })).toBeTruthy();
    expect(styles()).toHaveLength(1);
  });

  it("changes nothing outside a frame", async () => {
    mocks.props.embed = false;
    vi.stubGlobal("parent", { postMessage: messages });
    askForLook({ layout: "compact" });
    mocks.order.mockResolvedValue({
      lineItems: { "test-product ": { ...sale("test-product"), content_url: null } },
      canBuyerSignUp: true,
      offerCodes: [],
    });
    await openAndPay();

    expect(messages).not.toHaveBeenCalled();
    expect(screen.getByRole("region", { name: "Receipt" }).getAttribute("data-discover-url")).toBe(
      "https://example.com",
    );
    expect(orderRequest(0).embed).toBe(false);
    await act(() => vi.advanceTimersByTimeAsync(1000));
    expect(new Set(mocks.saveUrls)).toEqual(new Set(["/checkout"]));
    expect(mocks.checkout).toHaveBeenLastCalledWith({ embedded: false, recommendationsAbovePaymentForm: false });
    expect(styles()).toEqual([]);
  });

  it("still opens the receipt page for a refused payment outside a frame", async () => {
    mocks.props.embed = false;
    mocks.order.mockResolvedValue({
      lineItems: { "test-product ": { ...refusal(item(), null), permalink: "test-product" } },
      canBuyerSignUp: true,
      offerCodes: [],
    });
    await openAndPay();

    expect(screen.getByRole("region", { name: "Receipt" })).toBeTruthy();
    expect(screen.getByRole("button", { name: "Sign up" })).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Try again" })).toBeNull();
    expect(showAlert).not.toHaveBeenCalled();
    expect(scrollTo).not.toHaveBeenCalled();
  });
});

describe("a guest who bought one bundle", () => {
  const buyBundle = async (hasBundlePage: boolean) => {
    const goTo = vi.spyOn(window.location, "href", "set").mockImplementation(() => {});
    mocks.props.checkout_payment = config(false);
    mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
    mocks.order.mockResolvedValue({
      lineItems: {
        "test-product ": {
          success: true,
          id: "sale",
          permalink: "test-product",
          name: "Test product",
          currency_type: "usd",
          content_url: "https://gumroad.com/d/bundle",
          bundle_products: [{ id: "loops", content_url: "https://gumroad.com/d/loops" }],
          has_bundle_page: hasBundlePage,
        },
      },
      canBuyerSignUp: true,
      offerCodes: [],
    });
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    return goTo;
  };

  it("goes to the page of a bundle with files of its own", async () => {
    expect(await buyBundle(true)).toHaveBeenCalledExactlyOnceWith("https://gumroad.com/d/bundle?receipt=true");
  });

  it("gets a fresh checkout when going back restores the blank page they left", async () => {
    const reload = vi.spyOn(window.location, "reload").mockImplementation(() => {});
    await buyBundle(true);

    window.dispatchEvent(Object.assign(new Event("pageshow"), { persisted: false }));
    expect(reload).not.toHaveBeenCalled();
    window.dispatchEvent(Object.assign(new Event("pageshow"), { persisted: true }));
    expect(reload).toHaveBeenCalledOnce();
  });

  it("stays and sees the products of any other bundle", async () => {
    expect(await buyBundle(false)).not.toHaveBeenCalled();
    expect(screen.getByRole("region", { name: "Temporary library" })).toBeTruthy();
  });
});

describe("a buyer who goes back to the checkout after paying", () => {
  const sale = { success: true, id: "sale", permalink: "test-product", name: "Test product", currency_type: "usd" };
  const buy = async (lineItem: object = { ...sale, content_url: null }) => {
    mocks.props.checkout_payment = config(false);
    mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
    mocks.order.mockResolvedValue({
      lineItems: { "test-product ": lineItem },
      canBuyerSignUp: true,
      offerCodes: [],
    });
    const view = render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(screen.getByRole("region", { name: "Receipt" })).toBeTruthy();
    view.unmount();
  };
  const openCheckout = async (items: CartItem[] = []) => {
    mocks.props.cart = { ...cast<CartState>(mocks.props.cart), items };
    const view = render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    const shown = screen.getByLabelText("completed purchase").textContent;
    view.unmount();
    return shown;
  };
  const boughtItem = () => cast<CartItem>(cast<CartState>(mocks.props.cart).items[0]);

  beforeEach(() => {
    window.sessionStorage.clear();
    mocks.props.completed_purchase_notice = true;
  });
  afterEach(() => window.sessionStorage.clear());

  it("sees what they bought on the empty checkout", async () => {
    const { name } = boughtItem().product;
    expect(name).not.toBe("");
    await buy();
    expect(await openCheckout()).toBe(name);
  });

  it("sees the general empty checkout when they never paid", async () => {
    expect(await openCheckout()).toBe("");
  });

  it("no longer sees the purchase after they put something else in the cart", async () => {
    const item = boughtItem();
    await buy();
    expect(await openCheckout([item])).toBe("");
    expect(await openCheckout()).toBe("");
  });

  it("does not see a refused payment as a purchase", async () => {
    await buy({ success: false, permalink: "test-product", error_message: "Declined", name: "Test product" });
    expect(await openCheckout()).toBe("");
  });

  it("sees the general empty checkout while the feature is off", async () => {
    mocks.props.completed_purchase_notice = false;
    await buy();
    mocks.props.completed_purchase_notice = true;
    expect(await openCheckout()).toBe("");
  });
});

describe("a link that names the buyer", () => {
  it("keeps the buyer's name for a retry after a declined order and a reload", async () => {
    const checkout = cast<Record<string, unknown>>(mocks.props.checkout);
    const item = cast<CartItem>(cast<CartState>(mocks.props.cart).items[0]);
    mocks.props.buyer_prefill = { cart_id: "cart" };
    mocks.props.checkout_payment = config(false);
    mocks.props.checkout = { ...checkout, full_name: "Jane Doe" };
    mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
    mocks.order.mockResolvedValueOnce({
      lineItems: { "test-product ": { ...refusal(item, null), permalink: "test-product" } },
      canBuyerSignUp: false,
      offerCodes: [],
    });
    const openAndPay = async () => {
      render(<CheckoutPage />);
      await act(() => vi.advanceTimersByTimeAsync(400));
      fireEvent.click(screen.getByRole("button", { name: "Pay" }));
      await act(() => vi.advanceTimersByTimeAsync(0));
    };
    await openAndPay();
    expect(screen.getByRole("region", { name: "Receipt" })).toBeTruthy();
    window.dispatchEvent(new Event("pagehide"));
    cleanup();

    mocks.props.checkout = checkout;
    vi.spyOn(performance, "getEntriesByType").mockReturnValue([cast<PerformanceEntry>({ type: "reload" })]);
    await openAndPay();
    expect(mocks.order).toHaveBeenNthCalledWith(
      2,
      expect.objectContaining({ fullName: "Jane Doe" }),
      expect.anything(),
    );
  });

  it("quotes and orders with the name and country from the link", async () => {
    mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
    mocks.props = {
      ...mocks.props,
      checkout_payment: config(false),
      checkout: {
        ...cast<Record<string, unknown>>(mocks.props.checkout),
        countries: { US: "United States", DE: "Germany" },
        full_name: "Jane Doe",
        country: "DE",
        state: null,
        address: null,
      },
    };
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));

    expect(mocks.surcharges).toHaveBeenCalledWith(expect.objectContaining({ country: "DE" }), expect.anything());
    expect(mocks.order).toHaveBeenCalledWith(
      expect.objectContaining({ fullName: "Jane Doe", taxCountryElection: "DE", shippingInfo: null }),
      expect.anything(),
    );
  });
});
