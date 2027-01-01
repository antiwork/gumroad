// @vitest-environment happy-dom
import type { Stripe, StripeElements } from "@stripe/stripe-js";
import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { type CardSetupRecaptcha } from "$app/data/card_setup_recaptcha";
import { cast } from "$app/utils/cast";

import { parseAppearance } from "$app/components/Checkout/appearance";
import { CheckoutThemeProvider } from "$app/components/Checkout/checkoutTheme";
import {
  PayRecapContext,
  type PayRecap,
  reduceCheckoutState,
  StateContext,
  type CheckoutPaymentConfig,
  type State,
} from "$app/components/Checkout/payment";
import type { PaymentElementController } from "$app/components/Checkout/PaymentElementInput";
import { PaymentForm } from "$app/components/Checkout/PaymentForm";
import { LoggedInUserProvider, parseLoggedInUser } from "$app/components/LoggedInUser";
import { showAlert } from "$app/components/server-components/Alert";

vi.stubGlobal("Routes", new Proxy({}, { get: () => () => "#" }));
vi.stubGlobal("SSR", false);

const paymentElementInputRender = vi.hoisted<{
  controller: PaymentElementController | null;
  setupFutureUsage: "off_session" | undefined;
  walletsEnabled: boolean | undefined;
  tabs: boolean | undefined;
  invalid: boolean | undefined;
  onChange: ((evt: { value: { type: string } }) => void) | undefined;
}>(() => ({
  controller: null,
  setupFutureUsage: undefined,
  walletsEnabled: undefined,
  tabs: undefined,
  invalid: undefined,
  onChange: undefined,
}));

// Both PayPal flows run through this config: a saved-payment agreement carries a billing token,
// a one-time purchase approves an order the server created.
type PayPalOrderActions = { order?: { get: () => Promise<unknown> } };
type PayPalButtonsConfig = {
  createOrder?: () => Promise<string>;
  onApprove: (data: { billingToken?: string; orderID?: string }, actions?: PayPalOrderActions) => Promise<void>;
  onClick?: (data: Record<string, never>, actions: { resolve: () => void; reject: () => void }) => unknown;
};

const cardElementInputRender = vi.hoisted<{
  enableLink: boolean | undefined;
  invalid: boolean | undefined;
  onChange: ((evt: { complete: boolean }) => void) | undefined;
}>(() => ({ enableLink: undefined, invalid: undefined, onChange: undefined }));

const paypalMock = vi.hoisted<{
  buttonsConfig: null | PayPalButtonsConfig;
  createBillingAgreement: ReturnType<typeof vi.fn>;
  createOneTimeOrder: ReturnType<typeof vi.fn>;
  getPaymentMethodResult: ReturnType<typeof vi.fn>;
  getReusablePaymentMethodResult: ReturnType<typeof vi.fn>;
  loadScript: ReturnType<typeof vi.fn>;
  render: ReturnType<typeof vi.fn>;
}>(() => ({
  buttonsConfig: null,
  createBillingAgreement: vi.fn(),
  createOneTimeOrder: vi.fn(),
  getPaymentMethodResult: vi.fn(),
  getReusablePaymentMethodResult: vi.fn(),
  loadScript: vi.fn(),
  render: vi.fn(),
}));

// Keeps the render free of network and third-party scripts. The recurring UPI case captures the
// Payment Element props, while the other scenarios are free purchases whose payment subtrees do not mount.
const stripeMock = vi.hoisted<{ current: null | { paymentRequest: () => unknown } }>(() => ({ current: null }));
vi.mock("@stripe/react-stripe-js", () => ({ useStripe: () => stripeMock.current }));
vi.mock("@paypal/paypal-js", () => ({ loadScript: paypalMock.loadScript }));
vi.mock("$app/data/paypal", () => ({
  createBillingAgreement: paypalMock.createBillingAgreement,
  createBillingAgreementToken: vi.fn(),
  createOneTimeOrder: paypalMock.createOneTimeOrder,
}));
vi.mock("$app/data/payment_method_result", () => ({
  getPaymentMethodResult: paypalMock.getPaymentMethodResult,
  getPaymentRequestPaymentMethodResult: vi.fn(),
  getReusablePaymentMethodResult: paypalMock.getReusablePaymentMethodResult,
  getReusablePaymentRequestPaymentMethodResult: vi.fn(),
}));
vi.mock("$app/data/braintree_client_token_data", () => ({ useBraintreeToken: () => ({ type: "not-available" }) }));
vi.mock("$app/utils/stripe_loader", () => ({ getCheckoutStripeInstance: vi.fn(), getStripeInstance: vi.fn() }));
vi.mock("$app/components/Checkout/CreditCardInput", () => ({
  CreditCardInput: ({
    enableLink,
    invalid,
    onChange,
    onReady,
  }: {
    enableLink?: boolean;
    invalid?: boolean;
    onChange?: (evt: { complete: boolean }) => void;
    onReady?: (element: object) => void;
  }) => {
    cardElementInputRender.enableLink = enableLink;
    cardElementInputRender.invalid = invalid;
    cardElementInputRender.onChange = onChange;
    // Stripe says this once per mounted field, not again on each render.
    React.useEffect(() => onReady?.({}), []);
    return null;
  },
  StripeElementsProvider: ({ children }: { children: React.ReactNode }) => children,
}));
vi.mock("$app/components/Checkout/PaymentElementInput", () => ({
  PaymentElementInput: ({
    setupFutureUsage,
    walletsEnabled,
    tabs,
    invalid,
    onReady,
    onChange,
  }: {
    setupFutureUsage?: "off_session" | undefined;
    walletsEnabled: boolean;
    tabs?: boolean;
    invalid?: boolean;
    onReady: (controller: PaymentElementController | null) => void;
    onChange?: (evt: { value: { type: string } }) => void;
  }) => {
    React.useEffect(() => {
      if (paymentElementInputRender.controller) onReady(paymentElementInputRender.controller);
    }, [onReady]);
    paymentElementInputRender.setupFutureUsage = setupFutureUsage;
    paymentElementInputRender.walletsEnabled = walletsEnabled;
    paymentElementInputRender.tabs = tabs;
    paymentElementInputRender.invalid = invalid;
    paymentElementInputRender.onChange = onChange;
    return null;
  },
}));
const executeRecaptcha = vi.hoisted(() => vi.fn());
vi.mock("$app/components/useRecaptcha", () => ({
  useRecaptcha: ({ siteKey }: { siteKey: string | null }) => ({
    execute: () => executeRecaptcha(siteKey),
    container: null,
  }),
  RecaptchaDisclosure: () => null,
  RECAPTCHA_UNAVAILABLE_MESSAGE: "unavailable",
  RECAPTCHA_CANCELLED_MESSAGE: "cancelled",
  RecaptchaUnavailableError: class extends Error {},
  RecaptchaCancelledError: class extends Error {},
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn(), dismissAlert: vi.fn() }));

const cardElementConfig: CheckoutPaymentConfig = {
  integration: "card_element",
  stripe_link_enabled: true,
  fallback_reason: "not_checkout",
  disable_wallets: false,
  request_apple_pay_merchant_tokens: false,
  payment_element_wallets: false,
  flat_payment_methods: false,
  elements_options: null,
};

const state = (overrides: Partial<State> = {}): State => ({
  products: [
    {
      permalink: "product-a",
      name: "Product A",
      creator: { id: "seller-a", name: "Seller A", profile_url: "", avatar_url: "" },
      quantity: 1,
      price: 0,
      payInInstallments: false,
      requireShipping: false,
      customFields: [{ id: "field-1", type: "text", name: "Nickname", required: true, collect_per_product: false }],
      bundleProductCustomFields: [],
      supportsPaypal: null,
      listedCurrency: "usd",
      paypalOrderMerchantId: "SELLER",
      paypalCardFundingDisabled: false,
      testPurchase: false,
      requirePayment: false,
      hasFreeTrial: false,
      hasTippingEnabled: false,
      isPreorder: false,
      canGift: false,
      nativeType: "digital",
      recurrence: null,
      shippableCountryCodes: [],
    },
  ],
  countries: { US: "United States" },
  usStates: [],
  caProvinces: [],
  tipOptions: [],
  country: "US",
  email: "buyer@example.com",
  vatId: "",
  fullName: "",
  address: "",
  city: "",
  state: "",
  zipCode: "",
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
      subtotal: 0,
      buyer_currency_quote: null,
    },
  },
  availablePaymentMethods: [],
  paymentMethod: "card",
  paymentElementType: "card",
  willSaveCard: false,
  usingSavedCard: false,
  savedCreditCard: null,
  checkoutPayment: cardElementConfig,
  checkoutPaymentStale: false,
  resumeSubmitAfterCheckoutPayment: false,
  validationFailedCount: 0,
  awaitingBuyerConfirmation: false,
  paymentFailedCount: 0,
  status: { type: "input", errors: new Set() },
  recaptchaKey: null,
  recaptchaScoreBased: false,
  recaptchaChallengeKey: null,
  paypalClientId: "",
  tip: { type: "percentage", percentage: 0 },
  emailTypoSuggestion: null,
  acknowledgedEmails: new Set(),
  requireEmailTypoAcknowledgment: false,
  ...overrides,
});

const renderPaymentForm = (
  checkoutState: State,
  props: React.ComponentProps<typeof PaymentForm> = {},
  appearance: unknown = null,
) => {
  const view = (s: State) => (
    <LoggedInUserProvider value={null}>
      <CheckoutThemeProvider
        value={{ theme: null, stripe_fonts_css_source: "", appearance: parseAppearance(appearance) }}
      >
        <StateContext.Provider value={[s, vi.fn()] as const}>
          <PaymentForm {...props} />
        </StateContext.Provider>
      </CheckoutThemeProvider>
    </LoggedInUserProvider>
  );
  const utils = render(view(checkoutState));
  return { ...utils, rerenderWith: (s: State) => utils.rerender(view(s)) };
};

// Applies reducer updates so a second native PayPal approval sees the new tax location.
type CheckoutDispatch = React.Dispatch<Parameters<typeof reduceCheckoutState>[1]>;
type CheckoutAction = Parameters<typeof reduceCheckoutState>[1];
type CheckoutHarness = { dispatch: CheckoutDispatch; actions: CheckoutAction[] };

const buyer = parseLoggedInUser({
  id: "buyer-1",
  email: "buyer@example.com",
  name: "Buyer",
  avatar_url: "",
  team_memberships: [],
  can_create_brand_account: false,
  has_payout_setup_to_port: false,
  can_port_bank_payout_setup: false,
  will_copy_bank_payout: false,
  policies: {},
  promoted_nav_items: [],
  confirmed: true,
  lazy_load_offscreen_discover_images: false,
  header_nav: false,
});

const StatefulPaymentForm = ({
  initial,
  harness,
  loggedInUser = null,
}: {
  initial: State;
  harness: CheckoutHarness;
  loggedInUser?: ReturnType<typeof parseLoggedInUser>;
}) => {
  const [checkoutState, rawDispatch] = React.useReducer(reduceCheckoutState, initial);
  const actionsRef = React.useRef(harness.actions);
  actionsRef.current = harness.actions;
  const dispatch = React.useCallback((action: CheckoutAction) => {
    actionsRef.current.push(action);
    rawDispatch(action);
  }, []);
  harness.dispatch = dispatch;
  const contextValue = React.useMemo(
    (): NonNullable<React.ContextType<typeof StateContext>> => [checkoutState, dispatch],
    [checkoutState, dispatch],
  );
  return (
    <LoggedInUserProvider value={loggedInUser}>
      <StateContext.Provider value={contextValue}>
        <PaymentForm />
      </StateContext.Provider>
    </LoggedInUserProvider>
  );
};

describe("PaymentForm validation-failure feedback", () => {
  const scrollIntoView = vi.fn();

  beforeEach(() => {
    scrollIntoView.mockClear();
    vi.mocked(showAlert).mockClear();
    paymentElementInputRender.controller = null;
    paymentElementInputRender.setupFutureUsage = undefined;
    paymentElementInputRender.walletsEnabled = undefined;
    paymentElementInputRender.tabs = undefined;
    paymentElementInputRender.onChange = undefined;
    paypalMock.buttonsConfig = null;
    cardElementInputRender.enableLink = undefined;
    stripeMock.current = null;
    paypalMock.createBillingAgreement.mockReset();
    paypalMock.createOneTimeOrder.mockReset();
    paypalMock.getPaymentMethodResult.mockReset();
    paypalMock.getReusablePaymentMethodResult.mockReset();
    paypalMock.loadScript.mockReset();
    paypalMock.render.mockReset();
    paypalMock.loadScript.mockResolvedValue({
      Buttons: (config: PayPalButtonsConfig) => {
        paypalMock.buttonsConfig = config;
        return { render: paypalMock.render };
      },
    });
    paypalMock.createBillingAgreement.mockResolvedValue({
      id: "agreement-id",
      payer: {
        payer_info: {
          email: "paypal-buyer@example.com",
          payer_id: "payer-id",
          billing_address: { country_code: "DE", postal_code: "10115" },
          first_name: "PayPal",
          last_name: "Buyer",
        },
      },
    });
    paypalMock.getPaymentMethodResult.mockResolvedValue({ type: "paypal", reusable: false });
    Element.prototype.scrollIntoView = scrollIntoView;
  });
  afterEach(cleanup);

  it("shows an error and resets checkout when the post-wallet security check rejects unexpectedly", async () => {
    executeRecaptcha.mockRejectedValueOnce(new Error("provider failure"));
    const dispatch = vi.fn();
    const initial = state({
      recaptchaKey: "test-key",
      paymentMethod: "stripePaymentRequest",
      status: { type: "captcha", paymentMethod: { type: "not-applicable" } },
    });
    render(
      <LoggedInUserProvider value={null}>
        <StateContext.Provider value={[initial, dispatch]}>
          <PaymentForm />
        </StateContext.Provider>
      </LoggedInUserProvider>,
    );

    await waitFor(() => expect(dispatch).toHaveBeenCalledWith({ type: "cancel" }));
    expect(showAlert).toHaveBeenCalledWith(
      "We couldn't complete the security check. Please try again to finish your purchase.",
      "error",
    );
    expect(dispatch).not.toHaveBeenCalledWith(expect.objectContaining({ type: "set-recaptcha-response" }));
  });

  it("tells the buyer they were not charged when they close the security challenge", async () => {
    const { RecaptchaCancelledError } = await import("$app/components/useRecaptcha");
    executeRecaptcha.mockRejectedValueOnce(new RecaptchaCancelledError());
    const dispatch = vi.fn();
    const initial = state({
      recaptchaKey: "test-key",
      status: { type: "captcha", paymentMethod: { type: "saved" } },
    });
    render(
      <LoggedInUserProvider value={null}>
        <StateContext.Provider value={[initial, dispatch]}>
          <PaymentForm />
        </StateContext.Provider>
      </LoggedInUserProvider>,
    );

    await waitFor(() => expect(dispatch).toHaveBeenCalledWith({ type: "cancel" }));
    expect(showAlert).toHaveBeenCalledWith("cancelled", "warning");
    expect(dispatch).not.toHaveBeenCalledWith(expect.objectContaining({ type: "set-recaptcha-response" }));
  });

  it.each([
    { offer: {}, cardSetupOnly: false, siteKey: "score-key" },
    { offer: { challengeOffer: "an-offer" }, cardSetupOnly: false, siteKey: "challenge-key" },
    { offer: {}, cardSetupOnly: true, siteKey: "challenge-key" },
  ])("asks $siteKey for offer $offer, score at card setup only: $cardSetupOnly", async (example) => {
    const { offer, cardSetupOnly, siteKey } = example;
    executeRecaptcha.mockResolvedValueOnce("a-token");
    const dispatch = vi.fn();
    const initial = state({
      recaptchaKey: "score-key",
      recaptchaScoreBased: true,
      recaptchaChallengeKey: "challenge-key",
      recaptchaScoreAtCardSetupOnly: cardSetupOnly,
      status: { type: "captcha", paymentMethod: { type: "saved" }, ...offer },
    });
    render(
      <LoggedInUserProvider value={null}>
        <StateContext.Provider value={[initial, dispatch]}>
          <PaymentForm />
        </StateContext.Provider>
      </LoggedInUserProvider>,
    );

    await waitFor(() =>
      expect(dispatch).toHaveBeenCalledWith({ type: "set-recaptcha-response", recaptchaResponse: "a-token" }),
    );
    expect(executeRecaptcha).toHaveBeenLastCalledWith(siteKey);
  });

  it("does not ask for a second CAPTCHA when the card setup already earned a pass", async () => {
    executeRecaptcha.mockClear();
    const dispatch = vi.fn();
    const initial = state({
      recaptchaKey: "test-key",
      recaptchaBeforeCardSetup: true,
      status: { type: "captcha", paymentMethod: { type: "saved" }, recaptchaPass: "pass" },
    });
    render(
      <LoggedInUserProvider value={null}>
        <StateContext.Provider value={[initial, dispatch]}>
          <PaymentForm />
        </StateContext.Provider>
      </LoggedInUserProvider>,
    );

    await waitFor(() => expect(dispatch).toHaveBeenCalledWith({ type: "set-recaptcha-response" }));
    expect(executeRecaptcha).not.toHaveBeenCalled();
  });

  it("runs one CAPTCHA for a declined card, the next card, and the order", async () => {
    executeRecaptcha.mockReset().mockResolvedValue("token");
    const cardResults = [
      { status: "error", stripe_error: { type: "card_error", code: "card_declined", message: "Declined" } },
      { status: "success", reusable: true },
      { status: "success", reusable: true },
    ];
    const setupRequests: Record<string, unknown>[] = [];
    paypalMock.getReusablePaymentMethodResult.mockImplementation(
      async (_selected: unknown, { recaptcha }: { recaptcha: CardSetupRecaptcha }) => {
        await recaptcha.submit((params) => {
          setupRequests.push(params);
          const body = { checkout_recaptcha_pass: "pass", card_attempts_left: 3 - setupRequests.length };
          return Promise.resolve(new Response(JSON.stringify(body)));
        });
        return { type: "new", cardParamsResult: { type: "cc", cardParams: cardResults[setupRequests.length - 1] } };
      },
    );
    const products = state().products.map((product) => ({
      ...product,
      price: 500,
      requirePayment: true,
      nativeType: "commission" as const,
      customFields: [],
    }));
    const harness: CheckoutHarness = { dispatch: vi.fn(), actions: [] };
    render(
      <StatefulPaymentForm
        initial={state({ products, recaptchaKey: "test-key", recaptchaBeforeCardSetup: true, zipCode: "10001" })}
        harness={harness}
      />,
    );
    const pay = async () => {
      harness.actions.length = 0;
      for (const type of ["offer", "validate"] as const) act(() => harness.dispatch({ type }));
      await waitFor(() => expect(harness.actions).toContainEqual({ type: "set-recaptcha-response" }));
      expect(harness.actions).toContainEqual(
        expect.objectContaining({ type: "set-payment-method", recaptchaPass: "pass" }),
      );
      act(() => harness.dispatch({ type: "cancel" }));
    };

    await pay();
    await pay();

    expect(setupRequests).toEqual([{ "g-recaptcha-response": "token" }, { checkout_recaptcha_pass: "pass" }]);
    expect(executeRecaptcha).toHaveBeenCalledTimes(1);

    // The order took the pass, so the next one asks again.
    await pay();
    expect(setupRequests.at(-1)).toEqual({ "g-recaptcha-response": "token" });
    expect(executeRecaptcha).toHaveBeenCalledTimes(2);
  });

  it("keeps the pass when a field turns out to be invalid after the card is saved", async () => {
    executeRecaptcha.mockReset().mockResolvedValue("token");
    const setupRequests: Record<string, unknown>[] = [];
    const harness: CheckoutHarness = { dispatch: vi.fn(), actions: [] };
    paypalMock.getReusablePaymentMethodResult.mockImplementation(
      async (_selected: unknown, { recaptcha }: { recaptcha: CardSetupRecaptcha }) => {
        await recaptcha.submit((params) => {
          setupRequests.push(params);
          const body = { checkout_recaptcha_pass: "pass", card_attempts_left: 3 - setupRequests.length };
          return Promise.resolve(new Response(JSON.stringify(body)));
        });
        if (setupRequests.length === 1) act(() => harness.dispatch({ type: "set-value", email: "" }));
        return { type: "new", cardParamsResult: { type: "cc", cardParams: { status: "success", reusable: true } } };
      },
    );
    const products = state().products.map((product) => ({
      ...product,
      price: 500,
      requirePayment: true,
      nativeType: "commission" as const,
      customFields: [],
    }));
    const initial = state({ products, recaptchaKey: "test-key", recaptchaBeforeCardSetup: true, zipCode: "10001" });
    render(<StatefulPaymentForm initial={initial} harness={harness} />);
    const pay = () => {
      for (const type of ["offer", "validate"] as const) act(() => harness.dispatch({ type }));
    };

    pay();
    await waitFor(() =>
      expect(harness.actions).toContainEqual(expect.objectContaining({ type: "set-payment-method" })),
    );
    expect(harness.actions).not.toContainEqual({ type: "set-recaptcha-response" });

    act(() => harness.dispatch({ type: "set-value", email: initial.email }));
    pay();
    await waitFor(() => expect(harness.actions).toContainEqual({ type: "set-recaptcha-response" }));

    expect(setupRequests).toEqual([{ "g-recaptcha-response": "token" }, { checkout_recaptcha_pass: "pass" }]);
    expect(executeRecaptcha).toHaveBeenCalledTimes(1);
  });

  it("offers a working retry after price refresh fails without enabling payment", () => {
    const s = paidState({});
    if (s.surcharges.type !== "loaded") throw new Error("Expected loaded surcharges");
    const initial = {
      ...s,
      surcharges: { type: "error" } as const,
      buyerCurrencyRemint: { previousCurrency: "cad", surcharges: s.surcharges.result },
      warning: "Please review the updated total and try again.",
    };
    const harness: CheckoutHarness = { dispatch: vi.fn(), actions: [] };
    render(<StatefulPaymentForm initial={initial} harness={harness} />);
    fireEvent.click(screen.getByRole("button", { name: "Retry price update" }));
    expect(harness.actions).toContainEqual({ type: "refresh-expired-buyer-currency-quote" });
    expect(screen.queryByRole("button", { name: "Retry price update" })).toBeNull();
    expect(screen.getByRole("button", { name: "Pay" }).hasAttribute("disabled")).toBe(true);
  });

  it("still offers Retry price update when remint is held without a warning string", () => {
    const s = paidState({});
    if (s.surcharges.type !== "loaded") throw new Error("Expected loaded surcharges");
    render(
      <StatefulPaymentForm
        initial={{
          ...s,
          surcharges: { type: "error" },
          buyerCurrencyRemint: { previousCurrency: "cad", surcharges: s.surcharges.result },
          warning: null,
        }}
        harness={{ dispatch: vi.fn(), actions: [] }}
      />,
    );
    expect(screen.getByRole("button", { name: "Retry price update" })).toBeTruthy();
    expect(screen.getByRole("status").textContent).toContain("review the updated total");
    expect(screen.getByRole("button", { name: "Pay" })).toHaveProperty("disabled", true);
  });

  it("keeps the full FX warning sentence above Retry price update", () => {
    const s = state();
    if (s.surcharges.type !== "loaded") throw new Error("Expected loaded surcharges");
    const warning = "The local-currency price changed or expired. Please review the updated total and try again.";
    render(
      <StatefulPaymentForm
        initial={{
          ...s,
          surcharges: { type: "error" },
          buyerCurrencyRemint: { previousCurrency: "cad", surcharges: s.surcharges.result },
          warning,
        }}
        harness={{ dispatch: vi.fn(), actions: [] }}
      />,
    );
    const status = screen.getByRole("status");
    const retry = screen.getByRole("button", { name: "Retry price update" });
    const statusText = String(status.textContent);
    expect(statusText).toContain(warning);
    // Sentence completes before the retry control (own line / flex-col), matching mobile.
    expect(statusText.indexOf(warning)).toBeLessThan(statusText.indexOf("Retry price update"));
    expect(retry.compareDocumentPosition(status) & Node.DOCUMENT_POSITION_CONTAINS).toBeTruthy();
    expect(String(retry.parentElement?.className ?? "")).toContain("flex-col");
  });

  const failedState = (validationFailedCount: number) =>
    state({
      status: { type: "input", errors: new Set(["customFields.field-1"]) },
      validationFailedCount,
    });

  it("scrolls the first errored field into view and focuses it", () => {
    renderPaymentForm(failedState(1));

    const field = screen.getByLabelText("Nickname");
    expect(field.getAttribute("aria-invalid")).toBe("true");
    expect(scrollIntoView).toHaveBeenCalledTimes(1);
    expect(scrollIntoView.mock.instances[0]).toBe(field);
    expect(document.activeElement).toBe(field);
  });

  it("tells the page around a frame where the first errored field is, with its label", () => {
    const postMessage = vi.fn();
    const parent = vi.spyOn(window, "parent", "get").mockReturnValue(cast<Window>({ postMessage }));
    const place = vi
      .spyOn(HTMLFieldSetElement.prototype, "getBoundingClientRect")
      .mockReturnValue(new DOMRect(0, 542, 440, 78));
    renderPaymentForm(failedState(1));

    expect(postMessage).toHaveBeenCalledExactlyOnceWith({ type: "scroll-into-view", top: 542, bottom: 620 }, "*");
    parent.mockRestore();
    place.mockRestore();
  });

  it("re-scrolls when another submit is refused, but not on unrelated re-renders", () => {
    const { rerenderWith } = renderPaymentForm(failedState(1));
    expect(scrollIntoView).toHaveBeenCalledTimes(1);

    // A re-render with the same failure count (the buyer typing into some other field) must not
    // yank the viewport back to the errored field.
    rerenderWith(failedState(1));
    expect(scrollIntoView).toHaveBeenCalledTimes(1);

    rerenderWith(failedState(2));
    expect(scrollIntoView).toHaveBeenCalledTimes(2);
  });

  it("refuses to pay until the buyer ticks both withdrawal consent boxes", () => {
    const base = state();
    const harness: CheckoutHarness = { dispatch: () => {}, actions: [] };
    render(
      <StatefulPaymentForm
        initial={state({
          country: "GB",
          countries: { GB: "United Kingdom", US: "United States" },
          fullName: "Buyer",
          products: base.products.map((product) => ({
            ...product,
            price: 10_00,
            customFields: [],
            withdrawalConsent: {
              version: "v1",
              country_codes: ["GB"],
              statements: { immediate_supply: "Start delivery now.", loss_of_right: "I lose my right to cancel." },
            },
          })),
        })}
        harness={harness}
      />,
    );
    const supply = screen.getByRole<HTMLInputElement>("checkbox", { name: "Start delivery now." });
    const lossOfRight = screen.getByRole<HTMLInputElement>("checkbox", { name: "I lose my right to cancel." });
    expect(supply.checked).toBe(false);
    expect(lossOfRight.checked).toBe(false);

    act(() => harness.dispatch({ type: "validate" }));
    expect(screen.getAllByText("Confirm this to continue.")).toHaveLength(2);

    fireEvent.click(supply);
    expect(lossOfRight.checked).toBe(false);
    act(() => harness.dispatch({ type: "validate" }));
    expect(screen.getAllByText("Confirm this to continue.")).toHaveLength(1);

    fireEvent.click(lossOfRight);
    act(() => harness.dispatch({ type: "validate" }));
    expect(screen.queryByText("Confirm this to continue.")).toBeNull();
  });

  it("clears the Apple Pay renewal agreement when a membership becomes a gift", () => {
    const paymentRequest = vi.fn((_options?: unknown) => ({
      canMakePayment: () => Promise.resolve({ applePay: true }),
      on: vi.fn(),
      update: vi.fn(),
    }));
    stripeMock.current = { paymentRequest };
    const membership = paidState({
      checkoutPayment: { ...cardElementConfig, request_apple_pay_merchant_tokens: true },
    });
    const [product] = membership.products;
    if (!product) throw new Error("Expected a product");
    product.nativeType = "membership";
    product.recurrence = "yearly";
    const { rerenderWith } = renderPaymentForm(membership);
    expect(paymentRequest.mock.lastCall?.[0]).toHaveProperty("applePay.recurringPaymentRequest");

    rerenderWith({ ...membership, gift: { type: "normal", email: "recipient@example.com", note: "" } });
    expect(paymentRequest.mock.lastCall?.[0]).not.toHaveProperty("applePay");
  });

  describe("when Apple Pay or Google Pay returns a UK address", () => {
    const payWithWallet = async (initial: Partial<State>, requireShipping = false) => {
      const handlers: Record<string, (event: unknown) => void> = {};
      const abort = vi.fn();
      stripeMock.current = {
        paymentRequest: () => ({
          canMakePayment: () => Promise.resolve({ applePay: true }),
          on: (name: string, handler: (event: unknown) => void) => (handlers[name] = handler),
          show: vi.fn(),
          update: vi.fn(),
          // Browsers may show the sheet again after complete("fail").
          isShowing: () => true,
          abort,
        }),
      };
      const [digital] = state().products;
      if (!digital) throw new Error("Expected a product");
      const guide = {
        ...digital,
        price: 10_00,
        requirePayment: true,
        customFields: [],
        withdrawalConsent: {
          version: "v1",
          country_codes: ["GB"],
          statements: { immediate_supply: "Start delivery now.", loss_of_right: "I lose my right to cancel." },
        },
      };
      const print = { ...digital, permalink: "print", price: 5_00, customFields: [], requireShipping: true };
      const harness: CheckoutHarness = { dispatch: () => {}, actions: [] };
      render(
        <StatefulPaymentForm
          initial={state({
            countries: { GB: "United Kingdom", US: "United States" },
            fullName: "Buyer",
            paymentMethod: "stripePaymentRequest",
            status: { type: "starting" },
            products: requireShipping ? [guide, print] : [guide],
            ...initial,
          })}
          harness={harness}
        />,
      );
      const complete = vi.fn();
      const address = { country: "GB", region: "", city: "London", postalCode: "SW1A 1AA", recipient: "Buyer" };
      if (requireShipping) {
        // The wallet accepts a shipping address only once checkout has loaded a quote for it.
        const updateWith = vi.fn();
        act(() => handlers.shippingaddresschange?.({ shippingAddress: address, updateWith }));
        act(() => harness.dispatch({ type: "set-value", surcharges: state().surcharges }));
        expect(updateWith).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({ status: "success" }));
      }
      await act(async () => {
        handlers.paymentmethod?.({
          complete,
          payerName: "Buyer",
          payerEmail: "buyer@example.com",
          shippingAddress: requireShipping ? address : undefined,
          paymentMethod: {
            billing_details: {
              address: { country: requireShipping ? "US" : "GB", postal_code: "SW1A 1AA", state: "" },
            },
          },
        });
        await Promise.resolve();
      });
      expect(harness.actions).toContainEqual(expect.objectContaining({ type: "set-value", fullName: "Buyer" }));
      return { complete, abort, submitted: harness.actions.some((action) => action.type === "set-payment-method") };
    };

    it.each([
      ["billing", false],
      ["shipping", true],
    ])("asks for both consents before it submits a new UK %s address", async (_, requireShipping) => {
      const { complete, abort, submitted } = await payWithWallet({ country: "US" }, requireShipping);

      expect(submitted).toBe(false);
      expect(complete).toHaveBeenCalledWith("fail");
      expect(abort).toHaveBeenCalledTimes(1);
      expect(screen.getAllByText("Confirm this to continue.")).toHaveLength(2);
    });

    it("submits when the buyer already agreed", async () => {
      const { complete, submitted } = await payWithWallet({
        country: "GB",
        customFieldValues: {
          "withdrawalConsent.immediate_supply.v1.product-a": "true",
          "withdrawalConsent.loss_of_right.v1.product-a": "true",
        },
      });

      expect(submitted).toBe(true);
      expect(complete).not.toHaveBeenCalledWith("fail");
    });
  });

  // spec/requests/checkout/apple_google_pay_spec.rb covers the main flows. These need exact quote timing.
  describe("when the buyer changes the shipping address in the Apple Pay or Google Pay sheet", () => {
    const ukAddress = { country: "GB", region: "", city: "London", postalCode: "SW1A", recipient: "Buyer" };
    const frenchAddress = { country: "FR", region: "", city: "Paris", postalCode: "75001", recipient: "Buyer" };

    const openSheet = async () => {
      const handlers: Record<string, (event?: unknown) => void> = {};
      const update = vi.fn();
      stripeMock.current = {
        paymentRequest: () => ({
          canMakePayment: () => Promise.resolve({ applePay: true }),
          on: (name: string, handler: (event?: unknown) => void) => (handlers[name] = handler),
          show: vi.fn(),
          update,
        }),
      };
      const harness: CheckoutHarness = { dispatch: () => {}, actions: [] };
      const initial = state({
        countries: { FR: "France", GB: "United Kingdom", US: "United States" },
        paymentMethod: "stripePaymentRequest",
        status: { type: "starting" },
      });
      await act(async () => {
        render(
          <StatefulPaymentForm
            initial={{
              ...initial,
              products: initial.products.map((product) => ({
                ...product,
                price: 10_00,
                customFields: [],
                requirePayment: true,
                requireShipping: true,
              })),
            }}
            harness={harness}
          />,
        );
        await Promise.resolve();
      });
      const changeAddress = (shippingAddress: typeof ukAddress) => {
        const updateWith = vi.fn();
        act(() => handlers.shippingaddresschange?.({ shippingAddress, updateWith }));
        return updateWith;
      };
      const startQuote = (requestId: number) =>
        act(() =>
          harness.dispatch({ type: "set-value", surcharges: { type: "loading", requestId, abort: () => undefined } }),
        );
      const finishQuote = (requestId: number, shippingCents: number) =>
        act(() =>
          harness.dispatch({
            type: "surcharges-fetch-succeeded",
            requestId,
            result: {
              vat_id_valid: false,
              has_vat_id_input: false,
              shipping_rate_cents: shippingCents,
              tax_cents: 0,
              tax_included_cents: 0,
              subtotal: 10_00,
              buyer_currency_quote: null,
            },
          }),
        );
      const failQuote = (requestId: number) =>
        act(() => harness.dispatch({ type: "surcharges-fetch-failed", requestId }));
      return { handlers, update, changeAddress, startQuote, finishQuote, failQuote };
    };

    const acceptedWith = (shippingCents: number) => ({
      status: "success",
      shippingOptions: [{ id: "standard", label: "Standard Shipping", detail: "", amount: shippingCents }],
      total: { amount: 10_00 + shippingCents, label: "Gumroad" },
    });

    it("rejects the address when the quote fails", async () => {
      const { changeAddress, startQuote, failQuote } = await openSheet();

      const updateWith = changeAddress(ukAddress);
      startQuote(1);
      expect(updateWith).not.toHaveBeenCalled();
      failQuote(1);

      expect(updateWith).toHaveBeenCalledExactlyOnceWith({ status: "invalid_shipping_address" });
    });

    it("answers a second address change with its own quote", async () => {
      const { changeAddress, startQuote, finishQuote } = await openSheet();

      const first = changeAddress(ukAddress);
      startQuote(1);
      const second = changeAddress(frenchAddress);
      finishQuote(1, 7_00);
      expect(second).not.toHaveBeenCalled();
      startQuote(2);
      finishQuote(2, 9_00);

      expect(second).toHaveBeenCalledExactlyOnceWith(acceptedWith(9_00));
      expect(first).not.toHaveBeenCalled();
    });

    it("does not answer after the buyer closes the sheet", async () => {
      const { handlers, update, changeAddress, startQuote, finishQuote } = await openSheet();

      const updateWith = changeAddress(ukAddress);
      startQuote(1);
      act(() => handlers.cancel?.());
      finishQuote(1, 7_00);

      expect(updateWith).not.toHaveBeenCalled();
      // The next sheet opens with the total for the address the buyer picked.
      expect(update).toHaveBeenLastCalledWith({ total: { amount: 17_00, label: "Gumroad" } });
    });
  });

  it("does not scroll while nothing is flagged", () => {
    renderPaymentForm(state());
    expect(scrollIntoView).not.toHaveBeenCalled();
  });

  it("names the button of a free order when its total changed during a press", () => {
    renderPaymentForm(state({ heldPress: "priceChanged" }));
    expect(screen.getByText(/^The total changed/u).textContent).toBe("The total changed. Check it, then press Get.");
    expect(screen.getByRole("button", { name: "Get" })).toHaveProperty("disabled", false);
  });

  // Canary Islands / Ceuta / Melilla buyers are outside the EU VAT area; the postal code is the
  // buyer's own signal that the server honours over the connection's geolocation.
  const paidState = (overrides: Partial<State>) => {
    const base = state(overrides);
    return { ...base, products: base.products.map((product) => ({ ...product, price: 1000, requirePayment: true })) };
  };

  describe("client-confirm token errors", () => {
    const message =
      "We are experiencing issues connecting to our payments provider. Please check your internet connection.";
    const renderClientConfirm = ({
      loggedInUser = null,
      saveCardAvailable = false,
    }: { loggedInUser?: ReturnType<typeof parseLoggedInUser>; saveCardAvailable?: boolean } = {}) => {
      const submit = vi.fn().mockResolvedValue({});
      const createConfirmationToken = vi.fn().mockResolvedValue({ error: { type: "api_connection_error", message } });
      const stripe: Stripe = Object.create(null);
      stripe.createConfirmationToken = createConfirmationToken;
      const elements: StripeElements = Object.create(null);
      elements.submit = submit;
      paymentElementInputRender.controller = { stripe, elements, mountCurrency: "usd" };
      const initial = paidState({
        fullName: "Buyer",
        zipCode: "10001",
        customFieldValues: { "field-1": "Nick" },
        checkoutPayment: {
          integration: "payment_element_client_confirm",
          fallback_reason: null,
          recurring_upi_registration: false,
          save_card_available: saveCardAvailable,
          disable_wallets: false,
          request_apple_pay_merchant_tokens: false,
          payment_element_wallets: true,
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
        },
      });
      if (initial.surcharges.type !== "loaded") throw new Error("Expected loaded surcharges");
      initial.surcharges.result.subtotal = 1000;
      const harness: CheckoutHarness = { dispatch: vi.fn(), actions: [] };
      render(<StatefulPaymentForm initial={initial} harness={harness} loggedInUser={loggedInUser} />);
      const pay = () => {
        fireEvent.click(screen.getByRole("button", { name: "Pay" }));
        // Checkout normally advances the offer pipeline before PaymentForm validates.
        harness.dispatch({ type: "validate" });
      };
      return { submit, createConfirmationToken, harness, pay };
    };

    it("displays the SDK message after token creation fails and permits a fresh retry", async () => {
      const { submit, createConfirmationToken, harness, pay } = renderClientConfirm();
      pay();
      await waitFor(() => expect(harness.actions).toContainEqual({ type: "cancel", paymentFailed: true }));
      expect(createConfirmationToken).toHaveBeenCalledTimes(1);
      expect(showAlert).toHaveBeenCalledExactlyOnceWith(message, "error");
      expect(screen.getByRole("button", { name: "Pay" })).toHaveProperty("disabled", false);

      createConfirmationToken.mockResolvedValueOnce({
        confirmationToken: { id: "ctoken_retry", payment_method_preview: { card: { country: "US" } } },
      });
      pay();
      await waitFor(() =>
        expect(harness.actions).toContainEqual({
          type: "set-payment-method",
          paymentMethod: expect.objectContaining({ confirmationTokenId: "ctoken_retry" }),
        }),
      );
      expect(submit).toHaveBeenCalledTimes(2);
      expect(createConfirmationToken).toHaveBeenCalledTimes(2);
      expect(showAlert).toHaveBeenCalledTimes(1);
    });

    describe("save card checkbox", () => {
      const saveCard = () =>
        screen.queryByRole<HTMLInputElement>("checkbox", { name: "Save card for future purchases" });
      const select = (type: string) => act(() => paymentElementInputRender.onChange?.({ value: { type } }));
      const payAndReadChoice = async ({
        pay,
        createConfirmationToken,
        harness,
      }: ReturnType<typeof renderClientConfirm>) => {
        createConfirmationToken.mockResolvedValueOnce({
          confirmationToken: { id: "ctoken_1", payment_method_preview: { card: { country: "US" } } },
        });
        pay();
        await waitFor(() => expect(harness.actions.some((action) => action.type === "set-payment-method")).toBe(true));
        const action = harness.actions.find((action) => action.type === "set-payment-method");
        return action?.type === "set-payment-method" && action.paymentMethod.type === "payment-element-client-confirm"
          ? action.paymentMethod.keepOnFile
          : null;
      };

      it("shows a ticked box and asks to save the card", async () => {
        const view = renderClientConfirm({ loggedInUser: buyer, saveCardAvailable: true });
        expect(saveCard()?.checked).toBe(true);
        expect(await payAndReadChoice(view)).toBe(true);
      });

      it("does not ask to save the card when the buyer unticks the box", async () => {
        const view = renderClientConfirm({ loggedInUser: buyer, saveCardAvailable: true });
        const box = saveCard();
        if (!box) throw new Error("Expected the save-card box");
        fireEvent.click(box);
        expect(await payAndReadChoice(view)).toBe(false);
      });

      it("hides the box when the server cannot save the card", async () => {
        const view = renderClientConfirm({ loggedInUser: buyer });
        expect(saveCard()).toBeNull();
        expect(await payAndReadChoice(view)).toBe(false);
      });

      it("hides the box for a logged-out buyer", async () => {
        const view = renderClientConfirm({ saveCardAvailable: true });
        expect(saveCard()).toBeNull();
        expect(await payAndReadChoice(view)).toBe(false);
      });

      it.each([
        "upi",
        "pix",
        "ideal",
        "bancontact",
        "link",
        "cashapp",
        "klarna",
        "us_bank_account",
        "apple_pay",
        "google_pay",
      ])("hides the box while %s is selected and shows it again for a card", (type) => {
        renderClientConfirm({ loggedInUser: buyer, saveCardAvailable: true });
        select(type);
        expect(saveCard()).toBeNull();
        select("card");
        expect(saveCard()).not.toBeNull();
      });

      it("does not ask to save a method that cannot be kept", async () => {
        const view = renderClientConfirm({ loggedInUser: buyer, saveCardAvailable: true });
        select("ideal");
        expect(await payAndReadChoice(view)).toBe(false);
      });
    });

    describe("in-app browser notice", () => {
      const notice = /This can happen when this page is open inside another app/u;
      const inApp = "Mozilla/5.0 (iPhone) Instagram 300.0";

      it("shows only after the payment fails, and scrolls into view on every failure", async () => {
        vi.spyOn(window.navigator, "userAgent", "get").mockReturnValue(inApp);
        const scrollIntoView = vi.spyOn(Element.prototype, "scrollIntoView").mockImplementation(() => {});
        const { pay } = renderClientConfirm();
        expect(screen.queryByText(notice)).toBeNull();

        pay();
        expect(await screen.findByText(notice)).toBeTruthy();
        await waitFor(() => expect(scrollIntoView).toHaveBeenCalledTimes(1));

        pay();
        await waitFor(() => expect(scrollIntoView).toHaveBeenCalledTimes(2));
        expect(screen.getAllByText(notice)).toHaveLength(1);
      });

      it("stays hidden when Stripe refuses an incomplete form", async () => {
        vi.spyOn(window.navigator, "userAgent", "get").mockReturnValue(inApp);
        const { submit, harness, pay } = renderClientConfirm();
        submit.mockResolvedValueOnce({
          error: { type: "validation_error", code: "incomplete_number", message: "Your card number is incomplete." },
        });
        pay();
        await waitFor(() => expect(harness.actions).toContainEqual({ type: "cancel" }));
        expect(screen.queryByText(notice)).toBeNull();
      });

      it("stays hidden in a normal browser after the payment fails", async () => {
        vi.spyOn(window.navigator, "userAgent", "get").mockReturnValue("Mozilla/5.0 (iPhone) Safari/604.1");
        const { harness, pay } = renderClientConfirm();
        pay();
        await waitFor(() => expect(harness.actions).toContainEqual({ type: "cancel", paymentFailed: true }));
        expect(screen.queryByText(notice)).toBeNull();
      });
    });

    it("requests a new quote instead of opening the wallet sheet when Pay is pressed after a failed quote", () => {
      const { submit, harness } = renderClientConfirm();
      act(() => paymentElementInputRender.onChange?.({ value: { type: "apple_pay" } }));
      act(() => harness.dispatch({ type: "set-value", surcharges: { type: "error" } }));

      fireEvent.click(screen.getByRole("button", { name: "Pay" }));

      expect(harness.actions.at(-1)).toEqual({ type: "offer" });
      expect(submit).not.toHaveBeenCalled();
      expect(screen.getByRole("button", { name: "Pay" })).toHaveProperty("disabled", true);
    });

    describe("a press on Pay while the price loads", () => {
      const openWithPriceLoading = () => {
        const view = renderClientConfirm();
        view.createConfirmationToken.mockResolvedValue({
          confirmationToken: { id: "ctoken_1", payment_method_preview: { card: { country: "US" } } },
        });
        const loadPrice = () =>
          act(() => view.harness.dispatch({ type: "set-value", surcharges: { type: "pending" } }));
        const finishPrice = (taxCents: number) => {
          act(() =>
            view.harness.dispatch({
              type: "set-value",
              surcharges: { type: "loading", requestId: 1, abort: () => undefined },
            }),
          );
          act(() =>
            view.harness.dispatch({
              type: "surcharges-fetch-succeeded",
              requestId: 1,
              result: {
                vat_id_valid: false,
                has_vat_id_input: false,
                shipping_rate_cents: 0,
                tax_cents: taxCents,
                tax_included_cents: 0,
                subtotal: 10_00,
                buyer_currency_quote: null,
              },
            }),
          );
        };
        const press = (name = "Pay") => fireEvent.click(screen.getByRole("button", { name }));
        return { ...view, loadPrice, finishPrice, press };
      };

      it("is answered at once, locks the form, and pays when the price is the same", async () => {
        const { createConfirmationToken, harness, loadPrice, finishPrice, press } = openWithPriceLoading();
        loadPrice();
        press();

        expect(screen.getByRole("button", { name: "Updating total…" })).toHaveProperty("disabled", true);
        expect(screen.getByLabelText("Email address")).toHaveProperty("disabled", true);

        finishPrice(0);
        expect(createConfirmationToken).not.toHaveBeenCalled();
        act(() => harness.dispatch({ type: "validate" }));

        await waitFor(() =>
          expect(harness.actions).toContainEqual({
            type: "set-payment-method",
            paymentMethod: expect.objectContaining({ confirmationTokenId: "ctoken_1" }),
          }),
        );
        expect(createConfirmationToken).toHaveBeenCalledTimes(1);
        expect(screen.queryByText(/^The total changed/u)).toBeNull();
      });

      it("says above Pay that another price needs a new press", async () => {
        const { createConfirmationToken, harness, loadPrice, finishPrice, press } = openWithPriceLoading();
        loadPrice();
        press();
        finishPrice(1_90);

        const notice = screen.getByText(/^The total changed/u);
        const button = screen.getByRole("button", { name: "Pay" });
        expect(notice.textContent).toBe(
          "The total changed, so you haven't been charged yet. Check it, then press Pay.",
        );
        expect(notice.closest("[role=status]")).not.toBeNull();
        expect(notice.compareDocumentPosition(button)).toBe(Node.DOCUMENT_POSITION_FOLLOWING);
        expect(button).toHaveProperty("disabled", false);
        expect(screen.getByLabelText("Email address")).toHaveProperty("disabled", false);

        press();
        expect(screen.queryByText(/^The total changed/u)).toBeNull();
        act(() => harness.dispatch({ type: "validate" }));
        await waitFor(() => expect(createConfirmationToken).toHaveBeenCalledTimes(1));
      });

      it("submits the card itself after an earlier press on a wallet was refused", async () => {
        const { submit, createConfirmationToken, harness, loadPrice, finishPrice, press } = openWithPriceLoading();
        act(() => harness.dispatch({ type: "set-value", email: "" }));
        act(() => paymentElementInputRender.onChange?.({ value: { type: "apple_pay" } }));
        press();
        expect(submit).toHaveBeenCalledTimes(1);

        act(() => paymentElementInputRender.onChange?.({ value: { type: "card" } }));
        act(() => harness.dispatch({ type: "set-value", email: "buyer@example.com" }));
        loadPrice();
        press();
        finishPrice(0);
        act(() => harness.dispatch({ type: "validate" }));

        await waitFor(() => expect(createConfirmationToken).toHaveBeenCalledTimes(1));
        expect(submit).toHaveBeenCalledTimes(2);
      });

      it("stays off for a wallet, which opens its window from the press", () => {
        const { submit, loadPrice } = openWithPriceLoading();
        act(() => paymentElementInputRender.onChange?.({ value: { type: "apple_pay" } }));
        loadPrice();

        expect(screen.getByRole("button", { name: "Pay" })).toHaveProperty("disabled", true);
        expect(submit).not.toHaveBeenCalled();
      });
    });

    it("leaves field validation messages to Stripe's inline UI", async () => {
      const { submit, createConfirmationToken, harness, pay } = renderClientConfirm();
      submit.mockResolvedValueOnce({
        error: { type: "validation_error", code: "incomplete_number", message: "Your card number is incomplete." },
      });
      pay();
      await waitFor(() => expect(harness.actions).toContainEqual({ type: "cancel" }));
      expect(submit).toHaveBeenCalledTimes(1);
      expect(createConfirmationToken).not.toHaveBeenCalled();
      expect(showAlert).not.toHaveBeenCalled();
    });

    it("keeps the wallet submit's incomplete-validation cancellation quiet", async () => {
      const { submit, createConfirmationToken, harness, pay } = renderClientConfirm();
      // Stripe's wallet-dismissal branch localizes an incomplete input-validation error.
      submit.mockResolvedValueOnce({
        error: { type: "validation_error", code: "incomplete", message: "Your payment information is incomplete." },
      });
      pay();
      await waitFor(() => expect(harness.actions).toContainEqual({ type: "cancel" }));
      expect(submit).toHaveBeenCalledTimes(1);
      expect(createConfirmationToken).not.toHaveBeenCalled();
      expect(showAlert).not.toHaveBeenCalled();
      expect(screen.getByRole("button", { name: "Pay" })).toHaveProperty("disabled", false);
    });

    it("does not invent a message for a token error without one", async () => {
      const { createConfirmationToken, harness, pay } = renderClientConfirm();
      createConfirmationToken.mockResolvedValueOnce({ error: { type: "api_error" } });
      pay();
      await waitFor(() => expect(harness.actions).toContainEqual({ type: "cancel" }));
      expect(createConfirmationToken).toHaveBeenCalledTimes(1);
      expect(showAlert).not.toHaveBeenCalled();
    });
  });

  it("asks Spanish buyers for a postal code, like US buyers", () => {
    renderPaymentForm(paidState({ country: "ES" }));
    expect(screen.getByLabelText("Postal")).toBeTruthy();
  });

  it("does not ask other EU buyers for a postal code", () => {
    renderPaymentForm(paidState({ country: "DE" }));
    expect(screen.queryByLabelText("Postal")).toBeNull();
  });

  it("declares off-session future use for the recurring UPI client-confirm lane", () => {
    type ClientConfirmPayment = Extract<CheckoutPaymentConfig, { integration: "payment_element_client_confirm" }>;
    const checkoutPayment: ClientConfirmPayment = {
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
    const checkoutState = state();
    const [product] = checkoutState.products;
    if (product === undefined) throw new Error("Expected a checkout product");
    if (checkoutState.surcharges.type !== "loaded") throw new Error("Expected loaded surcharges");

    renderPaymentForm({
      ...checkoutState,
      products: [
        {
          ...product,
          price: 73_000,
          requirePayment: true,
          recurrence: "monthly",
          listedPriceCents: 73_000,
        },
      ],
      surcharges: {
        type: "loaded",
        result: { ...checkoutState.surcharges.result, subtotal: 73_000 },
      },
      checkoutPayment,
    });

    expect(paymentElementInputRender.setupFutureUsage).toBe("off_session");
  });

  it.each([true, false])(
    "after taking a second seller's product, keeps the card form while the server recomputes it: %s",
    (offersOtherSellersProduct) => {
      const checkoutState = state();
      const [product] = checkoutState.products;
      if (product === undefined) throw new Error("Expected a checkout product");
      paymentElementInputRender.walletsEnabled = undefined;

      renderPaymentForm({
        ...checkoutState,
        products: [
          { ...product, price: 1_000, requirePayment: true, offersOtherSellersProduct },
          { ...product, permalink: "product-b", creator: { ...product.creator, id: "seller-b" }, price: 1_000 },
        ],
        checkoutPaymentStale: true,
        checkoutPayment: {
          integration: "payment_element_client_confirm",
          fallback_reason: null,
          recurring_upi_registration: false,
          save_card_available: false,
          disable_wallets: false,
          request_apple_pay_merchant_tokens: false,
          payment_element_wallets: true,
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
        },
      });

      expect(paymentElementInputRender.walletsEnabled !== undefined).toBe(offersOtherSellersProduct);
    },
  );

  it("suppresses element wallets when a client-confirm checkout acquires a buyer-currency quote", () => {
    type ClientConfirmPayment = Extract<CheckoutPaymentConfig, { integration: "payment_element_client_confirm" }>;
    const checkoutPayment: ClientConfirmPayment = {
      integration: "payment_element_client_confirm",
      fallback_reason: null,
      recurring_upi_registration: false,
      save_card_available: false,
      disable_wallets: false,
      request_apple_pay_merchant_tokens: false,
      payment_element_wallets: true,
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
    const checkoutState = state();
    const [product] = checkoutState.products;
    if (product === undefined) throw new Error("Expected a checkout product");
    if (checkoutState.surcharges.type !== "loaded") throw new Error("Expected loaded surcharges");

    renderPaymentForm({
      ...checkoutState,
      buyerCurrency: "cad",
      products: [{ ...product, price: 2_013, requirePayment: true }],
      surcharges: {
        type: "loaded",
        result: {
          ...checkoutState.surcharges.result,
          subtotal: 2_013,
          buyer_currency_quote: {
            token: "quote-token",
            currency: "cad",
            canonical_total_cents: 2_013,
            presentment_total_cents: 2_813,
            charge_presentment_total_cents: 2_813,
            rate: 1.3974,
            subunit_to_unit: 100,
            expires_at: "2026-08-26T16:00:00Z",
            line_allocations: [
              {
                permalink: "product-a",
                price_cents: 2_813,
                tip_cents: 0,
                tax_cents: 0,
                shipping_cents: 0,
                total_cents: 2_813,
              },
            ],
          },
        },
      },
      checkoutPayment,
    });

    expect(paymentElementInputRender.walletsEnabled).toBe(false);
  });

  it("keeps element wallets on a server-chosen quote remount the server left wallets enabled on", () => {
    type ClientConfirmPayment = Extract<CheckoutPaymentConfig, { integration: "payment_element_client_confirm" }>;
    const checkoutPayment: ClientConfirmPayment = {
      integration: "payment_element_client_confirm",
      fallback_reason: null,
      recurring_upi_registration: false,
      save_card_available: false,
      disable_wallets: false,
      request_apple_pay_merchant_tokens: false,
      payment_element_wallets: true,
      flat_payment_methods: true,
      elements_options: {
        stripe_elements_mode: "payment",
        currency: "usd",
        buyer_currency_presentment: true,
        presentment_amount_cents: null,
        listed_currency_display: null,
        payment_method_types: ["card"],
        payment_method_list_token: null,
        stripe_link_enabled: false,
        stripe_connect_account_id: null,
      },
    };
    const checkoutState = state();
    const [product] = checkoutState.products;
    if (product === undefined) throw new Error("Expected a checkout product");
    if (checkoutState.surcharges.type !== "loaded") throw new Error("Expected loaded surcharges");

    renderPaymentForm({
      ...checkoutState,
      buyerCurrency: "cad",
      products: [{ ...product, price: 2_013, requirePayment: true }],
      surcharges: {
        type: "loaded",
        result: {
          ...checkoutState.surcharges.result,
          subtotal: 2_013,
          buyer_currency_quote: {
            token: "quote-token",
            currency: "cad",
            canonical_total_cents: 2_013,
            presentment_total_cents: 2_813,
            charge_presentment_total_cents: 2_813,
            rate: 1.3974,
            subunit_to_unit: 100,
            expires_at: "2026-08-26T16:00:00Z",
            line_allocations: [
              {
                permalink: "product-a",
                price_cents: 2_813,
                tip_cents: 0,
                tax_cents: 0,
                shipping_cents: 0,
                total_cents: 2_813,
              },
            ],
          },
        },
      },
      checkoutPayment,
    });

    expect(paymentElementInputRender.walletsEnabled).toBe(true);
  });

  it("suppresses element wallets on a quote remount the server disabled wallets on", () => {
    type ClientConfirmPayment = Extract<CheckoutPaymentConfig, { integration: "payment_element_client_confirm" }>;
    const checkoutPayment: ClientConfirmPayment = {
      integration: "payment_element_client_confirm",
      fallback_reason: null,
      recurring_upi_registration: false,
      save_card_available: false,
      disable_wallets: true,
      request_apple_pay_merchant_tokens: false,
      payment_element_wallets: true,
      flat_payment_methods: true,
      elements_options: {
        stripe_elements_mode: "payment",
        currency: "usd",
        buyer_currency_presentment: true,
        presentment_amount_cents: null,
        listed_currency_display: null,
        payment_method_types: ["card"],
        payment_method_list_token: null,
        stripe_link_enabled: false,
        stripe_connect_account_id: null,
      },
    };
    const checkoutState = state();
    const [product] = checkoutState.products;
    if (product === undefined) throw new Error("Expected a checkout product");
    if (checkoutState.surcharges.type !== "loaded") throw new Error("Expected loaded surcharges");

    renderPaymentForm({
      ...checkoutState,
      buyerCurrency: "cad",
      products: [{ ...product, price: 2_013, requirePayment: true }],
      surcharges: {
        type: "loaded",
        result: {
          ...checkoutState.surcharges.result,
          subtotal: 2_013,
          buyer_currency_quote: {
            token: "quote-token",
            currency: "cad",
            canonical_total_cents: 2_013,
            presentment_total_cents: 2_813,
            charge_presentment_total_cents: 2_813,
            rate: 1.3974,
            subunit_to_unit: 100,
            expires_at: "2026-08-26T16:00:00Z",
            line_allocations: [
              {
                permalink: "product-a",
                price_cents: 2_813,
                tip_cents: 0,
                tax_cents: 0,
                shipping_cents: 0,
                total_cents: 2_813,
              },
            ],
          },
        },
      },
      checkoutPayment,
    });

    expect(paymentElementInputRender.walletsEnabled).toBe(false);
  });

  it.each([
    [false, true],
    [true, false],
  ])(
    "on a direct-listed EUR card Element with disable_wallets=%s, wallets enabled is %s",
    (disableWallets, expected) => {
      type ClientConfirmPayment = Extract<CheckoutPaymentConfig, { integration: "payment_element_client_confirm" }>;
      const checkoutPayment: ClientConfirmPayment = {
        integration: "payment_element_client_confirm",
        fallback_reason: null,
        recurring_upi_registration: false,
        save_card_available: false,
        disable_wallets: disableWallets,
        request_apple_pay_merchant_tokens: false,
        payment_element_wallets: true,
        flat_payment_methods: true,
        elements_options: {
          stripe_elements_mode: "payment",
          currency: "eur",
          buyer_currency_presentment: false,
          presentment_amount_cents: 1_500,
          listed_currency_display: { currency: "eur", subunit_to_unit: 100 },
          payment_method_types: ["card"],
          payment_method_list_token: null,
          stripe_link_enabled: false,
          stripe_connect_account_id: null,
          direct_listed_card: true,
        },
      };
      const checkoutState = state();
      const [product] = checkoutState.products;
      if (product === undefined) throw new Error("Expected a checkout product");
      if (checkoutState.surcharges.type !== "loaded") throw new Error("Expected loaded surcharges");

      renderPaymentForm({
        ...checkoutState,
        buyerCurrency: "eur",
        products: [{ ...product, price: 1_800, requirePayment: true, listedPriceCents: 1_500 }],
        surcharges: { type: "loaded", result: { ...checkoutState.surcharges.result, subtotal: 1_800 } },
        checkoutPayment,
      });

      expect(paymentElementInputRender.walletsEnabled).toBe(expected);
    },
  );

  it("does not reuse a native PayPal agreement after PayPal changes the tax location", async () => {
    const surchargeResult = {
      vat_id_valid: false,
      has_vat_id_input: false,
      shipping_rate_cents: 0,
      tax_cents: 190,
      tax_included_cents: 0,
      subtotal: 1_000,
      buyer_currency_quote: null,
    };
    const checkoutState = state({
      country: "US",
      zipCode: "10001",
      paymentMethod: "paypal",
      paypalClientId: "paypal-client-id",
      customFieldValues: { "field-1": "Nick" },
      status: { type: "starting" },
      products: state().products.map((product) => ({
        ...product,
        price: 1_000,
        requirePayment: true,
        supportsPaypal: "native" as const,
        paypalCardFundingDisabled: false,
        // A discount keeps this cart on the saved-agreement flow, which is the flow this test
        // covers; the one-time order flow has its own tax-location coverage below.
        discountCode: "SAVE10",
      })),
    });
    paypalMock.createBillingAgreement.mockImplementation(async (token: string) => ({
      id: token === "billing-token-2" ? "agreement-id-2" : "agreement-id-1",
      payer: {
        payer_info: {
          email: "paypal-buyer@example.com",
          payer_id: "payer-id",
          billing_address: { country_code: "DE", postal_code: "10115" },
          first_name: "PayPal",
          last_name: "Buyer",
        },
      },
    }));
    const harness: CheckoutHarness = {
      dispatch: () => undefined,
      actions: [],
    };
    render(<StatefulPaymentForm initial={checkoutState} harness={harness} />);

    await waitFor(() => expect(paypalMock.buttonsConfig).not.toBeNull());
    await paypalMock.buttonsConfig?.onApprove({ billingToken: "billing-token-1" });

    expect(paypalMock.getPaymentMethodResult).not.toHaveBeenCalled();
    await waitFor(() =>
      expect(
        screen.getByText(
          "PayPal updated your tax location. Review the updated total below, then click PayPal again to continue.",
        ),
      ).toBeTruthy(),
    );

    // Pending tax quote lands, then the buyer clicks the same PayPal button again.
    harness.dispatch({
      type: "set-value",
      surcharges: { type: "loaded", result: surchargeResult },
    });
    const click = paypalMock.buttonsConfig?.onClick;
    if (click === undefined) throw new Error("expected PayPal onClick");
    await click({}, { resolve() {}, reject() {} });
    await waitFor(() => expect(screen.getByLabelText("Email address")).toHaveProperty("disabled", true));

    await paypalMock.buttonsConfig?.onApprove({ billingToken: "billing-token-2" });

    await waitFor(() => expect(paypalMock.getPaymentMethodResult).toHaveBeenCalledOnce());
    expect(paypalMock.getPaymentMethodResult).toHaveBeenCalledWith(
      expect.objectContaining({
        type: "paypal-native",
        info: expect.objectContaining({
          billingToken: "billing-token-2",
          agreementId: "agreement-id-2",
        }),
      }),
    );
    expect(paypalMock.getPaymentMethodResult).not.toHaveBeenCalledWith(
      expect.objectContaining({
        info: expect.objectContaining({ agreementId: "agreement-id-1" }),
      }),
    );
  });

  it("keeps a mainland-China buyer on China when PayPal answers C2", async () => {
    const checkoutState = state({
      countries: { US: "United States", CN: "China" },
      country: "CN",
      paymentMethod: "paypal",
      paypalClientId: "paypal-client-id",
      status: { type: "starting" },
      products: state().products.map((product) => ({
        ...product,
        price: 1_000,
        requirePayment: true,
        supportsPaypal: "native" as const,
        paypalCardFundingDisabled: false,
      })),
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
    });
    paypalMock.createOneTimeOrder.mockResolvedValue({ id: "PAYPAL-ORDER-1", totalCents: 1_000 });
    paypalMock.getPaymentMethodResult.mockResolvedValue({ type: "paypal", reusable: false });

    const harness: CheckoutHarness = { dispatch: () => undefined, actions: [] };
    render(<StatefulPaymentForm initial={checkoutState} harness={harness} />);

    await waitFor(() => expect(paypalMock.buttonsConfig).not.toBeNull());
    const order = {
      payment_source: {
        paypal: { email_address: "paypal-buyer@example.com", address: { country_code: "C2" } },
      },
    };
    await paypalMock.buttonsConfig?.onApprove(
      { orderID: "PAYPAL-ORDER-1" },
      { order: { get: () => Promise.resolve(order) } },
    );

    // C2 is PayPal's code for mainland China; carried through unmapped it is not a country the
    // checkout list has, and the buyer's country control fell through to Afghanistan.
    const action = harness.actions.find((action) => action.type === "set-paypal-billing-address");
    if (!action) throw new Error("Expected the PayPal billing address");
    expect(action).toMatchObject({ country: "CN" });
    expect(reduceCheckoutState(checkoutState, action).country).toBe("CN");
    expect(reduceCheckoutState(checkoutState, action).warning).toBeNull();
    expect(paypalMock.getPaymentMethodResult).toHaveBeenCalledWith(
      expect.objectContaining({
        type: "paypal-native",
        info: { kind: "oneTime", orderId: "PAYPAL-ORDER-1", email: "paypal-buyer@example.com", country: "CN" },
      }),
    );
  });

  it.each(["wallet", "payer", "country change"])("approves an order with a %s response", async (shape) => {
    const checkoutState = state({
      country: "US",
      zipCode: "10001",
      paymentMethod: "paypal",
      paypalClientId: "paypal-client-id",
      status: { type: "starting" },
      products: state().products.map((product) => ({
        ...product,
        price: 1_000,
        requirePayment: true,
        supportsPaypal: "native" as const,
        paypalCardFundingDisabled: false,
      })),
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
    });
    paypalMock.createOneTimeOrder.mockResolvedValue({ id: "PAYPAL-ORDER-1", totalCents: 1_000 });
    paypalMock.getPaymentMethodResult.mockResolvedValue({ type: "paypal", reusable: false });

    const harness: CheckoutHarness = { dispatch: () => undefined, actions: [] };
    render(<StatefulPaymentForm initial={checkoutState} harness={harness} />);

    await waitFor(() => expect(paypalMock.loadScript).toHaveBeenCalled());
    // No vault flag: the SDK must not offer a saved-payment agreement for a one-time purchase.
    expect(paypalMock.loadScript).toHaveBeenCalledWith(
      expect.objectContaining({ clientId: "paypal-client-id", merchantId: "SELLER", vault: false }),
    );

    await waitFor(() => expect(paypalMock.buttonsConfig).not.toBeNull());
    await expect(paypalMock.buttonsConfig?.createOrder?.()).resolves.toBe("PAYPAL-ORDER-1");
    expect(paypalMock.createOneTimeOrder).toHaveBeenCalledWith(
      expect.objectContaining({
        permalink: "product-a",
        priceCents: 1_000,
        quantity: 1,
        country: "US",
        postalCode: "10001",
      }),
    );

    const wallet = {
      email_address: "paypal-buyer@example.com",
      name: { given_name: "PayPal", surname: "Buyer" },
      address: { country_code: shape === "country change" ? "CA" : "US" },
    };
    const order = shape === "payer" ? { payer: wallet } : { payment_source: { paypal: wallet } };
    await paypalMock.buttonsConfig?.onApprove(
      { orderID: "PAYPAL-ORDER-1" },
      { order: { get: () => Promise.resolve(order) } },
    );
    if (shape === "country change") {
      const action = harness.actions.find((action) => action.type === "set-paypal-billing-address");
      if (!action) throw new Error("Expected the PayPal billing address");
      const next = reduceCheckoutState(checkoutState, action);
      expect(next.country).toBe("CA");
      expect(next.zipCode).toBe("");
      expect(paypalMock.getPaymentMethodResult).not.toHaveBeenCalled();
      return;
    }

    expect(paypalMock.getPaymentMethodResult).toHaveBeenCalledWith(
      expect.objectContaining({
        type: "paypal-native",
        info: { kind: "oneTime", orderId: "PAYPAL-ORDER-1", email: "paypal-buyer@example.com", country: "US" },
      }),
    );
  });

  it("drops back to the saved-agreement flow when the server refuses the one-time order", async () => {
    const checkoutState = state({
      country: "US",
      zipCode: "10001",
      paymentMethod: "paypal",
      paypalClientId: "paypal-client-id",
      status: { type: "starting" },
      products: state().products.map((product) => ({
        ...product,
        price: 1_000,
        requirePayment: true,
        supportsPaypal: "native" as const,
        paypalCardFundingDisabled: false,
      })),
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
    });
    paypalMock.createOneTimeOrder.mockRejectedValue(new Error("PayPal is not available for this order"));
    const { rerenderWith } = renderPaymentForm(checkoutState);

    await waitFor(() => expect(paypalMock.buttonsConfig).not.toBeNull());
    await expect(paypalMock.buttonsConfig?.createOrder?.()).rejects.toThrow("PayPal is not available for this order");

    await waitFor(() =>
      expect(paypalMock.loadScript).toHaveBeenLastCalledWith(
        expect.objectContaining({ clientId: "paypal-client-id", vault: true }),
      ),
    );

    rerenderWith({ ...checkoutState, zipCode: "97201" });
    await waitFor(() =>
      expect(paypalMock.loadScript).toHaveBeenLastCalledWith(
        expect.objectContaining({ merchantId: "SELLER", vault: false }),
      ),
    );
  });

  it("clears a leftover native PayPal payment method when the next approval changes tax location", async () => {
    const leftoverPayment = { type: "paypal", reusable: false, leftover: true };
    const checkoutState = state({
      country: "US",
      zipCode: "10001",
      paymentMethod: "paypal",
      paypalClientId: "paypal-client-id",
      customFieldValues: { "field-1": "Nick" },
      status: { type: "starting" },
      products: state().products.map((product) => ({
        ...product,
        price: 1_000,
        requirePayment: true,
        supportsPaypal: "native" as const,
        paypalCardFundingDisabled: false,
      })),
    });
    paypalMock.createBillingAgreement.mockImplementation(async (token: string) => ({
      id: token === "billing-token-2" ? "agreement-id-2" : "agreement-id-1",
      payer: {
        payer_info: {
          email: "paypal-buyer@example.com",
          payer_id: "payer-id",
          billing_address:
            token === "billing-token-2"
              ? { country_code: "DE", postal_code: "10115" }
              : { country_code: "US", postal_code: "10001" },
          first_name: "PayPal",
          last_name: "Buyer",
        },
      },
    }));
    paypalMock.getPaymentMethodResult.mockResolvedValue(leftoverPayment);
    const harness: CheckoutHarness = {
      dispatch: () => undefined,
      actions: [],
    };
    render(<StatefulPaymentForm initial={checkoutState} harness={harness} />);

    await waitFor(() => expect(paypalMock.buttonsConfig).not.toBeNull());
    await paypalMock.buttonsConfig?.onApprove({ billingToken: "billing-token-1" });
    await waitFor(() => expect(harness.actions.some((action) => action.type === "set-payment-method")).toBe(true));

    harness.dispatch({ type: "cancel" });
    harness.actions.length = 0;

    await paypalMock.buttonsConfig?.onApprove({ billingToken: "billing-token-2" });
    await waitFor(() =>
      expect(
        screen.getByText(
          "PayPal updated your tax location. Review the updated total below, then click PayPal again to continue.",
        ),
      ).toBeTruthy(),
    );
    expect(paypalMock.getPaymentMethodResult).toHaveBeenCalledOnce();

    // A later start-payment must not replay the first approval's tokenized method.
    harness.dispatch({ type: "start-payment" });
    await waitFor(() => expect(screen.getByLabelText("Email address")).toHaveProperty("disabled", true));
    expect(harness.actions.filter((action) => action.type === "set-payment-method")).toEqual([]);
  });

  // Mirrors Checkout/index.tsx: tip and gift inputs render as siblings of PaymentForm, all of them
  // inside the [data-checkout-scope] wrapper. `before` renders outside that wrapper, standing in
  // for the rest of the page.
  const renderCheckoutPage = ({
    before,
    siblings,
    value,
  }: {
    before?: React.ReactNode;
    siblings?: React.ReactNode;
    value: State;
  }) =>
    render(
      <LoggedInUserProvider value={null}>
        {before}
        <div data-checkout-scope>
          {siblings}
          <StateContext.Provider value={[value, vi.fn()]}>
            <PaymentForm />
          </StateContext.Provider>
        </div>
      </LoggedInUserProvider>,
    );

  const tipField = <input aria-label="Custom tip" aria-invalid="true" data-testid="tip-outside-payment-form" />;

  it("scans the whole checkout so fields flagged outside the payment form (tip, gift) are found", () => {
    renderCheckoutPage({
      siblings: tipField,
      value: state({ status: { type: "input", errors: new Set(["tip"]) }, validationFailedCount: 1 }),
    });

    const field = screen.getByTestId("tip-outside-payment-form");
    expect(scrollIntoView).toHaveBeenCalledTimes(1);
    expect(scrollIntoView.mock.instances[0]).toBe(field);
    expect(document.activeElement).toBe(field);
  });

  it("sends the buyer to the first unmet field in page order, not the first one inside the form", () => {
    // Tip and gift render before PaymentForm in Checkout/index.tsx. When both a tip and a custom
    // field are flagged, the earlier tip field must win — a form-subtree-first scan would skip it.
    renderCheckoutPage({
      siblings: tipField,
      value: state({
        status: { type: "input", errors: new Set(["tip", "customFields.field-1"]) },
        validationFailedCount: 1,
      }),
    });

    expect(screen.getByLabelText("Nickname").getAttribute("aria-invalid")).toBe("true");
    const field = screen.getByTestId("tip-outside-payment-form");
    expect(scrollIntoView).toHaveBeenCalledTimes(1);
    expect(scrollIntoView.mock.instances[0]).toBe(field);
    expect(document.activeElement).toBe(field);
  });

  it("ignores an invalid control outside the checkout, however early it sits in the page", () => {
    // A page-wide scan would hand focus to this instead, leaving the buyer's actual blocker
    // unfocused and off-screen.
    renderCheckoutPage({
      before: <input aria-label="Unrelated" aria-invalid="true" data-testid="outside-checkout" />,
      value: failedState(1),
    });

    const field = screen.getByLabelText("Nickname");
    expect(screen.getByTestId("outside-checkout").getAttribute("aria-invalid")).toBe("true");
    expect(scrollIntoView).toHaveBeenCalledTimes(1);
    expect(scrollIntoView.mock.instances[0]).toBe(field);
    expect(document.activeElement).toBe(field);
  });

  it("skips a disabled invalid control and lands on the one the buyer can act on", () => {
    renderCheckoutPage({
      siblings: <input aria-label="Disabled tip" aria-invalid="true" disabled data-testid="disabled-field" />,
      value: failedState(1),
    });

    const field = screen.getByLabelText("Nickname");
    expect(scrollIntoView).toHaveBeenCalledTimes(1);
    expect(scrollIntoView.mock.instances[0]).toBe(field);
    expect(document.activeElement).toBe(field);
  });

  it("skips a visibility-hidden invalid control, which only the named visibility check catches", () => {
    // happy-dom lacks checkVisibility, so mimic the spec: a `visibility: hidden` element reports
    // invisible only when the check is requested by option — an argless call still returns true.
    const original = Element.prototype.checkVisibility;
    Element.prototype.checkVisibility = function (this: Element, options?: CheckVisibilityOptions) {
      const hiddenByVisibility = this instanceof HTMLElement && this.style.visibility === "hidden";
      return !(hiddenByVisibility && (options?.visibilityProperty === true || options?.checkVisibilityCSS === true));
    };
    try {
      renderCheckoutPage({
        siblings: (
          <input
            aria-label="Hidden tip"
            aria-invalid="true"
            style={{ visibility: "hidden" }}
            data-testid="hidden-field"
          />
        ),
        value: failedState(1),
      });

      const field = screen.getByLabelText("Nickname");
      expect(scrollIntoView).toHaveBeenCalledTimes(1);
      expect(scrollIntoView.mock.instances[0]).toBe(field);
      expect(document.activeElement).toBe(field);
    } finally {
      Element.prototype.checkVisibility = original;
    }
  });

  it("lands on the State select when it is the unmet field, not only on invalid inputs", () => {
    // The US/CA State field renders as a native select — an input-only scan finds nothing and
    // the refused Pay is silent again.
    const base = state();
    renderPaymentForm({
      ...base,
      products: base.products.map((p) => ({ ...p, requireShipping: true, shippableCountryCodes: ["US"] })),
      usStates: ["AL", "CA"],
      status: { type: "input", errors: new Set(["state"]) },
      validationFailedCount: 1,
    });

    const field = screen.getByLabelText("State");
    expect(field.tagName).toBe("SELECT");
    expect(scrollIntoView).toHaveBeenCalledTimes(1);
    // isSameNode / id, not toBe: happy-dom hands out a Proxy per select lookup (for indexed
    // option access), so reference equality between lookups fails on the same node.
    const scrolled = scrollIntoView.mock.instances[0];
    expect(scrolled instanceof Node && field.isSameNode(scrolled)).toBe(true);
    expect(document.activeElement?.id).toBe(field.id);
  });

  it("still scans its own subtree when rendered with no checkout ancestor (preview dashboard)", () => {
    renderPaymentForm(failedState(1));

    const field = screen.getByLabelText("Nickname");
    expect(scrollIntoView.mock.instances[0]).toBe(field);
    expect(document.activeElement).toBe(field);
  });

  it("tells the buyer the flagged field is required", () => {
    const { rerenderWith } = renderPaymentForm(state());
    expect(screen.queryByText("This field is required.")).toBeNull();

    rerenderWith(failedState(1));
    expect(screen.getByText("This field is required.")).toBeTruthy();
    expect(screen.getByLabelText("Nickname").getAttribute("aria-describedby")).toBe(
      screen.getByText("This field is required.").id,
    );
  });
});

describe("PaymentForm import charges notice", () => {
  afterEach(cleanup);

  const NOTICE = "Import taxes and duties may be charged by the carrier on delivery.";
  const shippingState = (country: string) => {
    const base = state();
    return {
      ...base,
      country,
      products: base.products.map((p) => ({ ...p, requireShipping: true, shippableCountryCodes: ["US", "DE"] })),
    };
  };

  it("warns buyers shipping physical goods outside the US, Canada, and the UK", () => {
    renderPaymentForm(shippingState("DE"));
    expect(screen.getByText(NOTICE, { exact: false })).toBeTruthy();
  });

  it("stays quiet for US, Canadian, and UK addresses", () => {
    for (const country of ["US", "CA", "GB"]) {
      const { unmount } = renderPaymentForm(shippingState(country));
      expect(screen.queryByText(NOTICE, { exact: false })).toBeNull();
      unmount();
    }
  });

  it("does not show on digital-only checkouts", () => {
    renderPaymentForm({ ...state(), country: "DE" });
    expect(screen.queryByText(NOTICE, { exact: false })).toBeNull();
  });
});

describe("PaymentForm Lulu notice", () => {
  afterEach(cleanup);

  const cart = (...luluProductNames: string[][]) => {
    const products = state().products.flatMap((product) =>
      luluProductNames.map((names, index) => ({
        ...product,
        permalink: `product-${index}`,
        requireShipping: true,
        shippableCountryCodes: ["US"],
        luluProductNames: names,
      })),
    );
    return state({ products });
  };

  it("tells the buyer, above the address, who gets it and for which books", () => {
    renderPaymentForm(cart(["Field Notes"], [], ["Night Garden", "Field Notes"]));

    const notice = screen.getByText(/^Lulu prints and ships/u);
    expect(notice.textContent).toBe(
      "Lulu prints and ships Field Notes and Night Garden, so it gets the name and shipping address on your order.",
    );
    expect(
      notice.compareDocumentPosition(screen.getByLabelText("Full name")) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
  });

  it("says nothing when the seller ships everything", () => {
    renderPaymentForm(cart([], []));

    expect(screen.getByLabelText("Full name")).toBeTruthy();
    expect(screen.queryByText(/Lulu/u)).toBeNull();
  });
});

describe("PaymentForm refused payment", () => {
  const scrollIntoView = vi.fn();

  beforeEach(() => {
    scrollIntoView.mockClear();
    Element.prototype.scrollIntoView = scrollIntoView;
  });
  afterEach(cleanup);

  it.each([
    ["a paid cart", true, "Pay"],
    ["a free cart", false, "Get"],
  ])("says why under the button of %s, and brings it into view", (_, requirePayment, button) => {
    const products = state().products.map((product) => ({ ...product, requirePayment }));

    renderPaymentForm(state({ products }), { refusal: "Your card <b>was declined</b>." });

    const alert = screen.getByText("was declined").closest("[role=alert]");
    if (!alert) throw new Error("The reason is not in an alert");
    expect(alert.textContent).toBe("Your card was declined.");
    const pay = screen.getByRole("button", { name: button });
    expect(pay.compareDocumentPosition(alert) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    expect(scrollIntoView).toHaveBeenCalledExactlyOnceWith({ block: "nearest" });
    expect(scrollIntoView.mock.instances[0]).toBe(alert);
  });

  it("shows no alert before a payment is refused", () => {
    renderPaymentForm(state());
    expect(screen.queryByRole("alert")).toBeNull();
  });
});

describe("PaymentForm payment method visibility", () => {
  it("passes the seller's Link setting down to the card fields — Link renders the save-info block", () => {
    const checkoutState = state();
    const [product] = checkoutState.products;
    if (product === undefined) throw new Error("Expected a checkout product");

    renderPaymentForm({
      ...checkoutState,
      products: [{ ...product, requirePayment: true }],
      checkoutPayment: { ...cardElementConfig, stripe_link_enabled: false },
    });

    expect(cardElementInputRender.enableLink).toBe(false);
  });

  it("leaves Link on the card fields for a lane with no card_element config", () => {
    type ClientConfirmPayment = Extract<CheckoutPaymentConfig, { integration: "payment_element_client_confirm" }>;
    const checkoutPayment: ClientConfirmPayment = {
      integration: "payment_element_client_confirm",
      fallback_reason: null,
      recurring_upi_registration: false,
      save_card_available: false,
      disable_wallets: false,
      request_apple_pay_merchant_tokens: false,
      payment_element_wallets: false,
      flat_payment_methods: false,
      elements_options: {
        stripe_elements_mode: "payment",
        currency: "usd",
        buyer_currency_presentment: false,
        presentment_amount_cents: null,
        listed_currency_display: null,
        payment_method_types: ["card"],
        inr_local_methods: [],
        payment_method_list_token: null,
        stripe_link_enabled: false,
        stripe_connect_account_id: null,
      },
    };
    const checkoutState = state();
    const [product] = checkoutState.products;
    if (product === undefined) throw new Error("Expected a checkout product");

    renderPaymentForm({
      ...checkoutState,
      products: [{ ...product, requirePayment: true }],
      checkoutPayment,
      usingSavedCard: true,
    });

    expect(cardElementInputRender.enableLink).toBe(false);
  });

  it("hides PayPal's card funding button when every seller in the cart switched it off", async () => {
    const checkoutState = state({
      paypalClientId: "paypal-client-id",
      products: state().products.map((product) => ({
        ...product,
        requirePayment: true,
        supportsPaypal: "native" as const,
        paypalCardFundingDisabled: true,
      })),
    });
    renderPaymentForm(checkoutState);

    await waitFor(() => expect(paypalMock.loadScript).toHaveBeenCalled());
    expect(paypalMock.loadScript).toHaveBeenCalledWith(
      expect.objectContaining({ clientId: "paypal-client-id", vault: true, disableFunding: "card" }),
    );
  });

  it("re-decides PayPal's card funding button when an accepted offer changes the cart", async () => {
    paypalMock.loadScript.mockReset();
    paypalMock.render.mockReset();
    paypalMock.loadScript.mockResolvedValue({
      Buttons: (config: PayPalButtonsConfig) => {
        paypalMock.buttonsConfig = config;
        return { render: paypalMock.render };
      },
    });

    const [product] = state().products;
    if (product === undefined) throw new Error("Expected a checkout product");
    const harness: CheckoutHarness = { dispatch: () => {}, actions: [] };
    const mixedCart = state({
      paypalClientId: "paypal-client-id",
      paymentMethod: "paypal",
      products: [
        { ...product, requirePayment: true, supportsPaypal: "native" as const, paypalCardFundingDisabled: false },
        {
          ...product,
          permalink: "product-b",
          requirePayment: true,
          supportsPaypal: "native" as const,
          paypalCardFundingDisabled: true,
        },
      ],
    });
    render(<StatefulPaymentForm initial={mixedCart} harness={harness} />);

    await waitFor(() => expect(paypalMock.render).toHaveBeenCalled());
    expect(paypalMock.loadScript.mock.calls.at(-1)?.[0]).not.toHaveProperty("disableFunding");
    const rendersBeforeCartChange = paypalMock.render.mock.calls.length;

    act(() =>
      harness.dispatch({
        type: "update-products",
        products: mixedCart.products.map((item) => ({ ...item, paypalCardFundingDisabled: true })),
      }),
    );

    // The aggregate flipped, so the funding set is re-applied...
    await waitFor(() => expect(paypalMock.loadScript.mock.calls.at(-1)?.[0]).toMatchObject({ disableFunding: "card" }));
    // ...and the buttons rebuilt, because the funding set is fixed when the script loads.
    await waitFor(() => expect(paypalMock.render.mock.calls.length).toBeGreaterThan(rendersBeforeCartChange));
  });

  it("keeps PayPal's card funding button when another seller in the cart still offers it", async () => {
    const cartState = state();
    const checkoutState = state({
      paypalClientId: "paypal-client-id",
      products: cartState.products
        .flatMap((item) => [item, { ...item, permalink: "product-b" }])
        .map((item, index) => ({
          ...item,
          requirePayment: true,
          supportsPaypal: "native" as const,
          paypalCardFundingDisabled: index === 0,
        })),
    });
    renderPaymentForm(checkoutState);

    await waitFor(() => expect(paypalMock.loadScript).toHaveBeenCalled());
    expect(paypalMock.loadScript.mock.calls.at(-1)?.[0]).not.toHaveProperty("disableFunding");
  });
});

describe("PaymentForm before the first quote", () => {
  beforeEach(cleanup);
  afterEach(cleanup);

  const renderForm = (checkoutState: State) =>
    render(
      <LoggedInUserProvider value={null}>
        <StateContext.Provider value={[checkoutState, vi.fn()] as const}>
          <PaymentForm />
        </StateContext.Provider>
      </LoggedInUserProvider>,
    );
  const paid = (checkoutState: State): State => ({
    ...checkoutState,
    products: checkoutState.products.map((product) => ({ ...product, price: 1000, requirePayment: true })),
  });

  it("shows a free cart's own layout while its quote loads", () => {
    renderForm(state({ surcharges: { type: "pending" } }));
    expect(screen.queryByText("Pay with")).toBeNull();
    expect(screen.queryByLabelText("Full name")).toBeNull();
    expect(screen.queryByLabelText("ZIP code")).toBeNull();
  });

  it("keeps the card form for a paid cart while its quote loads", () => {
    renderForm(paid(state({ surcharges: { type: "pending" } })));
    expect(screen.getByText("Pay with")).toBeTruthy();
    expect(screen.getByLabelText("Full name")).toBeTruthy();
  });
});

describe("PaymentForm shipping country", () => {
  beforeEach(cleanup);
  afterEach(cleanup);

  const countries = { US: "United States", CA: "Canada", DE: "Germany" };
  const [baseProduct] = state().products;
  if (!baseProduct) throw new Error("expected a base product");
  const product = (overrides: Partial<typeof baseProduct>) => ({
    ...baseProduct,
    customFields: [],
    price: 1000,
    requirePayment: true,
    ...overrides,
  });
  const physical = (name: string, shippableCountryCodes: string[], shipsNowhere = false) =>
    product({
      permalink: name.toLowerCase(),
      name,
      requireShipping: true,
      nativeType: "physical",
      shippableCountryCodes,
      shipsNowhere,
    });
  const countryOptions = () =>
    Array.from(within(screen.getByLabelText("Country")).getAllByRole("option")).map((option) => option.textContent);
  const payButton = () => screen.getByRole("button", { name: "Pay" });

  it("offers only the countries a physical product ships to", () => {
    renderPaymentForm(state({ countries, products: [physical("Shirt", ["US", "CA"])] }));

    expect(countryOptions()).toEqual(["United States", "Canada"]);
    expect(payButton().hasAttribute("disabled")).toBe(false);
  });

  it("shows a physical product that ships nowhere as unavailable, with no country to pick", () => {
    renderPaymentForm(state({ countries, products: [physical("Poster", [], true)] }));

    expect(screen.getByText("Poster can't be shipped to any country right now.")).toBeTruthy();
    expect(screen.queryByLabelText("Country")).toBeNull();
    expect(screen.queryByRole("option", { name: "United States" })).toBeNull();
    expect(payButton().hasAttribute("disabled")).toBe(true);
  });

  it("says a physical product can't ship before asking for the shipping address", () => {
    renderPaymentForm(state({ countries, products: [physical("Poster", [], true)] }));

    const [alert, ...duplicates] = screen.getAllByText("Poster can't be shipped to any country right now.");
    if (!alert) throw new Error("expected the unavailable alert");
    expect(duplicates).toHaveLength(0);
    const fullName = screen.getByLabelText("Full name");
    expect(alert.compareDocumentPosition(fullName) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    expect(screen.getByLabelText("Street address")).toBeTruthy();
  });

  it("names the unshippable product in a mixed cart and keeps Pay disabled", () => {
    renderPaymentForm(
      state({
        countries,
        products: [
          physical("Shirt", ["US"]),
          physical("Poster", [], true),
          product({ permalink: "ebook", name: "Ebook" }),
        ],
      }),
    );

    expect(
      screen.getByText("Poster can't be shipped to any country right now. Remove it from your cart to buy the rest."),
    ).toBeTruthy();
    expect(payButton().hasAttribute("disabled")).toBe(true);
  });

  it("lets a digital product that collects a shipping address ship to any country", () => {
    renderPaymentForm(
      state({
        countries,
        products: [product({ permalink: "zine", name: "Zine", requireShipping: true, shippableCountryCodes: [] })],
      }),
    );

    expect(screen.queryByText(/can't be shipped/u)).toBeNull();
    expect(countryOptions()).toEqual(["United States", "Canada", "Germany"]);
    expect(payButton().hasAttribute("disabled")).toBe(false);
  });

  it("asks the buyer to choose a country the physical product ships to, instead of picking one", () => {
    const lamp = physical("Lamp", ["CA", "DE"]);
    const initial = reduceCheckoutState(state({ countries, products: [] }), {
      type: "update-products",
      products: [lamp],
    });
    const harness: CheckoutHarness = { dispatch: vi.fn(), actions: [] };
    render(<StatefulPaymentForm initial={initial} harness={harness} />);

    const select = screen.getByLabelText<HTMLSelectElement>("Country");
    expect(select.value).toBe("");
    expect(within(select).getByRole<HTMLOptionElement>("option", { name: "Choose a country" }).disabled).toBe(true);
    const explanation = screen.getByText(
      "This order can't be shipped to your country (United States). Choose the country you're shipping to.",
    );
    expect(select.getAttribute("aria-describedby")).toBe(explanation.id);
    expect(payButton().hasAttribute("disabled")).toBe(true);

    fireEvent.change(select, { target: { value: "CA" } });

    expect(harness.actions).toContainEqual(expect.objectContaining({ type: "set-value", country: "CA" }));
    expect(screen.getByLabelText<HTMLSelectElement>("Country").value).toBe("CA");
    expect(screen.queryByText(/can't be shipped to your country/u)).toBeNull();
  });

  it("keeps a digital cart's billing country choices", () => {
    renderPaymentForm(state({ countries, products: [product({ permalink: "ebook", name: "Ebook" })] }));

    expect(countryOptions()).toEqual(["United States", "Canada", "Germany"]);
    expect(payButton().hasAttribute("disabled")).toBe(false);
  });

  describe("state", () => {
    const renderShipping = (address: Pick<State, "country" | "state">) =>
      render(
        <StatefulPaymentForm
          initial={state({
            countries,
            usStates: ["AA", "NY"],
            caProvinces: ["AB", "QC"],
            products: [physical("Lamp", ["US", "CA", "DE", "GB"])],
            ...address,
          })}
          harness={{ dispatch: vi.fn(), actions: [] }}
        />,
      );
    const stateSelect = () => screen.getByLabelText<HTMLSelectElement>("State");
    const choose = () => within(stateSelect()).queryByRole<HTMLOptionElement>("option", { name: "Choose" });

    it("asks for a state that is not known, instead of showing the first one", () => {
      renderShipping({ country: "US", state: "" });
      expect(stateSelect().value).toBe("");
      expect(choose()?.disabled).toBe(true);

      fireEvent.change(stateSelect(), { target: { value: "NY" } });
      expect(stateSelect().value).toBe("NY");
      expect(choose()).toBeNull();
    });

    it("shows a saved state that the list does not have", () => {
      renderShipping({ country: "US", state: "New York" });
      expect(stateSelect().value).toBe("New York");
      expect(within(stateSelect()).getByRole<HTMLOptionElement>("option", { name: "New York" }).disabled).toBe(false);
      expect(choose()).toBeNull();
    });

    it.each([
      { what: "forgets a province in the United States", from: ["CA", "AB"], to: "US", label: "State", shows: "" },
      { what: "forgets a state in Germany", from: ["US", "NY"], to: "DE", label: "County", shows: "" },
      { what: "keeps a typed county in Germany", from: ["GB", "Kent"], to: "DE", label: "County", shows: "Kent" },
      { what: "forgets a county in the United States", from: ["GB", "Kent"], to: "US", label: "State", shows: "" },
      { what: "starts at the first province in Canada", from: ["US", "NY"], to: "CA", label: "Province", shows: "AB" },
    ])("$what", ({ from: [country = "", known = ""], to, label, shows }) => {
      renderShipping({ country, state: known });
      fireEvent.change(screen.getByLabelText("Country"), { target: { value: to } });
      expect(screen.getByLabelText<HTMLInputElement | HTMLSelectElement>(label).value).toBe(shows);
    });
  });
});

describe("PaymentForm saved PayPal account", () => {
  beforeEach(() => {
    paypalMock.buttonsConfig = null;
    paypalMock.createBillingAgreement.mockReset();
    paypalMock.createOneTimeOrder.mockReset();
    paypalMock.getPaymentMethodResult.mockReset();
    paypalMock.loadScript.mockReset();
    paypalMock.render.mockReset();
    paypalMock.loadScript.mockResolvedValue({
      Buttons: (config: PayPalButtonsConfig) => {
        paypalMock.buttonsConfig = config;
        return { render: paypalMock.render };
      },
    });
  });
  afterEach(cleanup);

  const managedPayPalState = (overrides: Partial<State> = {}) =>
    state({
      paymentMethod: "paypal",
      savedPayPal: { visual: "paypal-buyer@example.com" },
      paypalClientId: "paypal-client-id",
      payLabel: "Update membership",
      zipCode: "10001",
      customFieldValues: { "field-1": "Nick" },
      products: state().products.map((product) => ({
        ...product,
        price: 1_000,
        requirePayment: true,
        supportsPaypal: "native" as const,
      })),
      ...overrides,
    });
  const harness = (): CheckoutHarness => ({ dispatch: () => undefined, actions: [] });

  it("keeps the saved account without asking PayPal for a new agreement", async () => {
    const checkout = harness();
    render(<StatefulPaymentForm initial={managedPayPalState()} harness={checkout} />);

    expect(screen.getByRole("radio", { name: "PayPal · paypal-buyer@example.com" })).toHaveProperty("checked", true);
    fireEvent.click(screen.getByRole("button", { name: "Update membership" }));
    // The host page moves an accepted offer on to validation.
    act(() => checkout.dispatch({ type: "validate" }));

    await waitFor(() =>
      expect(checkout.actions).toContainEqual({ type: "set-payment-method", paymentMethod: { type: "saved" } }),
    );
    expect(paypalMock.render).not.toHaveBeenCalled();
    expect(paypalMock.createBillingAgreement).not.toHaveBeenCalled();
  });

  it("keeps the saved account selectable without offering another one while the PayPal SDK is unavailable", () => {
    render(<StatefulPaymentForm initial={managedPayPalState({ paypalClientId: "" })} harness={harness()} />);

    expect(screen.getByRole("radio", { name: "PayPal · paypal-buyer@example.com" })).toHaveProperty("checked", true);
    expect(screen.queryByRole("button", { name: "Use a different PayPal account" })).toBeNull();
    expect(screen.getByRole("button", { name: "Update membership" })).toBeTruthy();
  });

  it("offers PayPal's own button only once the buyer asks for a different account", async () => {
    render(<StatefulPaymentForm initial={managedPayPalState()} harness={harness()} />);

    fireEvent.click(await screen.findByRole("button", { name: "Use a different PayPal account" }));

    expect(screen.queryByRole("button", { name: "Update membership" })).toBeNull();
    await waitFor(() => expect(paypalMock.render).toHaveBeenCalled());
    expect(screen.getByRole("button", { name: "Keep the saved PayPal account" })).toBeTruthy();
  });

  it("lets the buyer switch from the saved account to the card fields", () => {
    const checkout = harness();
    render(<StatefulPaymentForm initial={managedPayPalState()} harness={checkout} />);

    fireEvent.click(screen.getByRole("radio", { name: "Card" }));

    expect(checkout.actions).toContainEqual({ type: "set-value", paymentMethod: "card" });
    expect(screen.queryByRole("button", { name: "Use a different PayPal account" })).toBeNull();
  });

  it("keeps the submit button when the buyer picks a free plan from the saved PayPal lane", async () => {
    const checkout = harness();
    const freePlan = managedPayPalState();
    render(
      <StatefulPaymentForm
        initial={{
          ...freePlan,
          products: freePlan.products.map((product) => ({ ...product, price: 0, requirePayment: false })),
        }}
        harness={checkout}
      />,
    );

    fireEvent.click(screen.getByRole("button", { name: "Update membership" }));
    act(() => checkout.dispatch({ type: "validate" }));

    await waitFor(() =>
      expect(checkout.actions).toContainEqual({
        type: "set-payment-method",
        paymentMethod: { type: "not-applicable" },
      }),
    );
  });

  const priced = (price: number, overrides: Partial<State> = {}) => {
    const base = managedPayPalState(overrides);
    const surcharges = base.surcharges;
    return {
      ...base,
      products: base.products.slice(0, 1).map((product) => ({ ...product, price })),
      surcharges:
        surcharges.type === "loaded"
          ? { ...surcharges, result: { ...surcharges.result, subtotal: price, charge_canonical_total_cents: price } }
          : surcharges,
    };
  };

  it.each([
    ["a saved account", {}],
    ["PayPal's own button", { savedPayPal: null }],
  ])("moves the buyer from %s to card when the total is above PayPal's $60,000 maximum", async (_, overrides) => {
    const checkout = harness();
    render(<StatefulPaymentForm initial={priced(60_000_01, overrides)} harness={checkout} />);

    await waitFor(() => expect(checkout.actions).toContainEqual({ type: "set-value", paymentMethod: "card" }));
    await waitFor(() => expect(paypalMock.loadScript).toHaveBeenCalled());
    expect(screen.queryByRole("radio", { name: /^PayPal/u })).toBeNull();
    expect(screen.getByRole("button", { name: "Update membership" })).toBeTruthy();
  });

  it.each([
    ["a card payment is processing", { status: { type: "validating" as const } }],
    ["a new quote is loading", { surcharges: { type: "pending" as const } }],
  ])("keeps PayPal hidden above its maximum while %s", async (_, change) => {
    const initial = priced(60_000_01, { paymentMethod: "card" });
    const checkoutWith = (value: State) => (
      <LoggedInUserProvider value={null}>
        <StateContext.Provider value={[value, () => undefined]}>
          <PaymentForm />
        </StateContext.Provider>
      </LoggedInUserProvider>
    );
    const { rerender } = render(checkoutWith(initial));
    await waitFor(() => expect(paypalMock.loadScript).toHaveBeenCalled());

    rerender(checkoutWith({ ...initial, ...change }));

    expect(screen.queryByRole("radio", { name: /^PayPal/u })).toBeNull();
  });

  it("keeps PayPal at exactly $60,000", () => {
    render(<StatefulPaymentForm initial={priced(60_000_00)} harness={harness()} />);

    expect(screen.getByRole("radio", { name: "PayPal · paypal-buyer@example.com" })).toHaveProperty("checked", true);
  });

  it("leaves checkout without a saved account on PayPal's own button", async () => {
    render(<StatefulPaymentForm initial={managedPayPalState({ savedPayPal: null })} harness={harness()} />);

    await waitFor(() => expect(paypalMock.render).toHaveBeenCalled());
    expect(screen.getByRole("radio", { name: "PayPal" })).toHaveProperty("checked", true);
    expect(screen.queryByRole("button", { name: "Update membership" })).toBeNull();
  });
});

describe("pay recap", () => {
  const renderWithRecap = (recap: PayRecap | null, overrides: Partial<State> = {}) => {
    const base = state();
    return render(
      <LoggedInUserProvider value={null}>
        <StateContext.Provider
          value={
            [
              state({ products: base.products.map((item) => ({ ...item, requirePayment: true })), ...overrides }),
              vi.fn(),
            ] as const
          }
        >
          <PayRecapContext.Provider value={recap}>
            <PaymentForm />
          </PayRecapContext.Provider>
        </StateContext.Provider>
      </LoggedInUserProvider>,
    );
  };

  afterEach(cleanup);

  it("puts the amount on the pay button and names each paid item of a mixed cart", () => {
    renderWithRecap({ amount: "$49", paidLines: [{ name: "Lifetime Membership", price: "$49" }] });

    expect(screen.getByRole("button", { name: "Pay $49" })).toBeTruthy();
    expect(screen.getByText("You are paying for: Lifetime Membership ($49)")).toBeTruthy();
  });

  it("shows no item line when the cart has no free item", () => {
    renderWithRecap({ amount: "$49", paidLines: [] });

    expect(screen.getByRole("button", { name: "Pay $49" })).toBeTruthy();
    expect(screen.queryByText(/You are paying for/u)).toBeNull();
  });

  it("keeps the line in place with pending prices while no amount is settled", () => {
    renderWithRecap({
      amount: null,
      paidLines: [
        { name: "Lifetime Membership", price: null },
        { name: "Shipping", price: null },
      ],
    });

    expect(screen.getByRole("button", { name: "Pay" })).toBeTruthy();
    const line = screen.getByText(/You are paying for:/u);
    expect(line.textContent).toBe("You are paying for: Lifetime Membership , Shipping ");
    expect(line.getAttribute("aria-busy")).toBe("true");
    expect(line.querySelectorAll('[data-slot="skeleton"]')).toHaveLength(2);
  });

  it("names each paid item above the native PayPal button too", async () => {
    paypalMock.render.mockReset();
    paypalMock.loadScript.mockResolvedValue({ Buttons: () => ({ render: paypalMock.render }) });
    renderWithRecap(
      { amount: "$49", paidLines: [{ name: "Lifetime Membership", price: "$49" }] },
      {
        paymentMethod: "paypal",
        paypalClientId: "paypal-client-id",
        products: state().products.map((item) => ({
          ...item,
          requirePayment: true,
          supportsPaypal: "native" as const,
          paypalCardFundingDisabled: false,
        })),
      },
    );

    expect(await screen.findByText("You are paying for: Lifetime Membership ($49)")).toBeTruthy();
  });
});

const paid = (overrides: Partial<State["products"][number]> = {}) =>
  state().products.map((product) => ({ ...product, price: 1000, requirePayment: true, ...overrides }));

const paymentElement: CheckoutPaymentConfig = {
  integration: "payment_element_client_confirm",
  fallback_reason: null,
  recurring_upi_registration: false,
  save_card_available: false,
  disable_wallets: false,
  request_apple_pay_merchant_tokens: false,
  payment_element_wallets: true,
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
const paidWith = (checkoutPayment: CheckoutPaymentConfig) => {
  const { surcharges } = state();
  if (surcharges.type !== "loaded") throw new Error("Expected loaded surcharges");
  return state({
    products: paid(),
    checkoutPayment,
    surcharges: { type: "loaded", result: { ...surcharges.result, subtotal: 1_000 } },
  });
};

describe("PaymentForm with a wrong field", () => {
  afterEach(cleanup);

  const shipped = paid({ requireShipping: true });

  it.each<[label: string, field: string, words: string, overrides: Partial<State>]>([
    ["Email address", "email", "Enter a valid email address.", {}],
    ["Full name", "fullName", "Enter your full name.", { products: paid() }],
    ["Country", "country", "Choose a country.", { products: paid() }],
    ["ZIP code", "zipCode", "Enter your ZIP code.", { products: paid() }],
    ["Postal", "zipCode", "Enter your postal code.", { products: paid(), country: "ES" }],
    ["Full name", "fullName", "Enter your full name.", { products: shipped }],
    ["Street address", "address", "Enter your street address.", { products: shipped }],
    ["City", "city", "Enter your city.", { products: shipped }],
    ["State", "state", "Choose a state.", { products: shipped, usStates: ["AL"] }],
    ["Province", "state", "Choose a province.", { products: shipped, country: "CA", caProvinces: ["AB"] }],
    ["County", "state", "Enter your county.", { products: shipped, country: "DE" }],
  ])("says under %s what is wrong with it", (label, field, words, overrides) => {
    const wrong = state({ ...overrides, status: { type: "input", errors: new Set([field]) } });

    renderPaymentForm(wrong);
    expect(screen.getByLabelText(label).getAttribute("aria-invalid")).toBe("true");
    expect(screen.getByLabelText(label).getAttribute("aria-describedby")).toBe(screen.getByText(words).id);
    cleanup();

    renderPaymentForm(state({ ...overrides, status: { type: "input", errors: new Set(["other"]) } }));
    expect(screen.getByLabelText(label).hasAttribute("aria-describedby")).toBe(false);
    expect(screen.queryByText(words)).toBeNull();
  });

  it("keeps the reason why a country was cleared instead of asking for one twice", () => {
    renderPaymentForm(
      state({
        products: shipped,
        country: "",
        unshippableCountry: "US",
        status: { type: "input", errors: new Set(["country"]) },
      }),
    );

    expect(screen.getByLabelText("Country").getAttribute("aria-describedby")).toBe(
      screen.getByText(/^This order can't be shipped to your country/u).id,
    );
    expect(screen.queryByText("Choose a country.")).toBeNull();
  });

  describe("after a press on Pay", () => {
    const submit = vi.fn();

    beforeEach(() => {
      Element.prototype.scrollIntoView = vi.fn();
      submit.mockReset().mockResolvedValue({ error: { type: "validation_error" } });
      const stripe: Stripe = Object.create(null);
      const elements: StripeElements = Object.create(null);
      elements.submit = submit;
      elements.getElement = () => null;
      paymentElementInputRender.controller = { stripe, elements, mountCurrency: "usd" };
    });
    afterEach(() => {
      paymentElementInputRender.controller = null;
    });

    const checkout = (overrides: Partial<State> = {}, config: CheckoutPaymentConfig = paymentElement) => {
      const harness: CheckoutHarness = { dispatch: vi.fn(), actions: [] };
      render(<StatefulPaymentForm initial={{ ...paidWith(config), ...overrides }} harness={harness} />);
      return () =>
        act(async () => {
          harness.dispatch({ type: "offer" });
          await Promise.resolve();
        });
    };

    it("marks the card together with the other fields, and goes to the first of them", async () => {
      await checkout({ email: "" })();

      for (const label of ["Nickname", "Email address", "ZIP code"])
        expect(screen.getByLabelText(label).getAttribute("aria-invalid")).toBe("true");
      expect(paymentElementInputRender.invalid).toBe(true);
      expect(document.activeElement).toBe(screen.getByLabelText("Nickname"));
    });

    it("does not mark a card that is complete", async () => {
      submit.mockResolvedValue({ selectedPaymentMethod: "card" });
      await checkout()();

      expect(submit).toHaveBeenCalledTimes(1);
      expect(paymentElementInputRender.invalid).toBe(false);
    });

    it("leaves the card to the payment itself when no other field is wrong", async () => {
      await checkout({ zipCode: "10001", customFieldValues: { "field-1": "Nick" } })();

      expect(submit).not.toHaveBeenCalled();
      expect(paymentElementInputRender.invalid).toBe(false);
    });

    it.each(["apple_pay", "google_pay", "link"])("does not open the window of %s", async (type) => {
      const press = checkout();
      act(() => paymentElementInputRender.onChange?.({ value: { type } }));
      await press();

      expect(submit).not.toHaveBeenCalled();
    });

    it.each<[string, Partial<State>]>([
      ["PayPal", { paymentMethod: "paypal" }],
      [
        "a saved card",
        {
          usingSavedCard: true,
          savedCreditCard: {
            type: "visa",
            number: "**** **** **** 4242",
            expiration_date: "12/99",
            requires_mandate: false,
          },
        },
      ],
    ])("does not ask for a card from a buyer who pays with %s", async (_, overrides) => {
      await checkout(overrides)();

      expect(screen.getByLabelText("Nickname").getAttribute("aria-invalid")).toBe("true");
      expect(submit).not.toHaveBeenCalled();
      expect(paymentElementInputRender.invalid).not.toBe(true);
    });

    it("marks the older card field until the card is complete", async () => {
      const press = checkout({}, cardElementConfig);
      await press();
      expect(cardElementInputRender.invalid).toBe(true);

      act(() => cardElementInputRender.onChange?.({ complete: true }));
      await press();
      expect(cardElementInputRender.invalid).toBe(false);
    });
  });
});

describe("PaymentForm in the look of the page around a framed checkout", () => {
  beforeEach(() => {
    paymentElementInputRender.tabs = undefined;
    paypalMock.loadScript.mockReset();
    paypalMock.loadScript.mockResolvedValue({ Buttons: () => ({ render: vi.fn() }) });
  });
  afterEach(cleanup);

  it("shows the card fields as tabs only without boxes, and not when PayPal ends the list", async () => {
    const checkout = paidWith(paymentElement);

    renderPaymentForm(checkout, {}, {});
    expect(paymentElementInputRender.tabs).toBe(false);
    expect(screen.getByRole("heading", { name: "Pay with" }).className).not.toContain("sr-only");
    cleanup();

    renderPaymentForm(checkout, {}, { layout: "compact" });
    expect(paymentElementInputRender.tabs).toBe(true);
    expect(screen.getByRole("heading", { name: "Pay with" }).className).toBe("sr-only");
    cleanup();

    renderPaymentForm(
      { ...checkout, paypalClientId: "paypal-client-id", products: paid({ supportsPaypal: "native" }) },
      {},
      { layout: "compact" },
    );
    expect(await screen.findByRole("radio", { name: "PayPal" })).toBeTruthy();
    expect(paymentElementInputRender.tabs).toBe(false);
  });

  it.each([
    ["a list of payment methods", paidWith(paymentElement), "Pay"],
    ["only a card", paidWith({ ...paymentElement, flat_payment_methods: false }), "Pay"],
    ["a box of payment methods", paidWith(cardElementConfig), "Pay"],
    ["nothing to pay", state(), "Get"],
  ])("says why a payment was refused over the button in the compact layout: %s", (_, checkout, button) => {
    const isUnderTheButton = (appearance: unknown) => {
      renderPaymentForm(checkout, { refusal: "Your card was declined." }, appearance);
      const pay = screen.getByRole("button", { name: button });
      const place = pay.compareDocumentPosition(screen.getByRole("alert"));
      cleanup();
      return Boolean(place & Node.DOCUMENT_POSITION_FOLLOWING);
    };

    expect(isUnderTheButton({})).toBe(true);
    expect(isUnderTheButton({ layout: "compact" })).toBe(false);
  });

  it("keeps the country and the ZIP code side by side on a narrower page in the compact layout", () => {
    const columns = (appearance: unknown) => {
      renderPaymentForm(state({ products: paid() }), {}, appearance);
      const pair = screen.getByLabelText("Country").closest<HTMLElement>("[style*=grid-template-columns]");
      const template = pair?.style.gridTemplateColumns;
      cleanup();
      return template;
    };

    expect(columns({})).toBe("repeat(auto-fit, minmax(min((20rem - 100%) * 1000, 100%), 1fr))");
    expect(columns({ layout: "compact" })).toBe("repeat(auto-fit, minmax(min((18rem - 100%) * 1000, 100%), 1fr))");
  });
});
