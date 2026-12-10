// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { PageLayoutMenu } from "$app/components/ProductEdit/ContentTab/PageLayoutMenu";

afterEach(cleanup);

const openMenu = async (layout?: "list" | "grid") => {
  const onChange = vi.fn();
  render(<PageLayoutMenu layout={layout} onChange={onChange} />);
  fireEvent.click(screen.getByRole("button", { name: /^File layout for buyers/u }));
  await screen.findByRole("menu");
  return onChange;
};
const option = (name: string) => screen.getByRole("menuitemradio", { name });

describe("PageLayoutMenu", () => {
  it("reads a page without a layout as the list", async () => {
    await openMenu();

    expect(screen.getByRole("button", { name: /^File layout for buyers/u }).textContent).toContain("List view");
    expect(option("Show files as a list").getAttribute("aria-checked")).toBe("true");
    expect(option("Show files as a grid").getAttribute("aria-checked")).toBe("false");
  });

  it("sets the grid from a list page", async () => {
    const onChange = await openMenu();

    fireEvent.click(option("Show files as a grid"));

    expect(onChange).toHaveBeenCalledExactlyOnceWith("grid");
  });

  it("sets the list back from a grid page", async () => {
    const onChange = await openMenu("grid");
    expect(screen.getByRole("button", { name: /^File layout for buyers/u }).textContent).toContain("Grid view");
    expect(option("Show files as a grid").getAttribute("aria-checked")).toBe("true");

    fireEvent.click(option("Show files as a list"));

    expect(onChange).toHaveBeenCalledExactlyOnceWith("list");
  });
});
