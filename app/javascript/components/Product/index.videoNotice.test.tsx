// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { Product, type FileSummaries, type Product as ProductData } from "$app/components/Product";
import type { Option } from "$app/components/Product/ConfigurationSelector";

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
  useOriginalLocation: () => "https://example.com/l/course",
}));
vi.mock("$app/components/useRunOnce", () => ({ useRunOnce: vi.fn() }));
vi.mock("$app/components/DomainSettings", () => ({
  useAppDomain: () => "example.com",
  useDomains: () => ({ scheme: "https", rootDomain: "example.com" }),
}));
vi.mock("$app/components/useIsAboveBreakpoint", () => ({ useIsAboveBreakpoint: () => false }));
vi.mock("$app/components/Product/ConfigurationSelector", async (importOriginal) => {
  const ConfigurationSelector = React.forwardRef(() => null);
  ConfigurationSelector.displayName = "ConfigurationSelector";
  return { ...(await importOriginal<object>()), ConfigurationSelector };
});
vi.mock("$app/components/Product/Thumbnail", () => ({ Thumbnail: () => <div data-testid="thumbnail" /> }));
vi.mock("$app/components/Product/ShareSection", () => ({ ShareSection: () => null }));

afterEach(cleanup);

const version = (id: string): Option => ({
  id,
  name: id,
  quantity_left: null,
  description: "",
  price_difference_cents: 0,
  recurrence_price_values: null,
  is_pwyw: false,
  duration_in_minutes: null,
});

const course = (file_summaries: FileSummaries): ProductData => ({
  id: "course",
  name: "Course",
  seller: null,
  collaborating_user: null,
  covers: [],
  main_cover_id: null,
  quantity_remaining: null,
  currency_code: "usd",
  long_url: "https://example.com/l/course",
  duration_in_months: null,
  is_sales_limited: false,
  price_cents: 900,
  pwyw: null,
  installment_plan: null,
  ratings: null,
  is_legacy_subscription: false,
  is_tiered_membership: false,
  is_recurring_billing: false,
  is_physical: false,
  custom_view_content_button_text: null,
  custom_button_text_option: null,
  permalink: "course",
  preorder: null,
  description_html: "",
  is_compliance_blocked: false,
  is_published: true,
  is_stream_only: false,
  streamable: true,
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
  options: [version("slides"), version("video"), version("license")],
  analytics: { google_analytics_id: null, facebook_pixel_id: null, tiktok_pixel_id: null, free_sales: true },
  has_third_party_analytics: false,
  ppp_details: null,
  can_edit: false,
  refund_policy: null,
  bundle_products: [],
  public_files: [],
  file_summaries,
});

const perVersion: FileSummaries = {
  product: null,
  options: {
    slides: { formats: ["PDF"], total_size: 10, count: 1, has_video: false },
    video: { formats: ["MP4", "PDF"], total_size: 20, count: 2, has_video: true },
    license: null,
  },
};

describe("video notice on the product page", () => {
  it.each([
    { selected: "the version with the video", optionId: "video", summaries: perVersion, shown: true },
    { selected: "a version with other files", optionId: "slides", summaries: perVersion, shown: false },
    { selected: "a version without files", optionId: "license", summaries: perVersion, shown: false },
    { selected: "no version", optionId: null, summaries: perVersion, shown: true },
    {
      selected: "a version of a product without summaries",
      optionId: "slides",
      summaries: { product: null, options: {} },
      shown: true,
    },
  ])("is shown: $shown, with $selected selected", ({ optionId, summaries, shown }) => {
    render(
      <Product
        product={course(summaries)}
        purchase={null}
        selection={{
          rent: false,
          optionId,
          price: { error: false, value: null },
          quantity: 1,
          recurrence: null,
          callStartTime: null,
          payInInstallments: false,
        }}
        disableAnalytics
      />,
    );

    expect(!!screen.queryByText("Video link provided after purchase")).toBe(shown);
  });
});
