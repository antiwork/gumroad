// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { Product, type Product as ProductData } from "$app/components/Product";
import type { PriceSelection } from "$app/components/Product/ConfigurationSelector";

vi.stubGlobal("SSR", false);
vi.stubGlobal("Routes", {
  checkout_url: () => "https://example.com/checkout",
  edit_link_url: () => "https://example.com/edit",
  license_key_lookup_url: () => "https://example.com/license-key-lookup",
});

vi.mock("$app/data/user_action_event", () => ({ trackUserProductAction: vi.fn().mockResolvedValue(undefined) }));
vi.mock("$app/data/view_event", () => ({ incrementProductViews: vi.fn() }));
vi.mock("$app/utils/user_analytics", () => ({
  startTrackingForSeller: vi.fn(),
  trackBuyerCurrencyDisplayView: vi.fn(),
  trackProductEvent: vi.fn(),
}));
vi.mock("$app/components/LoggedInUser", () => ({ useLoggedInUser: () => null }));
vi.mock("$app/components/RichTextEditor", () => ({ useRichTextEditor: () => null }));
vi.mock("$app/components/useAddThirdPartyAnalytics", () => ({ useAddThirdPartyAnalytics: () => vi.fn() }));
vi.mock("$app/components/useOriginalLocation", () => ({
  useOriginalLocation: () => "https://example.com/l/draft",
}));
vi.mock("$app/components/useRunOnce", () => ({ useRunOnce: vi.fn() }));
vi.mock("$app/components/DomainSettings", () => ({
  useAppDomain: () => "example.com",
  useDomains: () => ({ scheme: "https", rootDomain: "example.com" }),
}));
vi.mock("$app/components/useIsAboveBreakpoint", () => ({ useIsAboveBreakpoint: () => false }));
vi.mock("$app/components/Product/Thumbnail", () => ({ Thumbnail: () => <div data-testid="thumbnail" /> }));
vi.mock("$app/components/Product/ShareSection", () => ({ ShareSection: () => null }));

afterEach(cleanup);

const product = (overrides: Partial<ProductData> = {}): ProductData => ({
  id: "draft",
  name: "Draft",
  seller: null,
  collaborating_user: null,
  covers: [],
  main_cover_id: null,
  quantity_remaining: null,
  currency_code: "usd",
  long_url: "https://example.com/l/draft",
  duration_in_months: null,
  is_sales_limited: false,
  price_cents: 200,
  pwyw: null,
  installment_plan: null,
  ratings: null,
  is_legacy_subscription: false,
  is_tiered_membership: false,
  is_recurring_billing: false,
  is_physical: false,
  custom_view_content_button_text: null,
  custom_button_text_option: null,
  permalink: "draft",
  preorder: null,
  description_html: "",
  is_compliance_blocked: false,
  is_published: false,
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
  ...overrides,
});

const selection: PriceSelection = {
  rent: false,
  optionId: null,
  price: { error: false, value: null },
  quantity: 1,
  recurrence: null,
  callStartTime: null,
  payInInstallments: false,
};

const renderPage = (data: ProductData) =>
  render(<Product product={data} purchase={null} selection={selection} disableAnalytics />);

const OWNER_NOTICE =
  "Only you can buy this product until you publish it. This is a test purchase, so we won't charge you.";

describe("unpublished product page", () => {
  it("offers the seller a test purchase of their own unpublished product", () => {
    renderPage(product({ can_edit: true, viewer_is_seller: true }));

    expect(screen.getByRole("status").textContent).toBe(OWNER_NOTICE);
    expect(screen.queryByText("This product is not currently for sale.")).toBeNull();
    expect(screen.getByRole("link", { name: "I want this!" }).getAttribute("href")).toContain("product=draft");
  });

  it("keeps the product off sale for a visitor", () => {
    renderPage(product());

    expect(screen.getByRole("status").textContent).toBe("This product is not currently for sale.");
    expect(screen.queryByText(OWNER_NOTICE)).toBeNull();
    expect(screen.queryByRole("link", { name: "I want this!" })).toBeNull();
  });

  it("keeps the product off sale for a team member who can edit it, since only the seller's own purchase is a test purchase", () => {
    renderPage(product({ can_edit: true, viewer_is_seller: false }));

    expect(screen.getByRole("status").textContent).toBe("This product is not currently for sale.");
    expect(screen.queryByRole("link", { name: "I want this!" })).toBeNull();
  });

  it("keeps the sold-out notice for the seller when no units are left", () => {
    renderPage(product({ can_edit: true, viewer_is_seller: true, quantity_remaining: 0 }));

    expect(screen.getByRole("status").textContent).toBe("Sold out, please go back and pick another option.");
    expect(screen.queryByRole("link", { name: "I want this!" })).toBeNull();
  });

  it("shows no test-purchase notice to the seller on a published product", () => {
    renderPage(product({ can_edit: true, viewer_is_seller: true, is_published: true }));

    expect(screen.queryByText(OWNER_NOTICE)).toBeNull();
    expect(screen.getByRole("link", { name: "I want this!" })).toBeTruthy();
  });
});
