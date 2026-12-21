// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import Multibanco from "$app/pages/Checkout/Returns/Multibanco";

vi.mock("$app/components/ui/Card", () => ({
  Card: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
  CardContent: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
}));

afterEach(cleanup);

describe("Checkout/Returns/Multibanco", () => {
  it("shows the bank voucher details and does not promise delivery before settlement", () => {
    render(
      <Multibanco
        voucher={{
          entity: "12345",
          reference: "123 456 789",
          amount_cents: 4219,
          expires_at: Math.floor(new Date("2026-12-28T12:00:00Z").getTime() / 1000),
          hosted_url: "https://pay.stripe.com/multibanco/test",
        }}
      />,
    );

    expect(screen.getByRole("heading", { name: "Pay with Multibanco" })).toBeTruthy();
    expect(screen.getByText("12345")).toBeTruthy();
    expect(screen.getByText("123 456 789")).toBeTruthy();
    expect(screen.getByText(/42[.,]19/u)).toBeTruthy();
    expect(screen.getByRole("link", { name: "View and save your voucher" }).getAttribute("href")).toBe(
      "https://pay.stripe.com/multibanco/test",
    );
    expect(screen.getByText(/delivered after your payment is confirmed/u)).toBeTruthy();
  });
});
