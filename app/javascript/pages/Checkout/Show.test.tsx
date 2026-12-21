// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { type SurchargesResponse } from "$app/data/customer_surcharge";
import { PaymentConfirmedError } from "$app/data/order";
import { type StartCartPurchaseRequestPayload } from "$app/data/purchase";
import CheckoutPage from "$app/pages/Checkout/Show";
import { PLACEHOLDER_CART_ITEM } from "$app/utils/cart";
import { cast } from "$app/utils/cast";

import { type CartItem, type CartState } from "$app/components/Checkout/cartState";
import { type CartSaveCallbacks } from "$app/components/Checkout/checkoutPaymentRefresh";
import { type CheckoutPaymentConfig, PayRecapContext, useState } from "$app/components/Checkout/payment";

type CartSaveVisit = CartSaveCallbacks & { onStart?: () => void };

const mocks = vi.hoisted(() => {
  const props: Record<string, unknown> = {};
  const savedCarts: CartState[] = [];
  const saveVisits: CartSaveVisit[] = [];
  return {
    props,
    savedCarts,
    saveVisits,
    surcharges: vi.fn(),
    order: vi.fn(),
    clientOrder: vi.fn(),
    analytics: vi.fn(),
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
vi.mock("$app/components/LoggedInUser", () => ({ useLoggedInUser: () => null }));
vi.mock("$app/components/useAddThirdPartyAnalytics", () => ({ useAddThirdPartyAnalytics: () => vi.fn() }));
vi.mock("$app/components/useIsAboveBreakpoint", () => ({ useIsAboveBreakpoint: () => true }));
vi.mock("$app/components/Checkout/Receipt", () => ({ Receipt: () => <div>Checkout receipt</div> }));
vi.mock("$app/components/Checkout/TemporaryLibrary", () => ({ TemporaryLibrary: () => null }));
vi.mock("$app/components/Checkout/CrossSellModal", () => ({ CrossSellModal: () => null }));
vi.mock("$app/components/Checkout/UpsellModal", () => ({ UpsellModal: () => null }));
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
    const [data, setFormData] = React.useState(initial);
    const setData = (next: React.SetStateAction<{ cart: CartState }> | string, value?: string) => {
      if (next === "cart.email") setFormData((prev) => ({ cart: { ...prev.cart, email: value ?? "" } }));
      else if (typeof next === "string") throw new Error(`Unexpected form key: ${next}`);
      else setFormData(next);
    };
    const patch = vi.fn((_url: string, visit: CartSaveVisit) => {
      mocks.savedCarts.push(data.cart);
      mocks.saveVisits.push(visit);
    });
    return { data, setData, patch, cancel: vi.fn() };
  },
}));
const payRecap = { amount: "$10", paidLines: [] };
// Replace only collection of payment credentials. Show's real pay(), reducer, quote fetch,
// and choice of order endpoint remain in the test; no processor or payment is contacted.
vi.mock("$app/components/Checkout", () => ({
  Checkout: ({
    cart,
    updateCart,
    payConfirmation,
  }: {
    cart: CartState;
    updateCart: (updated: Partial<CartState>) => void;
    payConfirmation?: React.ReactNode;
  }) => {
    const [state, dispatch] = useState();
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
        <output>
          {state.surcharges.type === "loaded"
            ? (state.surcharges.result.direct_listed_line_allocations?.[0]?.total_cents ??
              state.surcharges.result.buyer_currency_quote?.presentment_total_cents)
            : "Updating"}
        </output>
        <p aria-label="payment required">{String(state.products[0]?.requirePayment)}</p>
        <p>{state.warning}</p>
        <p aria-label="buyer currency">{state.buyerCurrency}</p>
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
        <button onClick={() => dispatch({ type: "set-value", email: "returning@example.com" })}>
          Use returning email
        </button>
        <button onClick={() => dispatch({ type: "set-value", email: "buyer@example.com" })}>Use first email</button>
        {/* The real summary formats this; the confirmation only repeats it. */}
        <PayRecapContext.Provider value={payRecap}>{payConfirmation}</PayRecapContext.Provider>
        <button onClick={() => updateCart({ items: cart.items.map((item) => ({ ...item, option_id: "premium" })) })}>
          Change tier
        </button>
        {[1, 2, 3].map((quantity) => (
          <button
            key={quantity}
            onClick={() => updateCart({ items: cart.items.map((item) => ({ ...item, quantity })) })}
          >
            Quantity {quantity}
          </button>
        ))}
        <p aria-label="payment stale">{String(state.checkoutPaymentStale)}</p>
        <p aria-label="trial available">{String(!!cart.items[0]?.product.free_trial)}</p>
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
  vi.stubGlobal("SSR", false);
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-09-08T12:00:00Z"));
  vi.stubGlobal("Routes", { checkout_path: () => "/checkout" });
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
  mocks.saveVisits.length = 0;
  mocks.recaptchaExecutions = 0;
  cleanup();
  vi.useRealTimers();
  vi.resetAllMocks();
  document.cookie = "gumroad_buyer_currency=; path=/; max-age=0";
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

it("re-quotes a trial when the buyer email changes before allowing payment", async () => {
  const cart = cast<CartState>(mocks.props.cart);
  const trialItem = {
    ...cast<CartItem>(cart.items[0]),
    product: {
      ...cast<CartItem>(cart.items[0]).product,
      free_trial_enabled: true,
      free_trial: { duration: { amount: 1, unit: "week" as const } },
    },
  };
  mocks.props.cart = { ...cart, items: [trialItem] };
  mocks.props.checkout_payment = config(false);
  mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));

  render(<CheckoutPage />);
  await act(() => vi.advanceTimersByTimeAsync(1000));
  const initial = cast<CartSaveVisit>(mocks.saveVisits[0]);
  act(() => {
    initial.onStart?.();
    initial.onSuccess({ props: { checkout_payment: config(false), cart: { ...cart, items: [trialItem] } } });
    initial.onFinish({});
  });

  fireEvent.click(screen.getByRole("button", { name: "Use returning email" }));
  expect(screen.getByLabelText("payment stale").textContent).toBe("true");
  await act(() => vi.advanceTimersByTimeAsync(1000));
  const save = cast<CartSaveVisit>(mocks.saveVisits.at(-1));
  const noTrialItem = { ...trialItem, product: { ...trialItem.product, free_trial: null } };
  act(() => {
    save.onStart?.();
    save.onSuccess({
      props: { checkout_payment: config(false), cart: { ...mocks.savedCarts.at(-1), items: [noTrialItem] } },
    });
    save.onFinish({});
  });

  expect(screen.getByLabelText("trial available").textContent).toBe("false");
  expect(screen.getByLabelText("payment stale").textContent).toBe("false");
});

describe("checkout free trial withdrawn by a later quote", () => {
  const trial = { duration: { amount: 1, unit: "week" as const } };
  const membership = (freeTrial: typeof trial | null) => {
    const item = cast<CartItem>(cast<CartState>(mocks.props.cart).items[0]);
    return {
      ...item,
      product: { ...item.product, name: "Studio pass", free_trial_enabled: true, free_trial: freeTrial },
    };
  };
  it.each([
    { cycles: 1, required: true },
    { cycles: null, required: false },
  ])("checks for a later paid renewal when a restart costs zero ($cycles cycles)", async ({ cycles, required }) => {
    const item = membership(null);
    const cart = cast<CartState>(mocks.props.cart);
    cart.items = [
      {
        ...item,
        recurrence: "monthly",
        restart_intent: "fresh",
        product: {
          ...item.product,
          restart_without_charge: true,
          restart_schedule: { payments_left: null, next_charge_at: "2026-06-01T00:00:00Z", last_charge_at: null },
        },
      },
    ];
    cart.discountCodes = [
      {
        code: "COMP",
        fromUrl: false,
        products: {
          "test-product": {
            type: "percent",
            percents: 100,
            minimum_amount_cents: null,
            minimum_quantity: null,
            duration_in_billing_cycles: cycles,
            expires_at: null,
            product_ids: null,
          },
        },
      },
    ];
    mocks.props.checkout_payment = config(false);
    mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    expect(screen.getByLabelText("payment required").textContent).toBe(String(required));
  });

  it("waits for the first trial quote for the email from the checkout link", async () => {
    const original = window.location.href;
    try {
      window.history.replaceState({}, "", "?email=returning%40example.com");
      mocks.props.cart = { ...cast<CartState>(mocks.props.cart), items: [membership(trial)] };
      mocks.props.checkout_payment = config(false);
      mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
      render(<CheckoutPage />);
      expect(screen.getByLabelText("payment stale").textContent).toBe("true");

      await answerSave(null);

      expect(mocks.savedCarts[0]?.email).toBe("returning@example.com");
      expect(screen.getByLabelText("trial available").textContent).toBe("false");
      expect(screen.getByLabelText("payment stale").textContent).toBe("false");
    } finally {
      window.history.replaceState({}, "", original);
    }
  });

  const load = async (freeTrial: typeof trial | null) => {
    mocks.props.cart = { ...cast<CartState>(mocks.props.cart), items: [membership(freeTrial)] };
    mocks.props.checkout_payment = config(false);
    mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
    render(<CheckoutPage />);
    await answerSave(freeTrial);
  };
  // The server's answer to the newest cart save, with its trial eligibility for the email saved.
  const answerSave = async (freeTrial: typeof trial | null) => {
    await act(() => vi.advanceTimersByTimeAsync(1000));
    const save = cast<CartSaveVisit>(mocks.saveVisits.at(-1));
    act(() => {
      save.onStart?.();
      save.onSuccess({
        props: {
          checkout_payment: config(false),
          cart: { ...mocks.savedCarts.at(-1), items: [membership(freeTrial)] },
        },
      });
      save.onFinish({});
    });
    await act(() => vi.advanceTimersByTimeAsync(400));
  };
  const clickPay = async () => {
    fireEvent.click(screen.getByRole("button", { name: "Pay" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
  };
  const question = "Your order includes Studio pass. You'll pay $10 today.";

  it("sends the quoted charge when an overdue fixed plan keeps its price", async () => {
    const item = membership(null);
    const cart = cast<CartState>(mocks.props.cart);
    cart.items = [
      {
        ...item,
        recurrence: "monthly",
        restart_intent: "fresh",
        product: {
          ...item.product,
          restart_schedule: { payments_left: 2, current_price_cents: 700, next_charge_at: null, last_charge_at: null },
        },
      },
    ];
    mocks.props.checkout_payment = config(false);
    mocks.surcharges.mockResolvedValue(quote("2999-01-01T00:00:00Z"));
    render(<CheckoutPage />);
    await act(() => vi.advanceTimersByTimeAsync(400));
    await clickPay();
    expect(mocks.order.mock.lastCall?.[0]).toMatchObject({
      lineItems: [{ perceivedPriceCents: 700, restartChargeCents: 700, restartWithoutCharge: false }],
    });
  });

  it("still asks before charging when the buyer changes tiers after losing a trial", async () => {
    await load(trial);
    fireEvent.click(screen.getByRole("button", { name: "Use returning email" }));
    await answerSave(null);
    fireEvent.click(screen.getByRole("button", { name: "Change tier" }));
    await answerSave(null);
    await clickPay();
    expect(screen.getByText(question)).toBeTruthy();
    expect(mocks.order).not.toHaveBeenCalled();
  });

  it("asks the buyer to confirm the amount and submits nothing until they do", async () => {
    await load(trial);
    fireEvent.click(screen.getByRole("button", { name: "Use returning email" }));
    await answerSave(null);

    await clickPay();
    expect(screen.getByText(question)).toBeTruthy();
    expect(mocks.order).not.toHaveBeenCalled();

    // Going back charges nothing and leaves the question owed.
    fireEvent.click(screen.getByRole("button", { name: "Go back" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(screen.queryByText(question)).toBeNull();
    expect(mocks.order).not.toHaveBeenCalled();

    await clickPay();
    expect(mocks.order).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Pay $10" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(screen.queryByText(question)).toBeNull();
    expect(mocks.order).toHaveBeenCalledTimes(1);
    expect(mocks.order.mock.lastCall?.[0]).toMatchObject({ lineItems: [{ perceivedFreeTrialDuration: null }] });
  });

  it("cannot confirm while the quote behind the amount is being replaced", async () => {
    await load(trial);
    fireEvent.click(screen.getByRole("button", { name: "Use returning email" }));
    await answerSave(null);
    await clickPay();

    fireEvent.click(screen.getByRole("button", { name: "Quantity 2" }));
    expect(screen.getByLabelText("payment stale").textContent).toBe("true");
    expect(screen.queryByText(question)).toBeNull();
    expect(mocks.order).not.toHaveBeenCalled();

    await answerSave(null);
    expect(screen.getByLabelText("payment stale").textContent).toBe("false");
    await clickPay();
    expect(screen.getByRole("button", { name: "Go back" })).toBeTruthy();
    expect(mocks.order).not.toHaveBeenCalled();
  });

  it.each([false, true])(
    "shows a guest the restart receipt even with content or a bundle, bundle=%s",
    async (bundle) => {
      await load(null);
      mocks.order.mockResolvedValueOnce({
        lineItems: {
          "test-product ": {
            success: true,
            restart_without_charge: true,
            content_url: "https://app.example.test/content",
            currency_type: "usd",
            bundle_products: bundle ? [{ id: "book" }] : [],
          },
        },
        canBuyerSignUp: false,
        offerCodes: [],
      });
      await clickPay();
      expect(screen.getByText("Checkout receipt")).toBeTruthy();
    },
  );

  it("asks again after a failed payment when the buyer changes quantity", async () => {
    await load(trial);
    fireEvent.click(screen.getByRole("button", { name: "Use returning email" }));
    await answerSave(null);
    await clickPay();
    mocks.order.mockResolvedValueOnce({
      lineItems: { "test-product ": { success: false, error_code: "buyer_currency_quote_invalid" } },
      offerCodes: [],
    });
    fireEvent.click(screen.getByRole("button", { name: "Pay $10" }));
    await act(() => vi.advanceTimersByTimeAsync(400));
    expect(mocks.order).toHaveBeenCalledOnce();
    fireEvent.click(screen.getByRole("button", { name: "Quantity 2" }));
    await answerSave(null);
    await clickPay();
    expect(screen.getByText(question)).toBeTruthy();
    expect(mocks.order).toHaveBeenCalledOnce();
  });

  it("holds a confirmation through a retry of the same answer", async () => {
    await load(trial);
    fireEvent.click(screen.getByRole("button", { name: "Use returning email" }));
    await answerSave(null);
    await clickPay();
    mocks.order.mockResolvedValueOnce({
      lineItems: {
        "test-product ": {
          ...refusal(membership(null), "duplicate_purchase_confirmation_required"),
          permalink: "test-product",
        },
      },
      canBuyerSignUp: false,
      offerCodes: [],
    });
    fireEvent.click(screen.getByRole("button", { name: "Pay $10" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(mocks.order).toHaveBeenCalledTimes(1);

    fireEvent.click(screen.getByRole("button", { name: "Buy again" }));
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(screen.queryByText(question)).toBeNull();
    expect(mocks.order).toHaveBeenCalledTimes(2);
  });

  it("asks again once the trial has come back and been withdrawn again", async () => {
    await load(trial);
    fireEvent.click(screen.getByRole("button", { name: "Use returning email" }));
    await answerSave(null);
    fireEvent.click(screen.getByRole("button", { name: "Use first email" }));
    await answerSave(trial);
    fireEvent.click(screen.getByRole("button", { name: "Use returning email" }));
    await answerSave(null);

    await clickPay();
    expect(screen.getByText(question)).toBeTruthy();
    expect(mocks.order).not.toHaveBeenCalled();
  });

  it("does not ask once the email changes back and the trial returns", async () => {
    await load(trial);
    fireEvent.click(screen.getByRole("button", { name: "Use returning email" }));
    await answerSave(null);
    fireEvent.click(screen.getByRole("button", { name: "Use first email" }));
    await answerSave(trial);

    await clickPay();
    expect(screen.queryByText(question)).toBeNull();
    expect(mocks.order).toHaveBeenCalledTimes(1);
    expect(mocks.order.mock.lastCall?.[0]).toMatchObject({
      lineItems: [{ perceivedFreeTrialDuration: trial.duration }],
    });
  });

  it("pays without asking when an eligible buyer keeps the trial", async () => {
    await load(trial);
    fireEvent.click(screen.getByRole("button", { name: "Use returning email" }));
    await answerSave(trial);

    await clickPay();
    expect(screen.queryByText(question)).toBeNull();
    expect(mocks.order).toHaveBeenCalledTimes(1);
  });

  it("pays without asking when the page loaded without the trial", async () => {
    await load(null);

    await clickPay();
    expect(screen.queryByText(question)).toBeNull();
    expect(mocks.order).toHaveBeenCalledTimes(1);
  });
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
