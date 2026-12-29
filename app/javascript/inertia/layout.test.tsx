// @vitest-environment happy-dom
import { cleanup, render } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import Layout, { LoggedInUserLayout } from "$app/inertia/layout";

const { page } = vi.hoisted(() => {
  const props: Record<string, unknown> = {};
  return { page: { component: "Payouts/Index", props, url: "/payouts" } };
});

vi.mock("@inertiajs/react", async (importOriginal) => ({ ...(await importOriginal<object>()), usePage: () => page }));
vi.mock("$app/layouts/components/MetaTags", () => ({ default: () => null }));

const renderLayout = (props: Record<string, unknown>, Component = Layout) => {
  page.props = { flash: null, logged_in_user: null, current_seller: null, ...props };
  return render(<Component>page</Component>);
};

afterEach(() => {
  cleanup();
  document.documentElement.removeAttribute("data-mobile-app");
});

describe.each([
  ["Layout", Layout],
  ["LoggedInUserLayout", LoggedInUserLayout],
])("%s", (_name, Component) => {
  it("marks the document when the page is open in the mobile app", () => {
    renderLayout({ is_mobile_app_web_view: true }, Component);
    expect(document.documentElement.hasAttribute("data-mobile-app")).toBe(true);
  });

  it("leaves the document unmarked in a browser", () => {
    renderLayout({}, Component);
    expect(document.documentElement.hasAttribute("data-mobile-app")).toBe(false);
  });
});
