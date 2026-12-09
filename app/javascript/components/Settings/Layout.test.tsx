// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { PageSearchProvider } from "$app/components/PageSearch";
import { Layout } from "$app/components/Settings/Layout";

vi.mock("@inertiajs/react", () => ({
  Link: ({ href, children, ...props }: React.ComponentProps<"a">) => (
    <a href={href} {...props}>
      {children}
    </a>
  ),
  usePage: () => ({ props: {} }),
}));

// happy-dom has no ResizeObserver, and the header pads its scrolling parent on resize.
class NoopResizeObserver implements ResizeObserver {
  observe() {}
  unobserve() {}
  disconnect() {}
}
globalThis.ResizeObserver = NoopResizeObserver;

beforeEach(() => {
  Object.assign(globalThis, {
    Routes: {
      mcp_path: () => "/mcp",
      settings_main_path: () => "/settings",
      settings_password_path: () => "/settings/password",
      settings_authorized_applications_path: () => "/settings/authorized_applications",
    },
  });
});

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
});

describe("Settings layout navigation", () => {
  it("links to the connector page in a new tab even when no applications are authorized", () => {
    render(
      <Layout pages={["main", "password"]} currentPage="main">
        <div>content</div>
      </Layout>,
    );

    // The accessible name stays "AI connectors": the ↗ that marks the link as leaving the app is
    // hidden from assistive tech, so screen readers do not read it out as part of the tab label.
    const tab = screen.getByRole("tab", { name: "AI connectors" });
    expect(tab.getAttribute("href")).toBe("/mcp");
    expect(tab.getAttribute("target")).toBe("_blank");
    expect(tab.getAttribute("rel")).toBe("noreferrer");
  });

  it("places the connector entry next to Applications when that page is shown", () => {
    render(
      <Layout pages={["main", "authorized_applications", "password"]} currentPage="main">
        <div>content</div>
      </Layout>,
    );

    const hrefs = screen.getAllByRole("tab").map((tab) => tab.getAttribute("href"));
    expect(hrefs).toEqual(["/settings", "/settings/authorized_applications", "/mcp", "/settings/password"]);
  });
});

describe("Settings layout save button", () => {
  const renderLayout = (dashboardOmnibar: boolean, onSave: () => void) =>
    render(
      <PageSearchProvider enabled={dashboardOmnibar}>
        <Layout pages={["main", "password"]} currentPage="main" onSave={onSave} canUpdate>
          <input aria-label="Email" />
        </Layout>
      </PageSearchProvider>,
    );
  const header = () => screen.getByRole("heading", { name: "Settings" }).closest("header");

  it("ends the form in the omnibar trial, and stays in the header outside it", () => {
    const onSave = vi.fn();
    renderLayout(false, onSave);
    expect(header()?.contains(screen.getByRole("button", { name: "Update settings" }))).toBe(true);
    cleanup();

    renderLayout(true, onSave);
    const button = screen.getByRole("button", { name: "Update settings" });
    expect(header()?.contains(button)).toBe(false);
    // After the fields in the document, so it follows them in reading and tab order.
    expect(
      screen.getByLabelText("Email").compareDocumentPosition(button) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    fireEvent.click(button);
    expect(onSave).toHaveBeenCalledTimes(1);
  });
});
