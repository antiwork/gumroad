import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { getApplePayRecurringPaymentRequest } from "$app/components/Checkout/applePayRecurringPaymentRequest";
import { Product } from "$app/components/Checkout/payment";

const MANAGEMENT_URL = "https://gumroad.com/library";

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

const membership = (overrides: Partial<Product> = {}) =>
  product({ nativeType: "membership", recurrence: "monthly", ...overrides });

describe("getApplePayRecurringPaymentRequest", () => {
  // End dates are derived from the current date, so every example that asserts one runs against a
  // pinned clock. Left on the real clock they only pass on days whose target month is long enough
  // to hold the same day-of-month, so they go red on the 31st of a month 11 or 9 months ahead of a
  // 30-day one. Examples below that pin their own date override this.
  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date(2026, 2, 15)); // March 15, 2026
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it("returns null for a one-time cart", () => {
    expect(getApplePayRecurringPaymentRequest([product()], MANAGEMENT_URL)).toBeNull();
  });

  it("returns null for a multi-seller one-time cart", () => {
    expect(getApplePayRecurringPaymentRequest([product(), product({ permalink: "b" })], MANAGEMENT_URL)).toBeNull();
  });

  it("declares a monthly recurring request for a single membership", () => {
    const request = getApplePayRecurringPaymentRequest([membership()], MANAGEMENT_URL);
    expect(request).toEqual({
      paymentDescription: "Product A",
      managementURL: MANAGEMENT_URL,
      regularBilling: {
        label: "Product A",
        amount: 1_000,
        recurringPaymentIntervalUnit: "month",
        recurringPaymentIntervalCount: 1,
      },
      billingAgreement: "$10 a month until you cancel. Manage or cancel anytime from your Gumroad library.",
    });
  });

  it.each([
    ["quarterly", "month", 3],
    ["biannually", "month", 6],
    ["yearly", "year", 1],
    ["every_two_years", "year", 2],
  ] as const)("maps the %s recurrence onto the sheet interval", (recurrence, unit, count) => {
    const request = getApplePayRecurringPaymentRequest([membership({ recurrence })], MANAGEMENT_URL);
    expect(request?.regularBilling.recurringPaymentIntervalUnit).toBe(unit);
    expect(request?.regularBilling.recurringPaymentIntervalCount).toBe(count);
  });

  it("bills renewals at the renewal price when it differs from today's charge", () => {
    const request = getApplePayRecurringPaymentRequest(
      [membership({ price: 500, renewalPriceCents: 1_000 })],
      MANAGEMENT_URL,
    );
    expect(request?.regularBilling.amount).toBe(1_000);
    expect(request?.billingAgreement).toContain("$10 a month");
  });

  it("bounds the agreement with an end date for a fixed-duration membership", () => {
    // A 12-month membership billed monthly makes 12 payments; the first is charged today, so the
    // agreement ends 11 months out — February 15, 2027 from the pinned March 15, 2026.
    const request = getApplePayRecurringPaymentRequest([membership({ durationInMonths: 12 })], MANAGEMENT_URL);
    const endDate = request?.regularBilling.recurringPaymentEndDate;
    expect(endDate?.getFullYear()).toBe(2027);
    expect(endDate?.getMonth()).toBe(1); // February
    expect(endDate?.getDate()).toBe(15);
    expect(request?.billingAgreement).toBe("$10 a month for 12 payments. Manage anytime from your Gumroad library.");
  });

  it("computes billing cycles from the recurrence interval for fixed-duration memberships", () => {
    // 12 months billed quarterly = 4 payments, ending 9 months out — December 15, 2026.
    const request = getApplePayRecurringPaymentRequest(
      [membership({ recurrence: "quarterly", durationInMonths: 12 })],
      MANAGEMENT_URL,
    );
    const endDate = request?.regularBilling.recurringPaymentEndDate;
    expect(endDate?.getFullYear()).toBe(2026);
    expect(endDate?.getMonth()).toBe(11); // December
    expect(endDate?.getDate()).toBe(15);
    expect(request?.billingAgreement).toContain("for 4 payments");
  });

  it("returns null for a single-charge fixed-duration membership so it is treated as a one-time purchase", () => {
    const request = getApplePayRecurringPaymentRequest(
      [membership({ recurrence: "yearly", durationInMonths: 12 })],
      MANAGEMENT_URL,
    );
    expect(request).toBeNull();
  });

  it("keeps a recurring request for a single-cycle free trial membership", () => {
    const request = getApplePayRecurringPaymentRequest(
      [
        membership({
          recurrence: "yearly",
          durationInMonths: 12,
          hasFreeTrial: true,
          price: 0,
          renewalPriceCents: 1_000,
        }),
      ],
      MANAGEMENT_URL,
    );
    expect(request?.trialBilling).toEqual({ label: "Free trial", amount: 0 });
    expect(request?.regularBilling.recurringPaymentEndDate).toBeUndefined();
    expect(request?.billingAgreement).toBe("$10 a year for 1 payment. Manage anytime from your Gumroad library.");
  });

  it("keeps a recurring request for a subscription update with one fixed-duration charge remaining", () => {
    const request = getApplePayRecurringPaymentRequest(
      [membership({ subscription_id: "sub_123", durationInMonths: 1, price: 0, renewalPriceCents: 1_000 })],
      MANAGEMENT_URL,
    );
    expect(request?.regularBilling.amount).toBe(1_000);
    expect(request?.regularBilling.recurringPaymentEndDate).toBeUndefined();
    expect(request?.billingAgreement).toBe("$10 a month for 1 payment. Manage anytime from your Gumroad library.");
  });

  it("still bounds a multi-cycle fixed-duration membership with an end date", () => {
    // A 12-month membership billed monthly makes 12 payments; the first is charged today, so the
    // agreement ends 11 months out.
    const request = getApplePayRecurringPaymentRequest([membership({ durationInMonths: 12 })], MANAGEMENT_URL);
    const endDate = request?.regularBilling.recurringPaymentEndDate;
    expect(endDate?.getTime()).toBeGreaterThan(new Date().getTime());
    expect(request?.regularBilling.recurringPaymentIntervalCount).toBe(1);
  });

  it("leaves open-ended memberships without an end date", () => {
    const request = getApplePayRecurringPaymentRequest([membership({ durationInMonths: null })], MANAGEMENT_URL);
    expect(request?.regularBilling.recurringPaymentEndDate).toBeUndefined();
    expect(request?.billingAgreement).toContain("until you cancel");
  });

  it("keeps the renewal amount without advertising another trial on a covered restart", () => {
    const request = getApplePayRecurringPaymentRequest(
      [
        membership({
          restartWithoutCharge: true,
          restartSchedule: { payments_left: null, next_charge_at: "2026-04-23T12:00:00Z", last_charge_at: null },
        }),
      ],
      MANAGEMENT_URL,
    );
    expect(request?.regularBilling.amount).toBe(1_000);
    expect(request?.regularBilling.recurringPaymentStartDate).toEqual(new Date("2026-04-23T12:00:00Z"));
    expect(request?.regularBilling.recurringPaymentEndDate).toBeUndefined();
    expect(request?.trialBilling).toBeUndefined();
  });

  it("lists the discounted next renewal separately from the regular payments", () => {
    const request = getApplePayRecurringPaymentRequest(
      [
        membership({
          restartWithoutCharge: true,
          discountedRestartRenewal: { amount: 500, count: 1 },
          renewalPriceCents: 1000,
          restartSchedule: { payments_left: null, next_charge_at: "2026-04-23T12:00:00Z", last_charge_at: null },
        }),
      ],
      MANAGEMENT_URL,
    );
    expect(request?.trialBilling).toMatchObject({
      amount: 500,
      recurringPaymentStartDate: new Date("2026-04-23T12:00:00Z"),
    });
    expect(request?.regularBilling).toMatchObject({
      amount: 1000,
      recurringPaymentStartDate: new Date("2026-05-23T12:00:00Z"),
    });
    expect(request?.billingAgreement).toContain("$5 at your next renewal, then $10 a month");
  });

  it("ends a two-payment discount before the regular price starts", () => {
    const request = getApplePayRecurringPaymentRequest(
      [
        membership({
          restartWithoutCharge: true,
          discountedRestartRenewal: { amount: 500, count: 2 },
          renewalPriceCents: 1000,
          restartSchedule: { payments_left: null, next_charge_at: "2026-04-23T12:00:00Z", last_charge_at: null },
        }),
      ],
      MANAGEMENT_URL,
    );
    expect(request?.trialBilling).toMatchObject({
      amount: 500,
      recurringPaymentStartDate: new Date("2026-04-23T12:00:00Z"),
      recurringPaymentEndDate: new Date("2026-05-23T12:00:00Z"),
    });
    expect(request?.regularBilling).toMatchObject({
      amount: 1000,
      recurringPaymentStartDate: new Date("2026-06-23T12:00:00Z"),
    });
    expect(request?.billingAgreement).toContain("$5 a month for 2 payments, then $10 a month");
  });

  it("counts today's charge before applying the remaining discount to a paid restart", () => {
    const request = getApplePayRecurringPaymentRequest(
      [
        membership({
          price: 500,
          discountedRestartRenewal: { amount: 500, count: 1 },
          renewalPriceCents: 1000,
          restartSchedule: { payments_left: 3, next_charge_at: null, last_charge_at: null },
        }),
      ],
      MANAGEMENT_URL,
    );
    expect(request?.trialBilling?.recurringPaymentStartDate).toEqual(new Date(2026, 3, 15));
    expect(request?.regularBilling?.recurringPaymentStartDate).toEqual(new Date(2026, 4, 15));
    expect(request?.billingAgreement).toContain("$5 at your next renewal, then $10 a month for 1 payment");
  });

  it("excludes today's one-cycle discount from the full payments left on an overdue plan", () => {
    const request = getApplePayRecurringPaymentRequest(
      [
        membership({
          price: 500,
          renewalPriceCents: 1000,
          restartSchedule: { payments_left: 3, next_charge_at: null, last_charge_at: null },
        }),
      ],
      MANAGEMENT_URL,
    );
    expect(request?.trialBilling).toBeUndefined();
    expect(request?.regularBilling?.recurringPaymentStartDate).toEqual(new Date(2026, 3, 15));
    expect(request?.billingAgreement).toContain("$10 a month for 2 payments");
  });

  it("uses the discounted price through the end of a fixed plan", () => {
    const request = getApplePayRecurringPaymentRequest(
      [
        membership({
          restartWithoutCharge: true,
          discountedRestartRenewal: { amount: 500, count: 2 },
          renewalPriceCents: 1000,
          restartSchedule: {
            payments_left: 2,
            next_charge_at: "2026-04-23T12:00:00Z",
            last_charge_at: "2026-05-23T12:00:00Z",
          },
        }),
      ],
      MANAGEMENT_URL,
    );
    expect(request?.trialBilling).toBeUndefined();
    expect(request?.regularBilling?.amount).toBe(500);
    expect(request?.billingAgreement).toContain("$5 a month for 2 payments");
    expect(request?.billingAgreement).not.toContain("$10");
  });

  it("ends a fixed membership with its last discounted payment", () => {
    const next = "2026-04-23T12:00:00Z";
    const request = getApplePayRecurringPaymentRequest(
      [
        membership({
          restartWithoutCharge: true,
          discountedRestartRenewal: { amount: 500, count: 1 },
          renewalPriceCents: 1000,
          restartSchedule: { payments_left: 1, next_charge_at: next, last_charge_at: next },
        }),
      ],
      MANAGEMENT_URL,
    );
    expect(request?.trialBilling).toBeUndefined();
    expect(request?.regularBilling).toMatchObject({
      amount: 500,
      recurringPaymentStartDate: new Date(next),
      recurringPaymentEndDate: new Date(next),
    });
    expect(request?.billingAgreement).toContain("$5 for 1 payment");
    expect(request?.billingAgreement).not.toContain("$10");
  });

  it("counts only the remaining full payments after a discounted renewal", () => {
    const request = getApplePayRecurringPaymentRequest(
      [
        membership({
          restartWithoutCharge: true,
          discountedRestartRenewal: { amount: 500, count: 1 },
          renewalPriceCents: 1000,
          restartSchedule: {
            payments_left: 3,
            next_charge_at: "2026-04-23T12:00:00Z",
            last_charge_at: "2026-06-23T12:00:00Z",
          },
        }),
      ],
      MANAGEMENT_URL,
    );
    expect(request?.billingAgreement).toContain("$5 at your next renewal, then $10 a month for 2 payments");
  });

  it("uses only the payments left when a fixed-length membership restarts", () => {
    const covered = membership({ restartWithoutCharge: true, durationInMonths: 12 });
    const finalCharge = "2026-05-23T12:00:00Z";
    const request = getApplePayRecurringPaymentRequest(
      [
        {
          ...covered,
          restartSchedule: { payments_left: 2, next_charge_at: "2026-04-23T12:00:00Z", last_charge_at: finalCharge },
        },
      ],
      MANAGEMENT_URL,
    );
    expect(request?.regularBilling.recurringPaymentEndDate).toEqual(new Date(finalCharge));
    expect(request?.billingAgreement).toContain("for 2 payments");
    expect(
      getApplePayRecurringPaymentRequest(
        [{ ...covered, restartSchedule: { payments_left: 0, next_charge_at: null, last_charge_at: null } }],
        MANAGEMENT_URL,
      ),
    ).toBeNull();
  });

  it("starts full payments one new billing period after a paid upgrade", () => {
    const upgraded = membership({
      price: 400,
      renewalPriceCents: 1_000,
      recurrence: "quarterly",
      restartSchedule: { payments_left: null, next_charge_at: "2026-04-23T12:00:00Z", last_charge_at: null },
    });
    const request = getApplePayRecurringPaymentRequest([upgraded], MANAGEMENT_URL);
    expect(request?.regularBilling.amount).toBe(1_000);
    expect(request?.regularBilling.recurringPaymentStartDate).toEqual(new Date(2026, 5, 15));
    expect(request?.regularBilling.recurringPaymentEndDate).toBeUndefined();
    expect(request?.trialBilling).toBeUndefined();
  });

  it("excludes the prorated upgrade from the number of full payments", () => {
    const upgraded = membership({
      price: 400,
      renewalPriceCents: 1_000,
      restartSchedule: {
        payments_left: 3,
        next_charge_at: "2026-04-23T12:00:00Z",
        last_charge_at: "2026-06-23T12:00:00Z",
      },
    });
    const request = getApplePayRecurringPaymentRequest([upgraded], MANAGEMENT_URL);
    expect(request?.regularBilling.recurringPaymentStartDate).toEqual(new Date(2026, 3, 15));
    expect(request?.regularBilling.recurringPaymentEndDate).toEqual(new Date(2026, 4, 15));
    expect(request?.billingAgreement).toContain("for 2 payments");
  });

  it("counts today's payment when a fixed-length restart is overdue", () => {
    const resumed = membership({
      durationInMonths: 12,
      restartSchedule: { payments_left: 2, next_charge_at: null, last_charge_at: null },
    });
    const request = getApplePayRecurringPaymentRequest([resumed], MANAGEMENT_URL);
    expect(request?.regularBilling.recurringPaymentStartDate).toBeUndefined();
    expect(request?.regularBilling.recurringPaymentEndDate).toEqual(new Date(2026, 3, 15));
    expect(request?.billingAgreement).toContain("for 2 payments");
  });

  it("adds a zero-amount trial line for a free trial membership", () => {
    const request = getApplePayRecurringPaymentRequest(
      [membership({ hasFreeTrial: true, price: 0, renewalPriceCents: 1_000 })],
      MANAGEMENT_URL,
    );
    expect(request?.trialBilling).toEqual({ label: "Free trial", amount: 0 });
    expect(request?.regularBilling.amount).toBe(1_000);
  });

  it("still declares the membership when one-time items share the cart", () => {
    const request = getApplePayRecurringPaymentRequest(
      [membership(), product({ permalink: "one-time" })],
      MANAGEMENT_URL,
    );
    expect(request?.regularBilling.amount).toBe(1_000);
  });

  it("returns null when the cart holds two memberships (Apple models one agreement per payment)", () => {
    expect(
      getApplePayRecurringPaymentRequest([membership(), membership({ permalink: "b" })], MANAGEMENT_URL),
    ).toBeNull();
  });

  it("declares a bounded monthly request for an installment plan", () => {
    const request = getApplePayRecurringPaymentRequest(
      [product({ price: 10_000, payInInstallments: true, installmentPlan: { numberOfInstallments: 4 } })],
      MANAGEMENT_URL,
    );
    expect(request?.regularBilling.amount).toBe(2_500);
    expect(request?.regularBilling.recurringPaymentIntervalUnit).toBe("month");
    expect(request?.regularBilling.recurringPaymentIntervalCount).toBe(1);
    expect(request?.regularBilling.recurringPaymentEndDate).toBeInstanceOf(Date);
    expect(request?.paymentDescription).toBe("Product A (4 monthly installments)");
  });

  it("uses the even base amount for installment renewals when the total doesn't divide evenly", () => {
    // The first installment absorbs the rounding remainder and is charged today; every future
    // (recurring) installment charges the even base amount, which is what the sheet must state.
    const request = getApplePayRecurringPaymentRequest(
      [product({ price: 10_001, payInInstallments: true, installmentPlan: { numberOfInstallments: 4 } })],
      MANAGEMENT_URL,
    );
    expect(request?.regularBilling.amount).toBe(2_500);
  });

  it("returns null for a pay-in-installments item without a plan", () => {
    expect(
      getApplePayRecurringPaymentRequest([product({ payInInstallments: true, installmentPlan: null })], MANAGEMENT_URL),
    ).toBeNull();
  });

  // The subscription manage page mid-plan: some installments were already paid, `price` is
  // today's charge ($0 for a plain payment-method update), and the per-installment amount comes
  // from renewalPriceCents instead of being derived from `price`.
  it("describes only the remaining installments with the renewal amount on the manage page", () => {
    const request = getApplePayRecurringPaymentRequest(
      [
        product({
          price: 0,
          renewalPriceCents: 2_500,
          payInInstallments: true,
          installmentPlan: { numberOfInstallments: 4, remainingInstallments: 2 },
        }),
      ],
      MANAGEMENT_URL,
    );
    expect(request?.regularBilling.amount).toBe(2_500);
    expect(request?.paymentDescription).toBe("Product A (2 monthly installments)");
    expect(request?.billingAgreement).toBe("2 monthly installments of $25.");
  });

  it("omits the end date for an installment plan with one remaining charge", () => {
    const request = getApplePayRecurringPaymentRequest(
      [
        product({
          price: 0,
          renewalPriceCents: 2_500,
          payInInstallments: true,
          installmentPlan: { numberOfInstallments: 4, remainingInstallments: 1 },
        }),
      ],
      MANAGEMENT_URL,
    );
    expect(request?.regularBilling.amount).toBe(2_500);
    expect(request?.regularBilling.recurringPaymentEndDate).toBeUndefined();
    expect(request?.paymentDescription).toBe("Product A (1 monthly installment)");
    expect(request?.billingAgreement).toBe("1 monthly installment of $25.");
  });

  it("returns null for an installment plan with no payments remaining", () => {
    expect(
      getApplePayRecurringPaymentRequest(
        [
          product({
            price: 0,
            renewalPriceCents: 2_500,
            payInInstallments: true,
            installmentPlan: { numberOfInstallments: 4, remainingInstallments: 0 },
          }),
        ],
        MANAGEMENT_URL,
      ),
    ).toBeNull();
  });

  // Declared amounts are pre-tax, matching how the checkout table presents future installments
  // and renewal prices; the server computes each future payment's tax when it is charged.
  it("declares the pre-tax renewal amount", () => {
    const request = getApplePayRecurringPaymentRequest([membership({ price: 1_000 })], MANAGEMENT_URL);
    expect(request?.regularBilling.amount).toBe(1_000);
    expect(request?.billingAgreement).toContain("$10 a month");
  });

  it("declares only the installment item in a mixed cart, without tips", () => {
    // $10 one-time + $200 in 2 installments: the agreement describes only the installment item's
    // future payments ($100, pre-tax). The one-time item and any tip are part of the sheet's
    // one-time total (getChargeTodayPrice), never of the recurring declaration — tips are charged
    // once with the first payment and never re-charged on future installments.
    const request = getApplePayRecurringPaymentRequest(
      [
        product({ permalink: "one-time", price: 1_000 }),
        product({
          permalink: "installments",
          price: 20_000,
          payInInstallments: true,
          installmentPlan: { numberOfInstallments: 2 },
        }),
      ],
      MANAGEMENT_URL,
    );
    expect(request?.regularBilling.amount).toBe(10_000);
    expect(request?.billingAgreement).toContain("2 monthly installments of $100");
  });

  describe("month-boundary end dates", () => {
    beforeEach(() => {
      vi.useFakeTimers();
    });

    afterEach(() => {
      vi.useRealTimers();
    });

    it("clamps a fixed-duration membership end date to the last day of a shorter month", () => {
      // Buying on January 31 with a 2-month monthly membership: the agreement ends one month out.
      // Plain setMonth() would overflow January 31 + 1 month into March 3; the sheet should show
      // the last day of February instead, matching how billing anniversaries clamp.
      vi.setSystemTime(new Date(2026, 0, 31)); // January 31, 2026
      const request = getApplePayRecurringPaymentRequest([membership({ durationInMonths: 2 })], MANAGEMENT_URL);
      const endDate = request?.regularBilling.recurringPaymentEndDate;
      expect(endDate?.getFullYear()).toBe(2026);
      expect(endDate?.getMonth()).toBe(1); // February
      expect(endDate?.getDate()).toBe(28);
    });

    it("clamps an installment plan end date to the last day of a shorter month", () => {
      // 2 installments bought on October 31: the second (last) installment lands one month out,
      // which should clamp to November 30 rather than overflowing into December 1.
      vi.setSystemTime(new Date(2026, 9, 31)); // October 31, 2026
      const request = getApplePayRecurringPaymentRequest(
        [product({ price: 10_000, payInInstallments: true, installmentPlan: { numberOfInstallments: 2 } })],
        MANAGEMENT_URL,
      );
      const endDate = request?.regularBilling.recurringPaymentEndDate;
      expect(endDate?.getFullYear()).toBe(2026);
      expect(endDate?.getMonth()).toBe(10); // November
      expect(endDate?.getDate()).toBe(30);
    });
  });
});
