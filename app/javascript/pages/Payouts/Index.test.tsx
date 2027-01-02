// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";

import PayoutsIndex from "$app/pages/Payouts/Index";

import { UserAgentProvider } from "$app/components/UserAgent";

const mocks = vi.hoisted(() => ({ usePage: vi.fn(), post: vi.fn(), canOpenSettings: true }));

vi.mock("@inertiajs/react", () => ({
  router: { post: mocks.post, reload: vi.fn() },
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

afterEach(() => {
  cleanup();
  mocks.post.mockReset();
});

const props = (overrides: Record<string, unknown> = {}) => ({
  next_payout_period_data: null,
  processing_payout_periods_data: [],
  payouts_status: "paused",
  payouts_paused_by: "system",
  automatic_payout_hold: null,
  chargeback_rate_warning: null,
  payouts_paused_by_user: false,
  instant_payout: null,
  early_payout: null,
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
    expect(bannerText()).toContain("We hold 25% in reserve");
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

describe("chargeback rate warning", () => {
  const warning = { volume: "1.3%", window_days: 365, limit_percent: 1.5, reserve_percent: 25 };
  const payable = { payouts_status: "payable", payouts_paused_by: null };

  it("shows the rate, the limit, what a hold would do and how to lower the rate", () => {
    renderPage({ ...payable, chargeback_rate_warning: warning });

    expect(bannerText()).toBe(
      "Your chargeback rate is 1.3% by sales value over the last 365 days. If it is above 1.5% when a buyer opens a new dispute, we will hold 25% of your balance in reserve. See how to lower your rate.",
    );
    expect(screen.getByRole("link", { name: "See how to lower your rate" }).getAttribute("href")).toBe(
      "/help/article/134-how-does-gumroad-handle-chargebacks#How-Can-I-Lower-My-Chargeback-Rate--Xm9k2",
    );
  });

  it("says that all payouts would stop when no reserve would be held", () => {
    renderPage({ ...payable, chargeback_rate_warning: { ...warning, reserve_percent: null } });

    expect(bannerText()).toContain("we will pause all payouts");
    expect(bannerText()).not.toMatch(/reserve/iu);
  });

  it("shows nothing to a seller without a warning", () => {
    renderPage(payable);
    expect(screen.queryByRole("status")).toBeNull();
  });
});

describe("missing payout method", () => {
  const period = {
    status: "payable",
    is_current_period: true,
    payout_method_type: "none",
    payout_date_formatted: "June 12",
    payout_displayed_amount: "$120.00",
  };

  it("asks for a payout method instead of promising a payout date", () => {
    renderPage({ payouts_status: "payable", next_payout_period_data: period });

    expect(screen.getByRole("heading", { name: "Next payout: needs a payout method" })).toBeTruthy();
    expect(screen.getByRole("link", { name: "Add a payout method" }).getAttribute("href")).toBe("/settings_payments");
    expect(screen.queryByText(/June 12|Will be sent to/u)).toBeNull();
  });

  it("keeps the paused heading while payouts are paused", () => {
    renderPage({ next_payout_period_data: { ...period, status: "paused" } });

    expect(screen.getByRole("heading", { name: "Next payout: paused" })).toBeTruthy();
    expect(screen.getByRole("link", { name: "Add a payout method" })).toBeTruthy();
  });

  it("directs teammates who cannot open settings to an account admin", () => {
    renderPage({ payouts_status: "payable", next_payout_period_data: period }, false);

    expect(screen.getByText("Ask an account admin to add a payout method.")).toBeTruthy();
    expect(screen.queryByRole("link", { name: "Add a payout method" })).toBeNull();
  });
});

describe("chargeback reserve progress", () => {
  const period = {
    status: "paused",
    is_current_period: true,
    payout_method_type: "bank",
    payout_currency: "USD",
    payout_date_formatted: "June 12",
    payout_cents: 12000,
    payout_reserve_percent: 25,
    sales_cents: 16000,
    fees_cents: 0,
    taxes_cents: 0,
    stripe_connect_payout_cents: 0,
    paypal_payout_cents: 0,
  };
  const progress = { volume: "4.0%", window_days: 365 };

  it("shows the value-based rate, window, release threshold and estimated payout date", () => {
    renderPage({ automatic_payout_hold: { ...reserve, progress }, next_payout_period_data: period });

    expect(bannerText()).toBe(
      "We hold 25% in reserve for chargebacks. Your chargeback rate is 4.0% by sales value over the last 365 days. Our daily check must show 1.5% or less before we lift the reserve.",
    );
    expect(screen.getByText("Estimated payout on June 12")).toBeTruthy();
    expect(screen.queryByText(/Will be sent/u)).toBeNull();
  });

  it("does not turn missing sales into a zero rate", () => {
    renderPage({ automatic_payout_hold: { ...reserve, progress: { ...progress, volume: null } } });

    expect(bannerText()).toContain("No sales counted toward your chargeback rate in the last 365 days.");
    expect(bannerText()).toContain("Our daily check must show 1.5% or less before we lift the reserve.");
    expect(bannerText()).not.toMatch(/0%|automatically resume/iu);
  });

  it("keeps the seller's pause separate even when the rate meets the limit", () => {
    renderPage({
      automatic_payout_hold: { ...reserve, progress: { ...progress, volume: "1.5%" } },
      payouts_paused_by_user: true,
    });

    expect(bannerText()).toContain("turn off Pause payouts");
    expect(bannerText()).toContain("25% chargeback reserve will still apply");
    expect(bannerText()).toContain("Your chargeback rate is 1.5%");
    expect(bannerText()).not.toMatch(/payouts will resume|exceeded/iu);
  });

  it("describes a full hold without promising a payout", () => {
    renderPage({ automatic_payout_hold: { ...reserve, reserve_percent: null, progress } });

    expect(bannerText()).toContain("We paused all payouts.");
    expect(bannerText()).toContain("Your chargeback rate is 4.0%");
    expect(bannerText()).toContain("Our daily check must show 1.5% or less before we lift the hold.");
    expect(bannerText()).not.toMatch(/reserve/iu);
  });

  it("keeps the existing notice if the query times out", () => {
    renderPage({ automatic_payout_hold: { ...reserve, progress: null } });

    expect(bannerText()).toContain("your chargeback rate exceeded 1.5%");
    expect(bannerText()).not.toContain("No sales");
  });

  it("shows the PayPal address without promising a transfer", () => {
    renderPage({
      automatic_payout_hold: reserve,
      next_payout_period_data: { ...period, payout_method_type: "paypal", paypal_address: "payout@example.com" },
    });

    expect(screen.getByText("Estimated payout on June 12")).toBeTruthy();
    expect(screen.getByText("payout@example.com")).toBeTruthy();
    expect(screen.queryByText(/sent to PayPal/iu)).toBeNull();
  });

  it("does not promise a date when the reserve leaves nothing payable", () => {
    renderPage({
      automatic_payout_hold: reserve,
      next_payout_period_data: { ...period, payout_cents: 0, payout_displayed_amount: "$0" },
    });

    expect(screen.getByText("No payout this period")).toBeTruthy();
    expect(screen.queryByText("$0")).toBeNull();
    expect(screen.queryByText(/Will be sent/u)).toBeNull();
    expect(screen.queryByText(/June 12/u)).toBeNull();
  });

  it("does not blame the minimum if a whole balance cannot fit after the reserve", () => {
    renderPage({
      automatic_payout_hold: reserve,
      next_payout_period_data: {
        ...period,
        payout_cents: 0,
        payout_reserve_cents: 5000,
        payout_waiting_cents: 15000,
        minimum_payout_amount_cents: 10000,
      },
    });

    expect(screen.getByText("No payout this period")).toBeTruthy();
    expect(screen.getByText("Waiting for a later payout")).toBeTruthy();
    expect(screen.queryByText(/You need at least/u)).toBeNull();
  });

  it("names the minimum in the seller's payout currency when the server sends it", () => {
    const belowMinimum = {
      ...period,
      status: "not_payable" as const,
      balance_cents: 500,
      minimum_payout_amount_cents: 1000,
    };
    renderPage({
      next_payout_period_data: { ...belowMinimum, formatted_minimum_payout_amount: "$10 (based on ₹1,000)" },
    });

    expect(screen.getAllByRole("status").map((status) => status.textContent)).toContain(
      "Your balance is $5.00, below the $10 (based on ₹1,000) minimum. You'll be paid out automatically once you reach it.",
    );
  });

  it("prefers a new seller pause over a cached payable date", () => {
    renderPage({
      automatic_payout_hold: reserve,
      payouts_paused_by_user: true,
      next_payout_period_data: { ...period, status: "payable" },
    });

    expect(screen.getByText("Next payout: paused")).toBeTruthy();
    expect(screen.queryByText(/Will be sent/u)).toBeNull();
    expect(screen.queryByText(/June 12/u)).toBeNull();
  });

  it("does not estimate a payout if the seller fails the live payout check", () => {
    renderPage({
      automatic_payout_hold: reserve,
      next_payout_period_data: { ...period, payout_date_formatted: "", account_number: "******9999" },
    });

    expect(screen.getByText("Payout date unavailable")).toBeTruthy();
    expect(screen.queryByText(/Estimated payout/u)).toBeNull();
    expect(screen.queryByText("******9999")).toBeNull();
  });

  it("does not estimate a transfer to a missing destination", () => {
    renderPage({ automatic_payout_hold: reserve, next_payout_period_data: { ...period, payout_method_type: "none" } });

    expect(screen.getByText("Payout date unavailable")).toBeTruthy();
    expect(screen.queryByText(/June 12/u)).toBeNull();
  });

  it.each([
    { payouts_paused_by_user: true },
    { payouts_paused_by: "admin" },
    { automatic_payout_hold: { ...reserve, reserve_percent: null } },
    { automatic_payout_hold: { reason: "failed_payout" } },
  ])("keeps a full pause even if the cached period shows a reserve (%j)", (overrides) => {
    renderPage({ automatic_payout_hold: reserve, next_payout_period_data: period, ...overrides });

    expect(screen.getByText("Next payout: paused")).toBeTruthy();
    expect(screen.queryByText(/Will be sent/u)).toBeNull();
    expect(screen.queryByText(/June 12/u)).toBeNull();
  });
});

describe("early payout", () => {
  const earlyPayout = {
    amount_cents: 3140,
    fee_cents: 225,
    received_cents: 2915,
    fee_percent: 3,
    minimum_fee_cents: 225,
    payout_currency: "php",
  };
  const belowMinimum = {
    status: "not_payable",
    balance_cents: 3140,
    minimum_payout_amount_cents: 4600,
    stripe_connect_routing_active: false,
  };
  const renderOffer = (overrides: Record<string, unknown> = {}) =>
    renderPage({
      payouts_status: "payable",
      payouts_paused_by: null,
      next_payout_period_data: belowMinimum,
      early_payout: earlyPayout,
      ...overrides,
    });
  const openModal = () => {
    fireEvent.click(screen.getByRole("button", { name: "Get paid early" }));
    return within(screen.getByRole("dialog"));
  };

  it("shows nothing when there is no early payout", () => {
    renderOffer({ early_payout: null });

    expect(screen.getByRole("status").textContent).toContain("below the $46 minimum");
    expect(screen.queryByText(/early/iu)).toBeNull();
    expect(screen.queryByRole("region", { name: "Early payout" })).toBeNull();
  });

  it.each([
    ["below the minimum", belowMinimum],
    ["part of the balance has settled", { ...belowMinimum, balance_cents: 5000, settled_balance_cents: 3140 }],
    ["a payout note replaces the message", { ...belowMinimum, settled_balance_cents: 3140, payout_note: "A note." }],
    ["there is no payout period", null],
  ])("shows the offer with the fee when %s", (_state, period) => {
    renderOffer({ next_payout_period_data: period });

    expect(screen.getByRole("region", { name: "Early payout" }).textContent).toContain(
      "You'll receive $29.15 after a $2.25 fee. To avoid this fee, wait until your balance reaches the minimum.",
    );
  });

  it("shows the amount, the fee and what the seller receives before they confirm", () => {
    renderOffer();
    expect(screen.queryByText(/available now/u)).toBeNull();
    const modal = openModal();

    const row = (title: string) => modal.getByRole("heading", { name: title }).parentElement?.textContent;
    expect(row("Amount")).toBe("Amount$31.40");
    expect(row("Early payout fee (3%, at least $2.25)")).toBe("Early payout fee (3%, at least $2.25)-$2.25");
    expect(row("You'll receive")).toBe("You'll receive$29.15");
    expect(modal.queryByText(/has not settled yet/u)).toBeNull();
    expect(mocks.post).not.toHaveBeenCalled();
  });

  it("says what stays in the balance when only part of it has settled", () => {
    renderOffer({ next_payout_period_data: { ...belowMinimum, balance_cents: 4000 } });

    expect(screen.getByRole("region", { name: "Early payout" }).textContent).toContain(
      "$31.40 of your balance is available now. You'll receive $29.15 after a $2.25 fee.",
    );
    expect(openModal().getByText("The other $8.60 has not settled yet. It stays in your balance.")).toBeTruthy();
  });

  it("explains the conversion on a bank payout in another currency", () => {
    renderOffer();

    expect(openModal().getByText("In USD, before conversion to PHP.")).toBeTruthy();
  });

  it("does not mention conversion when the bank account is in USD", () => {
    renderOffer({ early_payout: { ...earlyPayout, payout_currency: "usd" } });

    expect(openModal().queryByText(/In USD/u)).toBeNull();
  });

  it("does not mention a minimum fee, a bank or conversion for PayPal", () => {
    renderOffer({
      early_payout: {
        ...earlyPayout,
        fee_cents: 95,
        received_cents: 3045,
        minimum_fee_cents: null,
        payout_currency: "usd",
      },
    });
    const modal = openModal();

    expect(modal.getByText("Early payout fee (3%)")).toBeTruthy();
    expect(modal.getByText(/PayPal account in 1 to 3 business days/u)).toBeTruthy();
    expect(modal.queryByText(/bank|In USD/u)).toBeNull();
  });

  it("posts the amount the seller saw", () => {
    renderOffer();
    fireEvent.click(openModal().getByRole("button", { name: "Confirm early payout" }));

    expect(mocks.post).toHaveBeenCalledOnce();
    expect(mocks.post).toHaveBeenCalledWith("/early_payouts", { amount_cents: 3140 }, expect.anything());
  });

  it("closes without a request when the seller cancels", () => {
    renderOffer();
    fireEvent.click(openModal().getByRole("button", { name: "Cancel" }));

    expect(screen.queryByRole("dialog")).toBeNull();
    expect(mocks.post).not.toHaveBeenCalled();
  });

  it.each([
    ["early", "Early"],
    ["instant", "Instant"],
  ])("labels a past %s payout", (type, label) => {
    renderPage({
      past_payout_period_data: [
        {
          status: "completed",
          type,
          payout_date_formatted: "June 12",
          payout_method_type: "paypal",
          paypal_address: "payout@example.com",
        },
      ],
    });

    expect(screen.getByText(label)).toBeTruthy();
    expect(screen.queryByText(label === "Early" ? "Instant" : "Early")).toBeNull();
  });
});
