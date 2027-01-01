// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { CurrentSellerProvider, type CurrentSeller } from "$app/components/CurrentSeller";
import { DashboardPage, type DashboardPageProps } from "$app/components/DashboardPage";
import { DomainSettingsProvider } from "$app/components/DomainSettings";
import { HeaderNavContext } from "$app/components/HeaderNavContext";
import { LoggedInUserProvider, type LoggedInUser } from "$app/components/LoggedInUser";
import { UserAgentProvider } from "$app/components/UserAgent";

vi.mock("@inertiajs/react", () => ({
  Link: ({ href, children }: { href?: string; children?: React.ReactNode }) => <a href={href}>{children}</a>,
  router: { on: () => () => undefined },
  usePage: () => ({ props: {}, url: "/dashboard", component: "Dashboard", version: null }),
}));

// Stats measures text with document.fonts + canvas, neither of which happy-dom implements.
vi.mock("$app/components/Stats", () => ({ Stats: () => null }));

// The dashboard builds its getting-started links at module scope, so Routes has to be on globalThis
// before the component is imported.
vi.hoisted(() => {
  const url = (path: string) => () => path;
  Object.assign(globalThis, {
    Routes: {
      dashboard_dismiss_getting_started_checklist_path: url("/dashboard/dismiss_getting_started_checklist"),
      dashboard_download_tax_form_path: url("/dashboard/download_tax_form"),
      dashboard_path: url("/dashboard"),
      edit_link_url: url("/links/:id/edit"),
      followers_path: url("/followers"),
      mcp_path: url("/mcp"),
      new_product_path: url("/products/new"),
      posts_path: url("/posts"),
      products_path: url("/products"),
      profile_path: url("/profile"),
      sales_dashboard_path: url("/sales"),
      settings_payments_path: url("/settings/payments"),
      settings_social_connections_path: url("/settings/social_connections"),
      tax_center_path: url("/tax_center"),
    },
  });
});

afterEach(cleanup);

const loggedInUser: LoggedInUser = {
  id: "1",
  email: "seller@example.com",
  name: "Seller",
  avatarUrl: "",
  confirmed: true,
  teamMemberships: [],
  canCreateBrandAccount: false,
  hasPayoutSetupToPort: false,
  canPortBankPayoutSetup: true,
  willCopyBankPayout: false,
  policies: {
    affiliate_requests_onboarding_form: { update: false },
    direct_affiliate: { create: false, update: false },
    collaborator: { create: false, update: false },
    product: { create: false },
    product_review_response: { update: false },
    balance: { index: false, export: false },
    checkout_offer_code: { create: false },
    checkout_form: { update: false },
    upsell: { create: false },
    settings_payments_user: { show: false },
    settings_main_user: { update_username: false },
    settings_profile: { manage_social_connections: false, update: false },
    settings_third_party_analytics_user: { update: false },
    installment: { create: false },
    workflow: { create: false },
    utm_link: { index: false },
    community: { index: false },
    churn: { show: false },
    page: { index: false, create: false },
  },
  promotedNavItems: [],
  lazyLoadOffscreenDiscoverImages: false,
  headerNav: false,
  dashboardTrial: false,
};

const minor: CurrentSeller = {
  id: "1",
  email: "seller@example.com",
  name: "Seller",
  subdomain: "seller",
  avatarUrl: "",
  isBuyer: false,
  timeZone: { name: "UTC", offset: 0 },
  has_published_products: false,
  can_publish_products: true,
  publishBlockedReason: null,
  noPayoutRailInComplianceCountry: false,
  legalGuardianRequirementMet: false,
  legalGuardianUnsupported: false,
  isNameInvalidForEmailDelivery: false,
  profileBackgroundColor: "#ffffff",
  profileHighlightColor: "#000000",
  profileFont: "ABC Favorit",
};

const props: DashboardPageProps = {
  name: "Seller",
  has_sale: false,
  getting_started_stats: {},
  getting_started_dismissed: true,
  social_connections: [],
  sales: [],
  balances: { balance: "$0", last_seven_days_sales_total: "$0", last_28_days_sales_total: "$0", total: "$0" },
  activity_items: [],
  tax_forms: {},
  show_1099_download_notice: false,
  tax_center_enabled: false,
};

const renderDashboard = (
  currentSeller: CurrentSeller,
  overrides: Partial<DashboardPageProps> = {},
  user: LoggedInUser = loggedInUser,
) =>
  render(
    <LoggedInUserProvider value={user}>
      <CurrentSellerProvider value={currentSeller}>
        <DomainSettingsProvider
          value={{
            scheme: "https",
            appDomain: "app.test.gumroad.com",
            rootDomain: "test.gumroad.com",
            shortDomain: "test.gumroad.com",
            discoverDomain: "discover.test.gumroad.com",
            thirdPartyAnalyticsDomain: "test.gumroad.com",
            apiDomain: "api.test.gumroad.com",
          }}
        >
          <UserAgentProvider value={{ isMobile: false, locale: "en-US" }}>
            <HeaderNavContext.Provider value={user.headerNav}>
              <DashboardPage {...props} {...overrides} />
            </HeaderNavContext.Provider>
          </UserAgentProvider>
        </DomainSettingsProvider>
      </CurrentSellerProvider>
    </LoggedInUserProvider>,
  );

describe("DashboardPage under-18 banner", () => {
  // The unsupported branch is the whole point of the split: a minor whose country has no guardian path
  // must not be sent to a payments page that tells them a guardian cannot help.
  it("points a minor outside the guardian countries at payouts starting at 18", () => {
    renderDashboard({ ...minor, legalGuardianUnsupported: true });

    expect(
      screen.getByText(/cannot verify a seller under 18 in your country, even with a legal guardian/u),
    ).toBeTruthy();
    expect(screen.getByRole("link", { name: "Review your payout setup" }).getAttribute("href")).toBe(
      "/settings/payments",
    );
    expect(screen.queryByRole("link", { name: "Add a guardian" })).toBeNull();
  });

  it("still asks a US minor with no guardian on file to add one", () => {
    renderDashboard({ ...minor, legalGuardianUnsupported: false });

    expect(screen.getByText(/a parent or guardian needs to be added to your account/u)).toBeTruthy();
    expect(screen.getByRole("link", { name: "Add a guardian" }).getAttribute("href")).toBe("/settings/payments");
    expect(screen.queryByText(/cannot verify a seller under 18/u)).toBeNull();
  });
});

describe("DashboardPage getting started", () => {
  const adult: CurrentSeller = { ...minor, legalGuardianRequirementMet: true };
  const owner: LoggedInUser = {
    ...loggedInUser,
    policies: { ...loggedInUser.policies, settings_payments_user: { show: true } },
  };
  // The checklist only renders while at least one item is still open.
  const renderChecklist = (stats: DashboardPageProps["getting_started_stats"]) =>
    renderDashboard(
      adult,
      { getting_started_dismissed: false, getting_started_stats: { first_sale: false, ...stats } },
      owner,
    );
  const bringYourAi = () => screen.getByText("Bring your AI").closest("[data-status]");

  it("keeps the checklist usable when reading or writing the preference fails", () => {
    const storage = vi.spyOn(window, "localStorage", "get").mockImplementation(() => {
      throw new DOMException("Storage unavailable", "SecurityError");
    });
    try {
      renderChecklist({});

      fireEvent.click(screen.getByRole("link", { name: "Minimize getting started" }));
      const expand = screen.getByRole("link", { name: "Expand getting started" });
      fireEvent.click(expand);
      expect(screen.getByRole("link", { name: "Minimize getting started" })).toBeTruthy();
    } finally {
      storage.mockRestore();
    }
  });

  it("still toggles the checklist when the preference cannot be written", () => {
    const write = vi.spyOn(Storage.prototype, "setItem").mockImplementation(() => {
      throw new DOMException("Storage is full", "QuotaExceededError");
    });
    try {
      renderChecklist({});

      fireEvent.click(screen.getByRole("link", { name: "Minimize getting started" }));
      fireEvent.click(screen.getByRole("link", { name: "Expand getting started" }));
      expect(screen.getByRole("link", { name: "Minimize getting started" })).toBeTruthy();
    } finally {
      write.mockRestore();
    }
  });

  it("sends a seller with no AI connection to the MCP page", () => {
    renderChecklist({});

    expect(bringYourAi()?.getAttribute("data-status")).toBe("pending");
    expect(bringYourAi()?.getAttribute("href")).toBe("/mcp");
  });

  it("marks the item done once the seller has connected an assistant", () => {
    renderChecklist({ connected_ai: true });

    expect(bringYourAi()?.getAttribute("data-status")).toBe("completed");
  });

  it("still counts command line use as done", () => {
    renderChecklist({ used_cli: true });

    expect(bringYourAi()?.getAttribute("data-status")).toBe("completed");
  });
});

describe("DashboardPage New product button", () => {
  const creator: LoggedInUser = {
    ...loggedInUser,
    policies: { ...loggedInUser.policies, product: { create: true }, settings_payments_user: { show: true } },
  };
  it("shows beside the sidebar", () => {
    renderDashboard(minor, {}, creator);

    expect(screen.getByRole("link", { name: "New product" })).toBeTruthy();
  });

  // The header nav has its own on a wide screen. A phone's bar does not, so the page keeps it there.
  it("shows on phones only under the header nav", () => {
    renderDashboard(minor, {}, { ...creator, headerNav: true });

    const wrapper = screen.getByRole("link", { name: "New product" }).parentElement;
    expect(wrapper?.className.split(" ")).toContain("lg:hidden");
  });

  const onboarding: Partial<DashboardPageProps> = {
    getting_started_dismissed: false,
    getting_started_stats: { first_product: false },
    new_seller_path: {
      steps: [
        {
          key: "thank_buyers",
          title: "Thank your first buyers",
          description: "Send a short thank-you email.",
          link: "/emails/new",
          done: false,
          locked: false,
        },
      ],
    },
    social_connections: [{ name: "X", connected: false }],
    setup_guide: {
      steps: [
        {
          key: "first_product",
          title: "Create your first product",
          description: "Start with a draft.",
          link: "/products/new",
          cta: "New product",
          done: false,
          locked: false,
          optional: false,
        },
        {
          key: "social",
          title: "Connect a social account",
          description: "If we ever review your account, it gives us more to go on.",
          link: "/settings/social_connections",
          cta: "Connect an account",
          done: false,
          locked: false,
          optional: true,
        },
      ],
    },
  };

  it("greets an account with no product, but not one that only buys", () => {
    const noProduct = { getting_started_stats: { first_product: false } };
    renderDashboard(minor, noProduct, creator);
    expect(screen.getByRole("link", { name: "Create your first product" })).toBeTruthy();

    cleanup();
    renderDashboard({ ...minor, isBuyer: true }, noProduct, creator);
    expect(screen.queryByRole("link", { name: "Create your first product" })).toBeNull();
    // A buyer who came to start selling still has a way in.
    expect(screen.getByRole("link", { name: "New product" })).toBeTruthy();
  });

  it("gives the trial one guide in place of the path after a first sale, the checklist and the social card", () => {
    renderDashboard(minor, onboarding, { ...creator, dashboardTrial: true });

    const guide = within(screen.getByRole("region", { name: "Getting started" }));
    expect(guide.getAllByRole("listitem")).toHaveLength(1);
    expect(guide.getByRole("link", { name: "New product" }).getAttribute("href")).toBe("/products/new");
    expect(screen.queryByText("Your next steps after the first sale")).toBeNull();
    expect(screen.queryByText("Welcome aboard")).toBeNull();
    expect(screen.queryByText("Connect a social account (optional)")).toBeNull();
    // The guide's first step starts a product, so the placeholder stays away.
    expect(screen.queryByRole("link", { name: "Create your first product" })).toBeNull();

    // The same props without the trial keep all three blocks and never the guide.
    cleanup();
    renderDashboard(minor, onboarding, creator);
    expect(screen.getByText("Your next steps after the first sale")).toBeTruthy();
    expect(screen.getByText("Welcome aboard")).toBeTruthy();
    expect(screen.getByText("Connect a social account (optional)")).toBeTruthy();
    expect(screen.queryByRole("region", { name: "Getting started" })).toBeNull();
  });

  it("shows a dormant seller the audience they still have, and hides the card for everyone else", () => {
    const card = {
      audience_count: 1840,
      last_sale_at: "2025-11-02T12:00:00Z",
      composer_path: "/emails/new",
    };

    renderDashboard(minor, { relaunch_card: card }, creator);

    const region = within(screen.getByTestId("relaunch-card"));
    expect(region.getByText(/1,840 people have bought from you or follow you/u)).toBeTruthy();
    expect(region.getByRole("link", { name: "Write your relaunch email" }).getAttribute("href")).toBe("/emails/new");

    cleanup();
    renderDashboard(minor, { relaunch_card: { ...card, audience_count: 1 } }, creator);
    const one = within(screen.getByTestId("relaunch-card"));
    expect(one.getByText(/1 person has bought from you or follows you/u)).toBeTruthy();

    cleanup();
    renderDashboard(minor, { relaunch_card: null }, creator);
    expect(screen.queryByTestId("relaunch-card")).toBeNull();
  });

  it("keeps the first-product placeholder when the trial's guide is dismissed and removes it after creation", () => {
    renderDashboard(minor, { getting_started_stats: { first_product: false } }, { ...creator, dashboardTrial: true });
    expect(screen.getByRole("link", { name: "Create your first product" })).toBeTruthy();
    cleanup();
    renderDashboard(minor, { getting_started_stats: { first_product: true } }, { ...creator, dashboardTrial: true });
    expect(screen.queryByRole("link", { name: "Create your first product" })).toBeNull();
  });
});
