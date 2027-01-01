import type { Stripe } from "@stripe/stripe-js";
import { beforeEach, describe, expect, it, vi } from "vitest";

import {
  mergeOfferCodes,
  offerCodesForFailedLineItems,
  PaymentConfirmedError,
  startClientConfirmOrderCreation,
  startOrderCreation,
} from "$app/data/order";
import type { ConfirmedPurchaseResponse, StartCartPurchaseRequestPayload } from "$app/data/purchase";
import type { Discount } from "$app/parsers/checkout";
import { cast } from "$app/utils/cast";
import { request } from "$app/utils/request";
import { getConnectedAccountStripeInstance, getStripeInstance } from "$app/utils/stripe_loader";

vi.mock("$app/utils/request", () => ({
  ResponseError: class ResponseError extends Error {},
  request: vi.fn(),
}));

vi.mock("$app/utils/stripe_loader", () => ({
  getConnectedAccountStripeInstance: vi.fn(),
  getStripeInstance: vi.fn(),
}));

const requestMock = vi.mocked(request);
const getStripeInstanceMock = vi.mocked(getStripeInstance);
const getConnectedAccountStripeInstanceMock = vi.mocked(getConnectedAccountStripeInstance);
const confirmPaymentMock = vi.fn();

const jsonResponse = (body: unknown) => new Response(JSON.stringify(body), { status: 200 });
const fixedDiscount = (cents: number): Extract<Discount, { type: "fixed" }> => ({
  type: "fixed",
  cents,
  product_ids: null,
  expires_at: null,
  minimum_quantity: null,
  duration_in_billing_cycles: null,
  minimum_amount_cents: null,
});
const oncePerCartDiscount = (cents: number, hasUsageLimit = true, id = "offer-code-1"): Discount => ({
  ...fixedDiscount(cents),
  type: "fixed",
  once_per_cart: true,
  once_per_cart_id: id,
  once_per_cart_amount_cents: 100,
  once_per_cart_has_usage_limit: hasUsageLimit,
});

const clientConfirmPaymentMethod = {
  type: "payment-element-client-confirm",
  confirmationTokenId: "ct_123",
  cardCountry: "US",
  walletType: null,
  mountCurrency: "usd",
  methodListToken: null,
  selectedMethodType: "card",
  keepOnFile: false,
} as const;

const requestData: StartCartPurchaseRequestPayload = {
  paymentMethod: clientConfirmPaymentMethod,
  email: "buyer@example.com",
  fullName: "Buyer",
  zipCode: "10001",
  state: "NY",
  shippingInfo: null,
  taxCountryElection: null,
  vatId: null,
  giftInfo: null,
  eventAttributes: {
    plugins: null,
    friend: null,
    locale: "en-US",
  },
  recaptchaResponse: null,
  usedStripePaymentElement: true,
  buyerCurrencyQuote: null,
  directListedAmountToken: null,
  lineItems: [
    {
      uid: "product-a ",
      permalink: "product-a",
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
      referrer: "direct",
      isPppDiscounted: false,
      forceNewSubscription: false,
      confirmedDuplicatePurchase: false,
      acceptedOffer: null,
      bundleProducts: [],
    },
  ],
};

const prepareResponse = {
  success: true,
  line_items: {
    "product-a ": {
      success: true,
      requires_payment_confirmation: true,
      client_secret: "pi_secret",
      order: { id: "order-token", stripe_connect_account_id: null },
    },
  },
  can_buyer_sign_up: true,
  offer_codes: [],
};

const confirmedPurchase = (permalink: string): ConfirmedPurchaseResponse => ({
  success: true,
  domain: "gumroad.test",
  protocol: "https",
  name: "Product",
  remaining: null,
  should_show_receipt: true,
  show_view_content_button_on_product_page: true,
  is_recurring_billing: false,
  is_physical: false,
  has_files: true,
  product_id: `product-${permalink}`,
  product_permalink: `https://gumroad.test/l/${permalink}`,
  permalink,
  is_gift_receiver_purchase: false,
  gift_receiver_text: "",
  is_gift_sender_purchase: false,
  gift_sender_text: "",
  content_url: null,
  redirect_token: null,
  url_redirect_external_id: null,
  price: "$10",
  id: `purchase-${permalink}`,
  seller_id: "seller",
  email: "buyer@example.com",
  full_name: "Buyer",
  view_content_button_text: "View content",
  is_following: null,
  has_third_party_analytics: false,
  currency_type: "usd",
  non_formatted_price: 10,
  is_free_purchase: false,
  seller_name: "Seller",
  subscription_has_lapsed: false,
  extra_purchase_notice: null,
  account_by_this_email_exists: false,
  display_product_reviews: false,
  has_shipping_to_show: false,
  shipping_amount: "$0",
  has_sales_tax_to_show: false,
  sales_tax_amount: "$0",
  non_formatted_seller_tax_amount: "0",
  was_tax_excluded_from_price: false,
  sales_tax_label: null,
  has_sales_tax_or_shipping_to_show: false,
  total_price_including_tax_and_shipping: "$10",
  quantity: 1,
  show_quantity: false,
  variants_displayable: "",
  twitter_share_url: "",
  twitter_share_text: "",
  enabled_integrations: { circle: false, discord: false },
  native_type: "digital",
});

describe("mergeOfferCodes", () => {
  it("keeps codes recovered during both order creation and confirmation", () => {
    expect(
      mergeOfferCodes(
        [{ code: "SAVE", products: { first: fixedDiscount(100) } }],
        [{ code: " save ", products: { second: fixedDiscount(0) } }],
      ),
    ).toMatchObject([{ code: "SAVE", products: { first: { cents: 100 }, second: { cents: 0 } } }]);
  });

  it("merges codes that differ only in unicode normalization", () => {
    expect(
      mergeOfferCodes(
        [{ code: "éclair".normalize("NFC"), products: { first: fixedDiscount(100) } }],
        [{ code: "éclair".normalize("NFD"), products: { second: fixedDiscount(0) } }],
      ),
    ).toMatchObject([{ products: { first: { cents: 100 }, second: { cents: 0 } } }]);
  });
});

describe("startOrderCreation", () => {
  it("sends PPP eligibility independently of the winning discount", async () => {
    vi.stubGlobal("Routes", { orders_path: () => "/orders" });
    requestMock.mockReset().mockResolvedValueOnce(jsonResponse({ success: false, error_message: "Try again." }));
    const lineItem = requestData.lineItems.at(0);
    if (!lineItem) throw new Error("Missing test line item");

    await startOrderCreation({ ...requestData, lineItems: [{ ...lineItem, acceptsPppDiscount: true }] });

    expect(requestMock).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({
          line_items: [expect.objectContaining({ accepts_purchasing_power_parity_discount: true })],
        }),
      }),
    );
  });

  it("sends a line's restart intent and omits the field for a saved line without one", async () => {
    vi.stubGlobal("Routes", { orders_path: () => "/orders" });
    requestMock
      .mockReset()
      .mockImplementation(() => Promise.resolve(jsonResponse({ success: false, error_message: "Try again." })));
    const lineItem = requestData.lineItems.at(0);
    if (!lineItem) throw new Error("Missing test line item");

    await startOrderCreation({ ...requestData, lineItems: [{ ...lineItem, restartIntent: "signed-intent" }] });
    await startOrderCreation({ ...requestData, lineItems: [lineItem] });

    const [arrived, saved] = requestMock.mock.calls.map(([options]) => options.data);
    expect(arrived).toMatchObject({ line_items: [{ restart_intent: "signed-intent" }] });
    expect(JSON.stringify(saved)).not.toContain("restart_intent");
  });

  it("preserves active codes when order creation fails before line results", async () => {
    vi.stubGlobal("Routes", { orders_path: () => "/orders" });
    requestMock.mockReset().mockResolvedValueOnce(jsonResponse({ success: false, error_message: "Try again." }));
    const activeOfferCodes = [{ code: "SAVE", products: { "product-a": oncePerCartDiscount(100) } }];

    const result = await startOrderCreation(requestData, activeOfferCodes);

    expect(result.offerCodes).toEqual(activeOfferCodes);
  });

  it("sends failed-line code candidates for server revalidation after SCA", async () => {
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardPayment = vi.fn().mockResolvedValue({});
    getStripeInstanceMock.mockResolvedValue(stripe);

    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b ", permalink: "product-b", quantity: 2 };
    const mixedRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    const activeOfferCodes = [{ code: "SAVE", products: { "product-a": fixedDiscount(100) } }];
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            "product-a ": {
              success: true,
              requires_card_action: true,

              client_secret: "pi_secret",

              intent_id: "pi",

              intent_type: "payment",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
            "product-b ": {
              success: false,
              permalink: "product-b",
              error_message: "Invalid variant.",
              name: null,
              formatted_price: "$10",
              error_code: null,
              is_tax_mismatch: false,
              card_country: null,
              ip_country: null,
              updated_product: null,
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [{ code: "SAVE", products: { "product-b": oncePerCartDiscount(0) } }],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: confirmedPurchase("product-a"),
            [secondLine.uid]: {
              success: false,
              permalink: "product-b",
              error_message: "Invalid variant.",
              name: null,
              formatted_price: "$10",
              error_code: null,
              is_tax_mismatch: false,
              card_country: null,
              ip_country: null,
              updated_product: null,
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [
            {
              code: "save",
              products: { "product-a": fixedDiscount(100), "product-b": oncePerCartDiscount(100) },
            },
          ],
        }),
      );

    const result = await startOrderCreation(mixedRequestData, activeOfferCodes);

    expect(requestMock.mock.calls[1]?.[0]).toMatchObject({
      data: {
        retry_offer_codes: [
          {
            code: "SAVE",
            products: {
              "product-a ": { permalink: "product-a", quantity: 1 },
              "product-b ": { permalink: "product-b", quantity: 2 },
            },
          },
        ],
      },
    });
    expect(result.offerCodes).toEqual([{ code: "save", products: { "product-b": oncePerCartDiscount(100) } }]);
  });

  it("preserves recovered codes when SCA throws before confirmation", async () => {
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
      confirm_error_order_path: (id: string) => `/orders/${id}/confirm_error`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardPayment = vi.fn().mockRejectedValue(new Error("Stripe unavailable"));
    getStripeInstanceMock.mockResolvedValue(stripe);

    const lineItem = requestData.lineItems.at(0);
    if (!lineItem) throw new Error("Missing test line item");
    const activeOfferCodes = [{ code: "SAVE", products: { [lineItem.permalink]: oncePerCartDiscount(100) } }];
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [lineItem.uid]: {
              success: true,
              requires_card_action: true,

              client_secret: "pi_secret",

              intent_id: "pi",

              intent_type: "payment",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(jsonResponse({ success: true, unavailable_once_per_cart_ids: [] }));

    const result = await startOrderCreation(requestData, activeOfferCodes);

    expect(result.offerCodes).toEqual(activeOfferCodes);
  });

  it("does not restore a reserved once-per-cart code when SCA cleanup fails", async () => {
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
      confirm_error_order_path: (id: string) => `/orders/${id}/confirm_error`,
    });
    const stripe = cast<Stripe>({});
    stripe.confirmCardPayment = vi.fn().mockRejectedValue(new Error("Stripe unavailable"));
    getStripeInstanceMock.mockResolvedValue(stripe);
    const lineItem = requestData.lineItems.at(0);
    if (!lineItem) throw new Error("Missing test line item");
    const activeOfferCodes = [{ code: "SAVE", products: { [lineItem.permalink]: oncePerCartDiscount(100) } }];
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [lineItem.uid]: {
              success: true,
              requires_card_action: true,

              client_secret: "pi_secret",

              intent_id: "pi",

              intent_type: "payment",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(jsonResponse({ success: true, unavailable_once_per_cart_ids: ["offer-code-1"] }));

    const result = await startOrderCreation(requestData, activeOfferCodes);

    expect(result.offerCodes).toEqual([]);
  });

  it("drops a legacy code rejected during SCA confirmation", async () => {
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardPayment = vi.fn().mockResolvedValue({});
    getStripeInstanceMock.mockResolvedValue(stripe);

    const lineItem = requestData.lineItems.at(0);
    if (!lineItem) throw new Error("Missing test line item");
    const activeOfferCodes = [{ code: "SAVE", products: { [lineItem.permalink]: fixedDiscount(100) } }];
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [lineItem.uid]: {
              success: true,
              requires_card_action: true,

              client_secret: "pi_secret",

              intent_id: "pi",

              intent_type: "payment",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            purchase: {
              success: false,
              permalink: lineItem.permalink,
              error_message: "The discount is no longer available.",
              name: null,
              formatted_price: "$10",
              error_code: null,
              is_tax_mismatch: false,
              card_country: null,
              ip_country: null,
              updated_product: null,
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      );

    const result = await startOrderCreation(requestData, activeOfferCodes);

    expect(result.offerCodes).toEqual([]);
  });

  it("keeps both confirmed lines when the cart holds two variants of the same product", async () => {
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardPayment = vi.fn().mockResolvedValue({});
    getStripeInstanceMock.mockResolvedValue(stripe);

    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "variant-b " };
    const mixedRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: {
              success: true,
              requires_card_action: true,

              client_secret: "pi_secret",

              intent_id: "pi",

              intent_type: "payment",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
            [secondLine.uid]: {
              success: true,
              requires_card_action: true,

              client_secret: "pi_secret",

              intent_id: "pi",

              intent_type: "payment",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: confirmedPurchase(firstLine.permalink),
            [secondLine.uid]: confirmedPurchase(secondLine.permalink),
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      );

    const result = await startOrderCreation(mixedRequestData, []);

    // Both lines share a permalink; keying by uid (not permalink) is what keeps them distinct.
    expect(result.lineItems[firstLine.uid]).toMatchObject({ success: true, permalink: firstLine.permalink });
    expect(result.lineItems[secondLine.uid]).toMatchObject({ success: true, permalink: secondLine.permalink });
    expect(result.lineItems[firstLine.uid]).not.toBe(result.lineItems[secondLine.uid]);
  });

  it("confirms every seller group's intent on its own Stripe account before confirming the order", async () => {
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    getConnectedAccountStripeInstanceMock.mockReset();
    const platformStripe = cast<Stripe>({});
    platformStripe.confirmCardSetup = vi.fn().mockResolvedValue({});
    platformStripe.confirmCardPayment = vi.fn().mockResolvedValue({});
    getStripeInstanceMock.mockResolvedValue(platformStripe);
    const connectStripe = cast<Stripe>({});
    connectStripe.confirmCardSetup = vi.fn().mockResolvedValue({});
    connectStripe.confirmCardPayment = vi.fn().mockResolvedValue({});
    getConnectedAccountStripeInstanceMock.mockResolvedValue(connectStripe);

    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b ", permalink: "product-b" };
    const mixedRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: {
              success: true,
              requires_card_setup: true,

              client_secret: "seti_connect_secret",

              intent_id: "seti_connect",

              intent_type: "setup",
              order: { id: "order-token", stripe_connect_account_id: "acct_connect" },
            },
            [secondLine.uid]: {
              success: true,
              requires_card_action: true,

              client_secret: "pi_platform_secret",

              intent_id: "pi_platform",

              intent_type: "payment",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: confirmedPurchase(firstLine.permalink),
            [secondLine.uid]: confirmedPurchase(secondLine.permalink),
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      );

    const result = await startOrderCreation(mixedRequestData, []);

    expect(getConnectedAccountStripeInstanceMock).toHaveBeenCalledWith("acct_connect");
    expect(connectStripe.confirmCardSetup).toHaveBeenCalledTimes(1);
    expect(connectStripe.confirmCardSetup).toHaveBeenCalledWith("seti_connect_secret");
    expect(platformStripe.confirmCardPayment).toHaveBeenCalledTimes(1);
    expect(platformStripe.confirmCardPayment).toHaveBeenCalledWith("pi_platform_secret");
    // One confirm POST finalizes the whole order after all confirmations.
    const confirmCalls = requestMock.mock.calls.filter(([options]) => options.url === "/orders/order-token/confirm");
    expect(confirmCalls).toHaveLength(1);
    expect(result.lineItems[firstLine.uid]).toMatchObject({ success: true });
    expect(result.lineItems[secondLine.uid]).toMatchObject({ success: true });
  });

  it("stops at the first failed confirmation and forwards its error when nothing was confirmed yet", async () => {
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    const stripeError = { type: "card_error", message: "We are unable to authenticate your payment method." };
    stripe.confirmCardSetup = vi.fn().mockResolvedValue({ error: stripeError });
    stripe.confirmCardPayment = vi.fn().mockResolvedValue({});
    getStripeInstanceMock.mockResolvedValue(stripe);

    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b ", permalink: "product-b" };
    const mixedRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: {
              success: true,
              requires_card_setup: true,

              client_secret: "seti_group_1_secret",

              intent_id: "seti_group_1",

              intent_type: "setup",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
            [secondLine.uid]: {
              success: true,
              requires_card_action: true,

              client_secret: "pi_group_2_secret",

              intent_id: "pi_group_2",

              intent_type: "payment",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {},
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      );

    await startOrderCreation(mixedRequestData, []);

    // The remaining group's charge must not be confirmed against a card that just failed.
    expect(stripe.confirmCardPayment).not.toHaveBeenCalled();
    const confirmCall = requestMock.mock.calls.find(([options]) => options.url === "/orders/order-token/confirm");
    expect(confirmCall?.[0]).toMatchObject({ data: { stripe_error: stripeError } });
  });

  it("keeps the result of a membership that was restarted while another seller's product waited for approval", async () => {
    // A restart is paid at creation and has no purchase in the order, so neither the confirm
    // response nor a browser error after it says anything about the membership.
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
      confirm_error_order_path: (id: string) => `/orders/${id}/confirm_error`,
    });
    const membership = requestData.lineItems.at(0);
    if (!membership) throw new Error("Missing test line item");
    const product = { ...membership, uid: "product-b", permalink: "product-b" };
    const twoSellerRequestData = { ...requestData, lineItems: [membership, product] };
    const createResponse = {
      success: true,
      line_items: {
        [membership.uid]: confirmedPurchase(membership.permalink),
        [product.uid]: {
          success: true,
          requires_card_action: true,
          client_secret: "pi_secret",
          order: { id: "order-token", stripe_connect_account_id: null },
        },
      },
      can_buyer_sign_up: false,
      offer_codes: [],
    };
    const stripe = cast<Stripe>({});
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    getStripeInstanceMock.mockResolvedValue(stripe);

    stripe.confirmCardPayment = vi.fn().mockResolvedValue({ paymentIntent: { id: "pi" } });
    requestMock.mockResolvedValueOnce(jsonResponse(createResponse)).mockResolvedValueOnce(
      jsonResponse({
        success: true,
        line_items: { [product.uid]: confirmedPurchase(product.permalink) },
        can_buyer_sign_up: false,
        offer_codes: [],
      }),
    );
    expect((await startOrderCreation(twoSellerRequestData, [])).lineItems).toMatchObject({
      [membership.uid]: { success: true, permalink: membership.permalink },
      [product.uid]: { success: true, permalink: product.permalink },
    });

    stripe.confirmCardPayment = vi.fn().mockRejectedValue(new Error("stripe.js blew up"));
    requestMock.mockResolvedValueOnce(jsonResponse(createResponse)).mockResolvedValue(jsonResponse({}));
    expect((await startOrderCreation(twoSellerRequestData, [])).lineItems).toMatchObject({
      [membership.uid]: { success: true, permalink: membership.permalink },
      [product.uid]: { success: false },
    });
  });

  it.each(["product-a", "product-b"])("matches a later failure with a sibling on %s", async (permalink) => {
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    const first = requestData.lineItems.at(0);
    if (!first) throw new Error("Missing test line item");
    const second = { ...first, uid: "another-line", permalink };
    getStripeInstanceMock.mockResolvedValue(
      cast<Stripe>({ confirmCardPayment: vi.fn().mockResolvedValue({ paymentIntent: { id: "pi" } }) }),
    );
    requestMock.mockReset();
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [first.uid]: { ...confirmedPurchase(first.permalink), id: "created-purchase" },
            [second.uid]: {
              success: true,
              requires_card_action: true,
              client_secret: "pi_secret",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            "123": {
              success: false,
              id: "created-purchase",
              permalink: first.permalink,
              error_message: "Payment failed.",
              name: null,
              formatted_price: "$10",
              error_code: null,
              is_tax_mismatch: false,
              card_country: null,
              ip_country: null,
              updated_product: null,
            },
            "456": confirmedPurchase(second.permalink),
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      );

    const result = await startOrderCreation({ ...requestData, lineItems: [first, second] }, []);
    expect(result.lineItems[first.uid]).toMatchObject({ success: false, error_message: "Payment failed." });
    expect(result.lineItems[second.uid]).toMatchObject({ success: true });
  });

  it("maps a purchase-id-keyed confirm response back to the cart line by permalink", async () => {
    // The legacy confirm endpoint (Order::ConfirmService) keys line items by purchase id, not
    // cart uid. Dropping such a response loses its error_message and the buyer gets the generic
    // failure copy instead of the SCA-specific one.
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardPayment = vi.fn().mockResolvedValue({ error: { type: "card_error" } });
    getStripeInstanceMock.mockResolvedValue(stripe);

    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: {
              success: true,
              requires_card_action: true,

              client_secret: "pi_secret",

              intent_id: "pi",

              intent_type: "payment",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            "123456": {
              success: false,
              permalink: firstLine.permalink,
              error_message: "We are unable to authenticate your payment method.",
              name: null,
              formatted_price: "$10",
              error_code: null,
              is_tax_mismatch: false,
              card_country: null,
              ip_country: null,
              updated_product: null,
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      );

    const result = await startOrderCreation(requestData, []);

    expect(result.lineItems[firstLine.uid]).toMatchObject({
      success: false,
      error_message: "We are unable to authenticate your payment method.",
    });
  });

  it("forwards the checkout's buyer currency quote to the confirm request", async () => {
    // A mandate pause happens before the group's charge exists, so the confirm request is the
    // first chance to lock the quote — dropping it would fall back to canonical USD.
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardSetup = vi.fn().mockResolvedValue({});
    getStripeInstanceMock.mockResolvedValue(stripe);

    const lineItem = requestData.lineItems.at(0);
    if (!lineItem) throw new Error("Missing test line item");
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [lineItem.uid]: {
              success: true,
              requires_card_setup: true,

              client_secret: "seti_secret",

              intent_id: "seti",

              intent_type: "setup",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: { [lineItem.uid]: confirmedPurchase(lineItem.permalink) },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      );

    await startOrderCreation({ ...requestData, buyerCurrencyQuote: "quote-token" }, []);

    const confirmCall = requestMock.mock.calls.find(([options]) => options.url === "/orders/order-token/confirm");
    expect(confirmCall?.[0]).toMatchObject({ data: { buyer_currency_quote: "quote-token" } });
  });

  it("throws a non-resubmittable error when confirm reports a processing debit", async () => {
    // An India e-mandate debit stays `processing` at Stripe after the charge is created; the
    // buyer must see a pending outcome, never a resubmittable cart that risks a second charge.
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardSetup = vi.fn().mockResolvedValue({});
    getStripeInstanceMock.mockResolvedValue(stripe);

    const lineItem = requestData.lineItems.at(0);
    if (!lineItem) throw new Error("Missing test line item");
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [lineItem.uid]: {
              success: true,
              requires_card_setup: true,

              client_secret: "seti_secret",

              intent_id: "seti",

              intent_type: "setup",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: { "123456": { success: true, processing: true, permalink: lineItem.permalink } },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      );

    const error: unknown = await startOrderCreation(requestData, []).catch((e: unknown) => e);
    if (!(error instanceof PaymentConfirmedError)) throw new Error("expected PaymentConfirmedError");
    // Nothing failed, so nothing is retryable: the consumer empties the whole cart.
    expect(error.retryable).toBeNull();
  });

  it("keeps failed sibling lines retryable when another seller group's debit is processing", async () => {
    // In a multi-seller cart one group's debit can be scheduled (processing) while another
    // group failed auth/charge and was never charged. The processing line must leave the cart,
    // but the failed line (and its recovered offer code) must stay retryable.
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardSetup = vi.fn().mockResolvedValue({});
    getStripeInstanceMock.mockResolvedValue(stripe);

    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b ", permalink: "product-b" };
    const twoSellerRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: {
              success: true,
              requires_card_setup: true,

              client_secret: "seti_secret",

              intent_id: "seti",

              intent_type: "setup",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
            [secondLine.uid]: {
              success: true,
              requires_card_setup: true,

              client_secret: "seti_secret",

              intent_id: "seti",

              intent_type: "setup",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: { success: true, processing: true, permalink: firstLine.permalink },
            [secondLine.uid]: {
              success: false,
              error_message: "Your card was declined.",
              permalink: secondLine.permalink,
              name: "Product B",
              formatted_price: "$10",
              error_code: "card_declined",
              is_tax_mismatch: false,
              card_country: "IN",
              ip_country: "IN",
              updated_product: null,
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [
            {
              code: "SAVE",
              products: {
                [firstLine.permalink]: fixedDiscount(100),
                [secondLine.permalink]: fixedDiscount(100),
              },
            },
          ],
        }),
      );

    const error: unknown = await startOrderCreation(twoSellerRequestData, []).catch((e: unknown) => e);

    if (!(error instanceof PaymentConfirmedError)) throw new Error("expected PaymentConfirmedError");
    const retryable = error.retryable;
    expect(retryable).not.toBeNull();
    // Only the failed line: the processing line must not be resubmittable.
    expect(Object.keys(retryable?.lineItems ?? {})).toEqual([secondLine.uid]);
    expect(retryable?.lineItems[secondLine.uid]).toMatchObject({
      success: false,
      error_message: "Your card was declined.",
    });
    // The offer code is recovered only for the failed line — never for the processing one,
    // whose discounted purchase is going to settle.
    expect(retryable?.offerCodes).toEqual([{ code: "SAVE", products: { [secondLine.permalink]: fixedDiscount(100) } }]);
  });

  it("never resubmits a variant line whose permalink also has a processing sibling", async () => {
    // Legacy confirm keys by purchase id, so failures match cart lines by permalink. Two
    // variants share a permalink: if one is processing and the other failed, neither may
    // re-enter — else resubmitting the processing line risks a double charge.
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardSetup = vi.fn().mockResolvedValue({});
    getStripeInstanceMock.mockResolvedValue(stripe);

    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "variant-b ", variants: ["variant-b-id"] };
    const twoVariantRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    const scaLineItem = {
      success: true,
      requires_card_setup: true,

      client_secret: "seti_secret",

      intent_id: "seti",

      intent_type: "setup",
      order: { id: "order-token", stripe_connect_account_id: null },
    };
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: { [firstLine.uid]: scaLineItem, [secondLine.uid]: scaLineItem },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            "101": { success: true, processing: true, permalink: firstLine.permalink },
            "102": {
              success: false,
              permalink: firstLine.permalink,
              error_message: "Your card was declined.",
              name: null,
              formatted_price: "$10",
              error_code: "card_declined",
              is_tax_mismatch: false,
              card_country: null,
              ip_country: null,
              updated_product: null,
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      );

    const error: unknown = await startOrderCreation(twoVariantRequestData, []).catch((e: unknown) => e);

    if (!(error instanceof PaymentConfirmedError)) throw new Error("expected PaymentConfirmedError");
    expect(error.retryable).toBeNull();
  });

  it("keeps a line that failed at creation retryable when another group's debit is processing", async () => {
    // A line that failed at creation has no purchase, so the confirm response never mentions
    // it. Its create-time failure must survive the merge — otherwise it is indistinguishable
    // from a processing line and silently vanishes from the cart despite never being charged.
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardSetup = vi.fn().mockResolvedValue({});
    getStripeInstanceMock.mockResolvedValue(stripe);

    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b ", permalink: "product-b" };
    const mixedRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: {
              success: true,
              requires_card_setup: true,

              client_secret: "seti_secret",

              intent_id: "seti",

              intent_type: "setup",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
            [secondLine.uid]: {
              success: false,
              permalink: secondLine.permalink,
              error_message: "Sold out, please try again later.",
              name: null,
              formatted_price: "$10",
              error_code: null,
              is_tax_mismatch: false,
              card_country: null,
              ip_country: null,
              updated_product: null,
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: { "101": { success: true, processing: true, permalink: firstLine.permalink } },
          can_buyer_sign_up: false,
          offer_codes: [
            {
              code: "SAVE",
              products: {
                [firstLine.permalink]: fixedDiscount(100),
                [secondLine.permalink]: fixedDiscount(100),
              },
            },
          ],
        }),
      );

    const error: unknown = await startOrderCreation(mixedRequestData, []).catch((e: unknown) => e);

    if (!(error instanceof PaymentConfirmedError)) throw new Error("expected PaymentConfirmedError");
    const retryable = error.retryable;
    expect(Object.keys(retryable?.lineItems ?? {})).toEqual([secondLine.uid]);
    expect(retryable?.lineItems[secondLine.uid]).toMatchObject({
      success: false,
      error_message: "Sold out, please try again later.",
    });
    expect(retryable?.offerCodes).toEqual([{ code: "SAVE", products: { [secondLine.permalink]: fixedDiscount(100) } }]);
  });

  it("throws pending when confirm_order is lost after SetupIntent confirmation", async () => {
    // The confirm POST may have created the off-session charge before the response was lost —
    // treat that as non-resubmittable.
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
      confirm_error_order_path: (id: string) => `/orders/${id}/confirm_error`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardSetup = vi.fn().mockResolvedValue({});
    getStripeInstanceMock.mockResolvedValue(stripe);

    const lineItem = requestData.lineItems.at(0);
    if (!lineItem) throw new Error("Missing test line item");
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [lineItem.uid]: {
              success: true,
              requires_card_setup: true,

              client_secret: "seti_secret",

              intent_id: "seti",

              intent_type: "setup",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockRejectedValueOnce(new Error("network down"));

    await expect(startOrderCreation(requestData, [])).rejects.toBeInstanceOf(PaymentConfirmedError);
  });

  it("does not forward stripe_error when a create-time processing group exists alongside a failed SCA", async () => {
    // Seller A's group was charged synchronously (processing). Seller B's group requires SCA
    // and the buyer fails auth. The stripe_error must not be forwarded because it would
    // server-fail seller A's already-processing group.
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardSetup = vi.fn().mockResolvedValue({ error: { type: "card_error", message: "auth failed" } });
    getStripeInstanceMock.mockResolvedValue(stripe);

    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b ", permalink: "product-b" };
    const twoSellerRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: { success: true, processing: true, permalink: firstLine.permalink },
            [secondLine.uid]: {
              success: true,
              requires_card_setup: true,
              client_secret: "seti_b_secret",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: { success: true, processing: true, permalink: firstLine.permalink },
            [secondLine.uid]: {
              success: false,
              error_message: "Authentication failed.",
              permalink: secondLine.permalink,
              name: "Product B",
              formatted_price: "$10",
              error_code: "card_declined",
              is_tax_mismatch: false,
              card_country: "IN",
              ip_country: "IN",
              updated_product: null,
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      );

    const error: unknown = await startOrderCreation(twoSellerRequestData, []).catch((e: unknown) => e);

    if (!(error instanceof PaymentConfirmedError)) throw new Error("expected PaymentConfirmedError");
    // The confirm POST must not carry the stripe_error — the processing group must not be failed.
    expect(requestMock.mock.calls[1]?.[0]).toMatchObject({ data: { stripe_error: undefined } });
    // The failed SCA line is retryable; the processing one is not.
    expect(Object.keys(error.retryable?.lineItems ?? {})).toEqual([secondLine.uid]);
  });

  it("throws pending when a create-time processing group exists and the confirm request is lost", async () => {
    // A processing group from create + a lost confirm response must not produce a resubmittable
    // cart — the processing debit is already scheduled.
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
      confirm_error_order_path: (id: string) => `/orders/${id}/confirm_error`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardSetup = vi.fn().mockResolvedValue({});
    getStripeInstanceMock.mockResolvedValue(stripe);

    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b ", permalink: "product-b" };
    const twoSellerRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: { success: true, processing: true, permalink: firstLine.permalink },
            [secondLine.uid]: {
              success: true,
              requires_card_setup: true,
              client_secret: "seti_b_secret",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockRejectedValueOnce(new Error("network down"));

    await expect(startOrderCreation(twoSellerRequestData, [])).rejects.toBeInstanceOf(PaymentConfirmedError);
  });

  it("throws pending when order creation itself reports a synchronously scheduled debit", async () => {
    // A saved India card whose e-mandate needs no authentication pause is charged inside
    // #create, and the debit can already be `processing` in the create response. That line must
    // leave the cart; a sibling that failed at creation was never charged and stays retryable.
    vi.stubGlobal("Routes", { orders_path: () => "/orders" });
    requestMock.mockReset();

    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b ", permalink: "product-b" };
    const mixedRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    requestMock.mockResolvedValueOnce(
      jsonResponse({
        success: true,
        line_items: {
          [firstLine.uid]: { success: true, processing: true, permalink: firstLine.permalink },
          [secondLine.uid]: {
            success: false,
            permalink: secondLine.permalink,
            error_message: "Your card was declined.",
            name: null,
            formatted_price: "$10",
            error_code: "card_declined",
            is_tax_mismatch: false,
            card_country: null,
            ip_country: null,
            updated_product: null,
          },
        },
        can_buyer_sign_up: false,
        offer_codes: [],
      }),
    );

    const error: unknown = await startOrderCreation(mixedRequestData, []).catch((e: unknown) => e);

    if (!(error instanceof PaymentConfirmedError)) throw new Error("expected PaymentConfirmedError");
    expect(Object.keys(error.retryable?.lineItems ?? {})).toEqual([secondLine.uid]);
    // One request only: nothing required SCA, so no confirm POST follows.
    expect(requestMock).toHaveBeenCalledTimes(1);
  });
});

describe("startClientConfirmOrderCreation", () => {
  beforeEach(() => {
    vi.stubGlobal("Routes", {
      prepare_orders_path: () => "/orders/prepare",
      finalize_order_path: (id: string) => `/orders/${id}/finalize`,
      confirm_error_order_path: (id: string) => `/orders/${id}/confirm_error`,
      checkout_return_url: (id: string) => `https://gumroad.test/checkout/returns/${id}`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    confirmPaymentMock.mockReset().mockResolvedValue({});
    stripe.confirmPayment = confirmPaymentMock;
    getStripeInstanceMock.mockResolvedValue(stripe);
  });

  it("sends the Payment Element mount currency when preparing a client-confirm checkout", async () => {
    requestMock.mockResolvedValueOnce(jsonResponse({ success: false, error_message: "Try again." }));

    await startClientConfirmOrderCreation(requestData, "ct_123", "card");

    expect(requestMock.mock.calls[0]?.[0]).toMatchObject({
      method: "POST",
      url: "/orders/prepare",
      data: {
        confirmation_token: "ct_123",
        payment_element_mount_currency: "usd",
      },
    });
  });

  it("throws a non-resubmittable error when finalize returns a failed line item after capture", async () => {
    requestMock.mockResolvedValueOnce(jsonResponse(prepareResponse)).mockResolvedValueOnce(
      jsonResponse({
        success: true,
        line_items: {
          "product-a ": {
            success: false,
            permalink: "product-a",
            error_message: "There is a temporary problem.",
            name: null,
            formatted_price: "$10",
            error_code: null,
            is_tax_mismatch: false,
            card_country: null,
            ip_country: null,
            updated_product: null,
          },
        },
        can_buyer_sign_up: false,
        offer_codes: [],
      }),
    );

    await expect(startClientConfirmOrderCreation(requestData, "ct_123", "card")).rejects.toBeInstanceOf(
      PaymentConfirmedError,
    );
  });

  it("carries the return-page URL on the error so the buyer can land on a durable outcome", async () => {
    requestMock
      .mockResolvedValueOnce(jsonResponse(prepareResponse))
      .mockResolvedValueOnce(
        jsonResponse({ success: true, line_items: {}, can_buyer_sign_up: false, offer_codes: [] }),
      );

    await expect(startClientConfirmOrderCreation(requestData, "ct_123", "card")).rejects.toMatchObject({
      returnUrl: "https://gumroad.test/checkout/returns/order-token?payment_intent=pi",
    });
  });

  it("carries the return-page URL even when the finalize request itself fails", async () => {
    requestMock.mockResolvedValueOnce(jsonResponse(prepareResponse)).mockRejectedValueOnce(new Error("network down"));

    await expect(startClientConfirmOrderCreation(requestData, "ct_123", "card")).rejects.toMatchObject({
      returnUrl: "https://gumroad.test/checkout/returns/order-token?payment_intent=pi",
    });
  });

  it("throws a non-resubmittable error when finalize returns no line items after capture", async () => {
    requestMock
      .mockResolvedValueOnce(jsonResponse(prepareResponse))
      .mockResolvedValueOnce(
        jsonResponse({ success: true, line_items: {}, can_buyer_sign_up: false, offer_codes: [] }),
      );

    await expect(startClientConfirmOrderCreation(requestData, "ct_123", "card")).rejects.toBeInstanceOf(
      PaymentConfirmedError,
    );
  });

  it("throws a non-resubmittable error when finalize returns processing after capture", async () => {
    requestMock.mockResolvedValueOnce(jsonResponse(prepareResponse)).mockResolvedValueOnce(
      jsonResponse({
        success: true,
        line_items: { "product-a ": { success: true, processing: true, permalink: "product-a" } },
        can_buyer_sign_up: false,
        offer_codes: [],
      }),
    );

    await expect(startClientConfirmOrderCreation(requestData, "ct_123", "card")).rejects.toBeInstanceOf(
      PaymentConfirmedError,
    );
  });

  it("keeps active code coverage only for failed lines", () => {
    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b ", permalink: "product-b" };
    const mixedRequestData = { ...requestData, lineItems: [...requestData.lineItems, secondLine] };
    const activeOfferCodes = [
      {
        code: "SAVE",
        products: { "product-a": fixedDiscount(100), "product-b": fixedDiscount(0) },
      },
    ];
    const result = offerCodesForFailedLineItems(
      mixedRequestData,
      { "product-a ": { success: true }, "product-b ": { success: false } },
      activeOfferCodes,
    );

    expect(result).toEqual([{ code: "SAVE", products: { "product-b": fixedDiscount(0) } }]);
  });

  it("does not restore a cart-level code rejected during a no-charge prepare", async () => {
    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b ", permalink: "product-b" };
    const mixedRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    const activeOfferCodes = [{ code: "SAVE", products: { "product-b": oncePerCartDiscount(0) } }];
    requestMock.mockResolvedValueOnce(
      jsonResponse({
        ...prepareResponse,
        line_items: {
          "product-a ": confirmedPurchase("product-a"),
          "product-b ": {
            success: false,
            permalink: "product-b",
            error_message: "The discount is no longer available.",
            name: null,
            formatted_price: "$10",
            error_code: null,
            is_tax_mismatch: false,
            card_country: null,
            ip_country: null,
            updated_product: null,
          },
        },
        offer_codes: [],
      }),
    );

    const result = await startClientConfirmOrderCreation(mixedRequestData, "ct_123", "card", activeOfferCodes);

    expect(confirmPaymentMock).not.toHaveBeenCalled();
    expect(result.lineItems["product-b "]?.success).toBe(false);
    expect(result.offerCodes).toEqual([]);
  });

  it("does not restore a legacy code rejected during a no-charge prepare", async () => {
    const activeOfferCodes = [{ code: "SAVE", products: { "product-a": fixedDiscount(100) } }];
    requestMock.mockResolvedValueOnce(
      jsonResponse({
        ...prepareResponse,
        line_items: {
          "product-a ": {
            success: false,
            permalink: "product-a",
            error_message: "The discount is no longer available.",
            name: null,
            formatted_price: "$10",
            error_code: null,
            is_tax_mismatch: false,
            card_country: null,
            ip_country: null,
            updated_product: null,
          },
        },
        offer_codes: [],
      }),
    );

    const result = await startClientConfirmOrderCreation(requestData, "ct_123", "card", activeOfferCodes);

    expect(confirmPaymentMock).not.toHaveBeenCalled();
    expect(result.lineItems["product-a "]?.success).toBe(false);
    expect(result.offerCodes).toEqual([]);
  });

  it("drops a legacy code when finalization no longer returns it", async () => {
    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b ", permalink: "product-b" };
    const mixedRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          ...prepareResponse,
          line_items: {
            ...prepareResponse.line_items,
            "product-b ": {
              success: false,
              permalink: "product-b",
              error_message: "There is a temporary problem.",
              name: null,
              formatted_price: "$10",
              error_code: null,
              is_tax_mismatch: false,
              card_country: null,
              ip_country: null,
              updated_product: null,
            },
          },
          offer_codes: [{ code: "SAVE", products: { "product-b": fixedDiscount(100) } }],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: { "product-a ": confirmedPurchase("product-a") },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      );

    const result = await startClientConfirmOrderCreation(mixedRequestData, "ct_123", "card");

    expect(requestMock).toHaveBeenNthCalledWith(
      2,
      expect.objectContaining({
        data: {
          retry_offer_codes: [
            {
              code: "SAVE",
              products: { "product-b ": { permalink: "product-b", quantity: 1 } },
            },
          ],
        },
      }),
    );
    expect(result.lineItems["product-b "]?.success).toBe(false);
    expect(result.offerCodes).toEqual([]);
  });

  it("does not restore a legacy code rejected by prepare when another line needs confirmation", async () => {
    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b ", permalink: "product-b" };
    const mixedRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    const activeOfferCodes = [
      { code: "SAVE", products: { "product-a": fixedDiscount(100), "product-b": fixedDiscount(100) } },
    ];
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          ...prepareResponse,
          line_items: {
            ...prepareResponse.line_items,
            "product-b ": {
              success: false,
              permalink: "product-b",
              error_message: "The discount is no longer available.",
              name: null,
              formatted_price: "$10",
              error_code: null,
              is_tax_mismatch: false,
              card_country: null,
              ip_country: null,
              updated_product: null,
            },
          },
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(jsonResponse({ success: true }));
    confirmPaymentMock.mockResolvedValueOnce({ error: { message: "Card failed." } });

    const result = await startClientConfirmOrderCreation(mixedRequestData, "ct_123", "card", activeOfferCodes);

    expect(result.offerCodes).toEqual([{ code: "SAVE", products: { "product-a": fixedDiscount(100) } }]);
  });

  it("reports a confirm failure to the server so redirect-method errors are visible in production", async () => {
    const activeOfferCodes = [{ code: "SAVE", products: { "product-a": fixedDiscount(100) } }];
    requestMock
      .mockResolvedValueOnce(jsonResponse(prepareResponse))
      .mockResolvedValueOnce(jsonResponse({ success: true, unavailable_once_per_cart_ids: [] }));
    const stripe = cast<Stripe>({});
    stripe.confirmPayment = vi.fn().mockResolvedValue({
      error: { type: "invalid_request_error", code: "payment_intent_unexpected_state", message: "Bad state." },
    });
    getStripeInstanceMock.mockResolvedValue(stripe);

    const result = await startClientConfirmOrderCreation(requestData, "ct_123", "card", activeOfferCodes);

    const reportRequest = requestMock.mock.calls.find(
      ([options]) => options.url === "/orders/order-token/confirm_error",
    )?.[0];
    expect(reportRequest).toMatchObject({
      method: "POST",
      url: "/orders/order-token/confirm_error",
      data: {
        stage: "confirm",
        stripe_error_type: "invalid_request_error",
        stripe_error_code: "payment_intent_unexpected_state",
        stripe_error_message: "Bad state.",
      },
    });
    // The buyer still sees the failure — reporting must not change the outcome.
    expect(Object.values(result.lineItems).every((lineItem) => !lineItem.success)).toBe(true);
    expect(result.offerCodes).toEqual(activeOfferCodes);
  });

  it("stops waiting for confirm-error cleanup and keeps capped codes unavailable", async () => {
    vi.useFakeTimers();
    try {
      const activeOfferCodes = [{ code: "SAVE", products: { "product-a": oncePerCartDiscount(100) } }];
      requestMock.mockResolvedValueOnce(jsonResponse(prepareResponse)).mockImplementationOnce(
        ({ abortSignal }) =>
          new Promise<Response>((_resolve, reject) => {
            abortSignal?.addEventListener("abort", () => reject(new Error("aborted")));
          }),
      );
      confirmPaymentMock.mockResolvedValueOnce({ error: { message: "Card failed." } });

      const resultPromise = startClientConfirmOrderCreation(requestData, "ct_123", "card", activeOfferCodes);
      await vi.advanceTimersByTimeAsync(5_000);
      const result = await resultPromise;

      expect(result.offerCodes).toEqual([]);
      const reportRequest = requestMock.mock.calls.find(
        ([options]) => options.url === "/orders/order-token/confirm_error",
      )?.[0];
      expect(reportRequest?.abortSignal?.aborted).toBe(true);
    } finally {
      vi.useRealTimers();
    }
  });

  it("does not restore a reserved once-per-cart code unless the server releases it", async () => {
    const activeOfferCodes = [{ code: "SAVE", products: { "product-a": oncePerCartDiscount(100) } }];
    requestMock
      .mockResolvedValueOnce(jsonResponse(prepareResponse))
      .mockResolvedValueOnce(jsonResponse({ success: true, unavailable_once_per_cart_ids: ["offer-code-1"] }));
    confirmPaymentMock.mockResolvedValueOnce({ error: { message: "Card failed." } });

    const result = await startClientConfirmOrderCreation(requestData, "ct_123", "card", activeOfferCodes);

    expect(result.offerCodes).toEqual([]);
  });

  it("restores a once-per-cart code after the server releases its reservation", async () => {
    const activeOfferCodes = [{ code: "SAVE", products: { "product-a": oncePerCartDiscount(100) } }];
    requestMock
      .mockResolvedValueOnce(jsonResponse(prepareResponse))
      .mockResolvedValueOnce(jsonResponse({ success: true, unavailable_once_per_cart_ids: [] }));
    confirmPaymentMock.mockResolvedValueOnce({ error: { message: "Card failed." } });

    const result = await startClientConfirmOrderCreation(requestData, "ct_123", "card", activeOfferCodes);

    expect(result.offerCodes).toEqual(activeOfferCodes);
  });

  it("keeps an uncapped once-per-cart code when no reservation can block retry", async () => {
    const activeOfferCodes = [{ code: "SAVE", products: { "product-a": oncePerCartDiscount(100, false) } }];
    requestMock
      .mockResolvedValueOnce(jsonResponse(prepareResponse))
      .mockResolvedValueOnce(jsonResponse({ success: true, unavailable_once_per_cart_ids: ["offer-code-1"] }));
    confirmPaymentMock.mockResolvedValueOnce({ error: { message: "Card failed." } });

    const result = await startClientConfirmOrderCreation(requestData, "ct_123", "card", activeOfferCodes);

    expect(result.offerCodes).toEqual(activeOfferCodes);
  });

  it("keeps a recovered capped code when a different code remains reserved", async () => {
    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b ", permalink: "product-b" };
    const mixedRequestData = { ...requestData, lineItems: [firstLine, secondLine] };
    const reservedCode = {
      code: "RESERVED",
      products: { "product-a": oncePerCartDiscount(100, true, "reserved-code") },
    };
    const recoveredCode = {
      code: "RECOVERED",
      products: { "product-b": oncePerCartDiscount(100, true, "recovered-code") },
    };
    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          ...prepareResponse,
          line_items: {
            ...prepareResponse.line_items,
            "product-b ": {
              success: false,
              permalink: "product-b",
              error_message: "Try again.",
              name: null,
              formatted_price: "$10",
              error_code: null,
              is_tax_mismatch: false,
              card_country: null,
              ip_country: null,
              updated_product: null,
            },
          },
          offer_codes: [recoveredCode],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          unavailable_once_per_cart_ids: ["reserved-code"],
        }),
      );
    confirmPaymentMock.mockResolvedValueOnce({ error: { message: "Card failed." } });

    const result = await startClientConfirmOrderCreation(mixedRequestData, "ct_123", "card", [
      reservedCode,
      recoveredCode,
    ]);

    expect(result.offerCodes).toEqual([recoveredCode]);
  });

  it("preserves active codes when a thrown confirmation error releases the attempt", async () => {
    const activeOfferCodes = [{ code: "SAVE", products: { "product-a": fixedDiscount(100) } }];
    requestMock
      .mockResolvedValueOnce(jsonResponse(prepareResponse))
      .mockResolvedValueOnce(jsonResponse({ success: true, unavailable_once_per_cart_ids: [] }));
    confirmPaymentMock.mockRejectedValueOnce(new Error("network down"));

    const result = await startClientConfirmOrderCreation(requestData, "ct_123", "card", activeOfferCodes);

    expect(Object.values(result.lineItems).every((lineItem) => !lineItem.success)).toBe(true);
    expect(result.offerCodes).toEqual(activeOfferCodes);
  });

  it("does not restore a reserved once-per-cart code when thrown-error cleanup fails", async () => {
    const activeOfferCodes = [{ code: "SAVE", products: { "product-a": oncePerCartDiscount(100) } }];
    requestMock
      .mockResolvedValueOnce(jsonResponse(prepareResponse))
      .mockResolvedValueOnce(jsonResponse({ success: true, unavailable_once_per_cart_ids: ["offer-code-1"] }));
    confirmPaymentMock.mockRejectedValueOnce(new Error("network down"));

    const result = await startClientConfirmOrderCreation(requestData, "ct_123", "card", activeOfferCodes);

    expect(result.offerCodes).toEqual([]);
  });

  it("reports the selected Payment Element row, which is the only method signal a decline carries", async () => {
    // A plain decline: Stripe returns no payment_method, so the server can only tell this is a
    // card from the selected row (gumroad-private#1514).
    requestMock
      .mockResolvedValueOnce(jsonResponse(prepareResponse))
      .mockResolvedValueOnce(jsonResponse({ success: true }));
    const stripe = cast<Stripe>({});
    stripe.confirmPayment = vi.fn().mockResolvedValue({
      error: { type: "card_error", code: "card_declined", message: "Your card was declined." },
    });
    getStripeInstanceMock.mockResolvedValue(stripe);

    await startClientConfirmOrderCreation(
      { ...requestData, paymentMethod: { ...clientConfirmPaymentMethod, selectedMethodType: "ideal" } },
      "ct_123",
      "ideal",
    );

    const reportRequest = requestMock.mock.calls.find(
      ([options]) => options.url === "/orders/order-token/confirm_error",
    )?.[0];
    expect(reportRequest).toMatchObject({
      url: "/orders/order-token/confirm_error",
      data: {
        payment_method_type: null,
        selected_payment_method_type: "ideal",
      },
    });
  });
});

// A CAPTCHA refusal happens in a before_action, so it arrives as a whole-order failure with no line
// items of its own. The offer of a challenge retry has to survive being fanned out across the cart
// (gumroad-private#1590).
describe("startOrderCreation", () => {
  beforeEach(() => {
    vi.stubGlobal("Routes", { orders_path: () => "/orders" });
    requestMock.mockReset();
  });

  it("surfaces the challenge-retry offer from a score-only CAPTCHA refusal", async () => {
    requestMock.mockResolvedValueOnce(
      jsonResponse({
        success: false,
        error_message: "Sorry, we could not complete this purchase",
        recaptcha_challenge_offer: "an-offer",
      }),
    );

    const result = await startOrderCreation(requestData);

    expect(result.recaptchaChallengeOffer).toBe("an-offer");
    // The refusal is still reported per line item, so a client that ignores the offer behaves as before.
    expect(result.lineItems["product-a "]).toMatchObject({ success: false });
  });

  it("does not offer a retry for an ordinary order failure", async () => {
    requestMock.mockResolvedValueOnce(jsonResponse({ success: false, error_message: "Try again." }));

    const result = await startOrderCreation(requestData);

    expect(result.recaptchaChallengeOffer).toBeNull();
    expect(result.recaptchaRequired).toBe(false);
  });

  it("resumes confirm_order before pending when setup succeeded but a later browser error aborts", async () => {
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardSetup = vi
      .fn()
      .mockResolvedValueOnce({ setupIntent: { id: "seti_a" } })
      .mockRejectedValueOnce(new Error("stripe.js blew up"));
    getStripeInstanceMock.mockResolvedValue(stripe);

    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b", permalink: "product-b" };
    const twoSellerRequestData = { ...requestData, lineItems: [firstLine, secondLine] };

    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: {
              success: true,
              requires_card_setup: true,
              client_secret: "seti_a_secret_abc",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
            [secondLine.uid]: {
              success: true,
              requires_card_setup: true,
              client_secret: "seti_b_secret_def",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: { success: true, processing: true, permalink: firstLine.permalink },
            [secondLine.uid]: {
              success: false,
              error_message: "Still waiting.",
              permalink: secondLine.permalink,
              name: "Product B",
              formatted_price: "$10",
              error_code: "processing",
              is_tax_mismatch: false,
              card_country: "IN",
              ip_country: "IN",
              updated_product: null,
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      );

    await expect(startOrderCreation(twoSellerRequestData, [])).rejects.toBeInstanceOf(PaymentConfirmedError);

    // Create once, then the catch-path resume confirm_order — never empty the cart on setup alone.
    expect(requestMock).toHaveBeenCalledTimes(2);
    expect(requestMock.mock.calls[1]?.[0]).toMatchObject({
      url: "/orders/order-token/confirm",
      data: { stripe_error: undefined },
    });
  });

  it("stops the follow-on confirm loop after a failed authentication when another group already confirmed", async () => {
    vi.stubGlobal("Routes", {
      orders_path: () => "/orders",
      confirm_order_path: (id: string) => `/orders/${id}/confirm`,
    });
    requestMock.mockReset();
    getStripeInstanceMock.mockReset();
    const stripe = cast<Stripe>({});
    stripe.confirmCardSetup = vi
      .fn()
      .mockResolvedValueOnce({ setupIntent: { id: "seti_a" } })
      .mockResolvedValueOnce({ error: { type: "card_error", message: "auth failed" } });
    getStripeInstanceMock.mockResolvedValue(stripe);

    const firstLine = requestData.lineItems.at(0);
    if (!firstLine) throw new Error("Missing test line item");
    const secondLine = { ...firstLine, uid: "product-b", permalink: "product-b" };
    const twoSellerRequestData = { ...requestData, lineItems: [firstLine, secondLine] };

    requestMock
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: {
              success: true,
              requires_card_setup: true,
              client_secret: "seti_a_secret",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: { success: true, processing: true, permalink: firstLine.permalink },
            [secondLine.uid]: {
              success: true,
              requires_card_setup: true,
              client_secret: "seti_b_secret",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: { success: true, processing: true, permalink: firstLine.permalink },
            [secondLine.uid]: {
              success: true,
              requires_card_setup: true,
              client_secret: "seti_b_secret",
              order: { id: "order-token", stripe_connect_account_id: null },
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          success: true,
          line_items: {
            [firstLine.uid]: { success: true, processing: true, permalink: firstLine.permalink },
            [secondLine.uid]: {
              success: false,
              error_message: "Authentication required.",
              permalink: secondLine.permalink,
              name: "",
              formatted_price: "",
              error_code: "requires_authentication",
              is_tax_mismatch: false,
              card_country: null,
              ip_country: null,
              updated_product: null,
            },
          },
          can_buyer_sign_up: false,
          offer_codes: [],
        }),
      );

    const processingError = await startOrderCreation(twoSellerRequestData, []).then(
      () => null,
      (error: unknown) => error,
    );
    expect(processingError).toBeInstanceOf(PaymentConfirmedError);
    if (!(processingError instanceof PaymentConfirmedError)) throw new Error("expected PaymentConfirmedError");
    expect(processingError.retryable?.lineItems[secondLine.uid]).toMatchObject({
      success: false,
    });

    // Create + first confirm + follow-on confirm + cancel leftover setup so B is retryable.
    expect(requestMock).toHaveBeenCalledTimes(4);
    expect(stripe.confirmCardSetup).toHaveBeenCalledTimes(2);
  });

  it("sends the offer back when resubmitting with a challenge token", async () => {
    requestMock.mockResolvedValueOnce(jsonResponse({ success: false, error_message: "Try again." }));

    await startOrderCreation({
      ...requestData,
      recaptchaResponse: "challenge-token",
      recaptchaChallengeOffer: "an-offer",
    });

    expect(requestMock).toHaveBeenCalledWith(
      expect.objectContaining({
        url: "/orders",
        data: expect.objectContaining({
          "g-recaptcha-response": "challenge-token",
          recaptcha_challenge_offer: "an-offer",
        }),
      }),
    );
  });

  it("sends no offer with an ordinary submission", async () => {
    requestMock.mockResolvedValueOnce(jsonResponse({ success: false, error_message: "Try again." }));

    await startOrderCreation(requestData);

    expect(requestMock).toHaveBeenCalledWith(
      expect.objectContaining({ data: expect.objectContaining({ recaptcha_challenge_offer: null }) }),
    );
  });
});
