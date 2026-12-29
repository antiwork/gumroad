// @vitest-environment happy-dom
import { cleanup, createEvent, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { ProductTags } from "$app/components/ProductsPage/ProductTags";
import { buildTagFilter } from "$app/components/ProductsPage/tagFilter";

vi.mock("@inertiajs/react", () => ({
  usePage: () => ({ url: "/products?query=ebook&status=published&tag=fonts&products_page=2&memberships_page=3" }),
}));

afterEach(cleanup);

const onChange = vi.fn();
afterEach(() => onChange.mockClear());

const tagLink = (tag: string) => screen.getByRole("link", { name: `Filter by tag: ${tag}` });

const click = (element: HTMLElement, init?: MouseEventInit) => {
  const event = createEvent.click(element, init);
  fireEvent(element, event);
  return event;
};

describe("ProductTags", () => {
  it("filters on a plain click, and leaves a modified click to the browser", () => {
    render(<ProductTags tags={["icons", "fonts"]} filter={{ value: null, onChange }} />);

    // The browser follows a click that is left to it, which the test page can't.
    const stopNavigation = (event: Event) => event.preventDefault();
    for (const modifier of ["metaKey", "ctrlKey", "shiftKey"]) {
      window.addEventListener("click", stopNavigation, { once: true });
      click(tagLink("icons"), { [modifier]: true });
    }
    expect(onChange).not.toHaveBeenCalled();

    expect(click(tagLink("icons")).defaultPrevented).toBe(true);
    expect(onChange).toHaveBeenCalledExactlyOnceWith("icons");
  });

  it("links to the tag with the search and the status kept, from the first page", () => {
    render(<ProductTags tags={["ui & ux"]} filter={{ value: null, onChange }} />);
    expect(tagLink("ui & ux").getAttribute("href")).toBe("?query=ebook&status=published&tag=ui+%26+ux");
  });

  it("marks only the active tag, however the URL spells it", () => {
    render(<ProductTags tags={["icon set", "fonts"]} filter={buildTagFilter(true, " Icon  Set ", onChange)} />);
    expect(tagLink("icon set").getAttribute("aria-current")).toBe("true");
    expect(tagLink("fonts").getAttribute("aria-current")).toBeNull();
  });

  it("shows plain pills while the filter is off, even with a tag in the URL", () => {
    const { container } = render(<ProductTags tags={["icons"]} filter={buildTagFilter(false, "icons", onChange)} />);
    expect(screen.queryByRole("link")).toBeNull();
    expect(container.querySelector("li")?.className).not.toMatch(/relative|z-1/u);
    expect(screen.getByText("icons").tagName).toBe("LI");
  });
});
