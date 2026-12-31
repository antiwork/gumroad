// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import type { Product } from "$app/components/Product";
import { ShareSection } from "$app/components/Product/ShareSection";

vi.mock("$app/components/DomainSettings", () => ({ useAppDomain: () => "test.gumroad.com" }));
vi.mock("$app/components/LoggedInUser", () => ({ useLoggedInUser: () => null }));

afterEach(cleanup);

const renderSection = (product: Partial<Product>) =>
  render(
    <ShareSection
      // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- the section reads only these fields
      product={{ id: "p", name: "Product", long_url: "https://seller.test/l/p", ...product } as Product}
      selection={{
        optionId: null,
        recurrence: null,
        rent: false,
        quantity: 1,
        price: { value: null, error: false },
        callStartTime: null,
        payInInstallments: false,
      }}
      wishlists={[]}
    />,
  );

describe("ShareSection", () => {
  it("shows the wishlist picker and the share button by default", () => {
    renderSection({});

    expect(screen.queryByLabelText("Add to wishlist")).not.toBeNull();
    expect(screen.queryByRole("button", { name: "Share" })).not.toBeNull();
  });

  it("shows only the share button, with its word, when the seller hides the wishlist button", () => {
    renderSection({ hide_wishlist_button: true });

    expect(screen.queryByLabelText("Add to wishlist")).toBeNull();
    expect(screen.queryByRole("button", { name: "Share" })).not.toBeNull();
    expect(screen.getByText("Share").className).not.toContain("hidden");
  });
});
