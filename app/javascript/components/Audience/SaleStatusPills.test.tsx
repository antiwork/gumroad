// @vitest-environment happy-dom
import { cleanup, render } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it } from "vitest";

import { PurchaseHistoryItem } from "$app/data/customers";

import { SaleStatusPills } from "$app/components/Audience/SaleStatusPills";

const show = (overrides: Partial<PurchaseHistoryItem>) => {
  cleanup();
  const sale: PurchaseHistoryItem = {
    id: "1",
    created_at: "2027-01-01T12:00:00Z",
    product: { name: "Product" },
    price: { cents: 1000, currency_type: "usd", recurrence: null, is_single_charge: false },
    is_bundle_purchase: false,
    subscription: null,
    refunded: false,
    partially_refunded: false,
    chargedback: false,
    dispute_lost: false,
    ...overrides,
  };
  render(<SaleStatusPills sale={sale} />);
  return document.body.textContent;
};

afterEach(cleanup);

describe("SaleStatusPills", () => {
  it("shows a lost dispute in place of the chargeback", () => {
    expect(show({ chargedback: true, dispute_lost: true })).toBe("Dispute lost");
  });

  it("keeps Chargedback while the dispute is not lost", () => {
    expect(show({ chargedback: true })).toBe("Chargedback");
  });

  it("shows no dispute pill on a sale without a chargeback", () => {
    expect(show({})).toBe("");
  });
});
