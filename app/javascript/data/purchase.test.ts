import { type Stripe } from "@stripe/stripe-js";
import { describe, expect, it, vi } from "vitest";

import {
  type CardPaymentMethodParams,
  type PaymentRequestPaymentMethodParams,
  type ReusablePayPalNativePaymentMethodParams,
  type StripeErrorParams,
} from "$app/data/payment_method_params";
import {
  confirmLineItem,
  createPurchasesRequestData,
  getPaymentDetailsSource,
  type PurchaseLineItemPayload,
  type PurchasePaymentMethod,
  type StartCartPurchaseRequestPayload,
} from "$app/data/purchase";
import { cast } from "$app/utils/cast";
import { request } from "$app/utils/request";
import { getStripeInstance } from "$app/utils/stripe_loader";

vi.mock("$app/utils/request", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/utils/request")>()),
  request: vi.fn(),
}));
vi.mock("$app/utils/stripe_loader", () => ({ getStripeInstance: vi.fn(), getConnectedAccountStripeInstance: vi.fn() }));
vi.stubGlobal("Routes", { confirm_purchase_path: (id: string) => `/purchases/${id}/confirm` });

const cardParams: CardPaymentMethodParams = {
  status: "success",
  type: "card",
  reusable: false,
  stripe_payment_method_id: "pm_123",
  card_country: "US",
  card_country_source: "stripe",
};

const paymentRequestParams: PaymentRequestPaymentMethodParams = {
  status: "success",
  type: "payment-request",
  reusable: false,
  stripe_payment_method_id: "pm_456",
  card_country: "US",
  card_country_source: "stripe",
  email: "buyer@example.com",
  zip_code: "10001",
  wallet_type: "apple_pay",
};

const paypalParams: ReusablePayPalNativePaymentMethodParams = {
  status: "success",
  type: "paypal-native",
  reusable: true,
  billingToken: "BA-TOKEN",
  billing_agreement_id: "BA-123",
  visual: "buyer@example.com",
  card_country: "US",
};

const stripeErrorParams: StripeErrorParams = {
  status: "error",
  stripe_error: { type: "validation_error", message: "Card details are incomplete." },
};

const cardPaymentMethod: PurchasePaymentMethod = {
  type: "new",
  cardParamsResult: { type: "cc", cardParams, keepOnFile: false, zipCode: null },
};

describe("getPaymentDetailsSource", () => {
  it("reports payment_element for a new card collected via the Payment Element", () => {
    expect(getPaymentDetailsSource(cardPaymentMethod, true)).toBe("payment_element");
  });

  it("reports card_element for a new card collected via the CardElement", () => {
    expect(getPaymentDetailsSource(cardPaymentMethod, false)).toBe("card_element");
  });

  it("reports payment_request for a wallet payment regardless of the element flag", () => {
    const walletPaymentMethod: PurchasePaymentMethod = {
      type: "new",
      cardParamsResult: { type: "cc-payment-request", cardParams: paymentRequestParams },
    };
    expect(getPaymentDetailsSource(walletPaymentMethod, true)).toBe("payment_request");
  });

  it("reports saved_payment_method for a stored card", () => {
    expect(getPaymentDetailsSource({ type: "saved" }, false)).toBe("saved_payment_method");
  });

  it("reports the element surface for a failed card creation so failed attempts are still recorded", () => {
    const erroredPaymentMethod: PurchasePaymentMethod = {
      type: "new",
      cardParamsResult: { type: "error", cardParams: stripeErrorParams },
    };
    expect(getPaymentDetailsSource(erroredPaymentMethod, true)).toBe("payment_element");
    expect(getPaymentDetailsSource(erroredPaymentMethod, false)).toBe("card_element");
  });

  it("reports nothing for PayPal, which is outside the Stripe payment-flow dimensions", () => {
    const paypalPaymentMethod: PurchasePaymentMethod = {
      type: "new",
      cardParamsResult: { type: "paypal", cardParams: paypalParams, keepOnFile: false },
    };
    expect(getPaymentDetailsSource(paypalPaymentMethod, false)).toBeNull();
  });

  it("reports nothing when there is no applicable payment method", () => {
    expect(getPaymentDetailsSource({ type: "not-applicable" }, true)).toBeNull();
  });

  it("reports payment_element for a client-confirm card, which always uses the Payment Element", () => {
    const clientConfirmPaymentMethod: PurchasePaymentMethod = {
      type: "payment-element-client-confirm",
      confirmationTokenId: "ctoken_123",
      cardCountry: "US",
      walletType: null,
      mountCurrency: "usd",
      methodListToken: null,
      selectedMethodType: "card",
      keepOnFile: false,
    };
    expect(getPaymentDetailsSource(clientConfirmPaymentMethod, true)).toBe("payment_element");
    expect(getPaymentDetailsSource(clientConfirmPaymentMethod, false)).toBe("payment_element");
  });
});

describe("createPurchasesRequestData wallet_type threading", () => {
  const payloadWith = (paymentMethod: PurchasePaymentMethod): StartCartPurchaseRequestPayload => ({
    paymentMethod,
    email: "buyer@example.com",
    fullName: "Buyer",
    zipCode: "10001",
    state: "NY",
    shippingInfo: null,
    taxCountryElection: null,
    vatId: null,
    giftInfo: null,
    eventAttributes: { plugins: null, friend: null, locale: "en-US" },
    lineItems: [],
    recaptchaResponse: null,
    usedStripePaymentElement: true,
    buyerCurrencyQuote: null,
    directListedAmountToken: null,
  });

  it("sends the displayed card ID only when the buyer selects the saved card", () => {
    const saved = { ...payloadWith({ type: "saved" }), savedCardId: "displayed" };
    const other = { ...payloadWith({ type: "not-applicable" }), savedCardId: "displayed" };

    expect(createPurchasesRequestData(saved, {})).toHaveProperty("saved_card_id", "displayed");
    expect(createPurchasesRequestData(other, {})).not.toHaveProperty("saved_card_id");
  });

  it("sends wallet_type for a wallet that paid through the server-confirm Payment Element", () => {
    const data = createPurchasesRequestData(
      payloadWith({
        type: "new",
        cardParamsResult: {
          type: "cc",
          keepOnFile: false,
          zipCode: null,
          cardParams: {
            ...cardParams,
            wallet: { type: "apple_pay", billingAddress: { country: "US", postal_code: "10001", state: "NY" } },
          },
        },
      }),
      {},
    );

    expect(data.wallet_type).toBe("apple_pay");
    expect(data.payment_details_source).toBe("payment_element");
  });

  it("sends wallet_type for a wallet that paid through the client-confirm lane", () => {
    const data = createPurchasesRequestData(
      payloadWith({
        type: "payment-element-client-confirm",
        confirmationTokenId: "ctoken_123",
        cardCountry: "US",
        walletType: "google_pay",
        mountCurrency: "usd",
        methodListToken: null,
        selectedMethodType: "card",
        keepOnFile: false,
      }),
      {},
    );

    expect(data.wallet_type).toBe("google_pay");
    expect(data.payment_details_source).toBe("payment_element");
  });

  // The token never leaving the browser silently re-enables gumroad-private#1528, so both the
  // presence and the absence branch are pinned.
  it("sends the mounted method-list token on the client-confirm lane", () => {
    const data = createPurchasesRequestData(
      payloadWith({
        type: "payment-element-client-confirm",
        confirmationTokenId: "ctoken_123",
        cardCountry: "GR",
        walletType: null,
        mountCurrency: "usd",
        methodListToken: "signed-method-list-token",
        selectedMethodType: "card",
        keepOnFile: false,
      }),
      {},
    );

    expect(data.payment_method_list_token).toBe("signed-method-list-token");
    expect(data.payment_element_mount_currency).toBe("usd");
  });

  it.each([true, false])("sends the save-card choice on the client-confirm path (%s)", (keepOnFile) => {
    const data = createPurchasesRequestData(
      payloadWith({
        type: "payment-element-client-confirm",
        confirmationTokenId: "ctoken_123",
        cardCountry: "GR",
        walletType: null,
        mountCurrency: "usd",
        methodListToken: null,
        selectedMethodType: "card",
        keepOnFile,
      }),
      {},
    );

    expect(data.save_card).toBe(keepOnFile);
  });

  it("sends no method-list token when the page mounted without one", () => {
    const data = createPurchasesRequestData(
      payloadWith({
        type: "payment-element-client-confirm",
        confirmationTokenId: "ctoken_123",
        cardCountry: "GR",
        walletType: null,
        mountCurrency: "usd",
        methodListToken: null,
        selectedMethodType: "card",
        keepOnFile: false,
      }),
      {},
    );

    expect(data.payment_method_list_token).toBeUndefined();
  });

  it("sends the signed direct-listed amount token that mounted the Payment Element", () => {
    const data = createPurchasesRequestData(
      { ...payloadWith({ type: "not-applicable" }), directListedAmountToken: "signed-amount-token" },
      {},
    );

    expect(data.direct_listed_amount_token).toBe("signed-amount-token");
  });

  it("sends no wallet_type for a plain card through the Payment Element", () => {
    const data = createPurchasesRequestData(
      payloadWith({ type: "new", cardParamsResult: { type: "cc", cardParams, keepOnFile: false, zipCode: null } }),
      {},
    );

    expect(data).not.toHaveProperty("wallet_type");
  });

  it("sends hide_gifter when the buyer chose to stay anonymous to the recipient", () => {
    const data = createPurchasesRequestData(
      {
        ...payloadWith({ type: "not-applicable" }),
        giftInfo: { gifteeEmail: "giftee@example.com", giftNote: "Happy birthday!", hideGifter: true },
      },
      {},
    );

    expect(data.giftee_email).toBe("giftee@example.com");
    expect(data.hide_gifter).toBe(true);
  });

  it("sends hide_gifter false when the buyer did not opt in", () => {
    const data = createPurchasesRequestData(
      {
        ...payloadWith({ type: "not-applicable" }),
        giftInfo: { gifteeEmail: "giftee@example.com", giftNote: "" },
      },
      {},
    );

    expect(data.hide_gifter).toBe(false);
  });

  // Buyer-currency presentment: an eligible wallet purchase must carry the quote token, or the
  // charge silently falls back to canonical USD and the buyer is charged a total that isn't the
  // one their wallet sheet showed. Pinned per lane because the two lanes build their params
  // through different branches of createPurchasesRequestData.
  describe("with a buyer-currency quote", () => {
    const walletPayloadWithQuote = (paymentMethod: PurchasePaymentMethod) => ({
      ...payloadWith(paymentMethod),
      buyerCurrencyQuote: "quote-token-abc",
    });

    it("sends the quote token alongside a server-confirm element wallet payment", () => {
      const data = createPurchasesRequestData(
        walletPayloadWithQuote({
          type: "new",
          cardParamsResult: {
            type: "cc",
            keepOnFile: false,
            zipCode: null,
            cardParams: {
              ...cardParams,
              wallet: { type: "apple_pay", billingAddress: { country: "US", postal_code: "10001", state: "NY" } },
            },
          },
        }),
        {},
      );

      expect(data.buyer_currency_quote).toBe("quote-token-abc");
      expect(data.wallet_type).toBe("apple_pay");
      expect(data.payment_details_source).toBe("payment_element");
    });

    it("sends the quote token alongside a client-confirm wallet payment", () => {
      const data = createPurchasesRequestData(
        walletPayloadWithQuote({
          type: "payment-element-client-confirm",
          confirmationTokenId: "ctoken_123",
          cardCountry: "US",
          walletType: "google_pay",
          mountCurrency: "usd",
          methodListToken: null,
          selectedMethodType: "card",
          keepOnFile: false,
        }),
        {},
      );

      expect(data.buyer_currency_quote).toBe("quote-token-abc");
      expect(data.wallet_type).toBe("google_pay");
      expect(data.payment_details_source).toBe("payment_element");
    });
  });
});

describe("createPurchasesRequestData zip_code mapping", () => {
  const payloadWith = (overrides: Partial<StartCartPurchaseRequestPayload>): StartCartPurchaseRequestPayload => ({
    paymentMethod: {
      type: "new",
      cardParamsResult: { type: "cc", keepOnFile: false, zipCode: null, cardParams },
    },
    email: "buyer@example.com",
    fullName: "Buyer",
    zipCode: null,
    state: null,
    shippingInfo: null,
    taxCountryElection: null,
    vatId: null,
    giftInfo: null,
    eventAttributes: { plugins: null, friend: null, locale: "en-US" },
    lineItems: [],
    recaptchaResponse: null,
    usedStripePaymentElement: true,
    buyerCurrencyQuote: null,
    directListedAmountToken: null,
    ...overrides,
  });

  // A digital checkout has no shippingInfo, so the top-level zipCode is the only carrier for the
  // buyer's postal code. Spain needs it: a 35xxx/38xxx/51xxx/52xxx code is what exempts the buyer
  // from VAT, and the surcharge quote already priced the order with it.
  const purchaseFor = (overrides: Partial<StartCartPurchaseRequestPayload>) => {
    const purchase: Record<string, unknown> = {};
    createPurchasesRequestData(payloadWith(overrides), purchase);
    return purchase;
  };

  it("carries a Spanish buyer's postal code into the purchase for a non-shipping purchase", () => {
    expect(purchaseFor({ taxCountryElection: "ES", zipCode: "35001" }).zip_code).toBe("35001");
  });

  it("still carries a US buyer's postal code into the purchase", () => {
    expect(purchaseFor({ taxCountryElection: "US", zipCode: "10001" }).zip_code).toBe("10001");
  });

  it("does not invent a postal code for a country with no postal-code rule", () => {
    expect(purchaseFor({ taxCountryElection: "DE", zipCode: "10115" }).zip_code).toBeUndefined();
  });

  // An empty string would win over the geoip fallback (`zip_code ||= geoip.postal_code`), so a
  // Spain purchase with no code typed must leave the field unset rather than blank.
  it("leaves a Spain purchase with no postal code unset", () => {
    expect(purchaseFor({ taxCountryElection: "ES", zipCode: null }).zip_code).toBeUndefined();
    expect(purchaseFor({ taxCountryElection: "ES", zipCode: "" }).zip_code).toBeUndefined();
  });

  it("tells the server which lines were shown with the tax inside the price", () => {
    const lineItem: PurchaseLineItemPayload = {
      permalink: "abc",
      uid: "abc ",
      isMultiBuy: false,
      isPreorder: false,
      isRental: false,
      perceivedPriceCents: 1000,
      priceCents: 1000,
      tipCents: null,
      quantity: 1,
      priceRangeUnit: null,
      priceId: null,
      payInInstallments: false,
      perceivedFreeTrialDuration: null,
      variants: [],
      callStartTime: null,
      discountCode: null,
      recommendedBy: null,
      recommenderModelName: null,
      affiliateId: null,
      customFields: [],
      urlParameters: {},
      referrer: "",
      isPppDiscounted: false,
      forceNewSubscription: false,
      confirmedDuplicatePurchase: false,
      acceptedOffer: null,
      bundleProducts: [],
    };
    const lineItems = [
      { ...lineItem, taxIncludedInPrice: true },
      { ...lineItem, permalink: "def", uid: "def ", taxIncludedInPrice: false },
    ];

    expect(createPurchasesRequestData(payloadWith({ lineItems }), {}).line_items).toMatchObject([
      { permalink: "abc", tax_included_in_price: true },
      { permalink: "def", tax_included_in_price: false },
    ]);
  });

  it("marks only an order that was paid in a frame on the seller's site", () => {
    expect(createPurchasesRequestData(payloadWith({ embed: true }), {}).embed).toBe(true);
    expect(createPurchasesRequestData(payloadWith({}), {}).embed).toBe(false);
  });
});

describe("confirmLineItem", () => {
  const confirm = (error: object | undefined, answer: object) => {
    vi.mocked(getStripeInstance).mockResolvedValue(
      cast<Stripe>({ confirmCardPayment: () => Promise.resolve({ error }) }),
    );
    vi.mocked(request).mockResolvedValue(Response.json(answer));
    return confirmLineItem({
      success: true,
      requires_card_action: true,
      client_secret: "secret",
      purchase: { id: "purchase", stripe_connect_account_id: null },
    });
  };
  const failed = { success: false, error_message: "You were not charged." };

  it.each([
    ["the bank declines the card", { type: "card_error", code: "card_declined" }],
    [
      "the buyer does not pass the check of the bank",
      { type: "invalid_request_error", code: "payment_intent_authentication_failure" },
    ],
  ])("says that the card was refused when %s", async (_when, error) => {
    await expect(confirm(error, failed)).resolves.toEqual({ ...failed, card_refused: true });
  });

  it("does not blame the card for any other failure", async () => {
    await expect(confirm({ type: "api_error" }, failed)).resolves.toEqual(failed);
    await expect(confirm(undefined, failed)).resolves.toEqual(failed);
  });

  it("does not blame the card when the purchase went through in the meantime", async () => {
    await expect(confirm({ type: "card_error" }, { success: true })).resolves.toEqual({ success: true });
  });
});
