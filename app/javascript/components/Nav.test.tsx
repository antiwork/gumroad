// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, describe, expect, it } from "vitest";

import { Nav, NavSection } from "$app/components/Nav";

// Routes is a global injected by js-routes in the app; the nav's logo links need it.
beforeAll(() => {
  Object.assign(globalThis, { Routes: { root_url: () => "/" } });
});

afterEach(cleanup);

const renderNav = () =>
  render(
    <Nav title="Dashboard" footer={<a href="/settings">Settings</a>}>
      <NavSection>
        <a href="/products">Products</a>
      </NavSection>
      <NavSection>
        <a href="/discover">Discover</a>
      </NavSection>
    </Nav>,
  );

const setScrollMetrics = (
  element: Element,
  metrics: { clientHeight: number; scrollHeight: number; scrollTop: number },
) => {
  Object.defineProperties(element, {
    clientHeight: { configurable: true, value: metrics.clientHeight },
    scrollHeight: { configurable: true, value: metrics.scrollHeight },
    scrollTop: { configurable: true, value: metrics.scrollTop, writable: true },
  });
};

const getScrollRegion = () => {
  const nav = screen.getByRole("navigation", { name: "Main" });
  const scrollRegion = nav.querySelector(".overflow-y-auto");
  if (!scrollRegion) throw new Error("Expected the nav links to have a scroll region");
  return { nav, scrollRegion };
};

describe("Nav", () => {
  it("scrolls only the link list, so the footer stays visible when the links overflow", () => {
    renderNav();

    const nav = screen.getByRole("navigation", { name: "Main" });
    const scrollRegion = nav.querySelector(".overflow-y-auto");

    expect(scrollRegion).not.toBeNull();
    expect(scrollRegion?.contains(screen.getByRole("link", { name: "Products" }))).toBe(true);
    // The footer sitting outside the scroll region is the whole fix: while it was inside, it
    // scrolled out of view exactly when the list was long enough to need scrolling.
    expect(scrollRegion?.contains(screen.getByRole("link", { name: "Settings" }))).toBe(false);
  });

  it.each([
    ["the sidebar's phone bar", undefined],
    ["the header trial's phone bar", { search: <input aria-label="Search" />, searchExpanded: false }],
  ])("says whether the menu is open on %s", (_bar, phoneBar) => {
    render(
      <Nav title="Dashboard" footer={null} {...(phoneBar && { phoneBar })}>
        <NavSection>
          <a href="/products">Products</a>
        </NavSection>
      </Nav>,
    );

    const toggle = screen.getByRole("button", { name: "Toggle navigation" });
    expect(toggle.getAttribute("aria-expanded")).toBe("false");
    fireEvent.click(toggle);
    expect(toggle.getAttribute("aria-expanded")).toBe("true");
  });

  it("shows the wordmark, the actions and the menu button on the phone bar kept from the top bar trial", () => {
    render(
      <Nav title="Dashboard" footer={null} wordmark headerAction={<button aria-label="Create" />}>
        <NavSection>
          <a href="/products">Products</a>
        </NavSection>
      </Nav>,
    );

    expect(screen.getByRole("link", { name: "Gumroad home" })).not.toBeNull();
    expect(screen.getByRole("button", { name: "Create" })).not.toBeNull();
    // The page shows its own title under this bar, so the bar has no heading.
    expect(screen.queryByRole("heading", { name: "Dashboard" })).toBeNull();
    const toggle = screen.getByRole("button", { name: "Toggle navigation" });
    expect(toggle.getAttribute("aria-expanded")).toBe("false");
    fireEvent.click(toggle);
    expect(toggle.getAttribute("aria-expanded")).toBe("true");
  });

  it("does not scroll the nav as a whole", () => {
    renderNav();

    expect(screen.getByRole("navigation", { name: "Main" }).className).not.toContain("overflow-y-auto");
  });

  it("only shows the bottom fade while there is more of the link list below", () => {
    renderNav();

    const { nav, scrollRegion } = getScrollRegion();

    setScrollMetrics(scrollRegion, { clientHeight: 100, scrollHeight: 100, scrollTop: 0 });
    fireEvent.scroll(scrollRegion);
    expect(nav.querySelector(".bg-gradient-to-t")).toBeNull();

    setScrollMetrics(scrollRegion, { clientHeight: 100, scrollHeight: 200, scrollTop: 0 });
    fireEvent.scroll(scrollRegion);
    expect(nav.querySelector(".bg-gradient-to-t")).not.toBeNull();

    setScrollMetrics(scrollRegion, { clientHeight: 100, scrollHeight: 200, scrollTop: 100 });
    fireEvent.scroll(scrollRegion);
    expect(nav.querySelector(".bg-gradient-to-t")).toBeNull();
  });
});
