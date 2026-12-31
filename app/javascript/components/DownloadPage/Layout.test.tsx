// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

import { showAlert } from "$app/components/server-components/Alert";

import { Layout } from "./Layout";
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));
vi.mock("$app/components/LoggedInUser", () => ({ useLoggedInUser: () => null }));
vi.mock("$app/components/useIsAboveBreakpoint", () => ({ useIsAboveBreakpoint: () => true }));
vi.mock("$app/components/Download/PageListLayout", () => ({
  PageListLayout: ({ pageList, children }: React.PropsWithChildren<{ pageList: React.ReactNode }>) => (
    <>
      {pageList}
      {children}
    </>
  ),
}));
beforeEach(() => {
  vi.stubGlobal("Routes", { receipt_purchase_url: () => "/receipt", resend_receipt_purchase_path: () => "/resend" });
  vi.stubGlobal("SSR", false);
});
afterEach(() => {
  cleanup();
  vi.clearAllMocks();
  vi.unstubAllGlobals();
});
const purchaseProps = () => ({
  id: "purchase-1",
  receipt_purchase_id: null,
  email: "buyer@example.com",
  free: false,
  seller_name: "Seller",
  email_digest: "digest",
  is_archived: false,
  has_invoice: false,
  product_id: "product-1",
  product_permalink: "course",
  product_name: "Course",
  variant_id: null,
  product_long_url: null,
  created_at: "2026-10-01T00:00:00Z",
  allows_review: false,
  product_available: true,
  disable_reviews_after_year: false,
  review: null,
  review_account_name: null,
  membership: null,
  purchase_custom_fields: [],
  call: null,
});
it.each([
  [204, "Receipt resent", "success"],
  [404, "We couldn't resend your receipt. Please try again.", "error"],
  [429, "You’ve reached the limit for this receipt. Try again in 1 hour.", "error"],
  [503, "We couldn't resend your receipt. Please try again.", "error"],
] as const)("shows the correct outcome for %i", async (status, message, severity) => {
  const reply = new Response(null, { status, headers: { "Retry-After": "3600" } });
  const send = vi.fn(async () => reply);
  vi.stubGlobal("fetch", send);
  render(
    <Layout
      content_unavailability_reason_code={null}
      terms_page_url=""
      token="token"
      redirect_id="redirect"
      purchase={purchaseProps()}
      add_to_library_option="none"
      is_mobile_app_web_view={false}
    >
      {null}
    </Layout>,
  );
  fireEvent.click(screen.getByText("Receipt"));
  fireEvent.click(screen.getByText("Resend receipt"));
  await waitFor(() => expect(showAlert).toHaveBeenCalled());
  expect(send).toHaveBeenCalledOnce();
  expect(showAlert).toHaveBeenCalledWith(message, severity);
});
it("leaves out the header bar only when it would be blank", () => {
  const props = {
    content_unavailability_reason_code: null,
    terms_page_url: "",
    token: "token",
    redirect_id: "redirect",
    purchase: null,
    add_to_library_option: "none",
    is_mobile_app_web_view: false,
    children: null,
  } as const;
  const { container, rerender } = render(<Layout {...props} />);
  expect(container.querySelector("header")).toBeNull();
  rerender(<Layout {...props} headerActions={<button>Download all</button>} />);
  expect(container.querySelector("header")?.textContent).toBe("Download all");
  rerender(<Layout {...props} purchase={purchaseProps()} />);
  expect(container.querySelector("header")?.textContent).toBe("Course");
});
