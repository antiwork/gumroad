import { describe, expect, it } from "vitest";

import type { SurchargesResponse } from "$app/data/customer_surcharge";
import type { CurrencyCode } from "$app/utils/currency";

import {
  formatCheckoutPrice,
  formatPresentmentCents,
  getCheckoutBuyerCurrencyDisplay,
  getCheckoutBuyerCurrencyQuoteToken,
  getCheckoutListedCurrencyAmounts,
  getCheckoutListedCurrencyDisplay,
  getCheckoutPresentmentAmounts,
  getMatchingDirectListedAllocations,
  toBuyerCurrencyCents,
  toCanonicalCents,
} from "$app/components/Checkout/buyerCurrencyDisplay";
import type { CheckoutPaymentConfig } from "$app/components/Checkout/payment";

const surcharges = (overrides: Partial<SurchargesResponse> = {}): SurchargesResponse => ({
  vat_id_valid: false,
  has_vat_id_input: false,
  shipping_rate_cents: 0,
  tax_cents: 0,
  tax_included_cents: 0,
  subtotal: 1_000,
  buyer_currency_quote: {
    token: "quote-token",
    currency: "cad",
    canonical_total_cents: 1_000,
    presentment_total_cents: 1_250,
    charge_presentment_total_cents: 500,
    rate: 1.25,
    subunit_to_unit: 100,
    expires_at: "2026-07-01T00:00:00Z",
    line_allocations: [
      { permalink: "prod", price_cents: 1_250, tip_cents: 0, tax_cents: 0, shipping_cents: 0, total_cents: 1_250 },
    ],
  },
  ...overrides,
});

const cartOptions = { cartPermalinks: ["prod"] };

describe("getCheckoutBuyerCurrencyDisplay", () => {
  it("uses the locked surcharge quote as the checkout display rate", () => {
    const display = getCheckoutBuyerCurrencyDisplay(surcharges(), cartOptions);

    if (!display) throw new Error("Expected a buyer-currency display");
    expect(display).toEqual({
      currencyCode: "cad",
      rate: 1.25,
      subunitToUnit: 100,
      presentmentTotalCents: 1_250,
      chargePresentmentTotalCents: 500,
      futureInstallmentsPresentmentTotalCents: null,
      lineAllocations: [
        { permalink: "prod", price_cents: 1_250, tip_cents: 0, tax_cents: 0, shipping_cents: 0, total_cents: 1_250 },
      ],
    });
    expect(toBuyerCurrencyCents(1_000, display)).toBe(1_250);
    expect(toCanonicalCents(1_250, display)).toBe(1_000);
  });

  it("does not use buyer-currency display when there is no quote", () => {
    expect(getCheckoutBuyerCurrencyDisplay(surcharges({ buyer_currency_quote: null }), cartOptions)).toBeNull();
  });

  it("does not use buyer-currency display when the checkout will save the card", () => {
    // Saving a card charges through the canonical path, so displaying locked local-currency
    // totals would show an amount the buyer is never charged.
    expect(getCheckoutBuyerCurrencyDisplay(surcharges(), { ...cartOptions, willSaveCard: true })).toBeNull();
    expect(getCheckoutBuyerCurrencyDisplay(surcharges(), { ...cartOptions, willSaveCard: false })).not.toBeNull();
  });

  it("does not use buyer-currency display while a non-card payment method is selected", () => {
    // PayPal and wallet charges can only be canonical USD, so the cart must show the USD
    // totals those methods will actually charge — and withhold the quote token, which would
    // otherwise dead-end the charge (it fails closed on a token it cannot present).
    expect(getCheckoutBuyerCurrencyDisplay(surcharges(), { ...cartOptions, paymentMethod: "paypal" })).toBeNull();
    expect(
      getCheckoutBuyerCurrencyDisplay(surcharges(), { ...cartOptions, paymentMethod: "stripePaymentRequest" }),
    ).toBeNull();
    expect(getCheckoutBuyerCurrencyDisplay(surcharges(), { ...cartOptions, paymentMethod: "card" })).not.toBeNull();
  });

  it("does not use buyer-currency display when the allocation is missing or belongs to another cart", () => {
    const responseWithoutAllocations = surcharges();
    if (responseWithoutAllocations.buyer_currency_quote) {
      delete responseWithoutAllocations.buyer_currency_quote.line_allocations;
    }

    expect(getCheckoutBuyerCurrencyDisplay(responseWithoutAllocations, cartOptions)).toBeNull();
    expect(getCheckoutBuyerCurrencyDisplay(surcharges(), { cartPermalinks: ["other"] })).toBeNull();
  });

  it("accepts a line whose total is lower than its price by the tax a business tax ID removed", () => {
    const responseWithTotal = (totalCents: number) =>
      surcharges({
        vat_id_valid: true,
        subtotal: 833,
        tax_removed_cents: 167,
        buyer_currency_quote: {
          token: "quote-token",
          currency: "cad",
          canonical_total_cents: 833,
          presentment_total_cents: totalCents,
          rate: 1.25,
          subunit_to_unit: 100,
          expires_at: "2026-07-01T00:00:00Z",
          line_allocations: [
            {
              permalink: "prod",
              price_cents: 1_250,
              tip_cents: 0,
              tax_cents: 0,
              tax_removed_cents: 209,
              shipping_cents: 0,
              total_cents: totalCents,
            },
          ],
        },
      });

    expect(getCheckoutBuyerCurrencyDisplay(responseWithTotal(1_041), cartOptions)?.presentmentTotalCents).toBe(1_041);
    expect(getCheckoutBuyerCurrencyDisplay(responseWithTotal(1_250), cartOptions)).toBeNull();
  });
});

describe("getCheckoutPresentmentAmounts", () => {
  // The PR's odd-cent example: 334 + 667 cents at a 1.25 rate. Converting each line
  // independently renders 418 + 834 = 1252, one cent above the locked/charged total of
  // 1251; the server allocation is [417, 834].
  const oddCentDisplay = () =>
    getCheckoutBuyerCurrencyDisplay(
      surcharges({
        subtotal: 1_001,
        buyer_currency_quote: {
          token: "quote-token",
          currency: "cad",
          canonical_total_cents: 1_001,
          presentment_total_cents: 1_251,
          rate: 1.25,
          subunit_to_unit: 100,
          expires_at: "2026-07-01T00:00:00Z",
          line_allocations: [
            { permalink: "first", price_cents: 417, tip_cents: 0, tax_cents: 0, shipping_cents: 0, total_cents: 417 },
            { permalink: "second", price_cents: 834, tip_cents: 0, tax_cents: 0, shipping_cents: 0, total_cents: 834 },
          ],
        },
      }),
      { cartPermalinks: ["first", "second"] },
    );

  it("renders the server's allocated line amounts so the visible lines sum exactly to the locked total", () => {
    const amounts = getCheckoutPresentmentAmounts(oddCentDisplay(), [
      { permalink: "first", discountCents: 0, unitPriceCents: 1_000, quantity: 1 },
      { permalink: "second", discountCents: 0, unitPriceCents: 1_000, quantity: 1 },
    ]);

    if (!amounts) throw new Error("Expected presentment amounts");
    expect(amounts.linePriceCents).toEqual([417, 834]);
    expect(amounts.totalCents).toBe(1_251);
    // The independently rounded conversions (418 + 834) would NOT reconcile; the allocated
    // amounts must.
    expect(
      amounts.linePriceCents.reduce((sum, cents) => sum + cents, 0) -
        amounts.discountCents +
        amounts.taxCents +
        amounts.shippingCents +
        amounts.tipCents,
    ).toBe(amounts.totalCents);
    expect(amounts.subtotalCents).toBe(1_251);
  });

  it("reconciles every visible row (lines, discount, tip, tax, shipping) to the locked total", () => {
    const display = getCheckoutBuyerCurrencyDisplay(
      surcharges({
        buyer_currency_quote: {
          token: "quote-token",
          currency: "cad",
          canonical_total_cents: 1_850,
          presentment_total_cents: 2_313,
          rate: 1.25,
          subunit_to_unit: 100,
          expires_at: "2026-07-01T00:00:00Z",
          line_allocations: [
            {
              permalink: "first",
              price_cents: 1_250,
              tip_cents: 125,
              tax_cents: 63,
              shipping_cents: 250,
              total_cents: 1_688,
            },
            { permalink: "second", price_cents: 625, tip_cents: 0, tax_cents: 0, shipping_cents: 0, total_cents: 625 },
          ],
        },
      }),
      { cartPermalinks: ["first", "second"] },
    );

    // The first line is displayed pre-discount (the discount has its own row), so its
    // visible price is the allocated charged amount plus the converted 100-cent discount.
    const amounts = getCheckoutPresentmentAmounts(display, [
      { permalink: "first", discountCents: 100, unitPriceCents: 1_000, quantity: 1 },
      { permalink: "second", discountCents: 0, unitPriceCents: 1_000, quantity: 1 },
    ]);

    if (!amounts) throw new Error("Expected presentment amounts");
    expect(amounts.linePriceCents).toEqual([1_375, 625]);
    expect(amounts.discountCents).toBe(125);
    expect(amounts.tipCents).toBe(125);
    expect(amounts.taxCents).toBe(63);
    expect(amounts.shippingCents).toBe(250);
    expect(amounts.subtotalCents).toBe(2_125);
    expect(amounts.subtotalCents - amounts.discountCents + amounts.taxCents + amounts.shippingCents).toBe(
      amounts.totalCents,
    );
  });

  it("shows a line the server priced like the product page at the page's own price before the discount", () => {
    const pricing = {
      exchange_rate: 1,
      rate: 0.9,
      subunit_to_unit: 100,
      whole_units: false,
      ending: {
        percent_caps: [{ below_minor: null, max_percent: 10 }],
        wide_step_max_per_thousand: 15,
        whole_price_from_units: 100,
        max_down_per_thousand: 100,
      },
    };
    const display = getCheckoutBuyerCurrencyDisplay(
      surcharges({
        buyer_currency_quote: {
          token: "quote-token",
          currency: "eur",
          canonical_total_cents: 3_198,
          presentment_total_cents: 2_798,
          rate: 0.9,
          subunit_to_unit: 100,
          expires_at: "2026-07-01T00:00:00Z",
          line_allocations: [
            {
              permalink: "first",
              price_cents: 2_798,
              tip_cents: 0,
              tax_cents: 0,
              shipping_cents: 0,
              total_cents: 2_798,
              pricing,
            },
          ],
        },
      }),
      { cartPermalinks: ["first"] },
    );
    // $19.99 is €17.99 on the page and $15.99 is €13.99, twice each.
    const amounts = getCheckoutPresentmentAmounts(display, [
      { permalink: "first", discountCents: 800, unitPriceCents: 1_999, quantity: 2 },
    ]);
    expect(amounts?.linePriceCents).toEqual([3_598]);
    expect(amounts?.discountCents).toBe(800);
    expect(amounts?.totalCents).toBe(2_798);
  });

  it("sums the tax inside the line prices apart from the tax that is added to them", () => {
    const display = getCheckoutBuyerCurrencyDisplay(
      surcharges({
        subtotal: 2_000,
        tax_included_cents: 250,
        buyer_currency_quote: {
          token: "quote-token",
          currency: "cad",
          canonical_total_cents: 2_000,
          presentment_total_cents: 2_500,
          rate: 1.25,
          subunit_to_unit: 100,
          expires_at: "2026-07-01T00:00:00Z",
          line_allocations: [
            {
              permalink: "first",
              price_cents: 1_250,
              tip_cents: 0,
              tax_cents: 0,
              tax_included_cents: 208,
              shipping_cents: 0,
              total_cents: 1_250,
            },
            {
              permalink: "second",
              price_cents: 1_250,
              tip_cents: 0,
              tax_cents: 0,
              tax_included_cents: 105,
              shipping_cents: 0,
              total_cents: 1_250,
            },
          ],
        },
      }),
      { cartPermalinks: ["first", "second"] },
    );

    const amounts = getCheckoutPresentmentAmounts(display, [
      { permalink: "first", discountCents: 0, unitPriceCents: 1_000, quantity: 1 },
      { permalink: "second", discountCents: 0, unitPriceCents: 1_000, quantity: 1 },
    ]);

    if (!amounts) throw new Error("Expected presentment amounts");
    expect(amounts.taxIncludedCents).toBe(313);
    expect(amounts.taxRemovedCents).toBe(0);
    expect(amounts.taxCents).toBe(0);
    expect(amounts.subtotalCents).toBe(2_500);
    expect(amounts.totalCents).toBe(2_500);
  });

  it("reconciles the listed price and the removed tax to the locked total", () => {
    const display = getCheckoutBuyerCurrencyDisplay(
      surcharges({
        vat_id_valid: true,
        subtotal: 833,
        tax_removed_cents: 167,
        buyer_currency_quote: {
          token: "quote-token",
          currency: "cad",
          canonical_total_cents: 833,
          presentment_total_cents: 1_041,
          rate: 1.25,
          subunit_to_unit: 100,
          expires_at: "2026-07-01T00:00:00Z",
          line_allocations: [
            {
              permalink: "prod",
              price_cents: 1_250,
              tip_cents: 0,
              tax_cents: 0,
              tax_removed_cents: 209,
              shipping_cents: 0,
              total_cents: 1_041,
            },
          ],
        },
      }),
      cartOptions,
    );

    const amounts = getCheckoutPresentmentAmounts(display, [
      { permalink: "prod", discountCents: 0, unitPriceCents: 1_000, quantity: 1 },
    ]);

    if (!amounts) throw new Error("Expected presentment amounts");
    expect(amounts.taxRemovedCents).toBe(209);
    expect(amounts.taxIncludedCents).toBe(0);
    expect(amounts.subtotalCents).toBe(1_250);
    expect(amounts.subtotalCents - amounts.taxRemovedCents).toBe(amounts.totalCents);
  });

  it("returns null while the allocation does not line up with the cart lines", () => {
    // Defense in depth for a caller holding a display derived from an earlier cart.
    expect(
      getCheckoutPresentmentAmounts(oddCentDisplay(), [
        { permalink: "first", discountCents: 0, unitPriceCents: 1_000, quantity: 1 },
      ]),
    ).toBeNull();
    expect(
      getCheckoutPresentmentAmounts(oddCentDisplay(), [
        { permalink: "first", discountCents: 0, unitPriceCents: 1_000, quantity: 1 },
        { permalink: "other", discountCents: 0, unitPriceCents: 1_000, quantity: 1 },
      ]),
    ).toBeNull();
    expect(getCheckoutPresentmentAmounts(null, [])).toBeNull();
  });
});

describe("getCheckoutBuyerCurrencyQuoteToken", () => {
  it("sends the locked quote token only when buyer-currency totals are displayed", () => {
    expect(getCheckoutBuyerCurrencyQuoteToken(surcharges(), cartOptions)).toBe("quote-token");
    // Saving the card charges canonically, so the token must be withheld with the display.
    expect(getCheckoutBuyerCurrencyQuoteToken(surcharges(), { ...cartOptions, willSaveCard: true })).toBeNull();
    // A non-card method (PayPal) also charges canonically; sending the token with it would
    // make the charge fail closed on every attempt instead of completing in USD.
    expect(getCheckoutBuyerCurrencyQuoteToken(surcharges(), { ...cartOptions, paymentMethod: "paypal" })).toBeNull();
    expect(getCheckoutBuyerCurrencyQuoteToken(surcharges({ buyer_currency_quote: null }), cartOptions)).toBeNull();
    expect(getCheckoutBuyerCurrencyQuoteToken(null, cartOptions)).toBeNull();
  });

  it("withholds the token when the quote allocation cannot be displayed", () => {
    const response = surcharges();
    if (response.buyer_currency_quote) delete response.buyer_currency_quote.line_allocations;

    expect(getCheckoutBuyerCurrencyQuoteToken(response, cartOptions)).toBeNull();
    expect(getCheckoutBuyerCurrencyQuoteToken(surcharges(), { cartPermalinks: ["other"] })).toBeNull();
  });
});

describe("formatCheckoutPrice", () => {
  it("formats buyer-currency amounts using the backend's minor-unit scale", () => {
    expect(formatCheckoutPrice(1_000, { currencyCode: "cad", rate: 1.25, subunitToUnit: 100 })).toBe("CA$12.50");
  });

  it("formats zero-decimal buyer currencies as whole units", () => {
    expect(formatCheckoutPrice(1_000, { currencyCode: "jpy", rate: 1.441, subunitToUnit: 1 })).toBe("¥1,441");
  });

  it("does not divide by the heuristic subunit when the backend scale is 1", () => {
    // Guards against falling back to the currencies.json single_unit heuristic, which would
    // divide non-flagged currencies by 100 regardless of how the backend denominates them.
    expect(formatCheckoutPrice(1_441, { currencyCode: "jpy", rate: 1, subunitToUnit: 1 })).toBe("¥1,441");
  });

  it("formats canonical USD when no buyer-currency display exists", () => {
    expect(formatCheckoutPrice(1_000, null)).toBe("US$10");
  });

  it("drops .00 on whole buyer-currency amounts the same way USD does", () => {
    expect(formatCheckoutPrice(0, { currencyCode: "gbp", rate: 1, subunitToUnit: 100 })).toBe("£0");
    expect(formatCheckoutPrice(1_000, { currencyCode: "gbp", rate: 0.8, subunitToUnit: 100 })).toBe("£8");
  });

  it("keeps two decimals on fractional buyer-currency amounts", () => {
    expect(formatCheckoutPrice(1_000, { currencyCode: "gbp", rate: 0.749, subunitToUnit: 100 })).toBe("£7.49");
  });
});

describe("getCheckoutListedCurrencyDisplay", () => {
  type ClientConfirmPayment = Extract<CheckoutPaymentConfig, { integration: "payment_element_client_confirm" }>;

  // A BRL product paid with Pix: the element mounts in BRL, the charge bills the listed
  // R$49.90 directly, and there is no FX quote anywhere in the flow.
  const listedCurrencyPayment = (
    listedCurrencyDisplay: { currency: string; subunit_to_unit: number } | null = {
      currency: "brl",
      subunit_to_unit: 100,
    },
  ): ClientConfirmPayment => ({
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
      listed_currency_display: listedCurrencyDisplay,
      payment_method_types: ["card", "pix"],
      payment_method_list_token: null,
      stripe_link_enabled: false,
      stripe_connect_account_id: null,
    },
  });

  const brlCartItems = (overrides: { currencyCode?: CurrencyCode; exchangeRate?: number; creatorId?: string } = {}) => [
    {
      product: {
        currency_code: overrides.currencyCode ?? "brl",
        exchange_rate: overrides.exchangeRate ?? 5.45,
        creator: { id: overrides.creatorId ?? "seller-a" },
      },
    },
  ];

  const recurringUpiPayment = (): ClientConfirmPayment => ({
    ...listedCurrencyPayment({ currency: "inr", subunit_to_unit: 100 }),
    recurring_upi_registration: true,
    save_card_available: false,
    elements_options: {
      ...listedCurrencyPayment().elements_options,
      currency: "inr",
      presentment_amount_cents: 73_000,
      listed_currency_display: { currency: "inr", subunit_to_unit: 100 },
      payment_method_types: ["card", "upi"],
    },
  });

  const directListedCardPayment = (): CheckoutPaymentConfig => {
    const payment = listedCurrencyPayment();
    if (payment.integration !== "payment_element_client_confirm") throw new Error("unexpected payment config");
    return {
      ...payment,
      elements_options: { ...payment.elements_options, direct_listed_card: true },
    };
  };

  it("renders the listed currency for a method-forced cart priced in that currency", () => {
    const listed = getCheckoutListedCurrencyDisplay(listedCurrencyPayment(), brlCartItems());

    expect(listed).toEqual({ currencyCode: "brl", rate: 5.45, subunitToUnit: 100 });
  });

  it("keeps tips on the direct-listed card lane but falls back for shipping", () => {
    expect(getCheckoutListedCurrencyDisplay(directListedCardPayment(), brlCartItems(), { hasTip: true })).toEqual({
      currencyCode: "brl",
      rate: 5.45,
      subunitToUnit: 100,
    });
    expect(
      getCheckoutListedCurrencyDisplay(directListedCardPayment(), brlCartItems(), { hasShipping: true }),
    ).toBeNull();
    expect(getCheckoutListedCurrencyDisplay(listedCurrencyPayment(), brlCartItems(), { hasTip: true })).not.toBeNull();
  });

  it("keeps the listed currency for a cart that ships when the server charges its shipping that way", () => {
    const payment = directListedCardPayment();
    if (payment.integration !== "payment_element_client_confirm") throw new Error("unexpected payment config");
    const shippingPayment: CheckoutPaymentConfig = {
      ...payment,
      elements_options: { ...payment.elements_options, direct_listed_shipping: true },
    };

    expect(getCheckoutListedCurrencyDisplay(shippingPayment, brlCartItems(), { hasShipping: true })).toEqual({
      currencyCode: "brl",
      rate: 5.45,
      subunitToUnit: 100,
    });
  });

  it("stays in canonical USD when the server did not choose the listed-currency lane", () => {
    expect(getCheckoutListedCurrencyDisplay(listedCurrencyPayment(null), brlCartItems())).toBeNull();
  });

  it("renders the listed currency for a multi-item cart uniformly priced in it", () => {
    expect(getCheckoutListedCurrencyDisplay(listedCurrencyPayment(), [...brlCartItems(), ...brlCartItems()])).toEqual({
      currencyCode: "brl",
      rate: 5.45,
      subunitToUnit: 100,
    });
  });

  it("stays in canonical USD when same-currency items come from two sellers", () => {
    expect(
      getCheckoutListedCurrencyDisplay(listedCurrencyPayment(), [
        ...brlCartItems(),
        ...brlCartItems({ creatorId: "seller-b" }),
      ]),
    ).toBeNull();
  });

  it("stays in canonical USD for an empty cart or one mixing pricing currencies", () => {
    expect(getCheckoutListedCurrencyDisplay(listedCurrencyPayment(), [])).toBeNull();
    // One USD line beside a BRL line means the server mounted the canonical USD element, so
    // displaying the listed currency would lie.
    expect(
      getCheckoutListedCurrencyDisplay(listedCurrencyPayment(), [
        ...brlCartItems(),
        ...brlCartItems({ currencyCode: "usd" }),
      ]),
    ).toBeNull();
  });

  it("stays in canonical USD when items disagree on the exchange rate", () => {
    // A partial rate reload could leave same-currency items on split rates; converting shared
    // USD rows (tax, shipping) with either rate could disagree with the charge.
    expect(
      getCheckoutListedCurrencyDisplay(listedCurrencyPayment(), [
        ...brlCartItems(),
        ...brlCartItems({ exchangeRate: 5.5 }),
      ]),
    ).toBeNull();
  });

  it("stays in canonical USD when the cart's product is not priced in the element's currency", () => {
    expect(getCheckoutListedCurrencyDisplay(listedCurrencyPayment(), brlCartItems({ currencyCode: "usd" }))).toBeNull();
  });

  it("stays in canonical USD when the product has no usable exchange rate", () => {
    // A zero rate would convert every USD-side row (tax, shipping) to zero.
    expect(getCheckoutListedCurrencyDisplay(listedCurrencyPayment(), brlCartItems({ exchangeRate: 0 }))).toBeNull();
  });

  // Only a new card confirmed through the Payment Element reaches Charge::MethodForcedPresentment.
  // Every other selection charges canonical USD, so the summary must keep showing USD for it.
  it("stays in canonical USD while the buyer pays with a card already on file", () => {
    // This is the DEFAULT for any returning buyer, so getting it wrong would mis-display the
    // common case rather than an edge case.
    expect(
      getCheckoutListedCurrencyDisplay(listedCurrencyPayment(), brlCartItems(), { usingSavedCard: true }),
    ).toBeNull();
  });

  it("stays in canonical USD while a non-card payment method is selected", () => {
    // PayPal charges USD or the merchant-account currency at its own rate, never the listed price.
    expect(
      getCheckoutListedCurrencyDisplay(listedCurrencyPayment(), brlCartItems(), { paymentMethod: "paypal" }),
    ).toBeNull();
  });

  it("stays in canonical USD for installment and ordinary subscription carts", () => {
    const brlItem = {
      product: { currency_code: "brl" as const, exchange_rate: 5.45, creator: { id: "seller-a" } },
    };
    expect(
      getCheckoutListedCurrencyDisplay(listedCurrencyPayment(), [{ ...brlItem, pay_in_installments: true }]),
    ).toBeNull();
    expect(
      getCheckoutListedCurrencyDisplay(listedCurrencyPayment(), [{ ...brlItem, recurrence: "monthly" }]),
    ).toBeNull();
  });

  // A same-currency MEMBERSHIP (gumroad#9391). The plan is listed in EUR and the buyer's IP
  // resolves to EUR, so the server mounts the payment element in EUR at the listed cents. A
  // recurring cart can never reach client-confirm, so before gp#2502 the summary rows above that
  // EUR sheet were the canonical USD conversion of the same cart.
  const membershipPayment = (directListedMembership: boolean): CheckoutPaymentConfig => ({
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
      direct_listed_membership: directListedMembership,
      presentment_amount_cents: 2_000,
      listed_currency_display: { currency: "eur", subunit_to_unit: 100 },
      direct_listed_currency_rate: 0.920513,
      payment_method_types: ["card"],
      payment_method_creation: "manual",
      payment_method_list_token: "signed-token",
      stripe_link_enabled: false,
    },
  });

  const eurMembershipItem = (overrides: { currencyCode?: CurrencyCode; exchangeRate?: number } = {}) => [
    {
      product: {
        currency_code: overrides.currencyCode ?? ("eur" as const),
        exchange_rate: overrides.exchangeRate ?? 0.920513,
        creator: { id: "seller-a" },
      },
      recurrence: "monthly",
    },
  ];

  it("renders the listed currency for a same-currency membership on the server-confirm element", () => {
    expect(getCheckoutListedCurrencyDisplay(membershipPayment(true), eurMembershipItem())).toEqual({
      currencyCode: "eur",
      rate: 0.920513,
      subunitToUnit: 100,
    });
  });

  it("stays in canonical USD for a server-confirm element the server did not mark as listed", () => {
    // Every other server-confirm element charges canonical USD, whatever the cart is priced in.
    expect(getCheckoutListedCurrencyDisplay(membershipPayment(false), eurMembershipItem())).toBeNull();
  });

  it("stays in canonical USD for a membership cart that ships, or that is not recurring", () => {
    // The presenter refuses `is_physical` for this lane, and a one-time cart is not a membership.
    expect(
      getCheckoutListedCurrencyDisplay(membershipPayment(true), eurMembershipItem(), { hasShipping: true }),
    ).toBeNull();
    expect(
      getCheckoutListedCurrencyDisplay(membershipPayment(true), [
        { product: { currency_code: "eur" as const, exchange_rate: 0.920513, creator: { id: "seller-a" } } },
      ]),
    ).toBeNull();
  });

  it("stays in canonical USD when the membership's plan is priced in another currency", () => {
    expect(
      getCheckoutListedCurrencyDisplay(membershipPayment(true), eurMembershipItem({ currencyCode: "usd" })),
    ).toBeNull();
  });

  it("stays in canonical USD for a membership while a saved card or PayPal is selected", () => {
    // Both leave the listed-currency element for the canonical USD charge (payment.ts
    // getServerConfirmDirectListedCurrency).
    expect(
      getCheckoutListedCurrencyDisplay(membershipPayment(true), eurMembershipItem(), { usingSavedCard: true }),
    ).toBeNull();
    expect(
      getCheckoutListedCurrencyDisplay(membershipPayment(true), eurMembershipItem(), { paymentMethod: "paypal" }),
    ).toBeNull();
  });

  it("renders INR for the server-selected recurring UPI registration lane", () => {
    expect(
      getCheckoutListedCurrencyDisplay(recurringUpiPayment(), [
        {
          product: { currency_code: "inr", exchange_rate: 85.4, creator: { id: "seller-a" } },
          recurrence: "monthly",
        },
      ]),
    ).toEqual({ currencyCode: "inr", rate: 85.4, subunitToUnit: 100 });
  });
});

describe("getCheckoutListedCurrencyAmounts", () => {
  const brl = { currencyCode: "brl" as const, rate: 5.45, subunitToUnit: 100 };

  it("shows listed prices verbatim and converts the USD-side tax and shipping at the stored rate", () => {
    // R$49.90 listed. The surcharge endpoint returns tax and shipping in USD (109 and 545
    // cents), which the charge converts back with this same stored rate — 109 * 5.45 = 594.05
    // and 545 * 5.45 = 2,970.25 — so the visible total equals the intent amount.
    const amounts = getCheckoutListedCurrencyAmounts(brl, {
      lines: [{ priceCents: 4_990, discountCents: 0 }],
      tipCents: 0,
      usdTaxCents: 109,
      usdTaxIncludedCents: 0,
      usdShippingCents: 545,
    });

    if (!amounts) throw new Error("Expected listed-currency amounts");
    expect(amounts.linePriceCents).toEqual([4_990]);
    expect(amounts.taxCents).toBe(594);
    expect(amounts.shippingCents).toBe(2_970);
    expect(amounts.subtotalCents).toBe(4_990);
    expect(amounts.totalCents).toBe(4_990 + 594 + 2_970);
  });

  it("keeps the listed price out of the USD round trip that produced the reported bug", () => {
    // The old rendering divided the listed price by the exchange rate, so a R$49.90 product
    // showed about US$9.15 next to a Stripe sheet charging R$49.90. The listed amount must
    // come through untouched.
    const amounts = getCheckoutListedCurrencyAmounts(brl, {
      lines: [{ priceCents: 4_990, discountCents: 0 }],
      tipCents: 0,
      usdTaxCents: 0,
      usdTaxIncludedCents: 0,
      usdShippingCents: 0,
    });

    if (!amounts) throw new Error("Expected listed-currency amounts");
    expect(amounts.totalCents).toBe(4_990);
    expect(formatPresentmentCents(amounts.totalCents, brl)).toBe("R$49.90");
    expect(Math.floor(4_990 / brl.rate)).toBe(915);
  });

  it("itemizes the discount and adds the tip in the listed currency", () => {
    const amounts = getCheckoutListedCurrencyAmounts(brl, {
      lines: [{ priceCents: 4_990, discountCents: 1_000 }],
      tipCents: 500,
      usdTaxCents: 0,
      usdTaxIncludedCents: 0,
      usdShippingCents: 0,
    });

    if (!amounts) throw new Error("Expected listed-currency amounts");
    expect(amounts.discountCents).toBe(1_000);
    expect(amounts.tipCents).toBe(500);
    expect(amounts.subtotalCents).toBe(5_490);
    expect(amounts.totalCents).toBe(4_490);
  });

  it("displays included tax without adding it to the total", () => {
    // Tax included in the price is already inside the line price, exactly as the canonical
    // USD total treats it — double-counting it would overstate what the buyer pays.
    const amounts = getCheckoutListedCurrencyAmounts(brl, {
      lines: [{ priceCents: 4_990, discountCents: 0 }],
      tipCents: 0,
      usdTaxCents: 0,
      usdTaxIncludedCents: 100,
      usdShippingCents: 0,
    });

    if (!amounts) throw new Error("Expected listed-currency amounts");
    expect(amounts.taxIncludedCents).toBe(545);
    expect(amounts.totalCents).toBe(4_990);
  });

  it("takes the tax that a business tax ID removes off the total", () => {
    const amounts = getCheckoutListedCurrencyAmounts(brl, {
      lines: [{ priceCents: 4_990, discountCents: 0 }],
      tipCents: 0,
      usdTaxCents: 0,
      usdTaxIncludedCents: 0,
      usdTaxRemovedCents: 100,
      usdShippingCents: 0,
    });

    if (!amounts) throw new Error("Expected listed-currency amounts");
    expect(amounts.taxRemovedCents).toBe(545);
    expect(amounts.subtotalCents).toBe(4_990);
    expect(amounts.totalCents).toBe(4_990 - 545);
  });

  it("prefers the server's per-line split for the included and the removed tax", () => {
    const amounts = getCheckoutListedCurrencyAmounts(brl, {
      lines: [
        { priceCents: 4_990, discountCents: 0 },
        { priceCents: 4_990, discountCents: 0 },
      ],
      tipCents: 0,
      usdTaxCents: 0,
      usdTaxIncludedCents: 100,
      usdTaxRemovedCents: 100,
      usdShippingCents: 0,
      listedTaxIncludedCents: 544,
      listedTaxRemovedCents: 546,
    });

    if (!amounts) throw new Error("Expected listed-currency amounts");
    expect(amounts.taxIncludedCents).toBe(544);
    expect(amounts.taxRemovedCents).toBe(546);
    expect(amounts.totalCents).toBe(9_980 - 546);
  });

  it("sums the server's per-line tax instead of converting the USD aggregate", () => {
    // Two 1c USD tax lines at rate 1.5: the charge rounds each line (2 + 2 = 4), while one
    // conversion of the 2c aggregate rounds to 3. The summary has to show what is charged.
    const cad = { currencyCode: "cad" as const, rate: 1.5, subunitToUnit: 100 };
    const amounts = getCheckoutListedCurrencyAmounts(cad, {
      lines: [
        { priceCents: 1_000, discountCents: 0 },
        { priceCents: 1_000, discountCents: 0 },
      ],
      tipCents: 0,
      usdTaxCents: 2,
      usdTaxIncludedCents: 0,
      usdShippingCents: 0,
      listedTaxCents: 4,
      listedShippingCents: 0,
    });

    if (!amounts) throw new Error("Expected listed-currency amounts");
    expect(amounts.taxCents).toBe(4);
    expect(amounts.totalCents).toBe(2_004);
  });

  it("matches direct-listed allocations to the cart before their sums may be used", () => {
    const allocation = (permalink: string) => ({
      permalink,
      price_cents: 1_000,
      tip_cents: 0,
      tax_cents: 2,
      shipping_cents: 0,
      total_cents: 1_002,
    });
    const allocations = [allocation("product-a"), allocation("product-b")];

    expect(
      getMatchingDirectListedAllocations({ direct_listed_line_allocations: allocations }, ["product-a", "product-b"]),
    ).toEqual(allocations);
    expect(
      getMatchingDirectListedAllocations({ direct_listed_line_allocations: allocations }, ["product-b", "product-a"]),
    ).toBeNull();
    expect(
      getMatchingDirectListedAllocations({ direct_listed_line_allocations: allocations }, ["product-a"]),
    ).toBeNull();
    expect(getMatchingDirectListedAllocations({ direct_listed_line_allocations: null }, ["product-a"])).toBeNull();
  });

  it("returns nothing when there is no listed-currency lane", () => {
    expect(
      getCheckoutListedCurrencyAmounts(null, {
        lines: [{ priceCents: 4_990, discountCents: 0 }],
        tipCents: 0,
        usdTaxCents: 0,
        usdTaxIncludedCents: 0,
        usdShippingCents: 0,
      }),
    ).toBeNull();
  });
});
