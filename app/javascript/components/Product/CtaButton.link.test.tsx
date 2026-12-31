// @vitest-environment happy-dom
import { render, screen } from "@testing-library/react";
import * as React from "react";
import { expect, it, vi } from "vitest";

import type { Product } from "$app/components/Product";
import type { PriceSelection } from "$app/components/Product/ConfigurationSelector";
import { CtaButton } from "$app/components/Product/CtaButton";

vi.mock("$app/components/useOriginalLocation", () => ({
  useOriginalLocation: () => "https://example.com/l/book?embed=true&a=123&email=buyer@example.com",
}));
vi.stubGlobal("Routes", { checkout_url: () => "https://example.com/checkout" });

const product: Product = {
  id: "book",
  name: "Book",
  seller: null,
  collaborating_user: null,
  covers: [],
  main_cover_id: null,
  quantity_remaining: null,
  currency_code: "usd",
  long_url: "https://example.com/l/book",
  duration_in_months: null,
  is_sales_limited: false,
  price_cents: 500,
  pwyw: null,
  installment_plan: null,
  ratings: null,
  is_legacy_subscription: false,
  is_tiered_membership: false,
  is_recurring_billing: false,
  is_physical: false,
  custom_view_content_button_text: null,
  custom_button_text_option: null,
  permalink: "book",
  preorder: null,
  description_html: "",
  is_compliance_blocked: false,
  is_published: true,
  is_stream_only: false,
  streamable: false,
  is_quantity_enabled: false,
  is_multiseat_license: false,
  is_licensed: false,
  native_type: "digital",
  sales_count: null,
  summary: null,
  attributes: [],
  free_trial: null,
  rental: null,
  recurrences: null,
  options: [],
  analytics: { google_analytics_id: null, facebook_pixel_id: null, tiktok_pixel_id: null, free_sales: true },
  has_third_party_analytics: false,
  ppp_details: null,
  can_edit: false,
  refund_policy: null,
  bundle_products: [],
  public_files: [],
};

const selection: PriceSelection = {
  optionId: null,
  price: { error: false, value: null },
  quantity: 1,
  recurrence: null,
  rent: false,
  callStartTime: null,
  payInInstallments: false,
  renewsAfterDuration: false,
};

it("does not carry `embed` from a product page in a frame to the checkout, which opens in the full window", () => {
  render(<CtaButton product={product} purchase={null} discountCode={null} selection={selection} />);

  const link = screen.getByRole("link", { name: "I want this!" });
  expect(link.getAttribute("target")).toBe("_top");
  expect(Object.fromEntries(new URL(link.getAttribute("href") ?? "").searchParams)).toEqual({
    affiliate_id: "123",
    email: "buyer@example.com",
    product: "book",
    quantity: "1",
  });
});
