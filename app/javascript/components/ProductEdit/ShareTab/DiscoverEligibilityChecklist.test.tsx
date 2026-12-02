// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it } from "vitest";

import { DiscoverEligibilityChecklist } from "$app/components/ProductEdit/ShareTab/DiscoverEligibilityChecklist";

describe("DiscoverEligibilityChecklist", () => {
  afterEach(cleanup);

  it("renders nothing once every criterion is met", () => {
    render(<DiscoverEligibilityChecklist reasons={{ taxonomy_filled: true, sale_made: true }} />);
    expect(screen.queryByText(/isn't on Gumroad Discover yet/u)).toBeNull();
  });

  it("renders nothing before the server sends the reasons", () => {
    render(<DiscoverEligibilityChecklist />);
    expect(screen.queryByText(/isn't on Gumroad Discover yet/u)).toBeNull();
  });

  it("names each unmet criterion with how to fix it", () => {
    render(
      <DiscoverEligibilityChecklist
        reasons={{ taxonomy_filled: false, sale_made: false, user_payout_filled: false, alive: true }}
      />,
    );

    expect(screen.getByText(/isn't on Gumroad Discover yet/u)).not.toBeNull();
    expect(screen.getByText(/has no category/u)).not.toBeNull();
    expect(screen.getByText(/Pick a category below/u)).not.toBeNull();
    expect(screen.getByText(/hasn't made a sale yet/u)).not.toBeNull();
    expect(screen.getByText(/haven't set up a payout method/u)).not.toBeNull();
    expect(screen.queryByText(/This product is deleted/u)).toBeNull();
  });

  it("still reports a gate the client has no copy for", () => {
    render(<DiscoverEligibilityChecklist reasons={{ user_tax_address_filled: false, sale_made: true }} />);

    expect(screen.getByText("Tax address filled.")).not.toBeNull();
  });
});
