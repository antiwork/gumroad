// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it } from "vitest";

import { BlackFridayBanner, Sell3dLink } from "$app/pages/Discover/Index";

import { CurrentSeller, CurrentSellerProvider } from "$app/components/CurrentSeller";

afterEach(cleanup);

describe("BlackFridayBanner", () => {
  it("renders the shared revenue total in USD", () => {
    render(
      <BlackFridayBanner stats={{ active_deals_count: 3, revenue_cents: 123_456, average_discount_percentage: 25 }} />,
    );

    expect(screen.queryByText("$1,234.56")).not.toBeNull();
  });
});

describe("Sell3dLink", () => {
  const url = "https://gumroad.com/sell/3d";

  const seller = (has_published_products: boolean): CurrentSeller => ({
    id: "seller",
    email: null,
    name: null,
    subdomain: null,
    avatarUrl: "",
    isBuyer: false,
    timeZone: { name: "UTC", offset: 0 },
    has_published_products,
    can_publish_products: true,
    publishBlockedReason: null,
    noPayoutRailInComplianceCountry: false,
    legalGuardianRequirementMet: true,
    legalGuardianUnsupported: false,
    isNameInvalidForEmailDelivery: false,
    profileBackgroundColor: "",
    profileHighlightColor: "",
    profileFont: "",
  });

  const renderLink = (props: Partial<React.ComponentProps<typeof Sell3dLink>>, currentSeller: CurrentSeller | null) =>
    render(
      <CurrentSellerProvider value={currentSeller}>
        <Sell3dLink url={url} taxonomyPath="3d" {...props} />
      </CurrentSellerProvider>,
    );

  it.each(["3d", "3d/3d-modeling"])("links logged-out visitors on /%s to the creator page", (taxonomyPath) => {
    renderLink({ taxonomyPath }, null);

    expect(screen.getByRole("link", { name: "Sell 3D models and assets" }).getAttribute("href")).toBe(url);
  });

  it("shows for a signed-in user without published products", () => {
    renderLink({}, seller(false));

    expect(screen.queryByRole("link")).not.toBeNull();
  });

  it("is hidden for a seller with published products", () => {
    renderLink({}, seller(true));

    expect(screen.queryByRole("link")).toBeNull();
  });

  it.each([undefined, "design", "design/3d", "3d-printing"])(
    "is hidden outside the 3D category (%s)",
    (taxonomyPath) => {
      renderLink({ taxonomyPath }, null);

      expect(screen.queryByRole("link")).toBeNull();
    },
  );

  it("is hidden when the server sends no URL", () => {
    renderLink({ url: null }, null);

    expect(screen.queryByRole("link")).toBeNull();
  });
});
