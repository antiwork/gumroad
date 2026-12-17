// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";

import PayoutsIndex from "$app/pages/Payouts/Index";

import { UserAgentProvider } from "$app/components/UserAgent";

const mocks = vi.hoisted(() => ({ usePage: vi.fn(), canOpenSettings: true }));

vi.mock("@inertiajs/react", () => ({
  router: { post: vi.fn(), reload: vi.fn() },
  usePage: mocks.usePage,
  Link: ({ href, children }: { href: string; children: React.ReactNode }) => <a href={href}>{children}</a>,
}));
vi.mock("$app/components/LoggedInUser", () => ({
  useLoggedInUser: () => ({
    policies: { settings_payments_user: { show: mocks.canOpenSettings }, balance: { export: false } },
  }),
}));

beforeAll(() => {
  Object.assign(globalThis, {
    Routes: new Proxy({}, { get: (_target, name: string) => () => `/${String(name).replace(/_path$|_url$/u, "")}` }),
  });
});

afterEach(cleanup);

const props = (overrides: Record<string, unknown> = {}) => ({
  next_payout_period_data: null,
  processing_payout_periods_data: [],
  payouts_status: "paused",
  payouts_paused_by: "system",
  automatic_payout_hold: null,
  payouts_paused_by_user: false,
  instant_payout: null,
  show_instant_payouts_notice: false,
  tax_center_enabled: false,
  past_payout_period_data: [],
  pagination: { pages: 1, page: 1 },
  scheduled_payout: null,
  ...overrides,
});

const bannerText = (): string => String(screen.getByRole("status").textContent);

const renderPage = (overrides: Record<string, unknown> = {}, canOpenSettings = true) => {
  mocks.canOpenSettings = canOpenSettings;
  mocks.usePage.mockReturnValue({ props: props(overrides) });
  return render(
    <UserAgentProvider value={{ isMobile: false, locale: "en-US" }}>
      <PayoutsIndex />
    </UserAgentProvider>,
  );
};

const reserve = { reason: "chargeback_rate", limit_percent: 1.5, reserve_percent: 25 };

describe("payout hold instructions", () => {
  it("shows the settings and save steps when the seller can allow eligible payouts", () => {
    renderPage({ automatic_payout_hold: reserve, payouts_paused_by_user: true });

    expect(screen.getByRole("link", { name: "Payment settings" }).getAttribute("href")).toBe("/settings_payments");
    expect(bannerText()).toContain("turn off Pause payouts");
    expect(bannerText()).toContain("select Update settings");
    expect(bannerText()).toContain("25% chargeback reserve will still apply");
  });

  it("shows the check date in the reserve notice when the seller has paused payouts", () => {
    renderPage({
      automatic_payout_hold: reserve,
      payouts_paused_by_user: true,
      next_payout_period_data: {
        status: "paused",
        pause_checked_on: "June 19, 2026",
        payout_method_type: "none",
      },
    });

    expect(bannerText()).toContain("When we checked on June 19, 2026, Pause payouts was on.");
    expect(bannerText()).toContain("turn off Pause payouts");
  });

  it("directs read-only teammates to an account admin", () => {
    renderPage(
      {
        automatic_payout_hold: reserve,
        payouts_paused_by_user: true,
        show_instant_payouts_notice: true,
        next_payout_period_data: { status: "not_payable" },
      },
      false,
    );

    expect(bannerText()).toContain("Ask an account admin");
    expect(screen.queryByRole("link", { name: /settings/iu })).toBeNull();
    expect(screen.queryByRole("link", { name: "View payout threshold" })).toBeNull();
    expect(screen.queryByRole("link", { name: "update your payout method" })).toBeNull();
  });

  it.each([false, true])("explains a full hold with the seller's pause set to %s", (pausedByUser) => {
    renderPage({ automatic_payout_hold: { ...reserve, reserve_percent: null }, payouts_paused_by_user: pausedByUser });

    expect(bannerText()).toContain("We paused all payouts because your chargeback rate exceeded 1.5%");
    expect(bannerText().includes("switch is also on")).toBe(pausedByUser);
    expect(bannerText()).not.toMatch(/reserve|resume automatically|turn off/iu);
    expect(screen.queryByRole("link", { name: "Payment settings" })).toBeNull();
  });

  it("explains the active reserve without promising a payout amount or date", () => {
    renderPage({ automatic_payout_hold: reserve });
    expect(bannerText()).toContain("We hold 25% of your balance in reserve");
    expect(bannerText()).toContain("eligible payouts");
  });

  it("acknowledges the bank update without promising release or requesting another submission", () => {
    renderPage({
      automatic_payout_hold: { reason: "failed_payout", bank_update_received: true },
      payouts_paused_by_user: true,
    });

    expect(bannerText()).toContain("received your bank update");
    expect(bannerText()).toContain("remain paused");
    expect(bannerText()).toContain("switch is also on");
    expect(bannerText()).not.toMatch(/resume automatically|next payout date|verified/iu);
    expect(screen.getByRole("link", { name: "Contact Gumroad support" })).toBeTruthy();
  });

  it("directs a teammate to support after a payout fails", () => {
    renderPage({ automatic_payout_hold: { reason: "failed_payout" } }, false);

    expect(bannerText()).toContain("after a payout failed");
    expect(screen.getByRole("link", { name: "Contact Gumroad support" }).getAttribute("href")).toBe(
      "mailto:support@gumroad.com",
    );
    expect(bannerText()).not.toMatch(/bank|different payout account|resume/iu);
  });

  it("keeps the security review message for other system holds", () => {
    renderPage();
    expect(bannerText()).toContain("security review");
  });
});
