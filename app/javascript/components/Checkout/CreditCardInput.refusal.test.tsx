// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { CreditCardInput } from "$app/components/Checkout/CreditCardInput";

vi.mock("@stripe/react-stripe-js", () => ({
  CardElement: () => null,
  Elements: ({ children }: { children: React.ReactNode }) => children,
}));
vi.mock("$app/utils/stripe_loader", () => ({ getStripeInstance: vi.fn() }));
vi.mock("$app/components/DesignSettings", () => ({ useFont: () => ({ name: "Inter", url: "inter.woff2" }) }));

const savedCard = {
  type: "visa",
  number: "**** **** **** 4242",
  expiration_date: "12/30",
  requires_mandate: false,
} as const;

describe("CreditCardInput after a refused card", () => {
  afterEach(cleanup);

  const show = (props: Partial<React.ComponentProps<typeof CreditCardInput>>) =>
    render(
      <CreditCardInput
        savedCreditCard={null}
        onReady={vi.fn()}
        useSavedCard={false}
        setUseSavedCard={vi.fn()}
        error="Your card was declined."
        {...props}
      />,
    );
  const marked = () => document.querySelectorAll(".danger");

  it("marks the fields of a new card and says why", () => {
    const { rerender } = show({});
    expect(screen.getByLabelText("Card information").getAttribute("aria-invalid")).toBe("true");
    expect(screen.getByRole("alert").textContent).toBe("Your card was declined.");
    expect(marked()).toHaveLength(1);

    rerender(
      <CreditCardInput savedCreditCard={null} onReady={vi.fn()} useSavedCard={false} setUseSavedCard={vi.fn()} />,
    );
    expect(screen.getByLabelText("Card information").getAttribute("aria-invalid")).toBe("false");
    expect(screen.queryByRole("alert")).toBeNull();
    expect(marked()).toHaveLength(0);
  });

  it.each([true, false])("marks the saved card when it was the one refused", (savedCardAsRow) => {
    show({ savedCreditCard: savedCard, useSavedCard: true, savedCardAsRow });
    expect(screen.getByRole("alert").textContent).toBe("Your card was declined.");
    expect(marked()).toHaveLength(1);
    expect(screen.queryByLabelText("Card information")).toBeNull();
  });

  it("marks the new card and not the row of the saved one", () => {
    show({ savedCreditCard: savedCard, savedCardAsRow: true });
    expect(marked()).toHaveLength(1);
    expect(marked()[0]?.contains(screen.getByLabelText("Card information"))).toBe(true);
    expect(marked()[0]?.textContent).toContain("Your card was declined.");
    expect(screen.getByRole("button", { name: "Keep old card" }).closest(".danger")).toBeNull();
  });
});
