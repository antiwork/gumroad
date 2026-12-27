// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it } from "vitest";

import { ComboBox } from "$app/components/ComboBox";

afterEach(cleanup);

const setup = () => {
  render(
    <ComboBox
      open
      options={["Gifts", "New wishlist"]}
      input={(props) => <div {...props}>Add to wishlist</div>}
      option={(item, props) => (
        <div {...props}>{item === "New wishlist" ? <input type="text" aria-label="Wishlist name" /> : item}</div>
      )}
    />,
  );
};

// A mouse down that is not prevented is what lets the browser move the focus.
describe("ComboBox option with a text field", () => {
  it("lets a press on the text field focus it", () => {
    setup();
    expect(fireEvent.mouseDown(screen.getByLabelText("Wishlist name"))).toBe(true);
  });

  it("still keeps the focus in place for a press on an option", () => {
    setup();
    expect(fireEvent.mouseDown(screen.getByText("Gifts"))).toBe(false);
  });
});
