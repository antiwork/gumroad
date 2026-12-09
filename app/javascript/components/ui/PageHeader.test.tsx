// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it } from "vitest";

import { PageSearchProvider } from "$app/components/PageSearch";
import { PageHeader, PlaceholderAction } from "$app/components/ui/PageHeader";
import { Tab, Tabs } from "$app/components/ui/Tabs";

afterEach(cleanup);

describe("PageHeader", () => {
  it.each([false, true])("keeps the title, tabs and actions together with the omnibar enabled (%s)", (enabled) => {
    render(
      <PageSearchProvider enabled={enabled}>
        <PageHeader title="Products" actions={<button type="button">Export</button>}>
          <Tabs>
            <Tab isSelected href="/products">
              All products
            </Tab>
          </Tabs>
        </PageHeader>
      </PageSearchProvider>,
    );
    const header = screen.getByRole("heading", { name: "Products" }).closest("header");
    expect(header).toBeTruthy();
    expect(header?.contains(screen.getByRole("tab", { name: "All products", selected: true }))).toBe(true);
    expect(header?.contains(screen.getByRole("button", { name: "Export" }))).toBe(true);
  });

  it("clamps a long name and exposes the full title on hover", () => {
    const title = "Field guide ".repeat(18).trim();
    render(
      <PageSearchProvider enabled={false}>
        <PageHeader title={title} />
      </PageSearchProvider>,
    );

    const heading = screen.getByRole("heading", { name: title });
    expect(heading.className).toContain("line-clamp-2");
    expect(heading.className).not.toMatch(/(^|[\s:])block!/u);
    expect(heading.title).toBe(title);
  });

  // Class names stand in for layout here: happy-dom applies no media queries.
  describe("a section the sidebar names", () => {
    const renderSection = (enabled: boolean, inNav: boolean | "tabs" = true) =>
      render(
        <PageSearchProvider enabled={enabled}>
          <PageHeader title="Products" inNav={inNav} actions={<button type="button">Export</button>}>
            <Tabs>
              <Tab isSelected href="/products">
                All products
              </Tab>
            </Tabs>
          </PageHeader>
        </PageSearchProvider>,
      );
    const titleHiddenOnWideScreens = () =>
      screen.getByRole("heading", { level: 1, name: "Products" }).classList.contains("lg:sr-only");
    const tabsHiddenOnWideScreens = () => screen.getByRole("tablist").closest(".lg\\:hidden") !== null;

    it("leaves its title and tabs to the sidebar on wide screens in the omnibar trial", () => {
      renderSection(true);
      expect(titleHiddenOnWideScreens()).toBe(true);
      expect(tabsHiddenOnWideScreens()).toBe(true);
      // The actions move right by their own margin. `justify-end` on the row would move the hidden
      // title too, past the page's edge where the header has no padding.
      const actions = screen.getByRole("button", { name: "Export" }).parentElement;
      expect(actions?.classList.contains("lg:ml-auto")).toBe(true);
      expect(actions?.parentElement?.classList.contains("lg:justify-end")).toBe(false);
    });

    it("keeps a title the sidebar does not name while its tabs move there", () => {
      renderSection(true, "tabs");
      expect(titleHiddenOnWideScreens()).toBe(false);
      expect(tabsHiddenOnWideScreens()).toBe(true);
    });

    it("shows both outside the trial", () => {
      renderSection(false);
      expect(titleHiddenOnWideScreens()).toBe(false);
      expect(tabsHiddenOnWideScreens()).toBe(false);
    });

    it("titles the page with what it lists on wide screens in the omnibar trial, and nowhere else", () => {
      const renderList = (enabled: boolean, props: { inNav?: boolean | "tabs"; empty?: boolean } = {}) =>
        render(
          <PageSearchProvider enabled={enabled}>
            <PageHeader
              title="Sales"
              heading="All sales (7)"
              inNav
              actions={<button type="button">Export</button>}
              {...props}
            />
          </PageSearchProvider>,
        );

      renderList(true);
      const heading = screen.getByRole("heading", { level: 1 });
      expect(heading.classList.contains("lg:sr-only")).toBe(false);
      expect(screen.getByText("Sales").classList.contains("lg:hidden")).toBe(true);
      expect(screen.getByText("All sales (7)").classList.contains("max-lg:hidden")).toBe(true);
      // The list's name takes the left of the row, which is what holds the actions on the right.
      expect(heading.nextElementSibling?.contains(screen.getByRole("button", { name: "Export" }))).toBe(true);
      expect(heading.nextElementSibling?.classList.contains("lg:ml-auto")).toBe(false);
      cleanup();

      for (const [enabled, props] of [
        [false, {}],
        [true, { inNav: "tabs" }],
        [true, { empty: true }],
      ] as const) {
        renderList(enabled, props);
        expect(screen.getByRole("heading", { level: 1, name: "Sales" })).toBeTruthy();
        expect(screen.queryByText("All sales (7)")).toBeNull();
        cleanup();
      }
    });
  });

  it("sticks to the top of the page on request, on the page's own surface in the omnibar trial", () => {
    const headerClasses = (enabled: boolean) => {
      render(
        <PageSearchProvider enabled={enabled}>
          <PageHeader title="Settings" sticky />
        </PageSearchProvider>,
      );
      const classes = screen.getByRole("heading", { name: "Settings" }).closest("header")?.className.split(" ") ?? [];
      cleanup();
      return classes;
    };

    expect(headerClasses(false)).toEqual(expect.arrayContaining(["sticky", "top-0", "bg-body"]));
    const trial = headerClasses(true);
    expect(trial).toEqual(expect.arrayContaining(["sticky", "top-0", "bg-background"]));
    expect(trial).not.toContain("bg-body");
  });

  it("leaves the actions of an empty page to its placeholder in the omnibar trial", () => {
    const renderEmpty = (dashboardOmnibar: boolean) =>
      render(
        <PageSearchProvider enabled={dashboardOmnibar}>
          <PageHeader title="Sales" empty actions={<button type="button">Export</button>} />
          <PlaceholderAction>
            <a href="/products/new">Start selling</a>
          </PlaceholderAction>
        </PageSearchProvider>,
      );

    renderEmpty(false);
    expect(screen.getByRole("button", { name: "Export" })).toBeTruthy();
    expect(screen.queryByRole("link", { name: "Start selling" })).toBeNull();
    cleanup();

    renderEmpty(true);
    expect(screen.queryByRole("button", { name: "Export" })).toBeNull();
    expect(screen.getByRole("link", { name: "Start selling" })).toBeTruthy();
  });
});
