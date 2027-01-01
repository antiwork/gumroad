import { describe, expect, it } from "vitest";

import { type CancellationOffer, describeCancellationOffer } from "$app/pages/Subscriptions/plans";

const offer = (overrides: Partial<CancellationOffer>) =>
  describeCancellationOffer(
    { price: 400, regular_price: 500, payments: 3, ...overrides },
    {
      seller: "Seller",
      entity: "membership",
      recurrence: "monthly",
      date: "Jan 30, 2099",
      formatPrice: (cents) => `$${cents / 100}`,
    },
  );

describe("describeCancellationOffer", () => {
  it("says how long the lower price lasts, and what comes after it", () => {
    expect(offer({})).toEqual({
      title: "Keep your membership for $4 a month?",
      terms:
        "Seller offers you a lower price. Your next 3 payments, from Jan 30, 2099, are $4 instead of $5. After that, you pay $5 a month again.",
      label: "Keep it for $4 a month",
      done: "Saved. Your next payment, on Jan 30, 2099, is $4.",
    });
  });

  it("does not promise more than one payment where only one is lower", () => {
    expect(offer({ payments: 1 })).toEqual({
      title: "Keep your membership for $4?",
      terms:
        "Seller offers you a lower price. Your next payment, on Jan 30, 2099, is $4 instead of $5. After that, you pay $5 a month again.",
      label: "Keep it for $4",
      done: "Saved. Your next payment, on Jan 30, 2099, is $4.",
    });
  });

  it("speaks of no end where the lower price has none", () => {
    expect(offer({ payments: null }).terms).toBe(
      "Seller offers you a lower price. From Jan 30, 2099, you pay $4 a month instead of $5.",
    );
  });

  it("says free where the member pays nothing", () => {
    expect(offer({ price: 0, payments: null })).toEqual({
      title: "Keep your membership for free?",
      terms: "Seller offers you a lower price. From Jan 30, 2099, you pay nothing.",
      label: "Keep it for free",
      done: "Saved. Your membership is free from Jan 30, 2099.",
    });
  });
});
