// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import type { CardProduct } from "$app/parsers/product";
import type { CreatorProfile, Tab } from "$app/parsers/profile";

import { EditProfile } from "$app/components/Profile/EditPage";

vi.stubGlobal("SSR", false);
vi.stubGlobal(
  "Routes",
  new Proxy({}, { get: (_target, name: string) => () => `/${name.replace(/_path$|_url$/u, "")}` }),
);
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));
vi.mock("$app/components/useOriginalLocation", () => ({ useOriginalLocation: () => "https://example.com/profile" }));
vi.mock("$app/components/Product/Card", () => ({
  Card: ({ product }: { product: CardProduct }) => <article>{product.name}</article>,
  RowCard: () => null,
}));
// The form needs the logged-in seller and reCAPTCHA; only whether it is drawn matters here.
vi.mock("$app/components/Profile/FollowForm", () => ({
  FollowForm: () => null,
  FollowFormBlock: () => <div>Subscribe form</div>,
}));

const creator_profile: CreatorProfile = {
  external_id: "9334451938077",
  avatar_url: "",
  name: "Seller",
  twitter_handle: null,
  subdomain: null,
  is_verified: false,
  can_edit: false,
};

const product: CardProduct = {
  id: "product-1",
  permalink: "product-1",
  name: "Watercolor brushes",
  seller: null,
  ratings: null,
  price_cents: 100,
  currency_code: "usd",
  thumbnail_url: null,
  native_type: "digital",
  url: "/l/product-1",
  is_pay_what_you_want: false,
  quantity_remaining: null,
  is_sales_limited: false,
  duration_in_months: null,
  recurrence: null,
};

const defaultSection = {
  id: "default-products",
  header: null,
  type: "SellerProfileProductsSection" as const,
  show_filters: false,
  default_product_sort: "page_layout" as const,
  pagination: "button" as const,
  search_results: { products: [product], total: 1, tags_data: [], filetypes_data: [], taxonomy_attributes_data: [] },
};

const wishlistsSection = {
  id: "section-1",
  type: "SellerProfileWishlistsSection" as const,
  header: "My wishlists",
  hide_header: false,
  shown_wishlists: [],
};

const renderPreview = (props: Partial<React.ComponentProps<typeof EditProfile>> = {}) =>
  render(
    <EditProfile
      creator_profile={creator_profile}
      currency_code="usd"
      sections={[]}
      tabs={[]}
      bio={null}
      products={[]}
      posts={[]}
      wishlist_options={[]}
      controls={false}
      defaultSection={defaultSection}
      {...props}
    />,
  );

const twoTabs: Tab[] = [
  { name: "Empty", sections: [] },
  { name: "Home", sections: ["section-1"] },
];

afterEach(cleanup);

describe("the profile editor preview", () => {
  it("shows the products of a seller who has no sections", () => {
    renderPreview();

    expect(screen.getByText("Watercolor brushes")).toBeTruthy();
    expect(screen.queryByText("Subscribe form")).toBeNull();
  });

  it("shows the subscribe form when there are no products either", () => {
    renderPreview({ defaultSection: null });

    expect(screen.getByText("Subscribe form")).toBeTruthy();
  });

  it("leaves out pages that have no sections, as the public page does", () => {
    renderPreview({ tabs: twoTabs.map((tab) => ({ ...tab, sections: [] })) });

    expect(screen.getByText("Watercolor brushes")).toBeTruthy();
    expect(screen.queryByRole("tab")).toBeNull();
  });

  it("keeps the subscribe form on an empty page when another page has a section", () => {
    renderPreview({ sections: [wishlistsSection], tabs: twoTabs, selectedTabIndex: 0 });

    expect(screen.getByText("Subscribe form")).toBeTruthy();
    expect(screen.queryByText("Watercolor brushes")).toBeNull();
    expect(screen.getAllByRole("tab")).toHaveLength(2);
  });
});
