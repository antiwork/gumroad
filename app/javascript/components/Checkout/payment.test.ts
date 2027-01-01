import { describe, expect, it, vi } from "vitest";

import { getSurcharges, type SurchargesResponse } from "$app/data/customer_surcharge";
import type { CurrencyCode } from "$app/utils/currency";

import {
  canDisplayBuyerCurrencyQuote,
  canUsePaypalOneTimeOrder,
  canUseStripePaymentElement,
  canUseStripePaymentElementClientConfirm,
  computeTip,
  computeTipForFreeCart,
  computeTipForListedLines,
  computeTipsForLines,
  getChargeTodayPrice,
  getConfiguredDirectListedCurrency,
  getFutureInstallmentsTotal,
  getPaymentSplit,
  getLoadedDirectListedAmountToken,
  getPayLabel,
  getSelectableDirectListedCurrency,
  getStripePaymentElementAmount,
  getStripePaymentElementMountCurrency,
  getServerConfirmDirectListedCurrency,
  getDirectListedAllocationCurrency,
  getStripePaymentElementPresentment,
  holdsPaymentElementWhileStale,
  isCardReadyToPay,
  isProcessing,
  isSubmitDisabled,
  loadSurcharges,
  paymentMethodTypesForMountCurrency,
  normalizePayPalCountryCode,
  reduceCheckoutState,
  requiresPayment,
  requiresPaymentElementReusablePaymentMethod,
  requiresReusablePaymentMethodForCardCollection,
  requiresReusablePaymentMethod,
  shouldSuppressClientConfirmWallets,
  saveCardSuppressesBuyerCurrencyQuote,
  BUYER_CURRENCY_QUOTE_REFRESH_MESSAGE,
  PAYMENT_FORM_CHANGED_MESSAGE,
  STRIPE_ELEMENTS_MODE_FOR_PAYMENT_INTENT,
  STRIPE_ELEMENTS_MODE_FOR_SETUP_INTENT,
  type CheckoutPaymentConfig,
  type Product,
  type State,
} from "$app/components/Checkout/payment";

vi.mock("$app/data/customer_surcharge", () => ({ getSurcharges: vi.fn() }));

const stripePaymentElementMinimumCharge = 50;

const paymentElementConfig: CheckoutPaymentConfig = {
  integration: "payment_element",
  fallback_reason: null,
  disable_wallets: false,
  request_apple_pay_merchant_tokens: false,
  payment_element_wallets: false,
  flat_payment_methods: false,
  elements_options: {
    stripe_elements_mode: STRIPE_ELEMENTS_MODE_FOR_PAYMENT_INTENT,
    currency: "usd",
    buyer_currency_presentment: false,
    payment_method_types: ["card"],
    payment_method_creation: "manual",
    stripe_link_enabled: false,
  },
};

const buyerCurrencyPresentmentPaymentElementConfig: CheckoutPaymentConfig = {
  integration: "payment_element",
  fallback_reason: null,
  disable_wallets: true,
  request_apple_pay_merchant_tokens: false,
  payment_element_wallets: false,
  flat_payment_methods: true,
  elements_options: {
    stripe_elements_mode: STRIPE_ELEMENTS_MODE_FOR_PAYMENT_INTENT,
    currency: "usd",
    buyer_currency_presentment: true,
    payment_method_types: ["card"],
    payment_method_creation: "manual",
    stripe_link_enabled: true,
  },
};

const futureChargePaymentElementConfig: CheckoutPaymentConfig = {
  integration: "payment_element",
  fallback_reason: null,
  disable_wallets: false,
  request_apple_pay_merchant_tokens: false,
  payment_element_wallets: false,
  flat_payment_methods: false,
  elements_options: {
    stripe_elements_mode: STRIPE_ELEMENTS_MODE_FOR_SETUP_INTENT,
    currency: "usd",
    buyer_currency_presentment: false,
    payment_method_types: ["card"],
    payment_method_creation: "manual",
    stripe_link_enabled: false,
  },
};

const cardElementConfig: CheckoutPaymentConfig = {
  integration: "card_element",
  stripe_link_enabled: true,
  fallback_reason: "stripe_payment_element_flag_disabled",
  disable_wallets: false,
  request_apple_pay_merchant_tokens: false,
  payment_element_wallets: false,
  flat_payment_methods: false,
  elements_options: null,
};

const paymentElementClientConfirmConfig: CheckoutPaymentConfig = {
  integration: "payment_element_client_confirm",
  fallback_reason: null,
  recurring_upi_registration: false,
  save_card_available: false,
  disable_wallets: false,
  request_apple_pay_merchant_tokens: false,
  payment_element_wallets: false,
  flat_payment_methods: false,
  elements_options: {
    stripe_elements_mode: STRIPE_ELEMENTS_MODE_FOR_PAYMENT_INTENT,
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

const buyerCurrencyClientConfirmConfig: CheckoutPaymentConfig = {
  ...paymentElementClientConfirmConfig,
  disable_wallets: true,
  flat_payment_methods: true,
  elements_options: {
    ...paymentElementClientConfirmConfig.elements_options,
    buyer_currency_presentment: true,
  },
};

const recurringUpiPaymentElementClientConfirmConfig: CheckoutPaymentConfig = {
  ...paymentElementClientConfirmConfig,
  recurring_upi_registration: true,
  save_card_available: false,
  disable_wallets: true,
  flat_payment_methods: true,
  elements_options: {
    ...paymentElementClientConfirmConfig.elements_options,
    currency: "inr",
    presentment_amount_cents: 73_000,
    listed_currency_display: { currency: "inr", subunit_to_unit: 100 },
    payment_method_types: ["card", "upi"],
    stripe_link_enabled: false,
    stripe_connect_account_id: null,
  },
};

const directListedCardConfig: CheckoutPaymentConfig = {
  ...paymentElementClientConfirmConfig,
  disable_wallets: true,
  flat_payment_methods: true,
  elements_options: {
    ...paymentElementClientConfirmConfig.elements_options,
    currency: "cad",
    presentment_amount_cents: 1_500,
    listed_currency_display: { currency: "cad", subunit_to_unit: 100 },
    direct_listed_card: true,
    direct_listed_currency_rate: 1.5,
  },
};

const methodForcedEurConfig: CheckoutPaymentConfig = {
  ...paymentElementClientConfirmConfig,
  disable_wallets: true,
  flat_payment_methods: true,
  elements_options: {
    ...paymentElementClientConfirmConfig.elements_options,
    currency: "eur",
    presentment_amount_cents: 1_500,
    listed_currency_display: { currency: "eur", subunit_to_unit: 100 },
    payment_method_types: ["card", "ideal"],
  },
};

const product = (overrides: Partial<Product> = {}): Product => ({
  permalink: "product-a",
  name: "Product A",
  creator: { id: "seller-a", name: "Seller A", profile_url: "", avatar_url: "" },
  quantity: 1,
  price: 1_000,
  payInInstallments: false,
  requireShipping: false,
  customFields: [],
  bundleProductCustomFields: [],
  supportsPaypal: null,
  paypalCardFundingDisabled: false,
  listedCurrency: "usd",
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

const state = (overrides: Partial<State> = {}): State => ({
  products: [product()],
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

const shippingAddress = { address: "1 Main St", city: "Portland", state: "OR" };

describe("a shipping country the physical cart doesn't cover", () => {
  const physical = (shippableCountryCodes: string[]) =>
    product({ permalink: "lamp", name: "Lamp", requireShipping: true, nativeType: "physical", shippableCountryCodes });
  const digitalWithAddress = product({
    permalink: "zine",
    name: "Zine",
    requireShipping: true,
    shippableCountryCodes: [],
  });
  const arrive = (products: Product[], country = "US") =>
    reduceCheckoutState(state({ ...shippingAddress, country, products: [] }), { type: "update-products", products });

  it("leaves the country unchosen, remembering the one it can't ship to, until the buyer picks one", () => {
    const checkout = arrive([physical(["CA", "DE"])]);

    expect(checkout.country).toBe("");
    expect(checkout.unshippableCountry).toBe("US");
    expect(isSubmitDisabled(checkout)).toBe(true);
    for (const type of ["offer", "validate"] as const) {
      expect(reduceCheckoutState(checkout, { type }).status.type).toBe("input");
    }
    expect(reduceCheckoutState({ ...checkout, surcharges: state().surcharges }, { type: "validate" }).status).toEqual({
      type: "input",
      errors: new Set(["country"]),
    });

    const chosen = reduceCheckoutState(checkout, { type: "set-value", country: "CA" });
    expect(chosen.country).toBe("CA");
    expect(chosen.unshippableCountry).toBeNull();
    expect(chosen.surcharges.type).toBe("pending");

    // Only a country the physical items can't reach is cleared.
    expect(arrive([physical(["US", "CA"])]).country).toBe("US");
    expect(arrive([digitalWithAddress]).country).toBe("US");
    expect(arrive([product({ ...physical([]), shipsNowhere: true })]).country).toBe("US");
  });

  it("brings back the buyer's own country once the cart can ship there, and never picks another", () => {
    const unchosen = arrive([physical(["CA", "DE"])]);

    expect(reduceCheckoutState(unchosen, { type: "update-products", products: [physical(["CA", "FR"])] }).country).toBe(
      "",
    );
    expect(reduceCheckoutState(unchosen, { type: "update-products", products: [physical(["US"])] }).country).toBe("US");
    expect(reduceCheckoutState(unchosen, { type: "update-products", products: [digitalWithAddress] }).country).toBe(
      "US",
    );
  });
});

describe("a physical product that ships nowhere", () => {
  const unshippable = product({
    permalink: "poster",
    name: "Poster",
    requireShipping: true,
    nativeType: "physical",
    shippableCountryCodes: [],
    shipsNowhere: true,
  });
  const shippable = product({
    permalink: "shirt",
    name: "Shirt",
    requireShipping: true,
    nativeType: "physical",
    shippableCountryCodes: ["US", "CA"],
  });
  const digital = product({ permalink: "ebook", name: "Ebook", shippableCountryCodes: [] });
  // Digital products that collect a shipping address send the same empty list, meaning any country.
  const digitalWithAddress = product({
    permalink: "zine",
    name: "Zine",
    requireShipping: true,
    shippableCountryCodes: [],
  });

  it("blocks Pay until the buyer corrects an unavailable shipment", () => {
    const loading = state({
      products: [shippable],
      country: "US",
      surcharges: { type: "loading", requestId: 2, abort: vi.fn() },
    });
    const message = "Cannot ship to this ZIP code.";
    const failed = reduceCheckoutState(loading, {
      type: "surcharges-fetch-failed",
      requestId: 2,
      shippingError: message,
    });
    expect(failed.surcharges).toEqual({ type: "shipping-unavailable", message });
    expect(isSubmitDisabled(failed)).toBe(true);
    expect(reduceCheckoutState(failed, { type: "set-value", zipCode: "98101" }).surcharges.type).toBe("pending");
    expect(reduceCheckoutState(failed, { type: "update-products", products: [digital] }).surcharges.type).toBe(
      "pending",
    );
    expect(
      reduceCheckoutState(loading, { type: "surcharges-fetch-failed", requestId: 1, shippingError: message }),
    ).toEqual(loading);
  });

  it.each([
    ["on its own", [unshippable]],
    ["next to a shippable physical product", [shippable, unshippable]],
    ["next to a digital product", [digital, unshippable]],
  ])("refuses every submit path %s", (_, products) => {
    const checkout = state({ ...shippingAddress, products });

    expect(isSubmitDisabled(checkout)).toBe(true);
    for (const type of ["offer", "validate"] as const) {
      expect(reduceCheckoutState(checkout, { type }).status).toEqual({
        type: "input",
        errors: new Set(["shippingUnavailable"]),
      });
    }
  });

  it.each([
    ["a physical product with coverage", [shippable]],
    ["a digital product", [digital]],
    ["a digital product that collects a shipping address", [digitalWithAddress]],
    ["a mixed cart whose physical product ships somewhere", [shippable, digital]],
  ])("leaves %s purchasable", (_, products) => {
    const checkout = state({ ...shippingAddress, products });

    expect(isSubmitDisabled(checkout)).toBe(false);
    expect(reduceCheckoutState(checkout, { type: "validate" }).status.type).toBe("validating");
  });
});

describe("pay label while a confirmation holds the submit open", () => {
  const charging = state({ status: { type: "finished", paymentMethod: { type: "saved" } } as const });

  it("reads as a charge in progress while the request is in flight", () => {
    expect(getPayLabel(charging)).toBe("Processing...");
  });

  it("reads as Pay again while the checkout waits on the buyer's own confirmation", () => {
    expect(
      getPayLabel(reduceCheckoutState(charging, { type: "set-awaiting-buyer-confirmation", awaiting: true })),
    ).toBe("Pay");
  });

  it("puts the amount on the label when a recap is known", () => {
    const recap = { amount: "$49", paidLines: [] };
    expect(getPayLabel(state({}), recap)).toBe("Pay $49");
    expect(getPayLabel(state({}), null)).toBe("Pay");
    expect(getPayLabel(state({ payLabel: "Pre-order" }), recap)).toBe("Pre-order");
  });

  it("keeps the caller's label override", () => {
    expect(getPayLabel(state({ payLabel: "Pre-order" }))).toBe("Pre-order");
  });

  it("is cleared by cancel, so a later charge cannot inherit the label", () => {
    const waiting = reduceCheckoutState(charging, { type: "set-awaiting-buyer-confirmation", awaiting: true });
    expect(reduceCheckoutState(waiting, { type: "cancel" }).awaitingBuyerConfirmation).toBe(false);
  });
});

describe("paymentFailedCount", () => {
  it("counts failed payments and ignores a plain cancel", () => {
    const cancelled = reduceCheckoutState(state({}), { type: "cancel" });
    expect(cancelled.paymentFailedCount).toBe(0);

    const failed = reduceCheckoutState(cancelled, { type: "cancel", paymentFailed: true });
    expect(failed.paymentFailedCount).toBe(1);
    expect(reduceCheckoutState(failed, { type: "cancel" }).paymentFailedCount).toBe(1);
    expect(reduceCheckoutState(failed, { type: "cancel", paymentFailed: true }).paymentFailedCount).toBe(2);
  });
});

describe("cardRefusal", () => {
  const charging = state({ status: { type: "finished", paymentMethod: { type: "saved" } } as const });
  const refused = reduceCheckoutState(charging, { type: "cancel", cardRefusal: "Your card was declined." });

  it("says why the card was refused, once the form can be used again", () => {
    expect(charging.cardRefusal).toBeUndefined();
    expect(refused.cardRefusal).toBe("Your card was declined.");
    expect(refused.status).toEqual({ type: "input", errors: new Set() });
  });

  it.each<[string, Parameters<typeof reduceCheckoutState>[1]]>([
    ["a new submit", { type: "offer" }],
    ["another card", { type: "set-value", cardRefusal: undefined }],
    ["another purchase", { type: "update-products", products: [product({ price: 2_000 })] }],
    ["a failure that has another reason", { type: "cancel" }],
  ])("ends with %s", (_reason, action) => {
    expect(reduceCheckoutState(refused, action).cardRefusal).toBeUndefined();
  });

  it("stays while the buyer fills in another field", () => {
    expect(reduceCheckoutState(refused, { type: "set-value", fullName: "Hal" }).cardRefusal).toBe(
      "Your card was declined.",
    );
  });
});

describe("expired buyer-currency quote submission", () => {
  const quotedState = (checkoutPayment: CheckoutPaymentConfig, expiresAt = "2000-01-01T00:00:00Z") => {
    const s = state({ checkoutPayment });
    if (s.surcharges.type !== "loaded") throw new Error("Expected loaded surcharges");
    s.surcharges.result.buyer_currency_quote = {
      token: "expired-token",
      currency: "cad",
      canonical_total_cents: 1000,
      presentment_total_cents: 1400,
      rate: 1.4,
      subunit_to_unit: 100,
      expires_at: expiresAt,
      line_allocations: [
        { permalink: "product-a", price_cents: 1400, tip_cents: 0, tax_cents: 0, shipping_cents: 0, total_cents: 1400 },
      ],
    };
    return s;
  };

  it.each([buyerCurrencyPresentmentPaymentElementConfig, buyerCurrencyClientConfirmConfig])(
    "requires a new submit after refreshing an expired quote on $integration",
    (config) => {
      for (const type of ["offer", "validate", "start-payment"] as const) {
        const expired = quotedState(config);
        const refused = reduceCheckoutState(expired, { type });
        expect(refused.status.type).toBe("input");
        expect(refused.surcharges.type).toBe("pending");
        expect(refused.resumeSubmitAfterCheckoutPayment).toBe(false);
        expect(refused.warning).toContain("review the updated total");
        expect(refused.buyerCurrencyRemint?.surcharges).toEqual(
          expired.surcharges.type === "loaded" ? expired.surcharges.result : null,
        );
        const loading = reduceCheckoutState(refused, {
          type: "set-value",
          surcharges: { type: "loading", requestId: 1, abort: vi.fn() },
        });
        const fresh = quotedState(config, "2999-01-01T00:00:00Z");
        if (fresh.surcharges.type !== "loaded" || !fresh.surcharges.result.buyer_currency_quote)
          throw new Error("Expected loaded quote");
        const result = {
          ...fresh.surcharges.result,
          buyer_currency_quote: {
            ...fresh.surcharges.result.buyer_currency_quote,
            token: "fresh-token",
            presentment_total_cents: 1500,
            line_allocations: [
              {
                permalink: "product-a",
                price_cents: 1500,
                tip_cents: 0,
                tax_cents: 0,
                shipping_cents: 0,
                total_cents: 1500,
              },
            ],
          },
        };
        const refreshed = reduceCheckoutState(loading, { type: "surcharges-fetch-succeeded", requestId: 1, result });
        expect(refreshed.status.type).toBe("input");
        expect(getStripePaymentElementAmount(refreshed)).toBe(1500);
        expect(reduceCheckoutState(refreshed, { type: "validate" }).status.type).toBe("validating");
      }
    },
  );

  it("keeps fresh, absent-quote, PayPal, server-confirm saved-card and direct-listed controls unchanged", () => {
    const fresh = quotedState(buyerCurrencyClientConfirmConfig, "2999-01-01T00:00:00Z");
    for (const s of [
      fresh,
      state(),
      { ...quotedState(buyerCurrencyClientConfirmConfig), paymentMethod: "paypal" as const },
      // The save-card box suppresses the quote on the server-confirm lane, where a kept card
      // moves the charge to canonical USD, so an expired quote there is not submitted. On the
      // client-confirm lane the box changes nothing and the quote still expires into a refresh.
      { ...quotedState(buyerCurrencyPresentmentPaymentElementConfig), willSaveCard: true },
      quotedState(directListedCardConfig),
    ]) {
      expect(reduceCheckoutState(s, { type: "offer" }).status.type).toBe("offering");
      expect(reduceCheckoutState(s, { type: "offer" }).surcharges.type).toBe("loaded");
    }
  });

  it("drops late credentials and CAPTCHA after expiry refresh without reusing their authorization", () => {
    const expired = quotedState(buyerCurrencyClientConfirmConfig);
    const paymentMethod = { type: "saved" } as const;
    for (const s of [
      { ...expired, status: { type: "starting" } as const },
      { ...expired, status: { type: "captcha", paymentMethod } as const },
    ]) {
      const action =
        s.status.type === "starting"
          ? ({ type: "set-payment-method", paymentMethod } as const)
          : ({ type: "set-recaptcha-response", recaptchaResponse: "late" } as const);
      const refreshed = reduceCheckoutState(s, action);
      expect(refreshed.status.type).toBe("input");
      expect(refreshed.surcharges.type).toBe("pending");
      expect(reduceCheckoutState(refreshed, action).status.type).toBe("input");
    }
  });

  it("does not release an in-flight order on a queued tab-focus action", () => {
    const s = {
      ...quotedState(buyerCurrencyClientConfirmConfig),
      status: { type: "finished", paymentMethod: { type: "saved" } } as const,
    };
    expect(reduceCheckoutState(s, { type: "refresh-expired-buyer-currency-quote" })).toBe(s);
    expect(reduceCheckoutState(s, { type: "set-payment-method", paymentMethod: { type: "saved" } })).toBe(s);
    expect(reduceCheckoutState(s, { type: "set-recaptcha-response", recaptchaResponse: "late" })).toBe(s);
  });

  it("preserves status.errors when refreshing an expired quote", () => {
    const expired = {
      ...quotedState(buyerCurrencyClientConfirmConfig),
      status: { type: "input" as const, errors: new Set(["zipCode", "email"]) },
    };
    const refreshed = reduceCheckoutState(expired, { type: "validate" });
    expect(refreshed.status.type).toBe("input");
    if (refreshed.status.type === "input") {
      expect(refreshed.status.errors).toEqual(new Set(["zipCode", "email"]));
    }
  });

  it("forces status back to input on every beforeSubmit abort path", () => {
    const base = quotedState(buyerCurrencyClientConfirmConfig);
    if (base.surcharges.type !== "loaded") throw new Error("expected loaded");

    const refreshed = reduceCheckoutState(
      { ...base, status: { type: "finished", paymentMethod: { type: "saved" } } },
      { type: "refresh-expired-buyer-currency-quote", beforeSubmit: true },
    );
    expect(refreshed.status.type).toBe("input");
    expect(refreshed.surcharges.type).toBe("pending");

    const aborted = reduceCheckoutState(
      {
        ...base,
        status: { type: "finished", paymentMethod: { type: "saved" } },
        surcharges: { type: "pending" },
        buyerCurrencyRemint: { surcharges: base.surcharges.result, previousCurrency: "cad" },
      },
      { type: "refresh-expired-buyer-currency-quote", beforeSubmit: true },
    );
    expect(aborted.status.type).toBe("input");

    const retried = reduceCheckoutState(
      {
        ...base,
        status: { type: "finished", paymentMethod: { type: "saved" } },
        surcharges: { type: "error" },
        buyerCurrencyRemint: { surcharges: base.surcharges.result, previousCurrency: "cad" },
        warning: "The local-currency price changed or expired. Please review the updated total and try again.",
      },
      { type: "refresh-expired-buyer-currency-quote", beforeSubmit: true },
    );
    expect(retried.status.type).toBe("input");
    expect(retried.surcharges.type).toBe("pending");
  });

  it("does not intercept expired quotes on Subscriptions/Manage (not_checkout CardElement)", () => {
    const manage = quotedState({
      ...cardElementConfig,
      fallback_reason: "not_checkout",
    });
    const next = reduceCheckoutState(manage, { type: "offer" });
    expect(next.status.type).toBe("offering");
    expect(next.surcharges.type).toBe("loaded");
    expect(next.warning ?? null).toBeNull();
  });

  it("still refreshes expired quotes on ordinary CardElement checkout", () => {
    const checkout = quotedState(cardElementConfig);
    const next = reduceCheckoutState(checkout, { type: "offer" });
    expect(next.status.type).toBe("input");
    expect(next.surcharges.type).toBe("pending");
    expect(next.warning).toContain("review the updated total");
  });

  it("clears the FX review warning after the buyer pays again or edits the cart", () => {
    const expired = quotedState(buyerCurrencyClientConfirmConfig);
    const reviewing = reduceCheckoutState(expired, { type: "validate" });
    expect(reviewing.warning).toContain("review the updated total");
    const loading = reduceCheckoutState(reviewing, {
      type: "set-value",
      surcharges: { type: "loading", requestId: 1, abort: vi.fn() },
    });
    const fresh = quotedState(buyerCurrencyClientConfirmConfig, "2999-01-01T00:00:00Z");
    if (fresh.surcharges.type !== "loaded") throw new Error("expected loaded");
    const ready = reduceCheckoutState(loading, {
      type: "surcharges-fetch-succeeded",
      requestId: 1,
      result: fresh.surcharges.result,
    });
    expect(ready.warning).toContain("review the updated total");
    const paying = reduceCheckoutState(ready, { type: "offer" });
    expect(paying.status.type).toBe("offering");
    expect(paying.warning).toBeNull();

    const reviewingAgain = reduceCheckoutState(expired, { type: "validate" });
    const edited = reduceCheckoutState(reviewingAgain, {
      type: "set-value",
      country: "CA",
      state: "ON",
    });
    expect(edited.warning).toBeNull();
    expect(edited.buyerCurrencyRemint).toBeNull();
  });

  it("keeps Retry reachable if a tip edit during review then fails to refresh", () => {
    const expired = quotedState(buyerCurrencyClientConfirmConfig);
    const reviewing = reduceCheckoutState(expired, { type: "validate" });
    const tipped = reduceCheckoutState(reviewing, {
      type: "set-value",
      tip: { type: "fixed", amount: 100 },
    });
    expect(tipped.warning).toContain("review the updated total");
    expect(tipped.buyerCurrencyRemint).not.toBeNull();
    const loading = reduceCheckoutState(tipped, {
      type: "set-value",
      surcharges: { type: "loading", requestId: 7, abort: vi.fn() },
    });
    const failed = reduceCheckoutState(loading, { type: "surcharges-fetch-failed", requestId: 7 });
    expect(failed.surcharges.type).toBe("error");
    expect(failed.buyerCurrencyRemint).not.toBeNull();
    expect(failed.warning).toContain("review the updated total");
  });

  it("refreshes at the expiry boundary and refuses malformed expiry", () => {
    vi.spyOn(Date, "now").mockReturnValue(Date.parse("2026-09-08T12:00:00Z"));
    try {
      for (const expiry of ["2026-09-08T12:00:00Z", "invalid"]) {
        expect(
          reduceCheckoutState(quotedState(buyerCurrencyClientConfirmConfig, expiry), { type: "validate" }).surcharges
            .type,
        ).toBe("pending");
      }
    } finally {
      vi.restoreAllMocks();
    }
  });
});

describe("expired direct-listed amount token submission", () => {
  const listedState = (checkoutPayment: CheckoutPaymentConfig, expiresAt = "2000-01-01T00:00:00Z") => {
    const s = state({ checkoutPayment });
    if (s.surcharges.type !== "loaded") throw new Error("Expected loaded surcharges");
    s.surcharges.result.direct_listed_amount_token = "expired-listed-token";
    s.surcharges.result.direct_listed_amount_token_expires_at = expiresAt;
    s.surcharges.result.direct_listed_line_allocations = [
      { permalink: "product-a", price_cents: 1500, tip_cents: 0, tax_cents: 0, shipping_cents: 0, total_cents: 1500 },
    ];
    return s;
  };

  it.each([directListedCardConfig, methodForcedEurConfig])(
    "requires a new submit after refreshing an expired listed token on $elements_options.currency",
    (config) => {
      for (const type of ["offer", "validate", "start-payment"] as const) {
        const expired = listedState(config);
        const refused = reduceCheckoutState(expired, { type });
        expect(refused.status.type).toBe("input");
        expect(refused.surcharges.type).toBe("pending");
        expect(refused.resumeSubmitAfterCheckoutPayment).toBe(false);
        expect(refused.warning).toContain("review the updated total");
        const loading = reduceCheckoutState(refused, {
          type: "set-value",
          surcharges: { type: "loading", requestId: 1, abort: vi.fn() },
        });
        const fresh = listedState(config, "2999-01-01T00:00:00Z");
        if (fresh.surcharges.type !== "loaded") throw new Error("Expected loaded");
        const result = {
          ...fresh.surcharges.result,
          direct_listed_amount_token: "fresh-listed-token",
          direct_listed_line_allocations: [
            {
              permalink: "product-a",
              price_cents: 1600,
              tip_cents: 0,
              tax_cents: 0,
              shipping_cents: 0,
              total_cents: 1600,
            },
          ],
        };
        const refreshed = reduceCheckoutState(loading, { type: "surcharges-fetch-succeeded", requestId: 1, result });
        expect(refreshed.status.type).toBe("input");
        expect(getLoadedDirectListedAmountToken(refreshed)).toBe("fresh-listed-token");
        expect(reduceCheckoutState(refreshed, { type: "validate" }).status.type).toBe("validating");
      }
    },
  );

  it("does not silently confirm an unchanged total after refresh", () => {
    const expired = listedState(directListedCardConfig);
    const refused = reduceCheckoutState(expired, { type: "validate" });
    const loading = reduceCheckoutState(refused, {
      type: "set-value",
      surcharges: { type: "loading", requestId: 1, abort: vi.fn() },
    });
    const sameTotal = listedState(directListedCardConfig, "2999-01-01T00:00:00Z");
    if (sameTotal.surcharges.type !== "loaded") throw new Error("Expected loaded");
    const refreshed = reduceCheckoutState(loading, {
      type: "surcharges-fetch-succeeded",
      requestId: 1,
      result: { ...sameTotal.surcharges.result, direct_listed_amount_token: "fresh-same-total" },
    });
    expect(refreshed.status.type).toBe("input");
    expect(refreshed.resumeSubmitAfterCheckoutPayment).toBe(false);
    expect(refreshed.warning).toContain("review the updated total");
    expect(reduceCheckoutState(refreshed, { type: "validate" }).status.type).toBe("validating");
  });

  it("does not intercept a still-fresh listed token", () => {
    const fresh = listedState(directListedCardConfig, "2999-01-01T00:00:00Z");
    expect(reduceCheckoutState(fresh, { type: "offer" }).status.type).toBe("offering");
    expect(reduceCheckoutState(fresh, { type: "offer" }).surcharges.type).toBe("loaded");
  });

  it("does not intercept a listed token on server-confirm Payment Element", () => {
    const serverConfirm = listedState(paymentElementConfig);
    expect(getLoadedDirectListedAmountToken(serverConfirm)).toBeNull();
    expect(reduceCheckoutState(serverConfirm, { type: "validate" }).status.type).toBe("validating");
  });

  it("keeps a method-forced listed currency when a matching preference is persisted", () => {
    const expired = listedState(methodForcedEurConfig);
    expired.buyerCurrency = "eur";
    const refused = reduceCheckoutState(expired, { type: "validate" });
    const loading = reduceCheckoutState(refused, {
      type: "set-value",
      surcharges: { type: "loading", requestId: 1, abort: vi.fn() },
    });
    const fresh = listedState(methodForcedEurConfig, "2999-01-01T00:00:00Z");
    if (fresh.surcharges.type !== "loaded") throw new Error("Expected loaded");
    const refreshed = reduceCheckoutState(loading, {
      type: "surcharges-fetch-succeeded",
      requestId: 1,
      result: {
        ...fresh.surcharges.result,
        buyer_currency_quote: null,
        direct_listed_amount_token: "fresh-listed-token",
        available_buyer_currencies: [
          { code: "usd", label: "$ (US Dollars)" },
          { code: "eur", label: "€ (Euros)" },
        ],
      },
    });
    expect(refreshed.buyerCurrency).toBe("eur");
    expect(refreshed.unavailableBuyerCurrency).toBeNull();
    expect(refreshed.surcharges.type).toBe("loaded");
    expect(getLoadedDirectListedAmountToken(refreshed)).toBe("fresh-listed-token");
    expect(refreshed.status.type).toBe("input");
    expect(refreshed.resumeSubmitAfterCheckoutPayment).toBe(false);
    expect(reduceCheckoutState(refreshed, { type: "validate" }).status.type).toBe("validating");
  });

  it("refreshes at the listed-token expiry boundary and refuses malformed expiry", () => {
    vi.spyOn(Date, "now").mockReturnValue(Date.parse("2026-09-08T12:00:00Z"));
    try {
      for (const expiry of ["2026-09-08T12:00:00Z", "invalid"]) {
        expect(
          reduceCheckoutState(listedState(directListedCardConfig, expiry), { type: "validate" }).surcharges.type,
        ).toBe("pending");
      }
    } finally {
      vi.restoreAllMocks();
    }
  });
});

describe("canUseStripePaymentElement", () => {
  it("allows a flagged positive one-off card checkout without a saved card", () => {
    expect(canUseStripePaymentElement(state())).toBe(true);
  });

  it("falls back when the server selected the Card Element integration", () => {
    expect(canUseStripePaymentElement(state({ checkoutPayment: cardElementConfig }))).toBe(false);
  });

  it("falls back when the cart is empty", () => {
    expect(canUseStripePaymentElement(state({ products: [] }))).toBe(false);
  });

  it("allows a checkout when a saved card is available (the saved-card toggle handles it)", () => {
    expect(
      canUseStripePaymentElement(
        state({
          savedCreditCard: { type: "visa", number: "**** 4242", expiration_date: "12/30", requires_mandate: false },
        }),
      ),
    ).toBe(true);
  });

  it("allows multi-seller carts", () => {
    expect(
      canUseStripePaymentElement(
        state({
          products: [
            product({ creator: { id: "seller-a", name: "Seller A", profile_url: "", avatar_url: "" } }),
            product({ creator: { id: "seller-b", name: "Seller B", profile_url: "", avatar_url: "" } }),
          ],
        }),
      ),
    ).toBe(true);
  });

  it("collects a reusable card for multi-seller Payment Element carts", () => {
    const multiSeller = state({
      products: [
        product({ creator: { id: "seller-a", name: "Seller A", profile_url: "", avatar_url: "" } }),
        product({ creator: { id: "seller-b", name: "Seller B", profile_url: "", avatar_url: "" } }),
      ],
    });
    expect(requiresReusablePaymentMethodForCardCollection(multiSeller, true)).toBe(true);
  });

  it("allows reusable card flows that keep the stripe payment method contract", () => {
    expect(canUseStripePaymentElement(state({ products: [product({ subscription_id: "sub_123" })] }))).toBe(true);
    expect(canUseStripePaymentElement(state({ products: [product({ recurrence: "monthly" })] }))).toBe(true);
    expect(canUseStripePaymentElement(state({ products: [product({ nativeType: "commission" })] }))).toBe(true);
  });

  it("falls back for future-charge flows in PaymentIntent mode", () => {
    expect(canUseStripePaymentElement(state({ products: [product({ isPreorder: true })] }))).toBe(false);
    expect(canUseStripePaymentElement(state({ products: [product({ hasFreeTrial: true })] }))).toBe(false);
  });

  it("allows installments on the canonical USD server-confirm element", () => {
    expect(canUseStripePaymentElement(state({ products: [product({ payInInstallments: true })] }))).toBe(true);
  });

  it("falls back when the server-owned first charge is below Stripe's minimum", () => {
    // The agreement total plus full tax would clear the floor, but the actual first charge does not.
    expect(
      canUseStripePaymentElement(
        state({
          products: [product({ price: 120, payInInstallments: true, installmentPlan: { numberOfInstallments: 3 } })],
          surcharges: loadedSurcharges({ subtotal: 120, tax_cents: 60, charge_canonical_total_cents: 48 }),
        }),
      ),
    ).toBe(false);
  });

  it("allows installments on the buyer-currency presentment lane, whose quote prices the first installment", () => {
    expect(
      canUseStripePaymentElement(
        state({
          checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
          products: [product({ payInInstallments: true })],
        }),
      ),
    ).toBe(true);
    // The lane does not admit the other future-charge shapes.
    expect(
      canUseStripePaymentElement(
        state({
          checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
          products: [product({ isPreorder: true })],
        }),
      ),
    ).toBe(false);
  });

  it("allows setup-mode checkout for preorder and free-trial flows", () => {
    expect(
      canUseStripePaymentElement(
        state({ checkoutPayment: futureChargePaymentElementConfig, products: [product({ isPreorder: true })] }),
      ),
    ).toBe(true);
    expect(
      canUseStripePaymentElement(
        state({ checkoutPayment: futureChargePaymentElementConfig, products: [product({ hasFreeTrial: true })] }),
      ),
    ).toBe(true);
  });

  it("falls back for setup-mode checkout when mixed with a charged product", () => {
    expect(
      canUseStripePaymentElement(
        state({
          checkoutPayment: futureChargePaymentElementConfig,
          products: [product({ isPreorder: true }), product({ permalink: "charged-product" })],
        }),
      ),
    ).toBe(false);
  });

  it("allows SetupIntent mode when every product is charged in the future", () => {
    expect(
      canUseStripePaymentElement(
        state({ checkoutPayment: futureChargePaymentElementConfig, products: [product({ isPreorder: true })] }),
      ),
    ).toBe(true);
    expect(
      canUseStripePaymentElement(
        state({ checkoutPayment: futureChargePaymentElementConfig, products: [product({ hasFreeTrial: true })] }),
      ),
    ).toBe(true);
    expect(
      canUseStripePaymentElement(
        state({
          checkoutPayment: futureChargePaymentElementConfig,
          products: [
            product({ isPreorder: true }),
            product({ permalink: "membership", hasFreeTrial: true, recurrence: "monthly" }),
          ],
        }),
      ),
    ).toBe(true);
  });

  it("falls back in SetupIntent mode when future-charge products are mixed with charged products", () => {
    expect(
      canUseStripePaymentElement(
        state({
          checkoutPayment: futureChargePaymentElementConfig,
          products: [product({ isPreorder: true }), product({ permalink: "product-b" })],
        }),
      ),
    ).toBe(false);
  });

  it("falls back in SetupIntent mode for non-future-charge, installment, and zero-amount products", () => {
    expect(
      canUseStripePaymentElement(
        state({
          checkoutPayment: futureChargePaymentElementConfig,
          products: [product({ nativeType: "commission" })],
        }),
      ),
    ).toBe(false);
    expect(
      canUseStripePaymentElement(
        state({ checkoutPayment: futureChargePaymentElementConfig, products: [product({ payInInstallments: true })] }),
      ),
    ).toBe(false);
    expect(
      canUseStripePaymentElement(
        state({
          checkoutPayment: futureChargePaymentElementConfig,
          products: [product({ isPreorder: true, price: 0 })],
        }),
      ),
    ).toBe(false);
  });

  it("falls back when loaded checkout total is zero", () => {
    expect(
      canUseStripePaymentElement(
        state({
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
        }),
      ),
    ).toBe(false);
  });

  it("falls back when loaded checkout total is below Stripe's USD minimum charge amount", () => {
    expect(
      canUseStripePaymentElement(
        state({
          surcharges: {
            type: "loaded",
            result: {
              vat_id_valid: false,
              has_vat_id_input: false,
              shipping_rate_cents: 0,
              tax_cents: 0,
              tax_included_cents: 0,
              subtotal: 49,
              buyer_currency_quote: null,
            },
          },
        }),
      ),
    ).toBe(false);
  });

  it("keeps the Payment Element path selected while the final total is pending", () => {
    expect(canUseStripePaymentElement(state({ surcharges: { type: "pending" } }))).toBe(true);
  });

  it("allows a loaded checkout total below Gumroad's USD minimum when Stripe can charge it", () => {
    expect(
      canUseStripePaymentElement(
        state({
          surcharges: {
            type: "loaded",
            result: {
              vat_id_valid: false,
              has_vat_id_input: false,
              shipping_rate_cents: 0,
              tax_cents: 0,
              tax_included_cents: 0,
              subtotal: 98,
              buyer_currency_quote: null,
            },
          },
        }),
      ),
    ).toBe(true);
  });
});

describe("canUseStripePaymentElementClientConfirm", () => {
  const clientConfirmState = (overrides: Partial<State> = {}) =>
    state({ checkoutPayment: paymentElementClientConfirmConfig, ...overrides });

  it("allows a single-seller one-off card checkout when the server selected the confirm integration", () => {
    expect(canUseStripePaymentElementClientConfirm(clientConfirmState())).toBe(true);
  });

  it("allows the server-selected recurring UPI registration lane", () => {
    expect(
      canUseStripePaymentElementClientConfirm(
        clientConfirmState({
          checkoutPayment: recurringUpiPaymentElementClientConfirmConfig,
          products: [product({ recurrence: "monthly", listedPriceCents: 73_000 })],
        }),
      ),
    ).toBe(true);
  });

  it("keeps recurring UPI available when a limited discount changes only today's charge", () => {
    expect(
      canUseStripePaymentElementClientConfirm(
        clientConfirmState({
          checkoutPayment: recurringUpiPaymentElementClientConfirmConfig,
          products: [
            product({
              recurrence: "monthly",
              // price is the discounted canonical amount charged today; listedPriceCents keeps
              // the selected pre-discount INR basis that the server rendered.
              price: 430,
              listedPriceCents: 73_000,
            }),
          ],
        }),
      ),
    ).toBe(true);
  });

  it("keeps recurring UPI on the server-rendered INR amount when a stale USD preference is stored", () => {
    const s = clientConfirmState({
      checkoutPayment: recurringUpiPaymentElementClientConfirmConfig,
      products: [product({ recurrence: "monthly", price: 1_000, listedPriceCents: 73_000 })],
      buyerCurrency: "usd",
    });

    expect(canUseStripePaymentElementClientConfirm(s)).toBe(true);
    expect(getStripePaymentElementAmount(s)).toBe(73_000);
    expect(getStripePaymentElementMountCurrency(s)).toBe("inr");
  });

  it("falls back when the server selected the server-confirm Payment Element integration", () => {
    expect(canUseStripePaymentElementClientConfirm(state())).toBe(false);
  });

  it("falls back when the server selected the Card Element integration", () => {
    expect(canUseStripePaymentElementClientConfirm(state({ checkoutPayment: cardElementConfig }))).toBe(false);
  });

  it("falls back when the cart is empty", () => {
    expect(canUseStripePaymentElementClientConfirm(clientConfirmState({ products: [] }))).toBe(false);
  });

  it("falls back for multi-seller carts because one ConfirmationToken funds one PaymentIntent", () => {
    expect(
      canUseStripePaymentElementClientConfirm(
        clientConfirmState({
          products: [
            product({ creator: { id: "seller-a", name: "Seller A", profile_url: "", avatar_url: "" } }),
            product({ creator: { id: "seller-b", name: "Seller B", profile_url: "", avatar_url: "" } }),
          ],
        }),
      ),
    ).toBe(false);
  });

  it("falls back for recurring and reusable-payment-method flows outside UPI registration", () => {
    expect(
      canUseStripePaymentElementClientConfirm(clientConfirmState({ products: [product({ recurrence: "monthly" })] })),
    ).toBe(false);
    expect(
      canUseStripePaymentElementClientConfirm(
        clientConfirmState({ products: [product({ subscription_id: "sub_123" })] }),
      ),
    ).toBe(false);
    expect(
      canUseStripePaymentElementClientConfirm(
        clientConfirmState({ products: [product({ nativeType: "commission" })] }),
      ),
    ).toBe(false);
  });

  it("fails closed when recurring UPI configuration or the live cart no longer matches", () => {
    const recurringProduct = product({ recurrence: "monthly", listedPriceCents: 73_000 });
    const recurringUpiState = (overrides: Partial<State> = {}) =>
      clientConfirmState({
        checkoutPayment: recurringUpiPaymentElementClientConfirmConfig,
        products: [recurringProduct],
        ...overrides,
      });

    expect(
      canUseStripePaymentElementClientConfirm(
        recurringUpiState({
          checkoutPayment: {
            ...recurringUpiPaymentElementClientConfirmConfig,
            recurring_upi_registration: false,
            save_card_available: false,
          },
        }),
      ),
    ).toBe(false);
    expect(
      canUseStripePaymentElementClientConfirm(
        recurringUpiState({
          checkoutPayment: {
            ...recurringUpiPaymentElementClientConfirmConfig,
            elements_options: {
              ...recurringUpiPaymentElementClientConfirmConfig.elements_options,
              payment_method_types: ["card", "link", "upi"],
            },
          },
        }),
      ),
    ).toBe(false);
    expect(
      canUseStripePaymentElementClientConfirm(
        recurringUpiState({ products: [product({ recurrence: "monthly", quantity: 2 })] }),
      ),
    ).toBe(false);
    expect(
      canUseStripePaymentElementClientConfirm(
        recurringUpiState({ products: [product({ recurrence: "monthly", listedPriceCents: 74_000 })] }),
      ),
    ).toBe(false);
    expect(
      canUseStripePaymentElementClientConfirm(
        recurringUpiState({ products: [product({ recurrence: null, listedPriceCents: 73_000 })] }),
      ),
    ).toBe(false);
    expect(
      canUseStripePaymentElementClientConfirm(
        recurringUpiState({
          products: [product({ recurrence: "monthly", installmentPlan: { numberOfInstallments: 2 } })],
        }),
      ),
    ).toBe(false);
    expect(
      canUseStripePaymentElementClientConfirm(
        recurringUpiState({ products: [product({ recurrence: "monthly", requireShipping: true })] }),
      ),
    ).toBe(false);
    expect(
      canUseStripePaymentElementClientConfirm(
        recurringUpiState({ gift: { type: "normal", email: "recipient@example.com", note: "" } }),
      ),
    ).toBe(false);
  });

  it("falls back for future-charge and installment flows", () => {
    expect(
      canUseStripePaymentElementClientConfirm(clientConfirmState({ products: [product({ payInInstallments: true })] })),
    ).toBe(false);
    expect(
      canUseStripePaymentElementClientConfirm(clientConfirmState({ products: [product({ isPreorder: true })] })),
    ).toBe(false);
    expect(
      canUseStripePaymentElementClientConfirm(clientConfirmState({ products: [product({ hasFreeTrial: true })] })),
    ).toBe(false);
  });

  it("keeps the confirm path selected while the final total is pending", () => {
    expect(canUseStripePaymentElementClientConfirm(clientConfirmState({ surcharges: { type: "pending" } }))).toBe(true);
  });

  it("falls back when the loaded checkout total is below Stripe's USD minimum charge amount", () => {
    expect(
      canUseStripePaymentElementClientConfirm(
        clientConfirmState({
          surcharges: {
            type: "loaded",
            result: {
              vat_id_valid: false,
              has_vat_id_input: false,
              shipping_rate_cents: 0,
              tax_cents: 0,
              tax_included_cents: 0,
              subtotal: stripePaymentElementMinimumCharge - 1,
              buyer_currency_quote: null,
            },
          },
        }),
      ),
    ).toBe(false);
  });
});

describe("requiresReusablePaymentMethod", () => {
  it("keeps the existing reusable setup contract for non-Payment Element paths", () => {
    expect(requiresReusablePaymentMethod(state())).toBe(false);
    expect(requiresReusablePaymentMethod(state({ products: [product({ subscription_id: "sub_123" })] }))).toBe(true);
    expect(requiresReusablePaymentMethod(state({ products: [product({ recurrence: "monthly" })] }))).toBe(false);
    expect(requiresReusablePaymentMethod(state({ products: [product({ nativeType: "commission" })] }))).toBe(true);
  });
});

describe("requiresPayment before the price is there", () => {
  const free = { price: 0, requirePayment: false };

  it.each<[string, Partial<Product>[], boolean]>([
    ["nothing is priced or shipped", [free], false],
    ["a line is priced", [free, { permalink: "b", price: 500 }], true],
    ["a free line ships, since shipping can be charged", [{ ...free, requireShipping: true }], true],
    ["a free trial collects a card", [{ price: 0, hasFreeTrial: true }], true],
  ])("when %s", (_cart, lines, expected) => {
    for (const surcharges of [
      { type: "pending" } as const,
      { type: "loading", requestId: 1, abort: vi.fn() } as const,
      { type: "error" } as const,
    ])
      expect(requiresPayment(state({ products: lines.map(product), surcharges }))).toBe(expected);
  });
});

describe("requiresPaymentElementReusablePaymentMethod", () => {
  it("requires reusable setup for Payment Element future-charge card flows", () => {
    expect(requiresPaymentElementReusablePaymentMethod(state())).toBe(false);
    expect(
      requiresPaymentElementReusablePaymentMethod(state({ products: [product({ subscription_id: "sub_123" })] })),
    ).toBe(true);
    expect(requiresPaymentElementReusablePaymentMethod(state({ products: [product({ recurrence: "monthly" })] }))).toBe(
      true,
    );
    expect(
      requiresPaymentElementReusablePaymentMethod(state({ products: [product({ nativeType: "commission" })] })),
    ).toBe(true);
    expect(
      requiresPaymentElementReusablePaymentMethod(
        state({ products: [product(), product({ permalink: "membership", recurrence: "monthly" })] }),
      ),
    ).toBe(true);
    expect(
      requiresPaymentElementReusablePaymentMethod(
        state({ products: [product(), product({ permalink: "subscription", subscription_id: "sub_123" })] }),
      ),
    ).toBe(true);
    expect(
      requiresPaymentElementReusablePaymentMethod(
        state({ products: [product(), product({ permalink: "commission", nativeType: "commission" })] }),
      ),
    ).toBe(true);
    expect(
      requiresPaymentElementReusablePaymentMethod(state({ products: [product({ payInInstallments: true })] })),
    ).toBe(true);
  });
});

describe("requiresReusablePaymentMethodForCardCollection", () => {
  it("routes recurring products through reusable setup only for Payment Element or the mandate flag", () => {
    const recurringState = state({ products: [product({ recurrence: "monthly" })] });

    expect(requiresReusablePaymentMethodForCardCollection(recurringState, true)).toBe(true);
    expect(requiresReusablePaymentMethodForCardCollection(recurringState, false)).toBe(false);
    expect(
      requiresReusablePaymentMethodForCardCollection(
        state({
          checkoutPayment: { ...cardElementConfig, india_card_mandate_reliability: true },
          products: [product({ recurrence: "monthly" })],
        }),
        false,
      ),
    ).toBe(true);
  });

  it("does not create a reusable card before setup-mode Payment Element collection", () => {
    const setupState = state({
      checkoutPayment: futureChargePaymentElementConfig,
      products: [product({ hasFreeTrial: true, recurrence: "monthly" })],
    });

    expect(requiresReusablePaymentMethodForCardCollection(setupState, true)).toBe(false);
  });
});

describe("getStripePaymentElementAmount", () => {
  it("returns the loaded checkout total for eligible Payment Element checkouts", () => {
    expect(
      getStripePaymentElementAmount(
        state({
          surcharges: {
            type: "loaded",
            result: {
              vat_id_valid: false,
              has_vat_id_input: false,
              shipping_rate_cents: 200,
              tax_cents: 100,
              tax_included_cents: 0,
              subtotal: 1_000,
              buyer_currency_quote: null,
            },
          },
        }),
      ),
    ).toBe(1_300);
  });

  it("returns the loaded checkout total for the client-confirm integration", () => {
    expect(
      getStripePaymentElementAmount(
        state({
          checkoutPayment: paymentElementClientConfirmConfig,
          surcharges: {
            type: "loaded",
            result: {
              vat_id_valid: false,
              has_vat_id_input: false,
              shipping_rate_cents: 200,
              tax_cents: 100,
              tax_included_cents: 0,
              subtotal: 1_000,
              buyer_currency_quote: null,
            },
          },
        }),
      ),
    ).toBe(1_300);
  });

  it("returns null until surcharges load", () => {
    expect(getStripePaymentElementAmount(state({ surcharges: { type: "pending" } }))).toBeNull();
  });

  it("returns the server-owned charge-now amount for a taxed installment cart", () => {
    // This mirrors the request spec: $10 in three installments with 5.5% tax charges
    // $3.34 + $0.18 today, while the full agreement is $10.55.
    expect(
      getStripePaymentElementAmount(
        state({
          products: [product({ price: 1_000, payInInstallments: true, installmentPlan: { numberOfInstallments: 3 } })],
          surcharges: loadedSurcharges({ subtotal: 1_000, tax_cents: 55, charge_canonical_total_cents: 352 }),
        }),
      ),
    ).toBe(352);
  });

  it("returns null for setup-mode checkout", () => {
    expect(
      getStripePaymentElementAmount(
        state({ checkoutPayment: futureChargePaymentElementConfig, products: [product({ isPreorder: true })] }),
      ),
    ).toBeNull();
  });

  it("returns null when the loaded checkout total is zero", () => {
    expect(
      getStripePaymentElementAmount(
        state({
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
        }),
      ),
    ).toBeNull();
  });

  it("returns null when the loaded checkout total is below Stripe's USD minimum charge amount", () => {
    expect(
      getStripePaymentElementAmount(
        state({
          surcharges: {
            type: "loaded",
            result: {
              vat_id_valid: false,
              has_vat_id_input: false,
              shipping_rate_cents: 0,
              tax_cents: 0,
              tax_included_cents: 0,
              subtotal: stripePaymentElementMinimumCharge - 1,
              buyer_currency_quote: null,
            },
          },
        }),
      ),
    ).toBeNull();
  });

  it("returns a positive loaded total below Gumroad's USD minimum when the server selected Payment Element", () => {
    expect(
      getStripePaymentElementAmount(
        state({
          surcharges: {
            type: "loaded",
            result: {
              vat_id_valid: false,
              has_vat_id_input: false,
              shipping_rate_cents: 0,
              tax_cents: 0,
              tax_included_cents: 0,
              subtotal: 98,
              buyer_currency_quote: null,
            },
          },
        }),
      ),
    ).toBe(98);
  });
});

describe("direct-listed card element", () => {
  it("mounts with the listed currency and amount", () => {
    const s = state({ checkoutPayment: directListedCardConfig });

    expect(getConfiguredDirectListedCurrency(s)).toBe("cad");
    expect(getSelectableDirectListedCurrency(s)).toBe("cad");
    expect(getStripePaymentElementAmount(s)).toBe(1_500);
    expect(getStripePaymentElementMountCurrency(s)).toBe("cad");
  });

  it("mounts with the canonical amount when the buyer selects USD", () => {
    const s = state({ checkoutPayment: directListedCardConfig, buyerCurrency: "usd" });

    expect(getSelectableDirectListedCurrency(s)).toBe("cad");
    expect(getStripePaymentElementAmount(s)).toBe(1_000);
    expect(getStripePaymentElementMountCurrency(s)).toBe("usd");
  });

  it("keeps the listed selection when save-card intent does not change the client-confirm charge", () => {
    const s = state({ checkoutPayment: directListedCardConfig, buyerCurrency: "cad", willSaveCard: true });

    expect(getSelectableDirectListedCurrency(s)).toBe("cad");
    expect(getStripePaymentElementAmount(s)).toBe(1_500);
    expect(getStripePaymentElementMountCurrency(s)).toBe("cad");
  });

  it("holds both mount inputs while a direct-listed currency change is loading", () => {
    const s = state({
      checkoutPayment: directListedCardConfig,
      buyerCurrency: "usd",
      surcharges: { type: "pending" },
    });

    expect(getStripePaymentElementAmount(s)).toBeNull();
    expect(getStripePaymentElementMountCurrency(s)).toBeNull();
  });

  it("stays canonical USD after the refreshed config drops the direct-listed card marker", () => {
    const s = state({
      checkoutPayment: {
        ...directListedCardConfig,
        elements_options: {
          ...directListedCardConfig.elements_options,
          currency: "eur",
          listed_currency_display: { currency: "eur", subunit_to_unit: 100 },
          direct_listed_card: false,
        },
      },
      buyerCurrency: "usd",
    });

    expect(getConfiguredDirectListedCurrency(s)).toBeNull();
    expect(getStripePaymentElementAmount(s)).toBe(1_000);
    expect(getStripePaymentElementMountCurrency(s)).toBe("usd");
  });

  it("keeps the direct-listed lane and amount when a percentage tip is added", () => {
    const s = state({
      checkoutPayment: directListedCardConfig,
      products: [product({ hasTippingEnabled: true, listedPriceCents: 1_500 })],
      tip: { type: "percentage", percentage: 15 },
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 0,
          tax_included_cents: 0,
          subtotal: 1_150,
          buyer_currency_quote: null,
        },
      },
    });

    expect(getSelectableDirectListedCurrency(s)).toBe("cad");
    expect(getStripePaymentElementAmount(s)).toBe(1_725);
    expect(getStripePaymentElementMountCurrency(s)).toBe("cad");
  });

  it("uses the final listed total for discounted percentage-tip direct-listed carts", () => {
    const s = state({
      checkoutPayment: directListedCardConfig,
      products: [
        product({
          hasTippingEnabled: true,
          listedPriceCents: 1_500,
          listedChargePriceCents: 1_200,
        }),
      ],
      tip: { type: "percentage", percentage: 15 },
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 100,
          tax_included_cents: 60,
          subtotal: 900,
          direct_listed_line_allocations: [
            {
              permalink: "product-a",
              price_cents: 1_200,
              tip_cents: 180,
              tax_cents: 150,
              shipping_cents: 0,
              total_cents: 1_530,
            },
          ],
          buyer_currency_quote: null,
        },
      },
    });

    expect(getStripePaymentElementAmount(s)).toBe(1_530);
    expect(getStripePaymentElementMountCurrency(s)).toBe("cad");
  });

  it("keeps the direct-listed lane and exact listed amount when a fixed tip is added", () => {
    const s = state({
      checkoutPayment: directListedCardConfig,
      products: [product({ hasTippingEnabled: true, listedPriceCents: 1_500 })],
      tip: { type: "fixed", amount: 291, listedAmount: 437 },
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 0,
          tax_included_cents: 0,
          subtotal: 1_291,
          buyer_currency_quote: null,
        },
      },
    });

    expect(getSelectableDirectListedCurrency(s)).toBe("cad");
    expect(getStripePaymentElementAmount(s)).toBe(1_937);
    expect(getStripePaymentElementMountCurrency(s)).toBe("cad");
  });

  it("uses the final listed total for discounted fixed-tip direct-listed carts", () => {
    const s = state({
      checkoutPayment: directListedCardConfig,
      products: [
        product({
          hasTippingEnabled: true,
          listedPriceCents: 1_500,
          listedChargePriceCents: 1_200,
        }),
      ],
      tip: { type: "fixed", amount: 291, listedAmount: 437 },
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 100,
          tax_included_cents: 60,
          subtotal: 1_191,
          direct_listed_line_allocations: [
            {
              permalink: "product-a",
              price_cents: 1_200,
              tip_cents: 437,
              tax_cents: 150,
              shipping_cents: 0,
              total_cents: 1_787,
            },
          ],
          buyer_currency_quote: null,
        },
      },
    });

    expect(getStripePaymentElementAmount(s)).toBe(1_787);
    expect(getStripePaymentElementMountCurrency(s)).toBe("cad");
  });

  it("uses the server direct-listed allocations so per-line tax rounding matches charge time", () => {
    const s = state({
      checkoutPayment: directListedCardConfig,
      products: [
        product({ permalink: "product-a", listedChargePriceCents: 1_000 }),
        product({ permalink: "product-b", listedChargePriceCents: 1_000 }),
      ],
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 2,
          tax_included_cents: 0,
          subtotal: 1_334,
          direct_listed_line_allocations: [
            {
              permalink: "product-a",
              price_cents: 1_000,
              tip_cents: 0,
              tax_cents: 2,
              shipping_cents: 0,
              total_cents: 1_002,
            },
            {
              permalink: "product-b",
              price_cents: 1_000,
              tip_cents: 0,
              tax_cents: 2,
              shipping_cents: 0,
              total_cents: 1_002,
            },
          ],
          buyer_currency_quote: null,
        },
      },
    });

    expect(getStripePaymentElementAmount(s)).toBe(2_004);
  });

  it("uses server allocations for JPY single-unit tax conversion", () => {
    const s = state({
      checkoutPayment: {
        ...directListedCardConfig,
        elements_options: {
          ...directListedCardConfig.elements_options,
          currency: "jpy",
          listed_currency_display: { currency: "jpy", subunit_to_unit: 1 },
          direct_listed_currency_rate: 150,
        },
      },
      products: [product({ listedChargePriceCents: 1_500 })],
      buyerCurrency: "jpy",
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 100,
          tax_included_cents: 0,
          subtotal: 1_000,
          direct_listed_line_allocations: [
            {
              permalink: "product-a",
              price_cents: 1_500,
              tip_cents: 0,
              tax_cents: 150,
              shipping_cents: 0,
              total_cents: 1_650,
            },
          ],
          buyer_currency_quote: null,
        },
      },
    });

    expect(getStripePaymentElementAmount(s)).toBe(1_650);
  });

  it("does not mount a listed amount when excluded tax has no matching per-line allocations", () => {
    const s = state({
      checkoutPayment: directListedCardConfig,
      products: [product({ listedChargePriceCents: 1_200 })],
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 100,
          tax_included_cents: 0,
          subtotal: 900,
          buyer_currency_quote: null,
        },
      },
    });

    expect(getStripePaymentElementAmount(s)).toBeNull();
  });

  it("does not mount a listed amount when removed tax has no matching per-line allocations", () => {
    const s = state({
      checkoutPayment: directListedCardConfig,
      products: [product({ listedChargePriceCents: 1_200 })],
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: true,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 0,
          tax_included_cents: 0,
          tax_removed_cents: 150,
          subtotal: 750,
          buyer_currency_quote: null,
        },
      },
    });

    expect(getStripePaymentElementAmount(s)).toBeNull();
  });

  it("mounts a method-forced element on the per-line allocations, not the converted aggregate", () => {
    // Two 1c USD tax lines at rate 1.5: the charge rounds each line (2 + 2 = 4 listed cents),
    // while converting the 2c aggregate once would mount 3 and disagree with the intent.
    const s = state({
      checkoutPayment: {
        ...methodForcedEurConfig,
        elements_options: { ...methodForcedEurConfig.elements_options, direct_listed_currency_rate: 1.5 },
      },
      products: [
        product({ permalink: "product-a", listedChargePriceCents: 1_000 }),
        product({ permalink: "product-b", listedChargePriceCents: 500 }),
      ],
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 2,
          tax_included_cents: 0,
          subtotal: 1_000,
          direct_listed_line_allocations: [
            {
              permalink: "product-a",
              price_cents: 1_000,
              tip_cents: 0,
              tax_cents: 2,
              shipping_cents: 0,
              total_cents: 1_002,
            },
            {
              permalink: "product-b",
              price_cents: 500,
              tip_cents: 0,
              tax_cents: 2,
              shipping_cents: 0,
              total_cents: 502,
            },
          ],
          buyer_currency_quote: null,
        },
      },
    });

    expect(getConfiguredDirectListedCurrency(s)).toBeNull();
    expect(getStripePaymentElementAmount(s)).toBe(1_504);
    expect(getStripePaymentElementMountCurrency(s)).toBe("eur");
    expect(getLoadedDirectListedAmountToken(s)).toBeNull();
  });

  it("submits the loaded amount token for a method-forced listed mount", () => {
    const s = state({
      checkoutPayment: {
        ...methodForcedEurConfig,
        elements_options: { ...methodForcedEurConfig.elements_options, direct_listed_currency_rate: 1.5 },
      },
      products: [product({ listedChargePriceCents: 1_000 })],
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 2,
          tax_included_cents: 0,
          subtotal: 1_000,
          direct_listed_amount_token: "signed-method-forced-amount",
          direct_listed_line_allocations: [
            {
              permalink: "product",
              price_cents: 1_000,
              tip_cents: 0,
              tax_cents: 2,
              shipping_cents: 0,
              total_cents: 1_002,
            },
          ],
          buyer_currency_quote: null,
        },
      },
    });

    expect(getConfiguredDirectListedCurrency(s)).toBeNull();
    expect(getLoadedDirectListedAmountToken(s)).toBe("signed-method-forced-amount");
  });

  it("does not mount a method-forced element with tax before the per-line allocations arrive", () => {
    const s = state({
      checkoutPayment: {
        ...methodForcedEurConfig,
        elements_options: { ...methodForcedEurConfig.elements_options, direct_listed_currency_rate: 0.9 },
      },
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 0,
          tax_cents: 100,
          tax_included_cents: 0,
          subtotal: 1_100,
          buyer_currency_quote: null,
        },
      },
    });

    expect(getStripePaymentElementAmount(s)).toBeNull();
  });

  it("remounts in canonical USD for a shipping cart", () => {
    const s = state({
      checkoutPayment: directListedCardConfig,
      products: [product({ requireShipping: true })],
      surcharges: {
        type: "loaded",
        result: {
          vat_id_valid: false,
          has_vat_id_input: false,
          shipping_rate_cents: 200,
          tax_cents: 0,
          tax_included_cents: 0,
          subtotal: 1_000,
          buyer_currency_quote: null,
        },
      },
    });

    expect(getStripePaymentElementAmount(s)).toBe(1_200);
    expect(getStripePaymentElementMountCurrency(s)).toBe("usd");
  });

  describe("when the server charges shipping in the listed currency", () => {
    const shippingConfig: CheckoutPaymentConfig = {
      ...directListedCardConfig,
      elements_options: { ...directListedCardConfig.elements_options, direct_listed_shipping: true },
    };
    const shippedCart = (
      allocations?: {
        permalink: string;
        price_cents: number;
        tip_cents: number;
        tax_cents: number;
        shipping_cents: number;
        total_cents: number;
      }[],
    ) =>
      state({
        checkoutPayment: shippingConfig,
        products: [product({ requireShipping: true, listedChargePriceCents: 1_500 })],
        buyerCurrency: "cad",
        surcharges: {
          type: "loaded",
          result: {
            vat_id_valid: false,
            has_vat_id_input: false,
            shipping_rate_cents: 200,
            tax_cents: 0,
            tax_included_cents: 0,
            subtotal: 1_000,
            ...(allocations ? { direct_listed_line_allocations: allocations } : {}),
            buyer_currency_quote: null,
          },
        },
      });

    it("mounts the listed currency with shipping in the amount", () => {
      const s = shippedCart([
        {
          permalink: "product-a",
          price_cents: 1_500,
          tip_cents: 0,
          tax_cents: 0,
          shipping_cents: 300,
          total_cents: 1_800,
        },
      ]);

      expect(getStripePaymentElementMountCurrency(s)).toBe("cad");
      expect(getStripePaymentElementAmount(s)).toBe(1_800);
    });

    it("does not mount a listed amount that leaves shipping out", () => {
      expect(getStripePaymentElementAmount(shippedCart())).toBeNull();
    });
  });
});

describe("server-confirm same-currency membership element", () => {
  const membershipConfig: CheckoutPaymentConfig = {
    integration: "payment_element",
    fallback_reason: null,
    disable_wallets: true,
    request_apple_pay_merchant_tokens: false,
    payment_element_wallets: false,
    flat_payment_methods: true,
    elements_options: {
      stripe_elements_mode: STRIPE_ELEMENTS_MODE_FOR_PAYMENT_INTENT,
      currency: "gbp",
      buyer_currency_presentment: false,
      payment_method_types: ["card"],
      payment_method_creation: "manual",
      stripe_link_enabled: false,
      direct_listed_membership: true,
      presentment_amount_cents: 3_500,
      listed_currency_display: { currency: "gbp", subunit_to_unit: 100 },
      direct_listed_currency_rate: 0.8,
      payment_method_list_token: "signed-token",
    },
  };
  const membership = (overrides: Partial<State> = {}) =>
    state({
      checkoutPayment: membershipConfig,
      products: [product({ recurrence: "monthly", listedCurrency: "gbp" })],
      ...overrides,
    });

  it("mounts in the listed currency with the listed amount and reports the signed token", () => {
    const s = membership();

    expect(getConfiguredDirectListedCurrency(s)).toBe("gbp");
    expect(getServerConfirmDirectListedCurrency(s)).toBe("gbp");
    expect(getStripePaymentElementMountCurrency(s)).toBe("gbp");
    expect(getStripePaymentElementAmount(s)).toBe(3_500);
    expect(getDirectListedAllocationCurrency(s)).toBe("gbp");
  });

  it("falls back to the USD element when the buyer picks USD, so the display matches the charge", () => {
    const s = membership({ buyerCurrency: "usd" });

    expect(getServerConfirmDirectListedCurrency(s)).toBeNull();
    expect(getStripePaymentElementMountCurrency(s)).toBe("usd");
    expect(getStripePaymentElementAmount(s)).toBe(1_000);
  });

  it("falls back to USD with a saved card", () => {
    const s = membership({ usingSavedCard: true });

    expect(getServerConfirmDirectListedCurrency(s)).toBeNull();
    expect(getStripePaymentElementMountCurrency(s)).toBe("usd");
  });

  it("is off for a USD membership", () => {
    const s = state({ products: [product({ recurrence: "monthly" })] });

    expect(getServerConfirmDirectListedCurrency(s)).toBeNull();
    expect(getStripePaymentElementMountCurrency(s)).toBe("usd");
  });
});

describe("client-confirm buyer-currency quote", () => {
  const quotedSurcharges = {
    type: "loaded" as const,
    result: {
      vat_id_valid: false,
      has_vat_id_input: false,
      shipping_rate_cents: 0,
      tax_cents: 0,
      tax_included_cents: 0,
      subtotal: 2_013,
      buyer_currency_quote: {
        token: "quote-token",
        currency: "cad" as const,
        canonical_total_cents: 2_013,
        presentment_total_cents: 2_813,
        charge_presentment_total_cents: 2_813,
        rate: 1.3974,
        subunit_to_unit: 100,
        expires_at: "2026-08-26T16:00:00Z",
        line_allocations: [
          {
            permalink: "product-a",
            price_cents: 2_446,
            tip_cents: 367,
            tax_cents: 0,
            shipping_cents: 0,
            total_cents: 2_813,
          },
        ],
      },
    },
  };

  it("remounts a stale method-forced element onto the tipped third-currency quote", () => {
    const s = state({
      checkoutPayment: methodForcedEurConfig,
      buyerCurrency: "cad",
      products: [product({ hasTippingEnabled: true })],
      tip: { type: "percentage", percentage: 15 },
      surcharges: quotedSurcharges,
    });

    expect(getConfiguredDirectListedCurrency(s)).toBeNull();
    expect(getStripePaymentElementPresentment(s)).toEqual({ currency: "cad", amountCents: 2_813 });
    expect(getStripePaymentElementAmount(s)).toBe(2_813);
    expect(getStripePaymentElementMountCurrency(s)).toBe("cad");
  });

  it("keeps the quote mount while the save-card box is checked, because the box does not change the charge", () => {
    // This lane's purchase payload never carries save_card and prepare builds the buyer-currency
    // decision with setup_future_charges: false, so the box saves nothing and the charge stays
    // the quoted one. Mounting canonical USD here would drop every forced-currency method from
    // the element, UPI included, for logged-in buyers whose box starts checked.
    const s = state({
      checkoutPayment: buyerCurrencyClientConfirmConfig,
      buyerCurrency: "cad",
      willSaveCard: true,
      products: [product({ hasTippingEnabled: true })],
      tip: { type: "percentage", percentage: 15 },
      surcharges: quotedSurcharges,
    });

    expect(saveCardSuppressesBuyerCurrencyQuote(s)).toBe(false);
    expect(getStripePaymentElementPresentment(s)).toEqual({ currency: "cad", amountCents: 2_813 });
    expect(getStripePaymentElementAmount(s)).toBe(2_813);
    expect(getStripePaymentElementMountCurrency(s)).toBe("cad");
  });

  it("still lets the save-card box suppress the quote on the server-confirm lane", () => {
    for (const checkoutPayment of [paymentElementConfig, cardElementConfig]) {
      const s = state({ checkoutPayment, willSaveCard: true, surcharges: quotedSurcharges });
      expect(saveCardSuppressesBuyerCurrencyQuote(s)).toBe(true);
    }
  });

  it("suppresses wallets as soon as a client-confirm checkout selects or loads a buyer currency", () => {
    expect(
      shouldSuppressClientConfirmWallets(
        state({
          checkoutPayment: paymentElementClientConfirmConfig,
          buyerCurrency: "cad",
          surcharges: { type: "pending" },
        }),
      ),
    ).toBe(true);

    expect(
      shouldSuppressClientConfirmWallets(
        state({
          checkoutPayment: paymentElementClientConfirmConfig,
          paymentMethod: "stripePaymentRequest",
          paymentElementType: "apple_pay",
          surcharges: quotedSurcharges,
        }),
      ),
    ).toBe(true);
  });

  it("does not suppress wallets on server-confirm presentment or canonical client-confirm checkout", () => {
    expect(
      shouldSuppressClientConfirmWallets(
        state({ checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig, surcharges: quotedSurcharges }),
      ),
    ).toBe(false);
    expect(shouldSuppressClientConfirmWallets(state({ checkoutPayment: paymentElementClientConfirmConfig }))).toBe(
      false,
    );
  });

  it("keeps legacy client-confirm configs on canonical USD when a quote loads", () => {
    const legacyElementsOptions = { ...paymentElementClientConfirmConfig.elements_options };
    delete legacyElementsOptions.buyer_currency_presentment;
    const s = state({
      checkoutPayment: { ...paymentElementClientConfirmConfig, elements_options: legacyElementsOptions },
      surcharges: quotedSurcharges,
    });

    expect(canDisplayBuyerCurrencyQuote(s)).toBe(false);
    expect(getStripePaymentElementPresentment(s)).toBeNull();
    expect(getStripePaymentElementAmount(s)).toBe(2_013);
    expect(getStripePaymentElementMountCurrency(s)).toBe("usd");
  });

  it("holds the method-forced mount while the replacement quote is loading", () => {
    const s = state({
      checkoutPayment: methodForcedEurConfig,
      products: [product({ hasTippingEnabled: true })],
      tip: { type: "percentage", percentage: 15 },
      surcharges: { type: "pending" },
    });

    expect(getStripePaymentElementAmount(s)).toBeNull();
    expect(getStripePaymentElementMountCurrency(s)).toBeNull();
  });
});

describe("buyer-currency presentment lane", () => {
  const buyerCurrencyQuote = {
    token: "quote-token",
    currency: "cad" as const,
    canonical_total_cents: 1_300,
    presentment_total_cents: 1_625,
    charge_presentment_total_cents: 625,
    rate: 1.25,
    subunit_to_unit: 100,
    expires_at: "2026-07-10T00:00:00Z",
    line_allocations: [
      {
        permalink: "product-a",
        price_cents: 1_625,
        tip_cents: 0,
        tax_cents: 0,
        shipping_cents: 0,
        total_cents: 1_625,
      },
    ],
  };
  const loadedSurchargesWithQuote = {
    type: "loaded" as const,
    result: {
      vat_id_valid: false,
      has_vat_id_input: false,
      shipping_rate_cents: 200,
      tax_cents: 100,
      tax_included_cents: 0,
      subtotal: 1_000,
      buyer_currency_quote: buyerCurrencyQuote,
    },
  };

  it("mounts the element with the quote's currency and locked current-charge amount", () => {
    const s = state({
      checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
      surcharges: loadedSurchargesWithQuote,
    });
    expect(getStripePaymentElementPresentment(s)).toEqual({ currency: "cad", amountCents: 625 });
    expect(getStripePaymentElementAmount(s)).toBe(625);
  });

  it("holds the presentment mount while a wallet is selected inside the element", () => {
    // A USD flip here remounts the element (currency is in the provider key) and wipes the
    // wallet selection before the sheet can open.
    for (const wallet of ["apple_pay", "google_pay"]) {
      const s = state({
        checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
        surcharges: loadedSurchargesWithQuote,
        paymentElementType: wallet,
      });
      expect(getStripePaymentElementPresentment(s)).toEqual({ currency: "cad", amountCents: 625 });
      expect(getStripePaymentElementMountCurrency(s)).toBe("cad");
    }
  });

  it("mounts canonical USD when the surcharge response has no quote", () => {
    const s = state({
      checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
      products: [product({ payInInstallments: true, installmentPlan: { numberOfInstallments: 3 } })],
      surcharges: {
        type: "loaded",
        result: {
          ...loadedSurchargesWithQuote.result,
          charge_canonical_total_cents: 352,
          buyer_currency_quote: null,
        },
      },
    });
    expect(getStripePaymentElementPresentment(s)).toBeNull();
    expect(getStripePaymentElementAmount(s)).toBe(352);
  });

  it("mounts canonical USD when the quote allocation does not match the cart", () => {
    const s = state({
      checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
      surcharges: {
        type: "loaded",
        result: {
          ...loadedSurchargesWithQuote.result,
          buyer_currency_quote: {
            ...buyerCurrencyQuote,
            line_allocations: buyerCurrencyQuote.line_allocations.map((allocation) => ({
              ...allocation,
              permalink: "other",
            })),
          },
        },
      },
    });

    expect(getStripePaymentElementPresentment(s)).toBeNull();
    expect(getStripePaymentElementAmount(s)).toBe(1_300);
    expect(getStripePaymentElementMountCurrency(s)).toBe("usd");
  });

  it("mounts canonical USD when the buyer opts to save the card (canonical charge path)", () => {
    const s = state({
      checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
      products: [product({ payInInstallments: true, installmentPlan: { numberOfInstallments: 3 } })],
      surcharges: {
        ...loadedSurchargesWithQuote,
        result: { ...loadedSurchargesWithQuote.result, charge_canonical_total_cents: 352 },
      },
      willSaveCard: true,
    });
    expect(getStripePaymentElementPresentment(s)).toBeNull();
    expect(getStripePaymentElementAmount(s)).toBe(352);
  });

  it("mounts canonical USD while a non-card payment method is selected", () => {
    // PayPal charges canonical USD (its merchant account can never pass presentment
    // eligibility), so the quote must be suppressed with the display: the buyer sees and
    // confirms the USD totals PayPal will charge, and no quote token is sent that the
    // charge path would fail closed on.
    const s = state({
      checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
      surcharges: loadedSurchargesWithQuote,
      paymentMethod: "paypal",
    });
    expect(getStripePaymentElementPresentment(s)).toBeNull();
    expect(getStripePaymentElementAmount(s)).toBe(1_300);
    expect(getStripePaymentElementMountCurrency(s)).toBe("usd");
  });

  it("ignores the quote on a server-confirm element that did not choose the presentment lane", () => {
    const s = state({ surcharges: loadedSurchargesWithQuote });
    expect(getStripePaymentElementPresentment(s)).toBeNull();
    expect(getStripePaymentElementAmount(s)).toBe(1_300);
  });

  it("remounts a client-confirm element in the quoted currency when the server marks it or a later edit acquires a quote", () => {
    const s = state({
      checkoutPayment: buyerCurrencyClientConfirmConfig,
      surcharges: loadedSurchargesWithQuote,
    });
    expect(getStripePaymentElementPresentment(s)).toEqual({ currency: "cad", amountCents: 625 });
    expect(getStripePaymentElementMountCurrency(s)).toBe("cad");

    const unmarked = state({
      checkoutPayment: paymentElementClientConfirmConfig,
      surcharges: loadedSurchargesWithQuote,
    });
    expect(getStripePaymentElementPresentment(unmarked)).toEqual({ currency: "cad", amountCents: 625 });
    expect(getStripePaymentElementMountCurrency(unmarked)).toBe("cad");
  });

  it("still displays a CardElement surcharge quote; willSaveCard is what suppresses save-card USD", () => {
    const s = state({
      checkoutPayment: cardElementConfig,
      surcharges: loadedSurchargesWithQuote,
    });
    expect(canDisplayBuyerCurrencyQuote(s)).toBe(true);
  });

  it("returns null until surcharges load", () => {
    expect(
      getStripePaymentElementPresentment(
        state({ checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig, surcharges: { type: "pending" } }),
      ),
    ).toBeNull();
  });

  describe("getStripePaymentElementMountCurrency", () => {
    it("mounts in the quote's currency when the surcharge response carries one", () => {
      const s = state({
        checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
        surcharges: loadedSurchargesWithQuote,
      });
      expect(getStripePaymentElementMountCurrency(s)).toBe("cad");
    });

    it("reports the currency as unknowable while a surcharge refresh is in flight, so the element keeps its mount", () => {
      // Tip/address/VAT/cart edits move surcharges through pending and loading before the
      // refreshed quote lands. Reporting canonical USD in that window would remount the
      // element twice (CAD → USD → CAD), wiping the buyer's entered card details.
      for (const surcharges of [
        { type: "pending" as const },
        { type: "loading" as const, requestId: 1, abort: () => {} },
      ]) {
        const s = state({ checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig, surcharges });
        expect(getStripePaymentElementMountCurrency(s)).toBeNull();
      }
    });

    it("keeps a client-confirm quote-presentment mount while a surcharge refresh is in flight", () => {
      const s = state({ checkoutPayment: buyerCurrencyClientConfirmConfig, surcharges: { type: "pending" } });

      expect(getStripePaymentElementMountCurrency(s)).toBeNull();
    });

    it("mounts canonical USD when a loaded surcharge response has no quote", () => {
      const s = state({
        checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
        surcharges: {
          type: "loaded",
          result: { ...loadedSurchargesWithQuote.result, buyer_currency_quote: null },
        },
      });
      expect(getStripePaymentElementMountCurrency(s)).toBe("usd");
    });

    it("mounts canonical USD when the buyer opts to save the card", () => {
      const s = state({
        checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
        surcharges: loadedSurchargesWithQuote,
        willSaveCard: true,
      });
      expect(getStripePaymentElementMountCurrency(s)).toBe("usd");
    });

    it("always reports canonical USD on the non-presentment Payment Element lane, even mid-refresh", () => {
      // The plain lane's currency never depends on the quote, so it must never go null —
      // otherwise this change would alter mount behavior outside the presentment lane.
      expect(getStripePaymentElementMountCurrency(state())).toBe("usd");
      expect(getStripePaymentElementMountCurrency(state({ surcharges: { type: "pending" } }))).toBe("usd");
    });

    it("returns null for non-Payment-Element integrations", () => {
      expect(getStripePaymentElementMountCurrency(state({ checkoutPayment: cardElementConfig }))).toBeNull();
    });
  });
});

describe("isCardReadyToPay", () => {
  it("is ready on the saved card even though the Payment Element never mounts", () => {
    expect(isCardReadyToPay({ useSavedCard: true, useStripePaymentElement: true, paymentElementReady: false })).toBe(
      true,
    );
  });

  it("waits for the Payment Element to mount when entering a new card", () => {
    expect(isCardReadyToPay({ useSavedCard: false, useStripePaymentElement: true, paymentElementReady: false })).toBe(
      false,
    );
    expect(isCardReadyToPay({ useSavedCard: false, useStripePaymentElement: true, paymentElementReady: true })).toBe(
      true,
    );
  });

  it("is ready when the Payment Element is not in use (Card Element fallback)", () => {
    expect(isCardReadyToPay({ useSavedCard: false, useStripePaymentElement: false, paymentElementReady: false })).toBe(
      true,
    );
  });
});

describe("reduceCheckoutState", () => {
  // The payment configuration decides which element is mounted and in which currency, and it is
  // computed by the server from the cart. A cart edit can change the answer — a two-seller cart
  // cannot be quoted in the buyer's currency, and removing one seller's item makes the very same
  // cart quotable — so the configuration on screen is stale from the moment the cart changes until
  // the server answers.
  describe("keeping the payment configuration in step with the cart", () => {
    it("marks the configuration stale on a cart edit and blocks Pay until it is refreshed", () => {
      const initial = state();
      expect(isSubmitDisabled(initial)).toBe(false);

      const stale = reduceCheckoutState(initial, { type: "invalidate-checkout-payment" });

      expect(stale.checkoutPaymentStale).toBe(true);
      // The buyer must not be able to pay through an element built for the previous cart.
      expect(isSubmitDisabled(stale)).toBe(true);
      // The configuration itself is untouched: the element stays mounted (and any card details
      // the buyer entered survive) while the refreshed one is on its way.
      expect(stale.checkoutPayment).toBe(initial.checkoutPayment);
    });

    it("adopts the refreshed configuration and re-enables Pay", () => {
      const stale = reduceCheckoutState(state(), { type: "invalidate-checkout-payment" });

      const refreshed = reduceCheckoutState(stale, {
        type: "update-checkout-payment",
        checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
      });

      expect(refreshed.checkoutPayment).toEqual(buyerCurrencyPresentmentPaymentElementConfig);
      expect(refreshed.checkoutPaymentStale).toBe(false);
      expect(isSubmitDisabled(refreshed)).toBe(false);
    });

    it("clears the stale flag even when the refreshed configuration is unchanged", () => {
      // Most cart edits do not move the cart to another lane. The response still has to clear the
      // flag, or Pay would stay disabled for the rest of the checkout.
      const stale = reduceCheckoutState(state(), { type: "invalidate-checkout-payment" });

      const refreshed = reduceCheckoutState(stale, {
        type: "update-checkout-payment",
        checkoutPayment: paymentElementConfig,
      });

      expect(refreshed.checkoutPaymentStale).toBe(false);
      expect(isSubmitDisabled(refreshed)).toBe(false);
    });

    it("refuses to validate while the configuration is stale, cancelling back to input", () => {
      // Accepting the final cross-sell dispatches "validate" in the same tick as the cart change,
      // so a passive invalidation would land too late. acceptOffer invalidates synchronously and
      // this refusal is what makes that meaningful: without it the offer pipeline would submit
      // through an element configured for the pre-offer cart.
      const stale = reduceCheckoutState(state({ status: { type: "offering" } }), {
        type: "invalidate-checkout-payment",
      });

      const next = reduceCheckoutState(stale, { type: "validate" });

      // Back to input rather than stranded in a processing status with the button disabled.
      expect(next.status).toEqual({ type: "input", errors: new Set() });
    });

    it("refuses to start a card payment while the configuration is stale", () => {
      const stale = reduceCheckoutState(state({ status: { type: "validating" } }), {
        type: "invalidate-checkout-payment",
      });

      const next = reduceCheckoutState(stale, { type: "start-payment" });

      expect(next.status).toEqual({ type: "input", errors: new Set() });
    });

    it("ignores a refreshed configuration that arrives mid-payment", () => {
      // Past "input" the mounted element has been handed to Stripe. Swapping the configuration
      // could remount it under an in-progress tokenization, or move the charged amount out from
      // under a wallet sheet the buyer already approved.
      const starting = state({ status: { type: "starting" } });

      const next = reduceCheckoutState(starting, {
        type: "update-checkout-payment",
        checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
      });

      expect(next.checkoutPayment).toBe(starting.checkoutPayment);
      expect(next.status).toEqual({ type: "starting" });
    });

    it("keeps the hold when a refresh response is lost, since the edit may have persisted", () => {
      // The reducer has no "release the hold" action on purpose. A failed or lost save does not
      // tell us whether the cart was persisted, so the only thing that can lift the hold is a
      // configuration computed from the persisted cart — see checkoutPaymentRefresh, which
      // re-requests one instead of guessing.
      const stale = reduceCheckoutState(state(), { type: "invalidate-checkout-payment" });

      expect(stale.checkoutPaymentStale).toBe(true);
      expect(isSubmitDisabled(stale)).toBe(true);
    });

    // Refusing the submit is only half the job: the offer pipeline's "validate" is the last step of
    // accepting a cross-sell, so if the refusal ended there the buyer would sit on the checkout page
    // with no feedback and no purchase after confirming one. The refused submit is resumed when the
    // refreshed configuration lands.
    describe("resuming a submit that was refused for staleness", () => {
      it("finishes the submit once the refreshed configuration lands", () => {
        // Exactly the acceptOffer sequence: invalidate synchronously, then dispatch "validate".
        const stale = reduceCheckoutState(
          state({
            status: { type: "offering" },
            checkoutPayment: { ...paymentElementConfig, disable_wallets: true, flat_payment_methods: true },
          }),
          {
            type: "invalidate-checkout-payment",
          },
        );
        const refused = reduceCheckoutState(stale, { type: "validate" });
        expect(refused.status).toEqual({ type: "input", errors: new Set() });
        expect(refused.resumeSubmitAfterCheckoutPayment).toBe(true);

        const refreshed = reduceCheckoutState(refused, {
          type: "update-checkout-payment",
          checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
        });

        // The purchase carries on through the element built for the cart the buyer actually has.
        expect(refreshed.status).toEqual({ type: "validating" });
        expect(refreshed.checkoutPayment).toEqual(buyerCurrencyPresentmentPaymentElementConfig);
        expect(refreshed.checkoutPaymentStale).toBe(false);
        expect(refreshed.resumeSubmitAfterCheckoutPayment).toBe(false);
      });

      // gumroad#6486: the refusal used to preserve whatever errors were already on screen, which for
      // the offer pipeline meant none — the cross-sell's own required fields were added to the form
      // by the very cart edit that made the configuration stale, and the "validate" that should have
      // flagged them was refused before it validated anything. spec/requests/purchases/product/
      // upsell_spec.rb:489 caught it: after "Add to cart" on a cross-sell with required fields, the
      // fields sat un-flagged (`aria-invalid` absent) and the buyer got no explanation.
      it("flags the buyer's missing required fields immediately instead of deferring them", () => {
        const withRequiredCheckbox = state({
          status: { type: "offering" },
          products: [
            product({
              customFields: [
                { id: "field-1", type: "checkbox", name: "Checkbox field", required: true, collect_per_product: false },
              ],
            }),
          ],
          customFieldValues: {},
        });
        const stale = reduceCheckoutState(withRequiredCheckbox, { type: "invalidate-checkout-payment" });

        const refused = reduceCheckoutState(stale, { type: "validate" });

        expect(refused.status).toEqual({ type: "input", errors: new Set(["customFields.field-1"]) });
        // No resume: the buyer has to fix the field and press Pay again, so an armed resume would
        // fire a submit they did not ask for as soon as the configuration lands.
        expect(refused.resumeSubmitAfterCheckoutPayment).toBe(false);

        const refreshed = reduceCheckoutState(refused, {
          type: "update-checkout-payment",
          checkoutPayment: paymentElementConfig,
        });
        expect(refreshed.status).toEqual({ type: "input", errors: new Set(["customFields.field-1"]) });
      });

      it("does not resume a submit the buyer never made", () => {
        // A plain cart edit with no submit behind it must not turn into a payment when the
        // configuration comes back.
        const stale = reduceCheckoutState(state(), { type: "invalidate-checkout-payment" });

        const refreshed = reduceCheckoutState(stale, {
          type: "update-checkout-payment",
          checkoutPayment: paymentElementConfig,
        });

        expect(refreshed.status).toEqual({ type: "input", errors: new Set() });
      });

      it("keeps a pending resume when the same cart's invalidation is repeated", () => {
        // acceptOffer invalidates eagerly and then dispatches "validate" in the same tick, and the
        // passive effect watching the cart fires for that same cart change afterwards. If that echo
        // reached the reducer it would read as a fresh buyer edit and drop the resume, leaving the
        // buyer on the checkout page with no purchase and no feedback. Show.tsx suppresses the echo
        // by remembering which cart it already invalidated; this pins the reducer behaviour that
        // makes the suppression necessary — a genuine second invalidation must still drop it.
        const refused = reduceCheckoutState(
          reduceCheckoutState(state({ status: { type: "offering" } }), { type: "invalidate-checkout-payment" }),
          { type: "validate" },
        );
        expect(refused.resumeSubmitAfterCheckoutPayment).toBe(true);

        // No echo: the refreshed configuration resumes the submit the buyer confirmed.
        const refreshed = reduceCheckoutState(refused, {
          type: "update-checkout-payment",
          checkoutPayment: paymentElementConfig,
        });

        expect(refreshed.status).toEqual({ type: "validating" });
      });

      it("drops a pending resume when the cart is edited again", () => {
        // The resume is only ever meant to finish the submit the buyer confirmed. If they changed
        // the cart after that, finishing it later would place an order they never pressed Pay for.
        const refused = reduceCheckoutState(
          reduceCheckoutState(state({ status: { type: "offering" } }), { type: "invalidate-checkout-payment" }),
          { type: "validate" },
        );
        expect(refused.resumeSubmitAfterCheckoutPayment).toBe(true);

        const editedAgain = reduceCheckoutState(refused, { type: "invalidate-checkout-payment" });
        const refreshed = reduceCheckoutState(editedAgain, {
          type: "update-checkout-payment",
          checkoutPayment: paymentElementConfig,
        });

        expect(refreshed.status).toEqual({ type: "input", errors: new Set() });
      });

      it("drops a pending resume when the submit is cancelled", () => {
        const refused = reduceCheckoutState(
          reduceCheckoutState(state({ status: { type: "offering" } }), { type: "invalidate-checkout-payment" }),
          { type: "validate" },
        );

        const cancelled = reduceCheckoutState(refused, { type: "cancel" });
        const refreshed = reduceCheckoutState(cancelled, {
          type: "update-checkout-payment",
          checkoutPayment: paymentElementConfig,
        });

        expect(refreshed.status).toEqual({ type: "input", errors: new Set() });
      });

      it("waits for the quote, then resumes when it lands", () => {
        // The common offer ordering: accepting an offer edits the cart, which resets the quote to
        // pending, so the refreshed configuration arrives while the quote is still in flight. The
        // resume must survive that first arrival and fire when the quote lands — consuming it early
        // is what stranded the buyer's confirmed purchase with no error shown.
        const stale = reduceCheckoutState(state({ status: { type: "offering" }, surcharges: { type: "pending" } }), {
          type: "invalidate-checkout-payment",
        });
        const refused = reduceCheckoutState(stale, { type: "validate" });
        expect(refused.resumeSubmitAfterCheckoutPayment).toBe(true);

        // Configuration first: not enough on its own, so the resume stays armed.
        const refreshed = reduceCheckoutState(refused, {
          type: "update-checkout-payment",
          checkoutPayment: paymentElementConfig,
        });
        expect(refreshed.status).toEqual({ type: "input", errors: new Set() });
        expect(refreshed.resumeSubmitAfterCheckoutPayment).toBe(true);

        // The quote completes the pair and the submit proceeds.
        const loading = { ...refreshed, surcharges: { type: "loading" as const, requestId: 1, abort: vi.fn() } };
        const quoted = reduceCheckoutState(loading, {
          type: "surcharges-fetch-succeeded",
          requestId: 1,
          result: loadedSurcharges().result,
        });

        expect(quoted.status.type).toBe("validating");
        expect(quoted.resumeSubmitAfterCheckoutPayment).toBe(false);
      });

      it("waits for a new press on Pay after the quote fails, and that press only requests a quote", () => {
        const stale = reduceCheckoutState(state({ status: { type: "offering" }, surcharges: { type: "pending" } }), {
          type: "invalidate-checkout-payment",
        });
        const refused = reduceCheckoutState(stale, { type: "validate" });
        const refreshed = reduceCheckoutState(refused, {
          type: "update-checkout-payment",
          checkoutPayment: paymentElementConfig,
        });
        const loading = (current: State, requestId: number): State => ({
          ...current,
          surcharges: { type: "loading", requestId, abort: vi.fn() },
        });
        const failed = reduceCheckoutState(loading(refreshed, 1), { type: "surcharges-fetch-failed", requestId: 1 });

        const retried = reduceCheckoutState(failed, { type: "offer" });
        expect(retried.surcharges.type).toBe("pending");
        const quoted = reduceCheckoutState(loading(retried, 2), {
          type: "surcharges-fetch-succeeded",
          requestId: 2,
          result: loadedSurcharges().result,
        });

        expect(quoted.status).toEqual({ type: "input", errors: new Set() });
      });

      it("resumes on the configuration when the quote landed first", () => {
        // The other arrival order. Whichever of the two completes the pair performs the resume.
        const stale = reduceCheckoutState(state({ status: { type: "offering" }, surcharges: { type: "pending" } }), {
          type: "invalidate-checkout-payment",
        });
        const refused = reduceCheckoutState(stale, { type: "validate" });

        const loading = { ...refused, surcharges: { type: "loading" as const, requestId: 1, abort: vi.fn() } };
        const quoted = reduceCheckoutState(loading, {
          type: "surcharges-fetch-succeeded",
          requestId: 1,
          result: loadedSurcharges().result,
        });
        // Configuration is still stale, so nothing has resumed yet.
        expect(quoted.status).toEqual({ type: "input", errors: new Set() });
        expect(quoted.resumeSubmitAfterCheckoutPayment).toBe(true);

        const refreshed = reduceCheckoutState(quoted, {
          type: "update-checkout-payment",
          checkoutPayment: paymentElementConfig,
        });

        expect(refreshed.status.type).toBe("validating");
      });

      describe("when the refreshed configuration changes the payment form", () => {
        const refusedOffer = (overrides: Partial<State>) =>
          reduceCheckoutState(
            reduceCheckoutState(
              state({
                status: { type: "offering" },
                checkoutPayment: paymentElementClientConfirmConfig,
                products: [product({ offersOtherSellersProduct: true })],
                ...overrides,
              }),
              { type: "invalidate-checkout-payment" },
            ),
            { type: "validate" },
          );
        const refresh = (refused: State, checkoutPayment: CheckoutPaymentConfig) =>
          reduceCheckoutState(refused, { type: "update-checkout-payment", checkoutPayment });

        it("resumes with the typed card after another seller's product moves the cart to the server-confirm lane", () => {
          const refreshed = refresh(refusedOffer({}), paymentElementConfig);

          expect(refreshed.status).toEqual({ type: "validating" });
          expect(refreshed.warning ?? null).toBeNull();
        });

        const connectConfig: CheckoutPaymentConfig = {
          ...paymentElementClientConfirmConfig,
          elements_options: {
            ...paymentElementClientConfirmConfig.elements_options,
            stripe_connect_account_id: "acct_seller",
          },
        };
        it.each<{ change: string; overrides: Partial<State>; config: CheckoutPaymentConfig }>([
          {
            change: "the element was not created for a lane change",
            overrides: { products: [product()] },
            config: paymentElementConfig,
          },
          {
            change: "the buyer had picked a method the new form does not take",
            overrides: { paymentElementType: "link" },
            config: paymentElementConfig,
          },
          {
            change: "the seller's own Stripe account no longer takes the payment",
            overrides: { checkoutPayment: connectConfig },
            config: paymentElementConfig,
          },
          {
            change: "the charge currency changes",
            overrides: { checkoutPayment: methodForcedEurConfig },
            config: paymentElementConfig,
          },
          {
            change: "the layout changes",
            overrides: {},
            config: { ...paymentElementConfig, flat_payment_methods: true },
          },
        ])("asks the buyer to check the form instead of paying when $change", ({ overrides, config }) => {
          const refreshed = refresh(refusedOffer(overrides), config);

          expect(refreshed.status).toEqual({ type: "input", errors: new Set() });
          expect(refreshed.warning).toBe(PAYMENT_FORM_CHANGED_MESSAGE);
          expect(refreshed.resumeSubmitAfterCheckoutPayment).toBe(false);
          expect(isSubmitDisabled(refreshed)).toBe(false);
          // Pressing Pay again is the review the message asks for.
          expect(reduceCheckoutState(refreshed, { type: "offer" }).warning).toBeNull();
        });

        it.each<Partial<State>>([{ usingSavedCard: true }, { paymentMethod: "paypal" }])(
          "resumes a payment that does not use the card form: %o",
          (overrides) => {
            expect(refresh(refusedOffer({ ...overrides, products: [product()] }), paymentElementConfig).status).toEqual(
              {
                type: "validating",
              },
            );
          },
        );

        it("holds the mounted element only while the configuration is stale", () => {
          const refused = refusedOffer({});
          expect(holdsPaymentElementWhileStale(refused)).toBe(true);
          expect(holdsPaymentElementWhileStale(refresh(refused, paymentElementConfig))).toBe(false);
          expect(holdsPaymentElementWhileStale(refusedOffer({ products: [product()] }))).toBe(false);
        });
      });

      it("surfaces validation errors instead of paying when the resumed form is incomplete", () => {
        // A resumed submit is not a free pass: it re-runs the same field validation a fresh submit
        // would, so an incomplete form lands back on "input" with the fields flagged rather than
        // proceeding to payment. (Missing ZIP on a US digital cart is one such field.)
        const refused = reduceCheckoutState(
          reduceCheckoutState(state({ status: { type: "offering" }, zipCode: "" }), {
            type: "invalidate-checkout-payment",
          }),
          { type: "validate" },
        );

        const refreshed = reduceCheckoutState(refused, {
          type: "update-checkout-payment",
          checkoutPayment: paymentElementConfig,
        });

        expect(refreshed.status.type).toBe("input");
        if (refreshed.status.type === "input") expect(refreshed.status.errors).toContain("zipCode");
      });
    });
  });

  it("stores the save-card intent without invalidating loaded surcharges", () => {
    const initial = state();

    const next = reduceCheckoutState(initial, { type: "set-value", willSaveCard: true });

    expect(next.willSaveCard).toBe(true);
    // The locked FX quote lives in the surcharges result; toggling the save-card checkbox must
    // not reset it, or every toggle would mint a fresh Stripe quote.
    expect(next.surcharges).toBe(initial.surcharges);

    const reverted = reduceCheckoutState(next, { type: "set-value", willSaveCard: false });
    expect(reverted.willSaveCard).toBe(false);
    expect(reverted.surcharges).toBe(initial.surcharges);
  });

  it("invalidates loaded surcharges for fields that change the totals", () => {
    const next = reduceCheckoutState(state(), { type: "set-value", tip: { type: "fixed", amount: 1_00 } });

    expect(next.surcharges).toEqual({ type: "pending" });
  });

  it("keeps an exact buyer-currency tip tagged while another currency is selected", () => {
    const exactTip = { type: "fixed", amount: 350, presentmentAmount: 437, presentmentCurrency: "cad" } as const;
    const next = reduceCheckoutState(
      state({
        buyerCurrency: "cad",
        products: [product({ hasTippingEnabled: true })],
        tip: exactTip,
        surcharges: loadedSurcharges(),
      }),
      { type: "set-value", buyerCurrency: "gbp" },
    );

    expect(next.tip).toEqual(exactTip);
    expect(next.surcharges).toEqual({ type: "pending" });
  });

  // Every field the server tax/shipping quote depends on must invalidate the loaded surcharges
  // (flipping them to "pending" is what triggers the debounced refetch) — a missing trigger
  // means the buyer-currency quote token submitted with the purchase was minted for different
  // totals than the ones charged.
  describe("total-affecting changes invalidate surcharges and queue a refetch", () => {
    it.each([
      ["country", { country: "CA" }, state()],
      ["tip", { tip: { type: "fixed", amount: 1_00 } } as const, state()],
      ["vatId", { vatId: "IE6388047V" }, state({ country: "IE" })],
      ["gift", { gift: { type: "normal", email: "friend@example.com", note: "" } } as const, state()],
      ["CA province", { state: "QC" }, state({ country: "CA", state: "ON" })],
      ["products", { products: [product({ permalink: "b" })] }, state()],
    ])("%s change flips loaded surcharges to pending", (_field, action, initial) => {
      const next = reduceCheckoutState(initial, { type: "set-value", ...action });
      expect(next.surcharges).toEqual({ type: "pending" });
    });

    it("aborts an in-flight surcharges request before invalidating", () => {
      const abort = vi.fn();
      const next = reduceCheckoutState(state({ surcharges: { type: "loading", requestId: 1, abort } }), {
        type: "set-value",
        tip: { type: "fixed", amount: 1_00 },
      });
      expect(abort).toHaveBeenCalledOnce();
      expect(next.surcharges).toEqual({ type: "pending" });
    });

    // These fences live in the reducer (rather than a ref compared in the fetch callback) so
    // they participate in dispatch ordering: any invalidation dispatched before the response
    // is already reflected in the state by the time the response's action runs.
    describe("stale surcharge response fencing", () => {
      // loadedSurcharges is declared later in the file; it blocks run after module evaluation,
      // so referencing it inside each test avoids the temporal dead zone.
      const result = () => loadedSurcharges().result;

      it("publishes a response only while its own loading state is current", () => {
        const next = reduceCheckoutState(state({ surcharges: { type: "loading", requestId: 7, abort: vi.fn() } }), {
          type: "surcharges-fetch-succeeded",
          requestId: 7,
          result: result(),
        });
        expect(next.surcharges).toEqual({ type: "loaded", result: result() });
      });

      it("drops a response whose request has been superseded by a newer one", () => {
        const initial = state({ surcharges: { type: "loading", requestId: 8, abort: vi.fn() } });
        const next = reduceCheckoutState(initial, {
          type: "surcharges-fetch-succeeded",
          requestId: 7,
          result: result(),
        });
        expect(next.surcharges).toBe(initial.surcharges);
      });

      it("drops a response after a total-affecting edit reset surcharges to pending", () => {
        // The debounce-window shape of the race: the edit's invalidation dispatched before the
        // stale response, so by the time the response's action runs the state is "pending" —
        // no ref bump (or effect flush) required for the fence to hold.
        const initial = state({ surcharges: { type: "pending" } });
        const next = reduceCheckoutState(initial, {
          type: "surcharges-fetch-succeeded",
          requestId: 7,
          result: result(),
        });
        expect(next.surcharges).toEqual({ type: "pending" });
      });

      it("lets only the current request flip the state to error", () => {
        const current = reduceCheckoutState(state({ surcharges: { type: "loading", requestId: 7, abort: vi.fn() } }), {
          type: "surcharges-fetch-failed",
          requestId: 7,
        });
        expect(current.surcharges).toEqual({ type: "error" });

        const freshLoading = { type: "loading", requestId: 8, abort: vi.fn() } as const;
        const stale = reduceCheckoutState(state({ surcharges: freshLoading }), {
          type: "surcharges-fetch-failed",
          requestId: 7,
        });
        expect(stale.surcharges).toBe(freshLoading);
      });
    });

    // The server derives the US taxable state and the TaxJar destination zip from the postal
    // code, and the purchase submits the current zip — so ANY US zip edit (not only a completed
    // 5-digit one) makes the loaded quote stale relative to what would be charged.
    it("any US zip edit flips loaded surcharges to pending", () => {
      const partial = reduceCheckoutState(state({ zipCode: "10001" }), { type: "set-value", zipCode: "1000" });
      expect(partial.surcharges).toEqual({ type: "pending" });

      const cleared = reduceCheckoutState(state({ zipCode: "10001" }), { type: "set-value", zipCode: "" });
      expect(cleared.surcharges).toEqual({ type: "pending" });
    });

    it("leaves loaded surcharges alone for changes the quote does not depend on", () => {
      const initial = state();
      // Non-US zip and non-CA state edits don't feed the server tax calculation.
      for (const action of [
        { type: "set-value", email: "other@example.com" } as const,
        { type: "set-value", fullName: "Other Buyer" } as const,
        { type: "set-value", zipCode: "SW1A 1AA" } as const,
        { type: "set-value", state: "NY" } as const,
      ]) {
        const next = reduceCheckoutState(state({ ...initial, country: "GB" }), action);
        expect(next.surcharges).toBe(initial.surcharges);
      }
    });
  });

  // The quote token is read from state.surcharges when the purchase payload is built, at the
  // END of the input → offering → validating → starting → captcha → finished pipeline. These
  // guards pin that read to the totals the buyer confirmed when the pipeline started.
  describe("stale-total submit guards", () => {
    it("refuses to offer while a surcharges refetch is queued or in flight", () => {
      for (const surcharges of [
        { type: "pending" } as const,
        { type: "loading", requestId: 1, abort: vi.fn() } as const,
      ]) {
        const next = reduceCheckoutState(state({ surcharges }), { type: "offer" });
        expect(next.status).toEqual({ type: "input", errors: new Set() });
      }
    });

    it("recovers from a failed surcharges fetch by queueing a refetch when the buyer submits", () => {
      // "error" is otherwise terminal — the refetch effect only fires on "pending" — so a
      // refusal that left it in place would permanently refuse every submit path (the native
      // PayPal button stays clickable in this state). The refusal converts the buyer's retry
      // click into an actual retry.
      for (const type of ["offer", "validate", "start-payment"] as const) {
        const next = reduceCheckoutState(state({ surcharges: { type: "error" } }), { type });
        expect(next.surcharges).toEqual({ type: "pending" });
        expect(next.status).toEqual({ type: "input", errors: new Set() });
      }
    });

    it("preserves visible field errors when refusing a submit during a refetch", () => {
      // The refusal isn't a revalidation — wiping the highlighted errors would clear them
      // without recomputing until the next real submit (Enter key / native PayPal can submit
      // inside the refetch window while errors are on screen).
      const errors = new Set(["email"]);
      for (const type of ["offer", "validate", "start-payment"] as const) {
        const next = reduceCheckoutState(
          state({ surcharges: { type: "pending" }, status: { type: "input", errors } }),
          { type },
        );
        expect(next.status).toEqual({ type: "input", errors });
      }
    });

    it("refuses to validate while a surcharges refetch is queued, cancelling back to input", () => {
      // The cross-sell offer pipeline dispatches "validate" from the "offering" status; the
      // refusal must return to "input" rather than strand the checkout mid-pipeline.
      const next = reduceCheckoutState(state({ surcharges: { type: "pending" }, status: { type: "offering" } }), {
        type: "validate",
      });
      expect(next.status).toEqual({ type: "input", errors: new Set() });
    });

    it("offers and validates normally once surcharges are loaded", () => {
      const offered = reduceCheckoutState(state(), { type: "offer" });
      expect(offered.status).toEqual({ type: "offering" });

      const validated = reduceCheckoutState(state({ status: { type: "offering" } }), { type: "validate" });
      expect(validated.status).toEqual({ type: "validating" });
    });

    it("cancels an in-progress payment when a total-affecting change lands mid-pipeline", () => {
      // e.g. the buyer changes the tip and the pipeline is already past "input" (debounce
      // window race): the quote the pipeline was confirming is no longer the one that would be
      // charged, so the payment must fall back to input instead of finishing on stale totals.
      for (const status of [
        { type: "offering" } as const,
        { type: "validating" } as const,
        { type: "starting" } as const,
      ]) {
        const next = reduceCheckoutState(state({ status }), {
          type: "set-value",
          tip: { type: "fixed", amount: 2_00 },
        });
        expect(next.surcharges).toEqual({ type: "pending" });
        expect(next.status).toEqual({ type: "input", errors: new Set() });
      }
    });

    it("does not cancel an in-progress payment for changes that keep the totals intact", () => {
      const next = reduceCheckoutState(state({ status: { type: "validating" } }), {
        type: "set-value",
        fullName: "Other Buyer",
      });
      expect(next.status).toEqual({ type: "validating" });
    });

    it("keeps a finished payment locked when a total-affecting change lands", () => {
      // "finished" means the purchase request has already been dispatched (pay() runs off a
      // status effect) and cannot be cancelled from the reducer. Resetting to "input" here would
      // not stop that charge — it would only re-enable the Pay button while the request is in
      // flight, allowing a second submission and a duplicate charge. The quote still invalidates
      // (the UI should not display totals it can no longer honor), but the status must not move.
      const finished = { type: "finished", paymentMethod: { type: "not-applicable" } } as const;
      for (const action of [
        { type: "set-value", tip: { type: "fixed", amount: 2_00 } } as const,
        { type: "set-value", gift: { type: "normal", email: "friend@example.com", note: "" } } as const,
        { type: "update-products" as const, products: [product({ price: 2_000 })] },
      ]) {
        const next = reduceCheckoutState(state({ status: finished }), action);
        expect(next.surcharges).toEqual({ type: "pending" });
        expect(next.status).toEqual(finished);
      }
    });

    it("invalidates surcharges when the buyer picks a currency", () => {
      const next = reduceCheckoutState(state(), { type: "set-value", buyerCurrency: "gbp" });
      expect(next.buyerCurrency).toBe("gbp");
      expect(next.surcharges).toEqual({ type: "pending" });
    });

    it("does not cancel an in-progress wallet payment when its own address updates land", () => {
      // The Apple Pay / Google Pay sheet dispatches address set-values as part of its own
      // payment flow (shipping address change, billing details from the chosen card). Wallet
      // payments never attach the buyer-currency quote token, so there is no stale-quote risk —
      // and cancelling here would break the sheet's completion handshake.
      for (const action of [
        { type: "set-value", country: "CA" } as const,
        { type: "set-value", zipCode: "94103" } as const,
        { type: "set-value", tip: { type: "fixed", amount: 2_00 } } as const,
      ]) {
        const next = reduceCheckoutState(
          state({ status: { type: "starting" }, paymentMethod: "stripePaymentRequest" }),
          action,
        );
        // The quote still invalidates (totals may change), but the payment continues.
        expect(next.surcharges).toEqual({ type: "pending" });
        expect(next.status).toEqual({ type: "starting" });
      }
    });

    // A wallet rendered inside the Payment Element pays through the "card" payment method, so
    // its billing address can't use plain "set-value" — the total-affecting cancel above would
    // abort the payment that the address belongs to. The dedicated action invalidates the quote
    // (the held wallet payment then waits for the reload; see resolveHeldWalletPayment) while
    // leaving the in-flight status untouched.
    describe("set-paypal-billing-address", () => {
      it("returns to input and queues a tax recheck when PayPal changes the taxable country", () => {
        const next = reduceCheckoutState(
          state({ status: { type: "starting" }, paymentMethod: "paypal", country: "US", zipCode: "10001" }),
          {
            type: "set-paypal-billing-address",
            country: "DE",
            zipCode: "10115",
            fullName: "PayPal Buyer",
            email: "paypal-buyer@example.com",
          },
        );

        expect(next.surcharges).toEqual({ type: "pending" });
        expect(next.status).toEqual({ type: "input", errors: new Set() });
        expect(next.country).toBe("DE");
        expect(next.zipCode).toBe("10115");
        expect(next.fullName).toBe("PayPal Buyer");
        expect(next.email).toBe("paypal-buyer@example.com");
        expect(next.warning).toBe(
          "PayPal updated your tax location. Review the updated total below, then click PayPal again to continue.",
        );
      });

      it("returns to input and queues a tax recheck when PayPal changes the Canadian province", () => {
        const next = reduceCheckoutState(
          state({
            status: { type: "starting" },
            paymentMethod: "paypal",
            country: "CA",
            state: "ON",
            zipCode: "M5V 2T6",
          }),
          {
            type: "set-paypal-billing-address",
            country: "CA",
            zipCode: "H2X 1Y4",
            state: "QC",
            fullName: "PayPal Buyer",
          },
        );

        expect(next.surcharges).toEqual({ type: "pending" });
        expect(next.status).toEqual({ type: "input", errors: new Set() });
        expect(next.country).toBe("CA");
        expect(next.state).toBe("QC");
        expect(next.zipCode).toBe("H2X 1Y4");
      });

      it("returns to input and queues a tax recheck when PayPal changes only the US ZIP", () => {
        const next = reduceCheckoutState(
          state({ status: { type: "starting" }, paymentMethod: "paypal", country: "US", zipCode: "10001" }),
          {
            type: "set-paypal-billing-address",
            country: "US",
            zipCode: "94103",
            fullName: "PayPal Buyer",
          },
        );

        expect(next.surcharges).toEqual({ type: "pending" });
        expect(next.status).toEqual({ type: "input", errors: new Set() });
        expect(next.country).toBe("US");
        expect(next.zipCode).toBe("94103");
      });

      it("prefers PayPal's explicit Canadian province over a conflicting postal derivation", () => {
        const next = reduceCheckoutState(
          state({
            status: { type: "starting" },
            paymentMethod: "paypal",
            country: "CA",
            state: "ON",
            zipCode: "M5V 2T6",
          }),
          {
            type: "set-paypal-billing-address",
            country: "CA",
            zipCode: "H2X 1Y4",
            state: "ON",
            fullName: "PayPal Buyer",
          },
        );

        expect(next.state).toBe("ON");
        expect(next.surcharges.type).not.toBe("pending");
        expect(next.status).toEqual({ type: "starting" });
      });

      it("derives a Canadian province from PayPal's postal code when the province is omitted", () => {
        const next = reduceCheckoutState(
          state({
            status: { type: "starting" },
            paymentMethod: "paypal",
            country: "CA",
            state: "ON",
            zipCode: "M5V 2T6",
          }),
          {
            type: "set-paypal-billing-address",
            country: "CA",
            zipCode: "H2X 1Y4",
            fullName: "PayPal Buyer",
          },
        );

        expect(next.surcharges).toEqual({ type: "pending" });
        expect(next.state).toBe("QC");
      });

      it("reads PayPal's C2 code for mainland China as CN, so the tax location does not change", () => {
        const next = reduceCheckoutState(
          state({ status: { type: "starting" }, paymentMethod: "paypal", country: "CN", zipCode: "" }),
          {
            type: "set-paypal-billing-address",
            country: normalizePayPalCountryCode("C2"),
            zipCode: "",
            fullName: "PayPal Buyer",
          },
        );

        expect(next.country).toBe("CN");
        expect(next.warning).toBeNull();
        expect(next.surcharges.type).not.toBe("pending");
        expect(next.status).toEqual({ type: "starting" });
      });

      it("does not interrupt a same-location PayPal approval", () => {
        const initial = state({ status: { type: "starting" }, paymentMethod: "paypal" });
        const next = reduceCheckoutState(initial, {
          type: "set-paypal-billing-address",
          country: initial.country,
          zipCode: initial.zipCode,
          fullName: "PayPal Buyer",
        });

        expect(next.surcharges).toBe(initial.surcharges);
        expect(next.status).toEqual({ type: "starting" });
        expect(next.warning).toBeNull();
      });

      it("aborts an in-flight surcharges request before sending PayPal back to review", () => {
        const abort = vi.fn();
        const next = reduceCheckoutState(
          state({
            status: { type: "starting" },
            paymentMethod: "paypal",
            surcharges: { type: "loading", requestId: 1, abort },
          }),
          {
            type: "set-paypal-billing-address",
            country: "CA",
            zipCode: "H2X 1Y4",
            fullName: "PayPal Buyer",
          },
        );

        expect(abort).toHaveBeenCalledOnce();
        expect(next.surcharges).toEqual({ type: "pending" });
        expect(next.status).toEqual({ type: "input", errors: new Set() });
      });
    });

    describe("set-wallet-billing-address", () => {
      it("invalidates surcharges on a tax-location change without cancelling the starting card payment", () => {
        for (const action of [
          { type: "set-wallet-billing-address", country: "CA", zipCode: "H2X 1Y4", state: "QC" } as const,
          // Any US ZIP change counts, ZIP+4 included — mirrors the "set-value" US ZIP rule.
          { type: "set-wallet-billing-address", country: "US", zipCode: "94103-1234", state: "CA" } as const,
        ]) {
          const next = reduceCheckoutState(state({ status: { type: "starting" } }), action);
          expect(next.surcharges).toEqual({ type: "pending" });
          expect(next.status).toEqual({ type: "starting" });
          expect(next.country).toBe(action.country);
          expect(next.zipCode).toBe(action.zipCode);
          expect(next.state).toBe(action.state);
        }
      });

      it("aborts an in-flight surcharges request before invalidating", () => {
        const abort = vi.fn();
        const next = reduceCheckoutState(state({ surcharges: { type: "loading", requestId: 1, abort } }), {
          type: "set-wallet-billing-address",
          country: "CA",
          zipCode: "H2X 1Y4",
          state: "QC",
        });
        expect(abort).toHaveBeenCalledOnce();
        expect(next.surcharges).toEqual({ type: "pending" });
      });

      it("keeps loaded surcharges when the wallet's address matches checkout's tax location", () => {
        const initial = state({ status: { type: "starting" } });
        const next = reduceCheckoutState(initial, {
          type: "set-wallet-billing-address",
          country: initial.country,
          zipCode: initial.zipCode,
          state: initial.state,
        });
        expect(next.surcharges).toBe(initial.surcharges);
        expect(next.status).toEqual({ type: "starting" });
      });
    });

    it("refuses start-payment for card payments while a surcharges refetch is queued", () => {
      // "start-payment" is dispatched unconditionally from effects (CustomerDetails on
      // "validating", the wallet payment-request watcher) — the pipeline must not re-enter on
      // a stale quote when an invalidation lands between "validate" and this action.
      const next = reduceCheckoutState(state({ surcharges: { type: "pending" } }), { type: "start-payment" });
      expect(next.status).toEqual({ type: "input", errors: new Set() });
    });

    it("lets start-payment through for wallet payments regardless of surcharge state", () => {
      // Wallets never carry the quote token; blocking them on surcharge readiness would only
      // break the payment-sheet flow.
      const next = reduceCheckoutState(
        state({ surcharges: { type: "pending" }, paymentMethod: "stripePaymentRequest" }),
        { type: "start-payment" },
      );
      expect(next.status).toEqual({ type: "starting" });
    });

    it("cancels an in-progress payment when a product update without a precomputed quote lands mid-pipeline", () => {
      // A cart update arriving after "offer"/"validate" without a fresh quote leaves surcharges
      // pending — the payload built at the end of the pipeline would carry totals the buyer
      // never confirmed, so the payment must fall back to input.
      for (const status of [
        { type: "offering" } as const,
        { type: "validating" } as const,
        { type: "starting" } as const,
      ]) {
        const next = reduceCheckoutState(state({ status }), {
          type: "update-products",
          products: [product({ price: 2_000 })],
        });
        expect(next.surcharges).toEqual({ type: "pending" });
        expect(next.status).toEqual({ type: "input", errors: new Set() });
      }
    });

    it("lets a cross-sell acceptance continue the pipeline when it carries a precomputed quote", () => {
      // Accepting an offer replaces the products mid-pipeline on purpose, and the offer flow
      // precomputes the surcharges for the accepted cart — the pipeline may continue on them.
      const next = reduceCheckoutState(state({ status: { type: "offering" } }), {
        type: "update-products",
        products: [product({ price: 2_000 })],
        surcharges: loadedSurcharges({ subtotal: 2_000 }).result,
      });
      expect(next.surcharges.type).toBe("loaded");
      expect(next.status).toEqual({ type: "offering" });
    });
  });

  // On the element-full mode (UPI on digital carts) the pane collects the postal code and
  // checkout's own Full name field is the only name source Stripe's confirm can use — the two
  // validation rules below keep the buyer from being blocked on a hidden ZIP field, and from
  // reaching Stripe's confirm with a blank billing name (the parameter_missing failure shape
  // of gumroad-private#933).
  describe("element-full billing validation (UPI pane collects the address)", () => {
    const elementFullState = (overrides: Partial<State> = {}) =>
      state({
        checkoutPayment: paymentElementClientConfirmConfig,
        paymentElementType: "upi",
        ...overrides,
      });

    it("requires a full name when the pane collects the billing details", () => {
      const next = reduceCheckoutState(elementFullState({ fullName: "" }), { type: "offer" });
      expect(next.status).toEqual({ type: "input", errors: new Set(["fullName"]) });
    });

    it("offers normally once the full name is present", () => {
      const next = reduceCheckoutState(elementFullState({ fullName: "Priya Sharma", zipCode: "" }), {
        type: "offer",
      });
      expect(next.status).toEqual({ type: "offering" });
    });

    it("waives the US ZIP requirement — the pane collects the postal code and checkout's field is hidden", () => {
      const next = reduceCheckoutState(elementFullState({ zipCode: "" }), { type: "offer" });
      expect(next.status).toEqual({ type: "offering" });
    });

    it("still requires the US ZIP when the element shows a card pane", () => {
      const next = reduceCheckoutState(elementFullState({ paymentElementType: "card", zipCode: "" }), {
        type: "offer",
      });
      expect(next.status).toEqual({ type: "input", errors: new Set(["zipCode"]) });
    });

    it("does not require the full name once the buyer switches to a method whose flow collects it", () => {
      // With PayPal selected the element-full mode is off: the fullName gate releases, and the
      // US ZIP requirement comes back (checkout's own field is visible again).
      const next = reduceCheckoutState(elementFullState({ fullName: "", zipCode: "", paymentMethod: "paypal" }), {
        type: "offer",
      });
      expect(next.status).toEqual({ type: "input", errors: new Set(["zipCode"]) });
    });
  });

  // Bancontact needs billing_details.name for Stripe's authorization to succeed, but unlike UPI
  // it leaves the address to checkout's own form ("form" collection mode), so the element-full
  // rules above never fire for it. Without its own gate a digital-cart buyer reached Stripe's
  // confirm with a blank name and got an un-actionable failure — no Bancontact purchase could
  // ever complete (gumroad-private#1306).
  describe("Bancontact billing-name validation", () => {
    const bancontactState = (overrides: Partial<State> = {}) =>
      state({
        checkoutPayment: paymentElementClientConfirmConfig,
        paymentElementType: "bancontact",
        ...overrides,
      });

    it("requires a full name when Bancontact is the selected method", () => {
      const next = reduceCheckoutState(bancontactState({ fullName: "" }), { type: "offer" });
      expect(next.status).toEqual({ type: "input", errors: new Set(["fullName"]) });
    });

    it("offers normally once the full name is present", () => {
      const next = reduceCheckoutState(bancontactState({ fullName: "Marie Peeters" }), { type: "offer" });
      expect(next.status).toEqual({ type: "offering" });
    });

    it("still requires the US ZIP — Bancontact leaves the address to checkout's own form", () => {
      const next = reduceCheckoutState(bancontactState({ fullName: "Marie Peeters", zipCode: "" }), {
        type: "offer",
      });
      expect(next.status).toEqual({ type: "input", errors: new Set(["zipCode"]) });
    });

    it("releases the requirement when the buyer switches away to PayPal", () => {
      const next = reduceCheckoutState(bancontactState({ fullName: "", paymentMethod: "paypal" }), {
        type: "offer",
      });
      expect(next.status).toEqual({ type: "offering" });
    });
  });

  // A score key only ever scores the session, so a buyer it scores as risky has nothing to answer
  // with. The server offers a retry against the challenge key, which can escalate to an interactive
  // challenge (gumroad-private#1590).
  describe("retrying a score-only CAPTCHA refusal against the challenge key", () => {
    const paymentMethod = { type: "not-applicable" } as const;

    it("sends the buyer back through the CAPTCHA step with the offer", () => {
      const refused = state({ status: { type: "finished", recaptchaResponse: "score-token", paymentMethod } });

      const next = reduceCheckoutState(refused, { type: "retry-recaptcha-challenge", offer: "an-offer" });

      // Back to "captcha" so PaymentForm executes a key again — this time the challenge one. The
      // score token is dropped: the resubmission has to carry the challenge token instead.
      expect(next.status).toEqual({ type: "captcha", paymentMethod, challengeOffer: "an-offer" });
    });

    it("carries the offer onto the resubmitted order alongside the challenge token", () => {
      const retrying = reduceCheckoutState(
        state({ status: { type: "finished", recaptchaResponse: "score-token", paymentMethod } }),
        { type: "retry-recaptcha-challenge", offer: "an-offer" },
      );

      const next = reduceCheckoutState(retrying, {
        type: "set-recaptcha-response",
        recaptchaResponse: "challenge-token",
      });

      expect(next.status).toEqual({
        type: "finished",
        recaptchaResponse: "challenge-token",
        paymentMethod,
        challengeOffer: "an-offer",
      });
    });

    // Terminal after one retry, matching the server withholding the offer on a fallback attempt.
    it("refuses a second retry once the failed attempt was already a challenge fallback", () => {
      const refusedFallback = state({
        status: { type: "finished", recaptchaResponse: "challenge-token", paymentMethod, challengeOffer: "an-offer" },
      });

      const next = reduceCheckoutState(refusedFallback, { type: "retry-recaptcha-challenge", offer: "an-offer" });

      expect(next.status).toEqual(refusedFallback.status);
    });

    it("ignores the retry outside a finished payment attempt", () => {
      const idle = state({ status: { type: "input", errors: new Set() } });

      const next = reduceCheckoutState(idle, { type: "retry-recaptcha-challenge", offer: "an-offer" });

      expect(next.status).toEqual({ type: "input", errors: new Set() });
    });

    // A dismissed challenge is a plain cancel: the buyer lands back in the form and can press Pay
    // again, which starts a fresh attempt against the score key.
    it("drops the offer when the buyer cancels out of the challenge", () => {
      const retrying = reduceCheckoutState(
        state({ status: { type: "finished", recaptchaResponse: "score-token", paymentMethod } }),
        { type: "retry-recaptcha-challenge", offer: "an-offer" },
      );

      const next = reduceCheckoutState(retrying, { type: "cancel" });

      expect(next.status).toEqual({ type: "input", errors: new Set() });
    });
  });
  describe("currency re-quote", () => {
    const quoted = (currency: CurrencyCode, available: CurrencyCode[]): SurchargesResponse => ({
      vat_id_valid: false,
      has_vat_id_input: false,
      shipping_rate_cents: 0,
      tax_cents: 0,
      tax_included_cents: 0,
      subtotal: 1_000,
      detected_buyer_currency: "cad",
      available_buyer_currencies: available.map((code) => ({ code, label: code.toUpperCase() })),
      buyer_currency_quote:
        currency === "usd"
          ? null
          : {
              token: "quote-token",
              currency,
              canonical_total_cents: 1_000,
              presentment_total_cents: 1_250,
              charge_presentment_total_cents: 1_250,
              rate: 1.25,
              subunit_to_unit: 100,
              expires_at: "2999-01-01T00:00:00Z",
              line_allocations: [],
            },
    });
    const loadedIn = (currency: CurrencyCode, available: CurrencyCode[]) =>
      ({ type: "loaded", result: quoted(currency, available) }) as const;

    it("holds the replaced quote so the summary can stay on screen while the new one is minted", () => {
      const before = state({ surcharges: loadedIn("cad", ["usd", "cad", "gbp"]) });

      const next = reduceCheckoutState(before, { type: "set-value", buyerCurrency: "gbp" });

      expect(next.surcharges).toEqual({ type: "pending" });
      expect(next.buyerCurrencyRemint?.surcharges).toEqual(quoted("cad", ["usd", "cad", "gbp"]));
      expect(next.buyerCurrencyRemint?.previousCurrency).toBe("cad");
    });

    it("keeps the first held quote when a second change lands before the first one returns", () => {
      const picked = reduceCheckoutState(state({ surcharges: loadedIn("cad", ["usd", "cad", "gbp"]) }), {
        type: "set-value",
        buyerCurrency: "gbp",
      });

      const pickedAgain = reduceCheckoutState(picked, { type: "set-value", buyerCurrency: "usd" });

      expect(pickedAgain.buyerCurrencyRemint?.surcharges).toEqual(quoted("cad", ["usd", "cad", "gbp"]));
      expect(pickedAgain.buyerCurrencyRemint?.previousCurrency).toBe("cad");
    });

    it("drops the held quote when the cart itself changes", () => {
      const picked = reduceCheckoutState(state({ surcharges: loadedIn("cad", ["usd", "cad", "gbp"]) }), {
        type: "set-value",
        buyerCurrency: "gbp",
      });

      const edited = reduceCheckoutState(picked, { type: "update-products", products: [product({ price: 2_000 })] });

      expect(edited.buyerCurrencyRemint).toBeNull();
    });

    it("releases the held quote once the chosen currency comes back", () => {
      const loading = state({
        buyerCurrency: "gbp",
        buyerCurrencyRemint: { surcharges: quoted("cad", ["usd", "cad", "gbp"]), previousCurrency: "cad" },
        surcharges: { type: "loading", requestId: 1, abort: () => {} },
      });

      const next = reduceCheckoutState(loading, {
        type: "surcharges-fetch-succeeded",
        requestId: 1,
        result: quoted("gbp", ["usd", "cad", "gbp"]),
      });

      expect(next.buyerCurrency).toBe("gbp");
      expect(next.buyerCurrencyRemint).toBeNull();
      expect(next.unavailableBuyerCurrency).toBeNull();
      expect(next.surcharges.type).toBe("loaded");
    });

    it("restores the previous currency and names the refused one when the response omits it", () => {
      const loading = state({
        buyerCurrency: "gbp",
        buyerCurrencyRemint: { surcharges: quoted("cad", ["usd", "cad", "gbp"]), previousCurrency: "cad" },
        surcharges: { type: "loading", requestId: 1, abort: () => {} },
      });

      // A cart-wide refusal answers in canonical USD and drops gbp from the menu.
      const next = reduceCheckoutState(loading, {
        type: "surcharges-fetch-succeeded",
        requestId: 1,
        result: quoted("usd", ["usd", "cad"]),
      });

      expect(next.unavailableBuyerCurrency).toBe("gbp");
      expect(next.buyerCurrency).toBe("cad");
      // The response in hand is the USD fallback, so the restored CAD selection is re-quoted.
      expect(next.surcharges).toEqual({ type: "pending" });
      expect(next.buyerCurrencyRemint?.previousCurrency).toBe("cad");
    });

    it("keeps a tagged exact tip when a refused currency restores its previous currency", () => {
      const exactTip = { type: "fixed", amount: 350, presentmentAmount: 437, presentmentCurrency: "cad" } as const;
      const loading = state({
        buyerCurrency: "gbp",
        buyerCurrencyRemint: { surcharges: quoted("cad", ["usd", "cad", "gbp"]), previousCurrency: "cad" },
        products: [product({ hasTippingEnabled: true })],
        surcharges: { type: "loading", requestId: 1, abort: () => {} },
        tip: exactTip,
      });

      const next = reduceCheckoutState(loading, {
        type: "surcharges-fetch-succeeded",
        requestId: 1,
        result: quoted("usd", ["usd", "cad", "gbp"]),
      });

      expect(next.buyerCurrency).toBe("cad");
      expect(next.tip).toEqual(exactTip);
      expect(next.surcharges).toEqual({ type: "pending" });
      expect(next.buyerCurrencyRemint?.previousCurrency).toBe("cad");
    });

    it("restores the previous currency when the menu keeps a currency that has no usable quote", () => {
      const loading = state({
        buyerCurrency: "cad",
        buyerCurrencyRemint: { surcharges: quoted("usd", ["usd", "cad"]), previousCurrency: "usd" },
        surcharges: { type: "loading", requestId: 1, abort: () => {} },
      });

      const next = reduceCheckoutState(loading, {
        type: "surcharges-fetch-succeeded",
        requestId: 1,
        result: quoted("usd", ["usd", "cad"]),
      });

      expect(next.unavailableBuyerCurrency).toBe("cad");
      expect(next.buyerCurrency).toBe("usd");
      expect(next.surcharges.type).toBe("loaded");
      expect(next.buyerCurrencyRemint).toBeNull();
    });

    it("falls back to USD when the currency restored after a refusal is also unquotable", () => {
      const loading = state({
        buyerCurrency: "cad",
        unavailableBuyerCurrency: "gbp",
        buyerCurrencyRemint: { surcharges: quoted("cad", ["usd", "cad", "gbp"]), previousCurrency: "cad" },
        surcharges: { type: "loading", requestId: 1, abort: () => {} },
      });

      const next = reduceCheckoutState(loading, {
        type: "surcharges-fetch-succeeded",
        requestId: 1,
        result: quoted("usd", ["usd", "cad", "gbp"]),
      });

      expect(next.unavailableBuyerCurrency).toBe("gbp");
      expect(next.buyerCurrency).toBe("usd");
      expect(next.surcharges.type).toBe("loaded");
      expect(next.buyerCurrencyRemint).toBeNull();
    });

    it("keeps the canonical response when the restored selection is US dollars", () => {
      const loading = state({
        buyerCurrency: "gbp",
        buyerCurrencyRemint: { surcharges: quoted("usd", ["usd", "gbp"]), previousCurrency: "usd" },
        surcharges: { type: "loading", requestId: 1, abort: () => {} },
      });

      const next = reduceCheckoutState(loading, {
        type: "surcharges-fetch-succeeded",
        requestId: 1,
        result: quoted("usd", ["usd"]),
      });

      expect(next.unavailableBuyerCurrency).toBe("gbp");
      expect(next.buyerCurrency).toBe("usd");
      expect(next.surcharges.type).toBe("loaded");
    });

    it("restores the previous currency when the re-quote never arrives", () => {
      const loading = state({
        buyerCurrency: "gbp",
        buyerCurrencyRemint: { surcharges: quoted("cad", ["usd", "cad", "gbp"]), previousCurrency: "cad" },
        surcharges: { type: "loading", requestId: 1, abort: () => {} },
      });

      const next = reduceCheckoutState(loading, { type: "surcharges-fetch-failed", requestId: 1 });

      expect(next.buyerCurrency).toBe("cad");
      // A request that never completed is not the server refusing the currency, so the notice
      // that says so must stay off; the generic error alert covers this.
      expect(next.unavailableBuyerCurrency).toBeNull();
      // The held quote stays: it is the one the summary is showing and the one the buyer is back on.
      expect(next.buyerCurrencyRemint?.previousCurrency).toBe("cad");
      expect(next.surcharges).toEqual({ type: "error" });
    });

    it("settles on the response when the currency it restores to was withdrawn as well", () => {
      // A transient FX failure withdraws every non-USD currency, so the buyer's previous choice
      // is gone too. Asking for it again would be refused again, without end.
      const loading = state({
        buyerCurrency: "gbp",
        buyerCurrencyRemint: { surcharges: quoted("cad", ["usd", "cad", "gbp"]), previousCurrency: "cad" },
        surcharges: { type: "loading", requestId: 1, abort: () => {} },
      });

      const next = reduceCheckoutState(loading, {
        type: "surcharges-fetch-succeeded",
        requestId: 1,
        result: quoted("usd", ["usd"]),
      });

      expect(next.unavailableBuyerCurrency).toBe("gbp");
      expect(next.buyerCurrency).toBe("cad");
      expect(next.surcharges.type).toBe("loaded");
      expect(next.buyerCurrencyRemint).toBeNull();
    });

    it("keeps the selection when the response carries no currency menu at all", () => {
      // A server from before the picker shipped says nothing about which currencies it can quote.
      const menuless = { ...quoted("gbp", []), available_buyer_currencies: undefined };
      const loading = state({
        buyerCurrency: "gbp",
        buyerCurrencyRemint: { surcharges: quoted("cad", ["usd", "cad", "gbp"]), previousCurrency: "cad" },
        surcharges: { type: "loading", requestId: 1, abort: () => {} },
      });

      const next = reduceCheckoutState(loading, {
        type: "surcharges-fetch-succeeded",
        requestId: 1,
        result: menuless,
      });

      expect(next.buyerCurrency).toBe("gbp");
      expect(next.unavailableBuyerCurrency).toBeNull();
      expect(next.surcharges.type).toBe("loaded");
    });

    it("retires the refusal notice as soon as the buyer picks again", () => {
      const notified = state({ unavailableBuyerCurrency: "gbp", surcharges: loadedIn("usd", ["usd", "cad"]) });

      const next = reduceCheckoutState(notified, { type: "set-value", buyerCurrency: "cad" });

      expect(next.unavailableBuyerCurrency).toBeNull();
    });

    it("retires the refusal notice when the cart it described is replaced", () => {
      const notified = state({ unavailableBuyerCurrency: "gbp", surcharges: loadedIn("cad", ["usd", "cad"]) });

      for (const action of [
        { type: "update-products" as const, products: [product({ price: 2_000 })] },
        { type: "set-value", tip: { type: "fixed", amount: 2_00 } } as const,
        { type: "set-value", country: "CA" } as const,
      ]) {
        expect(reduceCheckoutState(notified, action).unavailableBuyerCurrency).toBeNull();
      }
    });

    it("keeps the loaded amounts on screen while a saved-card switch is re-quoted", () => {
      // Switching payment surface re-asks which currencies the server can charge; the cart is
      // untouched, so blanking the summary's total for the round trip only reads as a hang.
      const before = state({ surcharges: loadedIn("cad", ["usd", "cad"]) });

      const next = reduceCheckoutState(before, { type: "set-value", usingSavedCard: true });

      expect(next.surcharges).toEqual({ type: "pending" });
      expect(next.buyerCurrencyRemint?.surcharges).toEqual(quoted("cad", ["usd", "cad"]));
      expect(next.buyerCurrencyRemint?.surfaceSwitch).toBe(true);
      // The surface those amounts were quoted on: the summary renders them as of it, so it has to
      // be the pre-toggle value and not the surface being switched to.
      expect(next.buyerCurrencyRemint?.previousUsingSavedCard).toBe(false);
    });

    it("keeps the held quote from a currency change when a saved-card switch lands on top of it", () => {
      const picked = reduceCheckoutState(state({ surcharges: loadedIn("cad", ["usd", "cad", "gbp"]) }), {
        type: "set-value",
        buyerCurrency: "gbp",
      });

      const switched = reduceCheckoutState(picked, { type: "set-value", usingSavedCard: true });

      // Still the quote the buyer last saw, and still revertible: the currency they picked is
      // the one the response has to answer for.
      expect(switched.buyerCurrencyRemint?.surcharges).toEqual(quoted("cad", ["usd", "cad", "gbp"]));
      expect(switched.buyerCurrencyRemint?.surfaceSwitch).toBeUndefined();
    });

    it("does not report a refusal for a currency a saved-card switch withdrew", () => {
      // The buyer changed nothing about their currency, so there is no selection to put back and
      // nothing to explain — a saved card simply cannot charge the listed currency.
      const loading = state({
        buyerCurrency: "cad",
        buyerCurrencyRemint: {
          surcharges: quoted("cad", ["usd", "cad"]),
          previousCurrency: "cad",
          surfaceSwitch: true,
        },
        surcharges: { type: "loading", requestId: 1, abort: () => {} },
      });

      const next = reduceCheckoutState(loading, {
        type: "surcharges-fetch-succeeded",
        requestId: 1,
        result: quoted("usd", ["usd"]),
      });

      expect(next.unavailableBuyerCurrency).toBeNull();
      expect(next.buyerCurrency).toBe("cad");
      expect(next.surcharges.type).toBe("loaded");
      expect(next.buyerCurrencyRemint).toBeNull();
    });

    it("still answers for a currency picked while a saved-card switch was in flight", () => {
      const before = state({ buyerCurrency: "cad", surcharges: loadedIn("cad", ["usd", "cad", "gbp"]) });
      const switched = reduceCheckoutState(before, { type: "set-value", usingSavedCard: true });

      const picked = reduceCheckoutState(switched, { type: "set-value", buyerCurrency: "gbp" });

      // The pick is now the thing the response has to answer for, even though there was no
      // loaded quote left to snapshot when it landed.
      expect(picked.buyerCurrencyRemint?.surfaceSwitch).toBe(false);
      expect(picked.buyerCurrencyRemint?.previousCurrency).toBe("cad");

      const next = reduceCheckoutState(
        { ...picked, surcharges: { type: "loading", requestId: 1, abort: () => {} } },
        { type: "surcharges-fetch-succeeded", requestId: 1, result: quoted("usd", ["usd", "cad"]) },
      );

      expect(next.unavailableBuyerCurrency).toBe("gbp");
      expect(next.buyerCurrency).toBe("cad");
    });

    it("keeps the refusal notice through the response that restores the previous currency", () => {
      // That response lists the refused currency again — the menu is settlement-based and only
      // drops what the request in hand tried — so it is no evidence the currency now works.
      const restoring = state({
        buyerCurrency: "cad",
        unavailableBuyerCurrency: "gbp",
        buyerCurrencyRemint: { surcharges: quoted("cad", ["usd", "cad", "gbp"]), previousCurrency: "cad" },
        surcharges: { type: "loading", requestId: 1, abort: () => {} },
      });

      const next = reduceCheckoutState(restoring, {
        type: "surcharges-fetch-succeeded",
        requestId: 1,
        result: quoted("cad", ["usd", "cad", "gbp"]),
      });

      expect(next.buyerCurrency).toBe("cad");
      expect(next.unavailableBuyerCurrency).toBe("gbp");
      expect(next.surcharges.type).toBe("loaded");
    });
  });
});

const loadedSurcharges = (
  overrides: Partial<{
    subtotal: number;
    tax_cents: number;
    shipping_rate_cents: number;
    charge_canonical_total_cents: number;
  }> = {},
) =>
  ({
    type: "loaded",
    result: {
      vat_id_valid: false,
      has_vat_id_input: false,
      shipping_rate_cents: 0,
      tax_cents: 0,
      tax_included_cents: 0,
      subtotal: 1_000,
      buyer_currency_quote: null,
      ...overrides,
    },
  }) as const;

describe("getChargeTodayPrice", () => {
  it("returns null until surcharges load", () => {
    expect(getChargeTodayPrice(state({ surcharges: { type: "pending" } }))).toBeNull();
  });

  it("matches the full total for carts without installments", () => {
    expect(
      getChargeTodayPrice(state({ surcharges: loadedSurcharges({ tax_cents: 100, shipping_rate_cents: 50 }) })),
    ).toBe(1_150);
  });

  it("uses the server-owned amount for a taxed installment cart", () => {
    expect(
      getChargeTodayPrice(
        state({
          products: [product({ price: 1_000, payInInstallments: true, installmentPlan: { numberOfInstallments: 2 } })],
          surcharges: loadedSurcharges({ subtotal: 1_000, tax_cents: 200, charge_canonical_total_cents: 600 }),
        }),
      ),
    ).toBe(600);
  });

  it("falls back to the display-derived amount for an older surcharge response", () => {
    expect(
      getChargeTodayPrice(
        state({
          products: [product({ price: 1_000, payInInstallments: true, installmentPlan: { numberOfInstallments: 2 } })],
          surcharges: loadedSurcharges({ subtotal: 1_000, tax_cents: 200 }),
        }),
      ),
    ).toBe(700);
  });

  it("gives the first installment the rounding remainder", () => {
    // $100.01 in 4 installments: today charges $25.01 (three future installments of $25.00).
    expect(
      getChargeTodayPrice(
        state({
          products: [product({ price: 10_001, payInInstallments: true, installmentPlan: { numberOfInstallments: 4 } })],
          surcharges: loadedSurcharges({ subtotal: 10_001 }),
        }),
      ),
    ).toBe(2_501);
  });

  it("only splits the installment item in a mixed cart", () => {
    expect(
      getChargeTodayPrice(
        state({
          products: [
            product({ price: 1_000, payInInstallments: true, installmentPlan: { numberOfInstallments: 2 } }),
            product({ permalink: "b", price: 500 }),
          ],
          surcharges: loadedSurcharges({ subtotal: 1_500 }),
        }),
      ),
    ).toBe(1_000);
  });

  it("handles a mixed cart with tips and taxes like the checkout table does", () => {
    // $10 one-time + $200 in 2 installments, $21 fixed tip, 10% tax. The surcharges quote's
    // subtotal already includes the tip (loadSurcharges sends tipped prices). Today =
    // total ($23,100 + $2,310 tax) minus the pre-tax future installment ($10,000): $154.10.
    // Tips and taxes are entirely part of today's number, mirroring the table.
    expect(
      getChargeTodayPrice(
        state({
          products: [
            product({ permalink: "one-time", price: 1_000, hasTippingEnabled: true }),
            product({
              permalink: "installments",
              price: 20_000,
              hasTippingEnabled: true,
              payInInstallments: true,
              installmentPlan: { numberOfInstallments: 2 },
            }),
          ],
          tip: { type: "fixed", amount: 2_100 },
          surcharges: loadedSurcharges({ subtotal: 23_100, tax_cents: 2_310 }),
        }),
      ),
    ).toBe(15_410);
  });
});

describe("getFutureInstallmentsTotal", () => {
  it("is zero for carts without installment items", () => {
    expect(getFutureInstallmentsTotal(state({ products: [product({ price: 1_000 })] }))).toBe(0);
  });

  it("sums the pre-tax future payments of installment items", () => {
    // $10 in 2 installments + $200 in 2 installments: $5 + $100 remain after today.
    expect(
      getFutureInstallmentsTotal(
        state({
          products: [
            product({ price: 1_000, payInInstallments: true, installmentPlan: { numberOfInstallments: 2 } }),
            product({
              permalink: "b",
              price: 20_000,
              payInInstallments: true,
              installmentPlan: { numberOfInstallments: 2 },
            }),
          ],
        }),
      ),
    ).toBe(10_500);
  });

  it("ignores items not paying in installments even when the product offers a plan", () => {
    expect(
      getFutureInstallmentsTotal(
        state({
          products: [product({ price: 1_000, payInInstallments: false, installmentPlan: { numberOfInstallments: 2 } })],
        }),
      ),
    ).toBe(0);
  });

  // On the subscription manage page `price` is today's charge alone — the future installments
  // were never folded into it, so there is nothing to deduct from the wallet sheet's total.
  it("skips items whose plan reports remaining installments (subscription manage page)", () => {
    expect(
      getFutureInstallmentsTotal(
        state({
          products: [
            product({
              price: 0,
              renewalPriceCents: 2_500,
              payInInstallments: true,
              installmentPlan: { numberOfInstallments: 4, remainingInstallments: 2 },
            }),
          ],
        }),
      ),
    ).toBe(0);
  });
});

describe("computeTipForListedLines", () => {
  const sumTips = (sum: number, tip: number | null) => sum + (tip ?? 0);

  // The method-forced listed-currency lane displays the tip by running the SUBMISSION's own
  // allocation over the same per-line bases the order sends, so the figure on screen is the figure
  // charged. Deriving it separately — a percentage re-taken from the canonical total, or a fixed tip
  // converted at the exchange rate — drifts by a minor unit, which is the mismatch this lane exists
  // to remove.
  it("gives a percentage tip in listed units, matching what the order submits", () => {
    // R$49.90 listed at a 5.45 rate is ~916 canonical USD cents.
    const s = state({
      products: [product({ permalink: "prod", price: 916, hasTippingEnabled: true })],
      tip: { type: "percentage", percentage: 15 },
    });
    const lines = [{ price: 4_990, permalink: "prod" }];

    expect(computeTipForListedLines(s, lines)).toBe(749);
    expect(computeTipForListedLines(s, lines)).toBe(
      computeTipsForLines(s, lines, { basis: "listed" }).reduce(sumTips, 0),
    );
    // Converting the canonical figure back up instead lands two centavos low.
    expect(computeTip(s)).toBe(137);
  });

  // Greptile P1 (2026-07-26): a fixed tip was displayed as round(canonicalTip * rate) while
  // submission allocates it from the listed/canonical price ratio and floors the result. Typing
  // R$10.00 on a R$49.90 product at 5.45 stores 183 canonical cents; the display showed 183 * 5.45
  // = R$9.97 while allocateFixedTipCents submits floor(183 * 4990 / 916) = R$9.96.
  //
  // The fix for that drift is to keep what the buyer typed: `listedAmount` carries R$10.00 through
  // to the charge, so both figures are 1 000 and neither is a rounding of the other.
  it("gives a fixed tip as the amount the buyer typed, in listed units", () => {
    const s = state({
      products: [product({ permalink: "prod", price: 916, hasTippingEnabled: true })],
      tip: { type: "fixed", amount: 183, listedAmount: 1_000 },
    });
    const lines = [{ price: 4_990, permalink: "prod" }];

    expect(computeTipForListedLines(s, lines)).toBe(1_000);
    expect(computeTipForListedLines(s, lines)).toBe(
      computeTipsForLines(s, lines, { basis: "listed" }).reduce(sumTips, 0),
    );
    // Both of the arithmetic paths that were tried before land short of what the buyer chose:
    // the rate conversion by three centavos, the canonical allocation by four.
    expect(Math.round(computeTip(s) * 5.45)).toBe(997);
    expect(computeTipsForLines(s, lines).reduce(sumTips, 0)).toBe(996);
  });

  // A tip carried over from a canonical-USD render (the buyer typed it before switching to the
  // local payment method, so it was only ever stored canonically) still has to produce something.
  it("falls back to the canonical allocation when no typed listed amount was recorded", () => {
    const s = state({
      products: [product({ permalink: "prod", price: 916, hasTippingEnabled: true })],
      tip: { type: "fixed", amount: 183 },
    });
    const lines = [{ price: 4_990, permalink: "prod" }];

    expect(computeTipForListedLines(s, lines)).toBe(996);
    expect(computeTipForListedLines(s, lines)).toBe(computeTipsForLines(s, lines).reduce(sumTips, 0));
  });

  it("splits a typed listed tip across a multi-line cart without inventing minor units", () => {
    const s = state({
      products: [
        product({ permalink: "a", price: 916, hasTippingEnabled: true }),
        product({ permalink: "b", price: 916, hasTippingEnabled: true }),
      ],
      tip: { type: "fixed", amount: 183, listedAmount: 1_001 },
    });
    const lines = [
      { price: 4_990, permalink: "a" },
      { price: 4_990, permalink: "b" },
    ];

    const perLine = computeTipsForLines(s, lines, { basis: "listed" });
    expect(perLine).toEqual([501, 500]);
    expect(computeTipForListedLines(s, lines)).toBe(1_001);
  });

  it("sums the per-line allocation across a multi-line cart", () => {
    const s = state({
      products: [
        product({ permalink: "a", price: 916, hasTippingEnabled: true }),
        product({ permalink: "b", price: 916, hasTippingEnabled: true }),
      ],
      tip: { type: "fixed", amount: 183 },
    });
    const lines = [
      { price: 4_990, permalink: "a" },
      { price: 4_990, permalink: "b" },
    ];

    expect(computeTipForListedLines(s, lines)).toBe(computeTipsForLines(s, lines).reduce(sumTips, 0));
  });

  it("is zero when tipping is disabled", () => {
    const s = state({ products: [product({ price: 916 })], tip: { type: "percentage", percentage: 15 } });
    expect(computeTipForListedLines(s, [{ price: 4_990, permalink: "product-a" }])).toBe(0);
  });
});

describe("computeTipsForLines", () => {
  const tippableProducts = (prices: number[]) =>
    prices.map((price, index) => product({ permalink: `product-${index}`, price, hasTippingEnabled: true }));
  const linesFor = (s: State) => s.products.map((item) => ({ price: item.price, permalink: item.permalink }));

  it("returns null per line when tipping is disabled", () => {
    const s = state({ products: [product({ price: 1_000 })], tip: { type: "fixed", amount: 100 } });
    expect(computeTipsForLines(s, linesFor(s))).toEqual([null]);
  });

  it("splits a fixed tip proportionally across lines", () => {
    const s = state({ products: tippableProducts([1_000, 3_000]), tip: { type: "fixed", amount: 100 } });
    expect(computeTipsForLines(s, linesFor(s))).toEqual([25, 75]);
  });

  // The regression this function exists to prevent: per-line rounding of a 1-cent fixed
  // tip across two equal items sends 1 + 1 = 2 cents even though the buyer chose 1.
  it("never sends more fixed tip than the buyer selected (two equal items, 1-cent tip)", () => {
    const s = state({ products: tippableProducts([1_000, 1_000]), tip: { type: "fixed", amount: 1 } });
    const tips = computeTipsForLines(s, linesFor(s));
    expect(tips).toEqual([1, 0]);
    expect(tips.reduce((sum: number, tip) => sum + (tip ?? 0), 0)).toBe(computeTip(s));
  });

  it("hands remainder cents to the lines with the largest fractional shares", () => {
    // Exact shares: 33.33..., 33.33..., 33.33... for 100 cents over three equal lines.
    const s = state({ products: tippableProducts([1_000, 1_000, 1_000]), tip: { type: "fixed", amount: 100 } });
    const tips = computeTipsForLines(s, linesFor(s));
    expect(tips).toEqual([34, 33, 33]);
    expect(tips.reduce((sum: number, tip) => sum + (tip ?? 0), 0)).toBe(computeTip(s));
  });

  it("sums exactly to the selected fixed tip across many uneven lines", () => {
    const prices = [199, 1_050, 333, 2_499, 61];
    const s = state({ products: tippableProducts(prices), tip: { type: "fixed", amount: 137 } });
    const tips = computeTipsForLines(s, linesFor(s));
    expect(tips.reduce((sum: number, tip) => sum + (tip ?? 0), 0)).toBe(137);
  });

  // Independent Math.round(pct * line) over [999, 1999, 2999] @ 20% yields 200+400+600 = 1200,
  // while TipSelector / Subtotal / confirm show computeTip = Math.round(0.2 * 5997) = 1199.
  // Allocation must make the charged line tips sum to that displayed cart tip.
  it("never charges more percentage tip than computeTip shows (999/1999/2999 @ 20%)", () => {
    const s = state({
      products: tippableProducts([999, 1_999, 2_999]),
      tip: { type: "percentage", percentage: 20 },
    });
    expect(computeTip(s)).toBe(1_199);
    const tips = computeTipsForLines(s, linesFor(s));
    expect(tips.reduce((sum: number, tip) => sum + (tip ?? 0), 0)).toBe(computeTip(s));
    // Independent per-line rounding is the stale path this guards against.
    expect([999, 1_999, 2_999].map((price) => Math.round(0.2 * price)).reduce((a, b) => a + b, 0)).toBe(1_200);
  });

  it("sums percentage line tips exactly to computeTip across uneven lines and rates", () => {
    const cases: { prices: number[]; percentage: number }[] = [
      { prices: [999, 1_001], percentage: 10 },
      { prices: [1, 1, 1], percentage: 10 },
      { prices: [199, 1_050, 333, 2_499, 61], percentage: 15 },
      { prices: [333, 333, 334], percentage: 33 },
      { prices: [50, 50], percentage: 1 },
    ];
    for (const { prices, percentage } of cases) {
      const s = state({ products: tippableProducts(prices), tip: { type: "percentage", percentage } });
      const tips = computeTipsForLines(s, linesFor(s));
      expect(tips.reduce((sum: number, tip) => sum + (tip ?? 0), 0)).toBe(computeTip(s));
    }
  });

  // The canonical lane's callers (Show.tsx order lines) pass prices in the product's OWN minor
  // units, while state.products holds unrounded USD — a KRW ₩5,000 product reads 500_000 in the
  // lines and ~521 in state. Percentage tips must be derived from the lines themselves; reading
  // the cart total from state.products misprices every non-USD tip (tipping_spec.rb "computes
  // the correct tip", KRW).
  it("computes canonical-lane percentage tips in the caller's line units for non-USD products", () => {
    const s = state({
      products: tippableProducts([521]),
      tip: { type: "percentage", percentage: 20 },
    });
    const lines = [{ price: 500_000, permalink: "product-0" }];
    expect(computeTipsForLines(s, lines)).toEqual([100_000]);
  });

  it("keeps listed-basis percentage tips summing to round(pct * listedTotal)", () => {
    const s = state({
      products: tippableProducts([916, 916]),
      tip: { type: "percentage", percentage: 20 },
    });
    const lines = [
      { price: 4_990, permalink: "product-0" },
      { price: 4_990, permalink: "product-1" },
    ];
    const listedTotal = 9_980;
    const expectedTip = Math.round(0.2 * listedTotal);
    const tips = computeTipsForLines(s, lines, { basis: "listed" });
    expect(tips.reduce((sum: number, tip) => sum + (tip ?? 0), 0)).toBe(expectedTip);
    expect(computeTipForListedLines(s, lines)).toBe(expectedTip);
  });

  // isTippingEnabled requires a positive cart total, so a free cart yields no tips here —
  // the free-cart split in computeTipForFreeCart is kept for parity with computeTipForPrice.
  it("returns null per line for a free cart (tipping requires a positive total)", () => {
    const s = state({
      products: [
        product({ permalink: "product-a", price: 0, hasTippingEnabled: true }),
        product({
          permalink: "product-b",
          price: 0,
          hasTippingEnabled: true,
          creator: { id: "seller-b", name: "Seller B", profile_url: "", avatar_url: "" },
        }),
      ],
      tip: { type: "fixed", amount: 100 },
    });
    expect(computeTipsForLines(s, linesFor(s))).toEqual([null, null]);
  });

  it("returns zero tips when the fixed tip amount is not positive", () => {
    const s = state({ products: tippableProducts([1_000, 2_000]), tip: { type: "fixed", amount: 0 } });
    expect(computeTipsForLines(s, linesFor(s))).toEqual([0, 0]);
  });
});

describe("computeTipForFreeCart", () => {
  const sellerB = { id: "seller-b", name: "Seller B", profile_url: "", avatar_url: "" };

  it("splits the fixed tip across one group for each creator", () => {
    const s = state({
      products: [
        product({ permalink: "product-a", price: 0, hasTippingEnabled: true }),
        product({ permalink: "product-b", price: 0, hasTippingEnabled: true, creator: sellerB }),
      ],
      tip: { type: "fixed", amount: 101 },
    });
    expect(computeTipForFreeCart(s, "product-a")).toBe(51);
    expect(computeTipForFreeCart(s, "product-b")).toBe(51);
  });

  it("counts a creator with several products once and matches only their first product", () => {
    const s = state({
      products: [
        product({ permalink: "first-a", price: 0, hasTippingEnabled: true }),
        product({ permalink: "second-a", price: 0, hasTippingEnabled: true }),
        product({ permalink: "product-b", price: 0, hasTippingEnabled: true, creator: sellerB }),
      ],
      tip: { type: "fixed", amount: 100 },
    });
    expect(computeTipForFreeCart(s, "first-a")).toBe(50);
    expect(computeTipForFreeCart(s, "second-a")).toBe(0);
  });

  it("returns zero when the permalink is not in the cart or the tip is not a positive fixed amount", () => {
    const products = [product({ permalink: "product-a", price: 0, hasTippingEnabled: true })];
    expect(computeTipForFreeCart(state({ products, tip: { type: "fixed", amount: 100 } }), "missing")).toBe(0);
    expect(computeTipForFreeCart(state({ products, tip: { type: "fixed", amount: 0 } }), "product-a")).toBe(0);
    expect(computeTipForFreeCart(state({ products, tip: { type: "percentage", percentage: 10 } }), "product-a")).toBe(
      0,
    );
  });
});

describe("the fields a press on Pay marks", () => {
  const withOwnField = product({
    customFields: [{ id: "field-1", type: "text", name: "Nickname", required: true, collect_per_product: false }],
  });
  const shipped = product({ requireShipping: true });
  const marks = (...fields: string[]) => ({ type: "input", errors: new Set(fields) });
  const press = (overrides: Partial<State>) => reduceCheckoutState(state(overrides), { type: "offer" }).status;

  it("marks the email and the ZIP code together with the seller's own fields", () => {
    expect(press({ products: [withOwnField], email: "", zipCode: "" })).toEqual(
      marks("customFields.field-1", "email", "zipCode"),
    );
  });

  it("marks every missing part of a shipping address, and only those", () => {
    expect(press({ products: [shipped], email: "", fullName: "", country: "", zipCode: "" })).toEqual(
      marks("email", "fullName", "country", "address", "city", "state", "zipCode"),
    );
    expect(press({ ...shippingAddress, products: [shipped], city: "" })).toEqual(marks("city"));
    expect(press({ ...shippingAddress, products: [shipped] })).toEqual({ type: "offering" });
  });

  it("marks the email of an order that costs nothing, whichever method was picked before", () => {
    const free = state({
      products: [product({ price: 0, requirePayment: false })],
      email: "",
      paymentMethod: "paypal",
    });
    if (free.surcharges.type === "loaded") free.surcharges.result.subtotal = 0;

    expect(reduceCheckoutState(free, { type: "offer" }).status).toEqual(marks("email"));
  });

  it.each(["paypal", "stripePaymentRequest"] as const)(
    "waits for the email and the address that the window of %s can bring",
    (paymentMethod) => {
      const empty = { products: [shipped], paymentMethod, email: "" };

      expect(press(empty)).toEqual({ type: "offering" });
      expect(reduceCheckoutState(state(empty), { type: "validate" }).status).toEqual({ type: "validating" });
      expect(
        reduceCheckoutState(state({ ...empty, status: { type: "starting" } }), {
          type: "set-payment-method",
          paymentMethod: { type: "not-applicable" },
        }).status,
      ).toEqual(marks("email", "address", "city", "state"));
    },
  );

  it("marks the address that an accepted offer needs before the payment starts", () => {
    const accepted = state({ products: [shipped], status: { type: "offering" } });
    expect(reduceCheckoutState(accepted, { type: "validate" }).status).toEqual(marks("address", "city", "state"));

    const refused = reduceCheckoutState(reduceCheckoutState(accepted, { type: "invalidate-checkout-payment" }), {
      type: "validate",
    });
    expect(refused.status).toEqual(marks("address", "city", "state"));
    expect(refused.resumeSubmitAfterCheckoutPayment).toBe(false);
  });
});

describe("a press on Pay while the price loads", () => {
  type Action = Parameters<typeof reduceCheckoutState>[1];

  // A checkout whose price the buyer has read.
  const settled = (overrides: Partial<State> = {}) => {
    const checkout = state(overrides);
    return reduceCheckoutState(checkout, { type: "set-value", fullName: checkout.fullName });
  };
  // The same checkout while its price is asked for again, as it is after every change of the email.
  const askedAgain = (overrides: Partial<State> = {}) => {
    const checkout = settled(overrides);
    return reduceCheckoutState(checkout, { type: "update-products", products: checkout.products });
  };
  const press = (checkout: State) => reduceCheckoutState(checkout, { type: "offer" });
  const priceArrives = (checkout: State, result: SurchargesResponse = loadedSurcharges().result) =>
    reduceCheckoutState(
      { ...checkout, surcharges: { type: "loading", requestId: 1, abort: vi.fn() } },
      { type: "surcharges-fetch-succeeded", requestId: 1, result },
    );
  const configurationArrives = (checkout: State, checkoutPayment = checkout.checkoutPayment) =>
    reduceCheckoutState(checkout, { type: "update-checkout-payment", checkoutPayment });
  const untouched = { type: "input", errors: new Set() };

  it("is kept, and the order goes on by itself once the same price is there", () => {
    const loading = askedAgain();
    expect(loading.surcharges.type).toBe("pending");
    expect(isSubmitDisabled(loading)).toBe(false);

    const held = press(loading);
    expect(held.status).toEqual(untouched);
    expect(isProcessing(held)).toBe(true);
    expect(isSubmitDisabled(held)).toBe(true);
    expect(getPayLabel(held)).toBe("Updating total…");

    const ordered = priceArrives(held);
    expect(ordered.status).toEqual({ type: "offering" });
    expect(ordered.heldPress).toBeUndefined();
  });

  it.each([
    ["higher", { tax_cents: 190 }],
    ["lower", { subtotal: 900 }],
  ])("orders nothing at a %s total, and asks for a new press", (_direction, price) => {
    const changed = priceArrives(press(askedAgain()), loadedSurcharges(price).result);
    expect(changed.status).toEqual(untouched);
    expect(changed.heldPress).toBe("priceChanged");
    expect(isProcessing(changed)).toBe(false);
    expect(isSubmitDisabled(changed)).toBe(false);

    const ordered = press(changed);
    expect(ordered.status).toEqual({ type: "offering" });
    expect(ordered.heldPress).toBeUndefined();

    // The notice is about the total on screen, so it leaves with it.
    const next = reduceCheckoutState(changed, { type: "update-products", products: changed.products });
    expect(next.heldPress).toBeUndefined();
    expect(priceArrives(press(next), loadedSurcharges(price).result).status).toEqual({ type: "offering" });
  });

  it("compares the amount in the buyer's own currency, not the token that carries it", () => {
    const quoted = (token: string, total: number): SurchargesResponse => ({
      ...loadedSurcharges().result,
      buyer_currency_quote: {
        token,
        currency: "cad",
        canonical_total_cents: 1_000,
        presentment_total_cents: total,
        rate: total / 1_000,
        subunit_to_unit: 100,
        expires_at: "2999-01-01T00:00:00Z",
        line_allocations: [
          {
            permalink: "product-a",
            price_cents: total,
            tip_cents: 0,
            tax_cents: 0,
            shipping_cents: 0,
            total_cents: total,
          },
        ],
      },
    });
    const held = press(
      askedAgain({
        checkoutPayment: buyerCurrencyPresentmentPaymentElementConfig,
        surcharges: { type: "loaded", result: quoted("first", 1_400) },
      }),
    );

    expect(priceArrives(held, quoted("second", 1_400)).status).toEqual({ type: "offering" });
    expect(priceArrives(held, quoted("second", 1_410)).heldPress).toBe("priceChanged");
    expect(priceArrives(held).heldPress).toBe("priceChanged");
  });

  it("is kept for a free order too, which asks for no ZIP code", () => {
    const surcharges = loadedSurcharges({ subtotal: 0 });
    const held = press(
      askedAgain({ products: [product({ price: 0, requirePayment: false })], zipCode: "", surcharges }),
    );
    expect(getPayLabel(held)).toBe("Processing...");
    expect(priceArrives(held, surcharges.result).status).toEqual({ type: "offering" });
  });

  it("marks what the form misses at once, and then waits for nothing", () => {
    const refused = press(askedAgain({ email: "", zipCode: "" }));
    expect(refused.status).toEqual({ type: "input", errors: new Set(["email", "zipCode"]) });
    expect(refused.validationFailedCount).toBe(1);
    expect(isProcessing(refused)).toBe(false);
    expect(priceArrives(refused).status).toEqual(refused.status);
  });

  it("waits for the price and the payment form of an edited cart, whichever comes first", () => {
    const edited = reduceCheckoutState(askedAgain(), { type: "invalidate-checkout-payment" });
    expect(isSubmitDisabled(edited)).toBe(false);
    const held = press(edited);

    const priced = priceArrives(held);
    expect(isProcessing(priced)).toBe(true);
    expect(priced.status).toEqual(untouched);
    expect(configurationArrives(priced).status).toEqual({ type: "offering" });

    const configured = configurationArrives(held);
    expect(isProcessing(configured)).toBe(true);
    expect(configured.status).toEqual(untouched);
    expect(priceArrives(configured).status).toEqual({ type: "offering" });
  });

  describe("on an edited cart whose payment form is still to come", () => {
    const edited = () => reduceCheckoutState(askedAgain(), { type: "invalidate-checkout-payment" });
    const newPrice = loadedSurcharges({ subtotal: 2_000 }).result;

    it("goes on at the new total when that was on screen at the press", () => {
      const held = press(priceArrives(edited(), newPrice));
      expect(isProcessing(held)).toBe(true);
      expect(held.status).toEqual(untouched);
      expect(configurationArrives(held).status).toEqual({ type: "offering" });
    });

    it("orders nothing at the total from before the edit when the new one was on screen at the press", () => {
      const held = press(priceArrives(edited(), newPrice));
      // The server can change the cart with its answer.
      const repriced = reduceCheckoutState(held, { type: "update-products", products: held.products });
      const changed = priceArrives(configurationArrives(repriced));
      expect(changed.status).toEqual(untouched);
      expect(changed.heldPress).toBe("priceChanged");
    });

    it("orders nothing at a new total that came after the press", () => {
      const held = priceArrives(press(edited()), newPrice);
      expect(isProcessing(held)).toBe(true);
      const changed = configurationArrives(held);
      expect(changed.status).toEqual(untouched);
      expect(changed.heldPress).toBe("priceChanged");
    });
  });

  it("orders nothing when the payment form was replaced meanwhile, since the card in it is gone", () => {
    const held = press(reduceCheckoutState(askedAgain(), { type: "invalidate-checkout-payment" }));
    const replaced = configurationArrives(priceArrives(held), paymentElementClientConfirmConfig);
    expect(replaced.status).toEqual(untouched);
    expect(replaced.warning).toBe(PAYMENT_FORM_CHANGED_MESSAGE);
    expect(isProcessing(replaced)).toBe(false);
  });

  it.each<[string, Action]>([
    ["the buyer edits the cart", { type: "invalidate-checkout-payment" }],
    ["the checkout is cancelled", { type: "cancel" }],
    ["the price cannot be loaded", { type: "surcharges-fetch-failed", requestId: 1 }],
    ["the server cannot say how the cart is paid", { type: "checkout-payment-refresh-failed" }],
  ])("is dropped when %s", (_reason, action) => {
    const held = press(askedAgain());
    const loading: State = { ...held, surcharges: { type: "loading", requestId: 1, abort: vi.fn() } };
    const dropped = reduceCheckoutState(loading, action);
    expect(isProcessing(dropped)).toBe(false);
    expect(configurationArrives(priceArrives(dropped)).status).toEqual(untouched);
  });

  it("turns Pay off when the server cannot say how the edited cart is paid", () => {
    const held = press(reduceCheckoutState(askedAgain(), { type: "invalidate-checkout-payment" }));
    const failed = priceArrives(reduceCheckoutState(held, { type: "checkout-payment-refresh-failed" }));
    expect(isProcessing(failed)).toBe(false);
    expect(isSubmitDisabled(failed)).toBe(true);
    expect(press(failed).heldPress).toBeUndefined();
  });

  it("asks for a price that failed again, and goes on with it", () => {
    const held = press({ ...settled(), surcharges: { type: "error" } });
    expect(held.surcharges).toEqual({ type: "pending" });
    expect(isProcessing(held)).toBe(true);
    expect(priceArrives(held).status).toEqual({ type: "offering" });
  });

  it("does not open the window of a payment method that was picked while it waited", () => {
    const held = reduceCheckoutState(press(askedAgain()), { type: "set-value", paymentElementType: "link" });
    const priced = priceArrives(held);
    expect(priced.status).toEqual(untouched);
    expect(isSubmitDisabled(priced)).toBe(false);
  });

  describe("is not taken, and Pay is off", () => {
    it.each<[string, () => State]>([
      ["before the first price", () => state({ surcharges: { type: "pending" } })],
      ["with PayPal", () => askedAgain({ paymentMethod: "paypal" })],
      ["with a wallet of the browser", () => askedAgain({ paymentMethod: "stripePaymentRequest" })],
      ["with Apple Pay", () => askedAgain({ paymentElementType: "apple_pay" })],
      ["with Google Pay", () => askedAgain({ paymentElementType: "google_pay" })],
      ["with Link", () => askedAgain({ paymentElementType: "link" })],
      ["while an accepted offer waits to go on", () => ({ ...askedAgain(), resumeSubmitAfterCheckoutPayment: true })],
      [
        "after the price in the buyer's currency ran out",
        () => ({ ...askedAgain(), warning: BUYER_CURRENCY_QUOTE_REFRESH_MESSAGE }),
      ],
      [
        "where nothing ships to the address",
        () => ({ ...settled(), surcharges: { type: "shipping-unavailable", message: "Not to your country." } }),
      ],
      [
        "on the manage page of a membership",
        () => askedAgain({ checkoutPayment: { ...cardElementConfig, fallback_reason: "not_checkout" } }),
      ],
    ])("%s", (_case, build) => {
      const checkout = build();
      expect(isSubmitDisabled(checkout)).toBe(true);
      expect(isProcessing(press(checkout))).toBe(false);
    });
  });
});

describe("counting submits refused by client-side validation", () => {
  const requiredFieldProduct = product({
    customFields: [{ id: "field-1", type: "text", name: "Nickname", required: true, collect_per_product: false }],
  });

  it("flags the unmet required custom field and counts the refused Pay click", () => {
    const refused = reduceCheckoutState(state({ products: [requiredFieldProduct] }), { type: "offer" });

    expect(refused.status).toEqual({ type: "input", errors: new Set(["customFields.field-1"]) });
    expect(refused.validationFailedCount).toBe(1);
  });

  it("counts every refused Pay click, so a repeat click re-triggers the feedback", () => {
    const first = reduceCheckoutState(state({ products: [requiredFieldProduct] }), { type: "offer" });
    const second = reduceCheckoutState(first, { type: "offer" });

    expect(second.validationFailedCount).toBe(2);
  });

  it("does not count a submit that passes validation", () => {
    const accepted = reduceCheckoutState(
      state({ products: [requiredFieldProduct], customFieldValues: { "field-1": "gum" } }),
      { type: "offer" },
    );

    expect(accepted.status).toEqual({ type: "offering" });
    expect(accepted.validationFailedCount).toBe(0);
  });

  it("does not count fixing a flagged field", () => {
    const refused = reduceCheckoutState(state({ products: [requiredFieldProduct] }), { type: "offer" });
    const fixed = reduceCheckoutState(refused, { type: "set-custom-field", key: "field-1", value: "gum" });

    expect(fixed.status).toEqual({ type: "input", errors: new Set() });
    expect(fixed.validationFailedCount).toBe(1);
  });

  it("counts a refused offer-pipeline validate, whose errors flag the cross-sold product's fields", () => {
    const stale = reduceCheckoutState(state({ products: [requiredFieldProduct], status: { type: "offering" } }), {
      type: "invalidate-checkout-payment",
    });

    const refused = reduceCheckoutState(stale, { type: "validate" });

    expect(refused.status).toEqual({ type: "input", errors: new Set(["customFields.field-1"]) });
    expect(refused.validationFailedCount).toBe(1);
  });

  it("counts a validation failure at the set-payment-method stage", () => {
    const refused = reduceCheckoutState(state({ email: "", status: { type: "starting" } }), {
      type: "set-payment-method",
      paymentMethod: { type: "not-applicable" },
    });

    expect(refused.status).toEqual({ type: "input", errors: new Set(["email"]) });
    expect(refused.validationFailedCount).toBe(1);
  });
});

describe("paymentMethodTypesForMountCurrency", () => {
  it("keeps MB WAY only on a EUR mount within Stripe's transaction window", () => {
    const methods = {
      payment_method_types: ["card", "link", "mb_way"],
      payment_method_max_amount_cents: { mb_way: 5_000_00 },
      payment_method_min_amount_cents: { mb_way: 50 },
    };

    expect(paymentMethodTypesForMountCurrency(methods, "eur", 49)).toEqual(["card", "link"]);
    expect(paymentMethodTypesForMountCurrency(methods, "eur", 50)).toEqual(["card", "link", "mb_way"]);
    expect(paymentMethodTypesForMountCurrency(methods, "eur", 5_000_00)).toEqual(["card", "link", "mb_way"]);
    expect(paymentMethodTypesForMountCurrency(methods, "eur", 5_000_01)).toEqual(["card", "link"]);
    expect(paymentMethodTypesForMountCurrency(methods, "usd", 50)).toEqual(["card", "link"]);
  });

  describe("with Klarna's amount window", () => {
    const klarna = {
      payment_method_types: ["card", "link", "klarna"],
      payment_method_max_amount_cents: { klarna: 4_000_00 },
      payment_method_min_amount_cents: { klarna: 1_00 },
    };

    it("drops Klarna outside the window and keeps it inside or while the amount is unknown", () => {
      expect(paymentMethodTypesForMountCurrency(klarna, "usd", 99)).toEqual(["card", "link"]);
      expect(paymentMethodTypesForMountCurrency(klarna, "usd", 4_000_01)).toEqual(["card", "link"]);
      expect(paymentMethodTypesForMountCurrency(klarna, "usd", 1_00)).toEqual(["card", "link", "klarna"]);
      expect(paymentMethodTypesForMountCurrency(klarna, "usd", 4_000_00)).toEqual(["card", "link", "klarna"]);
      expect(paymentMethodTypesForMountCurrency(klarna, "usd", null)).toEqual(["card", "link", "klarna"]);
    });
  });

  const listedEur = {
    payment_method_types: ["card", "link", "ideal", "bancontact"],
    inr_local_methods: ["upi"],
  };

  it("keeps iDEAL on an EUR mount and drops it on a CAD remount", () => {
    expect(paymentMethodTypesForMountCurrency(listedEur, "eur", null)).toEqual(["card", "link", "ideal", "bancontact"]);
    expect(paymentMethodTypesForMountCurrency(listedEur, "cad", null)).toEqual(["card", "link"]);
  });

  it("keeps Multibanco only on EUR and inside its voucher amount window", () => {
    const multibanco = {
      payment_method_types: ["card", "link", "multibanco"],
      payment_method_min_amount_cents: { multibanco: 50 },
      payment_method_max_amount_cents: { multibanco: 99_999_00 },
    };

    expect(paymentMethodTypesForMountCurrency(multibanco, "eur", 49)).toEqual(["card", "link"]);
    expect(paymentMethodTypesForMountCurrency(multibanco, "eur", 50)).toEqual(["card", "link", "multibanco"]);
    expect(paymentMethodTypesForMountCurrency(multibanco, "eur", 99_999_00)).toEqual(["card", "link", "multibanco"]);
    expect(paymentMethodTypesForMountCurrency(multibanco, "eur", 99_999_01)).toEqual(["card", "link"]);
    expect(paymentMethodTypesForMountCurrency(multibanco, "usd", null)).toEqual(["card", "link"]);
  });

  it("adds UPI only after an INR remount and drops Cash App", () => {
    const usdMount = {
      payment_method_types: ["card", "link", "cashapp"],
      inr_local_methods: ["upi"],
    };

    expect(paymentMethodTypesForMountCurrency(usdMount, "usd", null)).toEqual(["card", "link", "cashapp"]);
    expect(paymentMethodTypesForMountCurrency(usdMount, "inr", null)).toEqual(["card", "link", "upi"]);
  });

  describe("with a server-provided UPI amount cap", () => {
    const payment_method_max_amount_cents = { upi: 100_000_00 };
    const usdRemount = {
      payment_method_types: ["card", "link"],
      inr_local_methods: ["upi"],
      payment_method_max_amount_cents,
    };
    const inrListed = { payment_method_types: ["card", "link", "upi"], payment_method_max_amount_cents };

    it("keeps UPI up to the cap and drops it above, whether listed directly or added on the INR remount", () => {
      expect(paymentMethodTypesForMountCurrency(usdRemount, "inr", 100_000_00)).toEqual(["card", "link", "upi"]);
      expect(paymentMethodTypesForMountCurrency(usdRemount, "inr", 100_000_01)).toEqual(["card", "link"]);
      expect(paymentMethodTypesForMountCurrency(inrListed, "inr", 100_000_00)).toEqual(["card", "link", "upi"]);
      expect(paymentMethodTypesForMountCurrency(inrListed, "inr", 191_948_00)).toEqual(["card", "link"]);
    });

    it("keeps UPI while the amount is not yet known", () => {
      expect(paymentMethodTypesForMountCurrency(inrListed, "inr", null)).toEqual(["card", "link", "upi"]);
    });
  });
});

describe("getPaymentSplit", () => {
  it("renders the server's charge-today and commission balance", () => {
    expect(
      getPaymentSplit({
        total: 19_200,
        serverChargeTotal: 9_600,
        serverCommissionCompletionTotal: 9_600,
        commissionCompletionTotal: 8_000,
        futureInstallmentsTotal: 0,
        hasPreorder: false,
      }),
    ).toEqual({ today: 9_600, completion: 9_600, futureInstallments: 0 });
  });

  it("puts the tax of the later installments in their own amount", () => {
    expect(
      getPaymentSplit({
        total: 1_055,
        serverChargeTotal: 352,
        serverCommissionCompletionTotal: 0,
        commissionCompletionTotal: 0,
        futureInstallmentsTotal: 666,
        hasPreorder: false,
      }),
    ).toEqual({ today: 352, completion: 0, futureInstallments: 703 });
  });

  it("splits a cart with a commission and an installment plan into amounts that add up to the total", () => {
    expect(
      getPaymentSplit({
        total: 20_255,
        serverChargeTotal: 9_952,
        serverCommissionCompletionTotal: 9_600,
        commissionCompletionTotal: 8_000,
        futureInstallmentsTotal: 666,
        hasPreorder: false,
      }),
    ).toEqual({ today: 9_952, completion: 9_600, futureInstallments: 703 });
  });

  it("falls back to the untaxed split without the server amounts", () => {
    expect(
      getPaymentSplit({
        total: 19_200,
        serverChargeTotal: null,
        serverCommissionCompletionTotal: null,
        commissionCompletionTotal: 8_000,
        futureInstallmentsTotal: 0,
        hasPreorder: false,
      }),
    ).toEqual({ today: 11_200, completion: 8_000, futureInstallments: 0 });
    expect(
      getPaymentSplit({
        total: 1_055,
        serverChargeTotal: null,
        serverCommissionCompletionTotal: null,
        commissionCompletionTotal: 0,
        futureInstallmentsTotal: 666,
        hasPreorder: false,
      }),
    ).toEqual({ today: 389, completion: 0, futureInstallments: 666 });
  });

  it("keeps the untaxed split when the cart also holds a preorder", () => {
    expect(
      getPaymentSplit({
        total: 20_000,
        serverChargeTotal: 8_000,
        serverCommissionCompletionTotal: 8_000,
        commissionCompletionTotal: 8_000,
        futureInstallmentsTotal: 0,
        hasPreorder: true,
      }),
    ).toEqual({ today: 12_000, completion: 8_000, futureInstallments: 0 });
  });
});

describe("canUsePaypalOneTimeOrder", () => {
  const nativeProduct = (overrides: Partial<Product> = {}) =>
    product({ supportsPaypal: "native", paypalOrderMerchantId: "SELLER", ...overrides });
  const nativeCart = (overrides: Partial<State> = {}) => state({ products: [nativeProduct()], ...overrides });

  it("allows a single native PayPal product paid in full at its listed price", () => {
    expect(canUsePaypalOneTimeOrder(nativeCart())).toBe(true);
  });

  it("keeps the saved-agreement flow for carts needing a saved instrument or a later charge", () => {
    const ineligible: Partial<Product>[] = [
      { quantity: 2 },
      // PayPal orders settle in USD; a listing in another currency keeps the agreement flow.
      { listedCurrency: "eur" },
      { paypalOrderMerchantId: null },
      { requireShipping: true },
      { recurrence: "monthly" },
      { subscription_id: "sub_123" },
      { payInInstallments: true },
      { isPreorder: true },
      { hasFreeTrial: true },
      { nativeType: "commission" },
    ];
    for (const overrides of ineligible) {
      expect(canUsePaypalOneTimeOrder(state({ products: [nativeProduct(overrides)] }))).toBe(false);
    }
  });

  it("keeps the saved-agreement flow when checkout adds something the order cannot see", () => {
    expect(canUsePaypalOneTimeOrder(nativeCart({ vatId: "DE123456789" }))).toBe(false);
    expect(
      canUsePaypalOneTimeOrder(
        state({ products: [nativeProduct({ hasTippingEnabled: true })], tip: { type: "percentage", percentage: 10 } }),
      ),
    ).toBe(false);
    expect(canUsePaypalOneTimeOrder(nativeCart({ products: [nativeProduct({ discountCode: "SAVE10" })] }))).toBe(false);
    expect(canUsePaypalOneTimeOrder(nativeCart({ products: [nativeProduct({ affiliateId: "aff_1" })] }))).toBe(false);
    expect(canUsePaypalOneTimeOrder(nativeCart({ products: [nativeProduct({ recommended_by: "discover" })] }))).toBe(
      false,
    );
    expect(canUsePaypalOneTimeOrder(nativeCart({ surcharges: { type: "pending" } }))).toBe(false);
  });

  it("keeps the saved-agreement flow for a taxed sale", () => {
    const base = state();
    if (base.surcharges.type !== "loaded") throw new Error("expected loaded surcharges");
    const taxed = state({
      products: [nativeProduct()],
      surcharges: { type: "loaded", result: { ...base.surcharges.result, tax_cents: 190 } },
    });

    expect(canUsePaypalOneTimeOrder(taxed)).toBe(false);
  });

  it("keeps the saved-agreement flow when the listed price includes the tax", () => {
    const base = state();
    if (base.surcharges.type !== "loaded") throw new Error("expected loaded surcharges");
    const price = nativeProduct().price;
    // The order would match the total here, but it cannot tell Gumroad's tax from the seller's money.
    const taxed = state({
      products: [nativeProduct()],
      surcharges: {
        type: "loaded",
        result: { ...base.surcharges.result, subtotal: price, tax_included_cents: 167 },
      },
    });

    expect(getChargeTodayPrice(taxed)).toBe(price);
    expect(canUsePaypalOneTimeOrder(taxed)).toBe(false);
  });

  it("keeps the saved-agreement flow when the quoted charge includes more than price and tax", () => {
    const base = state();
    if (base.surcharges.type !== "loaded") throw new Error("expected loaded surcharges");
    const surcharged = state({
      products: [nativeProduct()],
      surcharges: { type: "loaded", result: { ...base.surcharges.result, charge_canonical_total_cents: 1_050 } },
    });

    expect(canUsePaypalOneTimeOrder(surcharged)).toBe(false);
  });

  it("keeps the saved-agreement flow for a free cart", () => {
    expect(canUsePaypalOneTimeOrder(state({ products: [nativeProduct({ price: 0 })] }))).toBe(false);
  });

  it("keeps the saved-agreement flow for a cart that is not native PayPal or not a single product", () => {
    expect(canUsePaypalOneTimeOrder(state({ products: [product({ supportsPaypal: "braintree" })] }))).toBe(false);
    expect(canUsePaypalOneTimeOrder(state({ products: [nativeProduct(), nativeProduct()] }))).toBe(false);
    expect(canUsePaypalOneTimeOrder(state({ products: [] }))).toBe(false);
  });
});

describe("the pass from the card setup", () => {
  it("is dropped when the CAPTCHA has to run again", () => {
    const paymentMethod = { type: "saved" } as const;
    const finished = state({ status: { type: "finished", paymentMethod, recaptchaPass: "pass" } });

    expect(reduceCheckoutState(finished, { type: "remint-recaptcha" }).status).toEqual({
      type: "captcha",
      paymentMethod,
    });
  });
});

describe("loadSurcharges", () => {
  const sentProducts = (overrides: Partial<State>) => {
    vi.mocked(getSurcharges).mockClear();
    void loadSurcharges(state(overrides));
    return vi.mocked(getSurcharges).mock.calls[0]?.[0].products;
  };

  it("sends the listed price after discounts, which the server prices the line from", () => {
    expect(sentProducts({ products: [product({ price: 1_350, listedChargePriceCents: 1_200, quantity: 2 })] })).toEqual(
      [expect.objectContaining({ price: 1_350, listed_line_price_cents: 1_200, quantity: 2 })],
    );
  });

  it("sends the listed price before the discount only for a line that has one", () => {
    const [discounted, full] =
      sentProducts({
        products: [
          product({ listedPriceCents: 1_500, listedChargePriceCents: 1_200, pageRateToken: "signed" }),
          product({ listedPriceCents: 1_500, listedChargePriceCents: 1_500 }),
        ],
      }) ?? [];

    expect(discounted).toMatchObject({ listed_line_price_cents: 1_200, undiscounted_line_price_cents: 1_500 });
    expect(discounted).toHaveProperty("page_rate_token", "signed");
    expect(full).not.toHaveProperty("undiscounted_line_price_cents");
  });

  it("sends no listed price for a free trial, which charges nothing now", () => {
    const [line] = sentProducts({ products: [product({ hasFreeTrial: true, listedChargePriceCents: 1_200 })] }) ?? [];

    expect(line).toMatchObject({ price: 0 });
    expect(line).not.toHaveProperty("listed_line_price_cents");
  });
});
