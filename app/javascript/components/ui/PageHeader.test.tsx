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
