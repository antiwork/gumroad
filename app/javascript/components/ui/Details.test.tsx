// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it } from "vitest";

import { Details, DetailsToggle } from "$app/components/ui/Details";
import { Switch } from "$app/components/ui/Switch";

afterEach(cleanup);

const chevron = () => {
  const svg = document.querySelector("summary svg");
  if (!svg) throw new Error("expected a chevron svg");
  return svg;
};

describe("DetailsToggle", () => {
  it("rotates one chevron when opened instead of swapping icons", () => {
    render(
      <Details>
        <DetailsToggle>More options</DetailsToggle>
        <p>Hidden until open</p>
      </Details>,
    );

    const closed = chevron();
    expect(closed.classList.contains("rotate-90")).toBe(false);
    expect(closed.classList.contains("transition-transform")).toBe(true);

    fireEvent.click(screen.getByText("More options"));

    const open = chevron();
    expect(open.classList.contains("rotate-90")).toBe(true);
    expect(document.querySelectorAll("summary svg")).toHaveLength(1);
  });

  it("hides the chevron when chevronPosition is none", () => {
    render(
      <Details>
        <DetailsToggle chevronPosition="none">Limit sales</DetailsToggle>
      </Details>,
    );

    expect(document.querySelector("summary svg")).toBeNull();
  });
});

describe("DetailsToggle with a switch in it", () => {
  const LimitRow = ({ disabled = false }: { disabled?: boolean }) => {
    const [isLimited, setIsLimited] = React.useState(false);
    return (
      <Details open={isLimited}>
        <DetailsToggle chevronPosition="none" data-testid="row">
          <Switch
            checked={isLimited}
            onChange={(e) => setIsLimited(e.target.checked)}
            disabled={disabled}
            label="Limit quantity"
          />
        </DetailsToggle>
        <input aria-label="Quantity" />
      </Details>
    );
  };

  const isOn = () => screen.getByRole<HTMLInputElement>("switch").checked;
  const isOpen = () => document.querySelector("details")?.open;

  it("turns the setting on and off when the row is clicked beside the switch", () => {
    render(<LimitRow />);

    fireEvent.click(screen.getByTestId("row"));
    expect([isOn(), isOpen()]).toEqual([true, true]);

    fireEvent.click(screen.getByTestId("row"));
    expect([isOn(), isOpen()]).toEqual([false, false]);
  });

  it("changes the setting once when the switch or its label is clicked", () => {
    render(<LimitRow />);

    fireEvent.click(screen.getByRole("switch"));
    expect(isOn()).toBe(true);

    fireEvent.click(screen.getByText("Limit quantity"));
    expect(isOn()).toBe(false);
  });

  it("cancels the native toggle when the switch is disabled", () => {
    render(<LimitRow disabled />);

    expect(fireEvent.click(screen.getByTestId("row"))).toBe(false);
    expect(isOn()).toBe(false);
  });
});
