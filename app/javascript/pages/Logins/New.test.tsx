// @vitest-environment happy-dom
import { act, cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import LoginPage from "$app/pages/Logins/New";

const SLOW_NOTICE = /taking longer than usual/iu;

// The page renders inside an Inertia app with Rails routes exposed as a `Routes` global; neither
// exists under vitest, so stub the routes and drive `form.processing` from the test.
vi.stubGlobal("Routes", new Proxy({}, { get: () => () => "#" }));

const form = vi.hoisted(() => ({ processing: false }));
const page = vi.hoisted(() => ({ props: {} }));
const defaultProps = {
  email: null,
  application_name: null,
  application_icon_url: null,
  authenticity_token: "test-csrf",
  passkey_login_options: null,
  is_gumroad_mobile_app: false,
};

vi.mock("@inertiajs/react", () => ({
  useForm: () => ({
    data: { user: { login_identifier: "seller@example.com", password: "hunter2" } },
    setData: () => undefined,
    post: () => undefined,
    processing: form.processing,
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

const advance = (ms: number) =>
  act(() => {
    vi.advanceTimersByTime(ms);
  });

afterEach(cleanup);
beforeEach(() => {
  form.processing = false;
  page.props = { ...defaultProps };
  vi.useFakeTimers();
});
afterEach(() => vi.useRealTimers());

describe("login form on a slow connection", () => {
  it("surfaces a slow-connection notice instead of spinning forever", () => {
    form.processing = true;
    render(<LoginPage />);
    // No type assertion: ts-eslint bans them, and the attribute is present exactly when the
    // submit is blocked, which is the state a stalled visit leaves the form in.
    expect(screen.getByRole("button", { name: "Logging in..." }).hasAttribute("disabled")).toBe(true);

    advance(15_000);

    expect(screen.getByRole("alert").textContent).toMatch(SLOW_NOTICE);
  });

  it("keeps the form quiet when the visit resolves normally", () => {
    form.processing = true;
    const { rerender } = render(<LoginPage />);
    advance(1_000);

    form.processing = false;
    rerender(<LoginPage />);
    advance(60_000);

    expect(screen.queryByRole("alert")).toBeNull();
  });
});

describe("login an application sent the person to", () => {
  const fromApplication = { application_name: "Test App", application_icon_url: "https://cdn.example.com/icon.png" };
  const applicationIcon = () => screen.getByTestId("layout").getAttribute("data-application-icon");

  it("shows the application's card and says why they are logging in", () => {
    page.props = { ...defaultProps, ...fromApplication };
    render(<LoginPage />);

    expect(applicationIcon()).toBe("https://cdn.example.com/icon.png");
    expect(screen.getByRole("heading", { name: "Connect Test App to Gumroad" })).not.toBeNull();
    expect(screen.getByText("Log in to your Gumroad account to continue.")).not.toBeNull();
    expect(screen.getByRole("link", { name: "Sign up" })).not.toBeNull();
  });

  it("keeps the full page when nobody sent them", () => {
    render(<LoginPage />);

    expect(applicationIcon()).toBe("");
    expect(screen.getByRole("heading", { name: "Log in" })).not.toBeNull();
  });

  it.each([
    ["in the mobile app's own webview", { is_gumroad_mobile_app: true }, "Connect Test App to Gumroad"],
    ["for an import from another platform", { migration_product_count: 2 }, "Log in to import your products"],
    ["until the server sends the icon", { application_icon_url: null }, "Connect Test App to Gumroad"],
  ])("keeps the full page %s", (_case, props, heading) => {
    page.props = { ...defaultProps, ...fromApplication, ...props };
    render(<LoginPage />);

    expect(applicationIcon()).toBe("");
    expect(screen.getByRole("heading", { name: heading })).not.toBeNull();
    expect(screen.queryByText("Log in to your Gumroad account to continue.")).toBeNull();
  });
});
