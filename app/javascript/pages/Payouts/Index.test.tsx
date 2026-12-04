// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";

import PayoutsIndex from "$app/pages/Payouts/Index";

import { UserAgentProvider } from "$app/components/UserAgent";

const mocks = vi.hoisted(() => ({ usePage: vi.fn() }));

vi.mock("@inertiajs/react", () => ({
  router: { post: vi.fn(), reload: vi.fn() },
  usePage: mocks.usePage,
  Link: ({ href, children }: { href: string; children: React.ReactNode }) => <a href={href}>{children}</a>,
}));
vi.mock("$app/components/LoggedInUser", () => ({
  useLoggedInUser: () => ({ policies: { settings_payments_user: { show: true }, balance: { export: false } } }),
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
  payout_reserve_percent: null,
  instant_payout: null,
  show_instant_payouts_notice: false,
  tax_center_enabled: false,
  past_payout_period_data: [],
  pagination: { pages: 1, page: 1 },
  scheduled_payout: null,
  ...overrides,
});

const bannerText = (): string => String(screen.getByRole("status").textContent);

const renderPage = (overrides: Record<string, unknown> = {}) => {
  mocks.usePage.mockReturnValue({ props: props(overrides) });
  return render(
    <UserAgentProvider value={{ isMobile: false, locale: "en-US" }}>
      <PayoutsIndex />
    </UserAgentProvider>,
  );
};

describe("payouts page banner for an automatic hold", () => {
  it("names the chargeback-rate hold rather than a security review when the creator also paused", () => {
    renderPage({ payouts_paused_for_chargeback_rate: true, payouts_paused_by_user: true });

    const alert = bannerText();
    expect(alert).toContain("chargeback rate is above 1.5%");
    expect(alert).toContain("you also paused payouts yourself");
    // The old copy promised a resume that ResumeChargebackRatePayoutPause will not make.
    expect(alert).not.toContain("security review");
    expect(alert).not.toContain("will be resumed once the review completes");
  });

  it("does not promise a resume to a creator who paused payouts themselves", () => {
    renderPage({ payouts_paused_for_chargeback_rate: true, payouts_paused_by_user: true });

    expect(bannerText()).not.toContain("resume automatically");
  });

  it("says the chargeback-rate hold lifts on its own when the creator has not paused", () => {
    renderPage({ payouts_paused_for_chargeback_rate: true, payout_reserve_percent: 25 });

    expect(bannerText()).toContain("We're holding 25% of your balance in reserve");
  });

  it("names a failed-payouts hold without calling it a security review", () => {
    renderPage({ payouts_paused_for_failed_payouts: true });

    const alert = bannerText();
    expect(alert).toContain("declined by your bank");
    expect(alert).not.toContain("security review");
  });

  it("keeps the security-review wording for a system hold that is neither of those", () => {
    renderPage();

    expect(bannerText()).toContain("security review");
  });
});
