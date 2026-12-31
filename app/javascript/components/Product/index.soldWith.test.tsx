// @vitest-environment happy-dom
import { cleanup, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { Product, type Product as ProductData } from "$app/components/Product";
import type { PriceSelection } from "$app/components/Product/ConfigurationSelector";
import type { SoldWith } from "$app/components/Product/SoldWithNotice";

vi.stubGlobal("SSR", false);
vi.stubGlobal("Routes", {
  checkout_url: () => "https://example.com/checkout",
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
  useOriginalLocation: () => "https://example.com/l/workbook",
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
  id: "workbook",
  name: "Workbook",
  seller: {
    id: "seller-id",
    name: "Ada",
    avatar_url: "",
    profile_url: "https://ada.example.com",
    is_verified: false,
  },
  collaborating_user: null,
  covers: [],
  main_cover_id: null,
  quantity_remaining: null,
  currency_code: "usd",
  long_url: "https://example.com/l/workbook",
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
  permalink: "workbook",
  preorder: null,
  description_html: "",
  is_compliance_blocked: false,
  is_published: true,
  is_stream_only: false,
  streamable: false,
  is_quantity_enabled: true,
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
  optionId: null,
  recurrence: null,
  rent: false,
  quantity: 1,
  price: { value: null, error: false },
  callStartTime: null,
  payInInstallments: false,
};

type PageProps = Partial<React.ComponentProps<typeof Product>>;

const page = (data: ProductData, props: PageProps = {}) => (
  <Product product={data} purchase={null} selection={selection} setSelection={vi.fn()} {...props} />
);
const renderPage = (data: ProductData) => render(page(data));

const main = (name: string) => ({ name, url: `https://ada.example.com/l/${name.toLowerCase()}` });

describe("Product sold only with other products", () => {
  it("points to the product it is sold with in place of the buy controls", () => {
    renderPage(product({ sold_with: { any: false, products: [main("Course")] } }));

    expect(screen.getByRole("status").textContent).toBe(
      "This product isn't sold on its own. Buy Course, then add this one at checkout.",
    );
    const link = screen.getByRole("link", { name: "View Course" });
    expect([link.getAttribute("href"), link.getAttribute("target")]).toEqual([main("Course").url, "_top"]);
    expect(screen.queryByRole("link", { name: "I want this!" })).toBeNull();
    expect(screen.queryByRole("spinbutton", { name: "Quantity" })).toBeNull();
  });

  it("lists three of the products it is sold with and folds the rest", () => {
    const names = ["Course", "Pro", "Team", "Studio", "Agency"];
    renderPage(product({ sold_with: { any: false, products: names.map(main) } }));

    const notice = screen.getByRole("status");
    expect(notice.textContent).toContain("Buy one of these products, then add this one at checkout:");
    const [shown, folded] = within(notice).getAllByRole("list", { hidden: true });
    expect([shown?.textContent, folded?.textContent]).toEqual(["CourseProTeam", "StudioAgency"]);
    expect(within(notice).getByText("2 more products")).toBeTruthy();
    const link = within(notice).getByRole("link", { name: "Pro" });
    expect([link.getAttribute("href"), link.getAttribute("target")]).toEqual([main("Pro").url, "_top"]);
  });

  it.each<[string, SoldWith, string, string | null]>([
    [
      "to the seller's profile when any other product of theirs offers it",
      { any: true, products: [] },
      "This product isn't sold on its own. Buy any other product from Ada, then add this one at checkout.",
      "https://ada.example.com",
    ],
    [
      "nowhere when no product offers it",
      { any: false, products: [] },
      "This product isn't sold on its own, and it can't be bought right now.",
      null,
    ],
  ])("points %s", (_, sold_with, message, href) => {
    renderPage(product({ sold_with }));

    expect(screen.getByRole("status").textContent).toBe(message);
    expect(screen.queryByRole("link", { name: "View products from Ada" })?.getAttribute("href") ?? null).toBe(href);
    expect(screen.queryByRole("link", { name: "I want this!" })).toBeNull();
  });

  it.each<[string, PageProps, Partial<ProductData>, string]>([
    [
      "a discount",
      {
        discountCode: {
          valid: true,
          code: "HALF",
          discount: {
            type: "percent",
            percents: 50,
            product_ids: null,
            expires_at: null,
            minimum_quantity: null,
            duration_in_billing_cycles: null,
            minimum_amount_cents: null,
          },
        },
      },
      {},
      "50% off will be applied at checkout",
    ],
    [
      "a failed discount check",
      { quote: { state: "failed", retry: vi.fn() } },
      {},
      "We couldn't check the discount for this selection.",
    ],
    [
      "the renewal reminders",
      { selection: { ...selection, recurrence: "monthly" } },
      {
        recurrences: {
          default: "monthly",
          enabled: [{ recurrence: "monthly", price_cents: 200, id: "monthly", renewal_reminder_days: [1] }],
          free_trial_reminder_days: null,
        },
      },
      "We'll email you a reminder 1 day before each renewal.",
    ],
  ])("leaves out %s", (_, props, overrides, text) => {
    const { rerender } = render(page(product(overrides), props));
    expect(screen.getByText(text)).toBeTruthy();

    rerender(page(product({ ...overrides, sold_with: { any: false, products: [main("Course")] } }), props));
    expect(screen.queryByText(text)).toBeNull();
  });

  it("says that an unpublished product isn't for sale instead", () => {
    renderPage(product({ is_published: false, sold_with: { any: false, products: [main("Course")] } }));

    expect(screen.getByRole("status").textContent).toBe("This product is not currently for sale.");
    expect(screen.queryByRole("link", { name: "View Course" })).toBeNull();
  });

  it("keeps the buy controls of a product that is sold on its own", () => {
    renderPage(product());

    expect(screen.getByRole("link", { name: "I want this!" })).toBeTruthy();
    expect(screen.queryByText(/sold on its own/u)).toBeNull();
  });
});
