// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";

import MainPage from "$app/pages/Settings/Main/Show";

const mocks = vi.hoisted(() => ({ usePage: vi.fn() }));

vi.mock("@inertiajs/react", () => ({
  router: { reload: vi.fn() },
  useForm: (data: object) => ({ data, setData: vi.fn(), post: vi.fn(), processing: false }),
  usePage: mocks.usePage,
  Link: ({ href, children }: { href: string; children: React.ReactNode }) => <a href={href}>{children}</a>,
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));
vi.mock("$app/components/DomainSettings", () => ({
  useDomains: () => ({ rootDomain: "gumroad.com", scheme: "https" }),
}));
vi.mock("$app/components/LoggedInUser", () => ({ useLoggedInUser: () => null }));

beforeAll(() => {
  Object.assign(globalThis, { Routes: new Proxy({}, { get: (_target, name: string) => () => `/${name}` }) });
});

afterEach(cleanup);

const renderPage = (overrides: Record<string, unknown> = {}) => {
  mocks.usePage.mockReturnValue({
    props: {
      settings_pages: ["main"],
      is_form_disabled: false,
      invalidate_active_sessions: false,
      ios_app_store_url: "https://apps.apple.com/app/id916819108",
      android_app_store_url: "https://play.google.com/store/apps/details?id=com.gumroad.app",
      timezones: [],
      currencies: [],
      user: {
        email: "seller@example.com",
        username: "seller",
        support_email: null,
        products: [],
        purchasing_power_parity_excluded_product_ids: [],
        feature_announcements: { subscribed: true, version: 1 },
        seller_refund_policy: { allowed_refund_periods_in_days: [] },
        product_level_support_emails: [],
      },
      ...overrides,
    },
  });
  render(<MainPage />);
};

describe("MainPage", () => {
  it("links to the apps from the notification settings", () => {
    renderPage();

    expect(screen.getByRole("link", { name: "App Store" })).toBeTruthy();
    expect(screen.getByRole("link", { name: "Play Store" })).toBeTruthy();
  });

  it("does not name the stores inside the mobile app", () => {
    renderPage({ is_mobile_app_web_view: true });

    expect(screen.getByText(/choose whether to receive mobile notifications or email/u)).toBeTruthy();
    expect(screen.queryByText(/install the Gumroad app/u)).toBeNull();
    expect(screen.queryByRole("link", { name: /App Store|Play Store/u })).toBeNull();
  });
});
