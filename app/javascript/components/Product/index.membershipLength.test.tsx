// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { Product, useSelectionFromUrl, type Product as ProductData } from "$app/components/Product";
import { FeaturedProductView } from "$app/components/Profile/Sections";

const location = vi.hoisted(() => ({ url: "https://example.com/l/membership" }));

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
  useOriginalLocation: () => location.url,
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

const recurrences = (overrides: Partial<NonNullable<ProductData["recurrences"]>> = {}) => ({
  default: "yearly" as const,
  enabled: [
    { recurrence: "monthly" as const, price_cents: 1_000, id: "monthly", renewal_reminder_days: [1] },
    { recurrence: "yearly" as const, price_cents: 10_000, id: "yearly", renewal_reminder_days: [30, 7] },
  ],
  free_trial_reminder_days: null,
  ...overrides,
});

const membership = (overrides: Partial<ProductData> = {}): ProductData => ({
  id: "membership",
  name: "Membership",
  seller: null,
  collaborating_user: null,
  covers: [],
  main_cover_id: null,
  quantity_remaining: null,
  currency_code: "usd",
  long_url: "https://example.com/l/membership",
  duration_in_months: 12,
  membership_length_choice: { renews_by_default: false },
  is_sales_limited: false,
  price_cents: 1_000,
  pwyw: null,
  installment_plan: null,
  ratings: null,
  is_legacy_subscription: false,
  is_tiered_membership: false,
  is_recurring_billing: true,
  is_physical: false,
  custom_view_content_button_text: null,
  custom_button_text_option: null,
  permalink: "membership",
  preorder: null,
  description_html: "",
  is_compliance_blocked: false,
  is_published: true,
  is_stream_only: false,
  streamable: false,
  is_quantity_enabled: false,
  is_multiseat_license: false,
  is_licensed: false,
  native_type: "membership",
  sales_count: null,
  summary: null,
  attributes: [],
  free_trial: null,
  rental: null,
  recurrences: recurrences(),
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

// Reads its first selection from the URL and owns it afterwards, like the real page.
const ProductPage = ({ product }: { product: ProductData }) => {
  const [selection, setSelection] = useSelectionFromUrl(product);
  return (
    <Product product={product} purchase={null} selection={selection} setSelection={setSelection} disableAnalytics />
  );
};

const show = (product: ProductData, query = "") => {
  location.url = `https://example.com/l/membership${query}`;
  render(<ProductPage product={product} />);
};
const picked = () => screen.getByRole("radio", { checked: true, name: /Ends after|Renews automatically/u }).textContent;
const checkoutChoice = () => {
  const link = screen.getAllByRole("link").find((el) => el.getAttribute("href")?.includes("/checkout"));
  return new URL(link?.getAttribute("href") ?? "").searchParams.get("renews_after_duration");
};
const endsAlert = /This membership will automatically end after 12 months/u;

describe("product page membership length choice", () => {
  it("starts on ending, and sends renewing to checkout once the buyer picks it", () => {
    show(membership());

    expect(picked()).toContain("Ends after 12 months");
    expect(screen.queryByText(endsAlert)).not.toBeNull();
    expect(screen.queryByRole("note")).toBeNull();
    expect(checkoutChoice()).toBe("false");

    fireEvent.click(screen.getByRole("radio", { name: /Renews automatically/u }));

    expect(picked()).toContain("Renews automatically");
    expect(screen.queryByText(endsAlert)).toBeNull();
    expect(screen.getByRole("note").textContent).toContain("before each renewal");
    expect(checkoutChoice()).toBe("true");
  });

  it("starts on the seller's default unless the link names a choice", () => {
    const product = membership({ membership_length_choice: { renews_by_default: true } });

    show(product);
    expect(picked()).toContain("Renews automatically");
    cleanup();

    show(product, "?renews_after_duration=false");
    expect(picked()).toContain("Ends after 12 months");
  });

  it("starts a profile's featured product on the seller's default too", () => {
    render(
      <FeaturedProductView
        props={{
          product: membership({ membership_length_choice: { renews_by_default: true } }),
          purchase: null,
          discount_code: null,
          wishlists: [],
        }}
      />,
    );

    expect(picked()).toContain("Renews automatically");
    expect(checkoutChoice()).toBe("true");
  });

  it("offers nothing and sends nothing when the seller does not offer the choice", () => {
    show(membership({ membership_length_choice: null }), "?renews_after_duration=true");

    expect(screen.queryByRole("radiogroup", { name: "Membership length" })).toBeNull();
    expect(screen.queryByText(endsAlert)).not.toBeNull();
    expect(checkoutChoice()).toBeNull();
  });
});
