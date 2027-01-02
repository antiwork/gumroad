// @vitest-environment happy-dom
//
// The profile editor's "Add section" menu builds and POSTs its own section, separate from the
// form's createSection path. A new products section has to carry the creator's catalog: an empty
// list matches no product, so the public section read "No products found" until products were
// picked by hand.
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { cast } from "$app/utils/cast";

import type { Props as ProductProps } from "$app/components/Product";
import {
  AddSectionButton,
  EditSection,
  ReducerContext,
  type Action,
  type PageProps,
  type Section,
} from "$app/components/Profile/EditSections";

// Keep the popover's own open/close machinery out of a payload test, but merge the trigger's props
// (its aria-label) onto the child the way Radix's `asChild` slot does.
vi.mock("$app/components/Popover", () => {
  const Passthrough = ({ children }: { children?: React.ReactNode }) => <div>{children}</div>;
  const Trigger = ({
    children,
    asChild,
    ...rest
  }: { children: React.ReactElement; asChild?: boolean } & React.HTMLAttributes<HTMLElement>) => {
    void asChild;
    return React.cloneElement(children, rest);
  };
  return { Popover: Passthrough, PopoverContent: Passthrough, PopoverTrigger: Trigger };
});

const mocks = vi.hoisted(() => ({ request: vi.fn(), dispatch: vi.fn() }));
vi.mock("$app/utils/request", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/utils/request")>()),
  request: mocks.request,
}));
vi.stubGlobal("Routes", {
  profile_sections_path: () => "/profile/sections",
  profile_product_path: (id: string) => `/profile/products/${id}`,
});
vi.mock("$app/components/Profile/Sections", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/components/Profile/Sections")>()),
  FeaturedProductView: ({ props }: { props: { product: { name: string } } }) => <article>{props.product.name}</article>,
}));
const alerts = vi.hoisted(() => ({ showAlert: vi.fn() }));
vi.mock("$app/components/server-components/Alert", () => alerts);

const pageProps = (): PageProps => ({
  currency_code: "usd",
  creator_profile: {
    external_id: "seller-1",
    avatar_url: "",
    name: "Creator",
    twitter_handle: null,
    subdomain: "creator.gumroad.com",
    is_verified: false,
    can_edit: true,
  },
  sections: [],
  products: [
    { id: "product-second", name: "Second product" },
    { id: "product-first", name: "First product" },
  ],
  posts: [],
  wishlist_options: [],
});

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe("AddSectionButton", () => {
  it("posts a products section already carrying the creator's catalog, in order", async () => {
    const context: readonly [PageProps, React.Dispatch<Action>] = [pageProps(), mocks.dispatch];
    mocks.request.mockResolvedValue(new Response(JSON.stringify({ id: "section-1" }), { status: 200 }));
    render(
      <ReducerContext.Provider value={context}>
        <AddSectionButton index={0} />
      </ReducerContext.Provider>,
    );

    fireEvent.click(screen.getByRole("button", { name: "Add section" }));
    fireEvent.click(screen.getByRole("menuitem", { name: "Products" }));
    await waitFor(() => expect(mocks.request).toHaveBeenCalled());

    expect(mocks.request).toHaveBeenCalledWith({
      method: "POST",
      url: "/profile/sections",
      data: expect.objectContaining({
        type: "SellerProfileProductsSection",
        shown_products: ["product-second", "product-first"],
      }),
      accept: "json",
    });
  });
});

describe("EditSection with a featured product", () => {
  const featuredSection = {
    type: "SellerProfileFeaturedProductSection" as const,
    id: "section-1",
    header: "",
    hide_header: true,
    featured_product_id: "product-first",
  };
  const renderSection = (section: Section, controls: boolean) => {
    const context: readonly [PageProps, React.Dispatch<Action>] = [
      { ...pageProps(), sections: [section] },
      mocks.dispatch,
    ];
    return render(
      <ReducerContext.Provider value={context}>
        <EditSection section={section} controls={controls} />
      </ReducerContext.Provider>,
    );
  };

  it("shows the embedded product on the seller's product page without requesting it", () => {
    const props = cast<ProductProps>({ product: { name: "First product" } });
    renderSection({ ...featuredSection, props }, false);

    expect(screen.getByRole("article").textContent).toBe("First product");
    expect(mocks.request).not.toHaveBeenCalled();
    expect(alerts.showAlert).not.toHaveBeenCalled();
  });

  it("shows nothing when the embedded product no longer exists", () => {
    const { container } = renderSection({ ...featuredSection, props: null }, false);

    expect(screen.queryByRole("article")).toBeNull();
    expect(container.querySelector(".h-128")).toBeNull();
    expect(mocks.request).not.toHaveBeenCalled();
  });

  it("still requests the product in the profile editor", async () => {
    mocks.request.mockResolvedValue(new Response(JSON.stringify({ product: { name: "First product" } })));
    renderSection(featuredSection, true);

    expect((await screen.findByRole("article")).textContent).toBe("First product");
    expect(mocks.request).toHaveBeenCalledWith({
      method: "GET",
      url: "/profile/products/product-first",
      accept: "json",
    });
  });
});
