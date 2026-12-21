// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import SignupPage from "$app/pages/Signup/New";

vi.stubGlobal("Routes", new Proxy({}, { get: () => () => "#" }));

const page = vi.hoisted(() => ({ props: {} }));
const defaultProps = {
  email: null,
  application_name: null,
  application_icon_url: null,
  is_gumroad_mobile_app: false,
  referrer: null,
  stats: { number_of_creators: 100, total_made: 1_000_00 },
};

vi.mock("@inertiajs/react", () => ({
  useForm: () => ({
    data: { user: { email: "", password: "" } },
    setData: () => undefined,
    post: () => undefined,
    processing: false,
  }),
  usePage: () => page,
  Link: ({ href, children }: { href: string; children: React.ReactNode }) => <a href={href}>{children}</a>,
}));

// Stands in for the layout: says which of its two forms the page asked for, and shows what it was given.
vi.mock("$app/components/Authentication/Layout", () => ({
  Layout: ({
    children,
    header,
    headerActions,
    application,
  }: {
    children: React.ReactNode;
    header: React.ReactNode;
    headerActions?: React.ReactNode;
    application?: { iconUrl: string };
  }) => (
    <div data-testid="layout" data-application-icon={application?.iconUrl ?? ""}>
      <header>{header}</header>
      <footer>{headerActions}</footer>
      {children}
    </div>
  ),
}));
vi.mock("$app/components/Authentication/SocialAuth", () => ({ SocialAuth: () => null }));
vi.mock("$app/components/useOriginalLocation", () => ({
  useOriginalLocation: () => "https://gumroad.com/signup?next=%2Foauth%2Fauthorize",
}));

afterEach(cleanup);
beforeEach(() => {
  page.props = { ...defaultProps };
});

describe("signup an application sent the person to", () => {
  const fromApplication = { application_name: "Test App", application_icon_url: "https://cdn.example.com/icon.png" };
  const applicationIcon = () => screen.getByTestId("layout").getAttribute("data-application-icon");

  it("shows the application's card, with the way back to logging in", () => {
    page.props = { ...defaultProps, ...fromApplication };
    render(<SignupPage />);

    expect(applicationIcon()).toBe("https://cdn.example.com/icon.png");
    expect(screen.getByRole("heading", { name: "Sign up for Gumroad and connect Test App" })).not.toBeNull();
    expect(screen.getByRole("link", { name: "Log in" })).not.toBeNull();
  });

  it("keeps the full page when nobody sent them", () => {
    render(<SignupPage />);

    expect(applicationIcon()).toBe("");
  });

  it.each([
    ["in the mobile app's own webview", { is_gumroad_mobile_app: true }, "Sign up for Gumroad and connect Test App"],
    ["for an import from another platform", { migration_product_count: 1 }, "Sign up to import your product"],
    ["for someone a seller referred", { referrer: { id: "r1", name: "Ada" } }, "Join Ada on Gumroad"],
    ["until the server sends the icon", { application_icon_url: null }, "Sign up for Gumroad and connect Test App"],
  ])("keeps the full page %s", (_case, props, heading) => {
    page.props = { ...defaultProps, ...fromApplication, ...props };
    render(<SignupPage />);

    expect(applicationIcon()).toBe("");
    expect(screen.getByRole("heading", { name: heading })).not.toBeNull();
  });
});
