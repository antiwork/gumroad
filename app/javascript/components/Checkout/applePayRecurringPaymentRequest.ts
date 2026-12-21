import { PaymentRequestOptions } from "@stripe/stripe-js";

import { formatPriceCentsWithCurrencySymbol } from "$app/utils/currency";
import { numberOfMonthsInRecurrence, recurrenceLabels } from "$app/utils/recurringPricing";

import { Product } from "$app/components/Checkout/payment";

// Stripe's types define ApplePayRecurringPaymentRequest in an internal module that isn't
// re-exported from the package root, so derive it from the exported PaymentRequestOptions shape.
export type ApplePayRecurringPaymentRequest = NonNullable<
  NonNullable<PaymentRequestOptions["applePay"]>["recurringPaymentRequest"]
>;

// Builds the Apple Pay `recurringPaymentRequest` for a cart, or null when the cart shouldn't
// declare recurring intent.
//
// Why this exists: when the Apple Pay sheet carries a recurring payment request, Apple issues a
// merchant token (MPAN) instead of a device token (DPAN). A DPAN is bound to the card-in-Wallet-
// on-that-device and dies when the buyer wipes, trades in, or upgrades their phone — from then on
// every off-session renewal declines and the subscription churns. An MPAN is bound to the
// buyer↔Gumroad relationship and survives device changes. Nothing about how the charge is
// processed changes; the declaration only affects which kind of token Apple mints. When the
// buyer's card issuer doesn't support merchant tokens, Apple silently falls back to a device
// token, which is exactly today's behavior.
//
// This module is deliberately independent of which Stripe surface shows the wallet button
// (Payment Request Button today, Payment Element / Express Checkout Element later) so the same
// cart policy applies when the wallet surface migrates.
//
// Cart policy: Apple's payment sheet models ONE recurring agreement per payment, so a recurring
// request is only declared when the cart contains exactly one item that bills again in the future
// (a membership, a free trial that converts into one, or an installment plan). Carts with zero
// such items are plain one-time payments; carts with two or more can't be represented truthfully
// on the sheet, so they keep today's one-time request (and a device token) rather than
// misdescribing the purchase.

// Adds calendar months to a date without JavaScript's month-boundary overflow. A plain
// `setMonth()` call rolls over when the target month is shorter than the starting day — e.g.
// January 31 + 1 month lands on March 3 instead of a day in February. Billing anniversaries clamp
// to the last day of shorter months, so the end date shown on the sheet should too. The date here
// is display-only (it bounds the agreement Apple prints); actual charge scheduling happens
// server-side and is unaffected.
const addMonthsClamped = (date: Date, months: number): Date => {
  const result = new Date(date);
  const dayOfMonth = result.getDate();
  // Move to the 1st first so changing the month can never overflow, then restore the day capped
  // at the target month's length.
  result.setDate(1);
  result.setMonth(result.getMonth() + months);
  const lastDayOfTargetMonth = new Date(result.getFullYear(), result.getMonth() + 1, 0).getDate();
  result.setDate(Math.min(dayOfMonth, lastDayOfTargetMonth));
  return result;
};

export const getApplePayRecurringPaymentRequest = (
  products: Product[],
  managementURL: string,
): ApplePayRecurringPaymentRequest | null => {
  const recurringItems = products.filter(
    (item) => item.recurrence !== null || (item.payInInstallments && item.installmentPlan != null),
  );
  if (recurringItems.length !== 1) return null;
  const item = recurringItems[0];
  if (!item) return null;

  if (item.payInInstallments && item.installmentPlan != null) return installmentPlanRequest(item, managementURL);
  return membershipRequest(item, managementURL);
};

const membershipRequest = (item: Product, managementURL: string): ApplePayRecurringPaymentRequest | null => {
  if (item.recurrence === null) return null;

  const months = numberOfMonthsInRecurrence(item.recurrence);
  const interval =
    months % 12 === 0
      ? { recurringPaymentIntervalUnit: "year" as const, recurringPaymentIntervalCount: months / 12 }
      : { recurringPaymentIntervalUnit: "month" as const, recurringPaymentIntervalCount: months };

  // Memberships with a fixed duration stop billing on their own after the configured number of
  // months, so the agreement on the sheet is bounded by an end date rather than described as
  // billing until the buyer cancels.
  const totalBillingCycles = item.restartSchedule
    ? item.restartSchedule.payments_left
    : item.durationInMonths != null
      ? Math.ceil(item.durationInMonths / months)
      : null;
  if (totalBillingCycles === 0) return null;

  // Single-cycle purchases are one-time Apple Pay requests unless a later off-session charge
  // still needs Apple's durable merchant token (free trials and subscription payment updates).
  if (
    totalBillingCycles !== null &&
    totalBillingCycles <= 1 &&
    !item.hasFreeTrial &&
    !item.restartWithoutCharge &&
    item.subscription_id == null
  ) {
    return null;
  }

  // A paid upgrade starts a new period today. A covered restart keeps the old renewal date.
  const nextCharge = item.restartSchedule?.next_charge_at;
  const paidUpgrade = !!nextCharge && !item.restartWithoutCharge;
  const now = new Date();
  const discount = item.discountedRestartRenewal;
  const differentPriceToday =
    item.restartSchedule && item.renewalPriceCents != null && item.renewalPriceCents !== item.price;
  const paidToday = !item.restartWithoutCharge && (paidUpgrade || discount || differentPriceToday) ? 1 : 0;
  const paymentsLeft = totalBillingCycles == null ? null : totalBillingCycles - paidToday;
  const throughEnd = discount && discount.count === paymentsLeft;
  const renewalAmount = throughEnd ? discount.amount : (item.renewalPriceCents ?? item.price);
  const introductory = throughEnd ? undefined : discount;
  const regularPayments = paymentsLeft == null ? null : paymentsLeft - (introductory?.count ?? 0);

  // Count from the billing date so a short month cannot shift all later payments.
  const anchor = item.restartWithoutCharge && nextCharge ? new Date(nextCharge) : now;
  const renewalDate = (index: number) => addMonthsClamped(anchor, (index + paidToday) * months);
  const recurringPaymentStartDate =
    nextCharge || discount || paidToday ? renewalDate(introductory?.count ?? 0) : undefined;

  let recurringPaymentEndDate: Date | undefined;
  if (!paidUpgrade && item.restartSchedule?.last_charge_at) {
    recurringPaymentEndDate = new Date(item.restartSchedule.last_charge_at);
  } else if (totalBillingCycles != null && totalBillingCycles > 1) {
    recurringPaymentEndDate = addMonthsClamped(now, (totalBillingCycles - 1) * months);
  }

  const money = (amount: number) => formatPriceCentsWithCurrencySymbol("usd", amount, { symbolFormat: "short" });
  const formattedRenewal =
    throughEnd && paymentsLeft === 1
      ? money(renewalAmount)
      : `${money(renewalAmount)} ${recurrenceLabels[item.recurrence]}`;
  const firstPaymentLabel = !introductory
    ? ""
    : introductory.count === 1
      ? `${money(introductory.amount)} at your next renewal, then `
      : `${money(introductory.amount)} ${recurrenceLabels[item.recurrence]} for ${introductory.count} payments, then `;
  const terms =
    regularPayments != null
      ? `for ${regularPayments} ${regularPayments === 1 ? "payment" : "payments"}. Manage anytime from your Gumroad library.`
      : "until you cancel. Manage or cancel anytime from your Gumroad library.";

  return {
    paymentDescription: item.name,
    managementURL,
    regularBilling: {
      label: item.name,
      amount: renewalAmount,
      ...interval,
      ...(recurringPaymentStartDate ? { recurringPaymentStartDate } : {}),
      ...(recurringPaymentEndDate ? { recurringPaymentEndDate } : {}),
    },
    // A free trial charges nothing today and bills the regular price after the trial ends. The
    // zero-amount trial line tells Apple (and the buyer, on the sheet) that the first charge is
    // deferred — the case where a durable token matters most, since the token must still be alive
    // when the first real charge happens.
    ...(introductory
      ? {
          trialBilling: {
            label: introductory.count === 1 ? "Next payment" : "Discounted payments",
            amount: introductory.amount,
            ...interval,
            recurringPaymentStartDate: renewalDate(0),
            recurringPaymentEndDate: renewalDate(introductory.count - 1),
          },
        }
      : item.hasFreeTrial
        ? { trialBilling: { label: "Free trial", amount: 0 } }
        : {}),
    billingAgreement: `${firstPaymentLabel}${formattedRenewal} ${terms}`,
  };
};

const installmentPlanRequest = (item: Product, managementURL: string): ApplePayRecurringPaymentRequest | null => {
  const numberOfInstallments = item.installmentPlan?.numberOfInstallments;
  if (numberOfInstallments == null || numberOfInstallments < 2) return null;

  // Installments charge monthly until the fixed count is reached. Later installments charge the
  // even base amount (the first installment absorbs the rounding remainder and has already been
  // paid by the time any recurring charge happens), and the end date bounds the agreement.
  // Amounts are pre-tax, matching the checkout table's "Future installments" row.
  //
  // On the subscription manage page some installments have already been paid: the agreement
  // describes only the payments still owed (remainingInstallments), and the per-installment
  // amount comes from renewalPriceCents — item.price there is today's charge (usually zero for a
  // payment-method update), not the plan total it derives from at checkout.
  const remainingInstallments = item.installmentPlan?.remainingInstallments ?? numberOfInstallments;
  if (remainingInstallments < 1) return null;
  const baseInstallmentAmount = item.renewalPriceCents ?? Math.floor(item.price / numberOfInstallments);
  const endDate = remainingInstallments > 1 ? addMonthsClamped(new Date(), remainingInstallments - 1) : undefined;
  const installmentsLabel = `${remainingInstallments} monthly ${remainingInstallments === 1 ? "installment" : "installments"}`;

  return {
    paymentDescription: `${item.name} (${installmentsLabel})`,
    managementURL,
    regularBilling: {
      label: item.name,
      amount: baseInstallmentAmount,
      recurringPaymentIntervalUnit: "month",
      recurringPaymentIntervalCount: 1,
      ...(endDate ? { recurringPaymentEndDate: endDate } : {}),
    },
    billingAgreement: `${installmentsLabel} of ${formatPriceCentsWithCurrencySymbol("usd", baseInstallmentAmount, {
      symbolFormat: "short",
    })}.`,
  };
};
