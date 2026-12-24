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

  it("points the reviews fix at the Share tab switch that actually holds it", () => {
    render(<DiscoverEligibilityChecklist reasons={{ reviews_displayed: false, sale_made: true }} />);

    expect(screen.getByText(/Product reviews are turned off/u)).not.toBeNull();
    expect(screen.getByText(/1-5 star rating to prospective customers/u)).not.toBeNull();
    expect(screen.queryByText(/in the Product tab/u)).toBeNull();
  });

  it("names the next step a seller can take while their account is under risk review", () => {
    render(
      <DiscoverEligibilityChecklist
        reasons={{ user_compliant: false, sale_made: true }}
        accountUnderReview
        riskReviewReason="activity on your account matched a pattern we check before releasing payouts"
      />,
    );

    expect(screen.getByText(/Your account is still under risk review/u)).not.toBeNull();
    expect(screen.getByText(/Discover stays off until the review finishes/u)).not.toBeNull();
    expect(
      screen.getByText(
        /connecting your largest social account other than Instagram in your social connections settings/u,
      ),
    ).not.toBeNull();
    expect(
      screen.getByText(/We're reviewing it because activity on your account matched a pattern we check/u),
    ).not.toBeNull();
    expect(screen.queryByText(/\$100/u)).toBeNull();
  });

  it("keeps the review line when the caller does not say whether a review is open", () => {
    render(<DiscoverEligibilityChecklist reasons={{ user_compliant: false, sale_made: true }} />);

    expect(screen.getByText(/Your account is still under risk review/u)).not.toBeNull();
    expect(screen.queryByText(/\$100/u)).toBeNull();
  });

  it("names the $100 balance bar for an account whose review has not started", () => {
    render(
      <DiscoverEligibilityChecklist reasons={{ user_compliant: false, sale_made: true }} accountUnderReview={false} />,
    );

    expect(screen.getByText(/haven't reached the \$100 balance yet/u)).not.toBeNull();
    expect(screen.getByText(/at least \$100 USD from genuine sales/u)).not.toBeNull();
    expect(screen.getByText(/Payouts page/u)).not.toBeNull();
    expect(screen.getByText(/the risk review starts after that/u)).not.toBeNull();
    expect(screen.queryByText(/still under risk review/u)).toBeNull();
  });

  it("still reports a gate the client has no copy for", () => {
    render(<DiscoverEligibilityChecklist reasons={{ user_tax_address_filled: false, sale_made: true }} />);

    expect(screen.getByText("Tax address filled.")).not.toBeNull();
  });

  it("calls an unpublished listing unpublished, not deleted", () => {
    render(<DiscoverEligibilityChecklist reasons={{ alive: false, sale_made: true }} isPublished={false} />);

    expect(screen.getByText(/isn't published yet/u)).not.toBeNull();
    expect(screen.getByText(/Publish it to be considered for Discover/u)).not.toBeNull();
    expect(screen.queryByText(/This product is deleted/u)).toBeNull();
    expect(screen.queryByText(/Restore it from your archived products/u)).toBeNull();
  });

  it("still calls a published listing deleted when the gate says so", () => {
    render(<DiscoverEligibilityChecklist reasons={{ alive: false, sale_made: true }} isPublished />);

    expect(screen.getByText(/This product is deleted/u)).not.toBeNull();
    expect(screen.getByText(/Restore it from your archived products/u)).not.toBeNull();
    expect(screen.queryByText(/isn't published yet/u)).toBeNull();
  });
});
