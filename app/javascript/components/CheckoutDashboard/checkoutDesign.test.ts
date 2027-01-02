import { describe, expect, it } from "vitest";

import { ownTheme, resolveTheme } from "$app/components/CheckoutDashboard/checkoutDesign";

const storeTheme = {
  font: "Domine",
  background_color: "#ffffff",
  highlight_color: "#009a49",
  border_radius: "small",
};

describe("ownTheme", () => {
  it.each([
    ["nothing when all values are the store's", {}, {}],
    ["nothing for the store's color in capital letters", { highlight_color: "#009A49" }, {}],
    ["only the font when only the font differs", { font: "Inter" }, { font: "Inter" }],
    [
      "both colors when one of them differs",
      { highlight_color: "#000000" },
      { background_color: "#ffffff", highlight_color: "#000000" },
    ],
  ])("keeps %s", (_name, changes, own) => {
    expect(ownTheme({ ...storeTheme, ...changes }, storeTheme)).toEqual({
      font: null,
      background_color: null,
      highlight_color: null,
      border_radius: null,
      ...own,
    });
  });

  it("lets a later change to the store reach the rest", () => {
    const own = ownTheme({ ...storeTheme, font: "Inter" }, storeTheme);

    expect(resolveTheme(own, { ...storeTheme, font: "Roboto Mono", border_radius: "large" })).toEqual({
      ...storeTheme,
      font: "Inter",
      border_radius: "large",
    });
  });
});
