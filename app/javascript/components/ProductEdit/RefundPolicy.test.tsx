// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it } from "vitest";

import { RefundPolicy, RefundPolicySelector } from "$app/components/ProductEdit/RefundPolicy";

const refundPolicy: RefundPolicy = {
  allowed_refund_periods_in_days: [
    { key: 14, value: "14-day money back guarantee" },
    { key: 30, value: "30-day money back guarantee" },
  ],
  max_refund_period_in_days: 14,
  fine_print_enabled: false,
  fine_print: null,
  refund_approval_required: false,
  title: "14-day money back guarantee",
};

const Harness = ({ initiallyEnabled }: { initiallyEnabled: boolean }) => {
  const [isEnabled, setIsEnabled] = React.useState(initiallyEnabled);
  const [policy, setPolicy] = React.useState(refundPolicy);
  return (
    <RefundPolicySelector
      refundPolicy={policy}
      setRefundPolicy={setPolicy}
      refundPolicies={[]}
      isEnabled={isEnabled}
      setIsEnabled={setIsEnabled}
      setShowPreview={() => {}}
    />
  );
};

describe("RefundPolicySelector", () => {
  afterEach(cleanup);

  // gumroad-private#6053: with the switch off the server never writes the terms, so an
  // editable refund period there let a save report success and keep nothing.
  it("shows no editable terms while the policy is off", () => {
    render(<Harness initiallyEnabled={false} />);

    expect(screen.queryByLabelText("Refund period")).toBeNull();
    expect(screen.queryByLabelText("Fine print (optional)")).toBeNull();
  });

  it("shows the terms once the policy is turned on", () => {
    render(<Harness initiallyEnabled={false} />);
    fireEvent.click(screen.getByRole("switch"));

    expect(screen.getByLabelText("Refund period")).toBeTruthy();
  });

  it("turns the policy on when the row is clicked beside the switch", () => {
    const { container } = render(<Harness initiallyEnabled={false} />);
    const summary = container.querySelector("summary");
    if (summary) fireEvent.click(summary);

    expect(screen.getByLabelText("Refund period")).toBeTruthy();
  });
});
