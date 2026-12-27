// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import Success from "$app/pages/Purchases/DisputeEvidence/Success";

const mocks = vi.hoisted(() => ({ usePage: vi.fn() }));
vi.mock("@inertiajs/react", () => ({ usePage: mocks.usePage }));

const props = {
  is_paypal: false,
  seller_response_due_at_formatted: "December 30, 2026 at 10:34 AM UTC",
  purchase_for_dispute_evidence_id: "abc",
};

describe("DisputeEvidence Success", () => {
  beforeEach(() => {
    Object.assign(globalThis, {
      Routes: { purchase_dispute_evidence_path: (id: string) => `/purchases/${id}/dispute_evidence` },
    });
  });

  afterEach(cleanup);

  it.each([
    [
      false,
      "We send it to our payment processor at the deadline, December 30, 2026 at 10:34 AM UTC. Until then you can come back and add files or revise what you wrote.",
    ],
    [
      true,
      "You can come back and add files or revise what you wrote until the deadline, December 30, 2026 at 10:34 AM UTC. After that, we send it to PayPal.",
    ],
  ])("says who gets the response and when (is_paypal: %s)", (is_paypal, text) => {
    mocks.usePage.mockReturnValue({ props: { ...props, is_paypal } });
    render(<Success />);

    expect(screen.getByText(text)).toBeTruthy();
  });
});
