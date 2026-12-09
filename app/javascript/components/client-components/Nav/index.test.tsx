// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { Nav, type OmnibarNavigation } from "$app/components/client-components/Nav";
import { CurrentSellerProvider, type CurrentSeller } from "$app/components/CurrentSeller";
import { DomainSettingsProvider } from "$app/components/DomainSettings";
import { LoggedInUserProvider, type LoggedInUser } from "$app/components/LoggedInUser";

// `prefetch` is a behavior of Inertia's Link, not a DOM attribute, so the only way to assert on it
// is to capture the props each row is rendered with.
const linkPropsByText = new Map<string, { prefetch?: unknown }>();
const routerPush = vi.hoisted(() => vi.fn());

vi.mock("@inertiajs/react", () => ({
  Link: ({
    children,
    prefetch,
    title,
    href,
    className,
    onClick,
    role,
    "aria-current": ariaCurrent,
    "data-key": dataKey,
  }: {
    children?: React.ReactNode;
    prefetch?: unknown;
    title?: string;
    href?: string;
    className?: string;
    onClick?: (event: React.MouseEvent) => void;
    role?: string;
    "aria-current"?: "page" | "true" | undefined;
    "data-key"?: string;
  }) => {
    if (title !== undefined) linkPropsByText.set(title, { prefetch });
    return (
      <a
        href={href}
        title={title}
        className={className}
        onClick={onClick}
        role={role}
        aria-current={ariaCurrent}
        data-key={dataKey}
      >
        {children}
      </a>
    );
  },
  router: { on: () => () => undefined, visit: () => undefined, push: routerPush },
}));

beforeEach(() => {
  linkPropsByText.clear();
  routerPush.mockClear();
});

// The nav builds every href through js-routes, which the app injects as a global.
beforeAll(() => {
  const url = (path: string) => () => path;
  Object.assign(globalThis, {
    Routes: {
      // Absolute, as js-routes builds it: the nav resolves the server's paths against it.
      root_url: () => `${window.location.origin}/`,
      dashboard_url: url("/dashboard"),
      discover_url: url("/discover"),
      profile_url: url("/profile"),
      pages_url: url("/pages"),
      products_url: url("/products"),
      collaborators_url: url("/collaborators"),
      checkout_discounts_url: url("/checkout/discounts"),
      checkout_form_url: url("/checkout/form"),
      checkout_upsells_url: url("/checkout/upsells"),
      emails_url: url("/emails"),
      followers_url: url("/followers"),
      workflows_url: url("/workflows"),
      customers_url: url("/customers"),
      sales_dashboard_url: url("/dashboard/sales"),
      audience_dashboard_url: url("/dashboard/audience"),
      dashboard_utm_links_url: url("/dashboard/utm_links"),
      churn_dashboard_url: url("/dashboard/churn"),
      affiliates_url: url("/affiliates"),
      balance_url: url("/payouts"),
      communities_path: url("/communities"),
      library_url: url("/library"),
      wishlists_url: url("/wishlists"),
      reviews_url: url("/reviews"),
      settings_main_url: url("/settings/main"),
      new_product_url: url("/products/new"),
      new_email_url: url("/emails/new"),
      new_workflow_url: url("/workflows/new"),
      settings_team_url: url("/settings/team"),
      settings_payments_path: url("/settings/payments"),
      settings_billing_path: url("/settings/billing"),
      help_center_root_url: url("/help"),
      logout_url: url("/logout"),
    },
  });
});

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

const seller: CurrentSeller = {
  id: "1",
  email: "seller@example.com",
  name: "Gum",
  subdomain: "gum",
  avatarUrl: "/avatar.png",
  isBuyer: false,
  timeZone: { name: "UTC", offset: 0 },
  has_published_products: true,
  can_publish_products: true,
  publishBlockedReason: null,
  noPayoutRailInComplianceCountry: false,
  legalGuardianRequirementMet: true,
  legalGuardianUnsupported: false,
  isNameInvalidForEmailDelivery: false,
  profileBackgroundColor: "#ffffff",
  profileHighlightColor: "#000000",
  profileFont: "ABC Favorit",
};

// Every policy is granted so the tests isolate promotion from authorization; the one test that
// cares about a denied row turns its policy off explicitly.
const buildUser = (promotedNavItems: string[]): LoggedInUser => ({
  id: "1",
  email: "seller@example.com",
  name: "Gum",
  avatarUrl: "/avatar.png",
  confirmed: true,
  teamMemberships: [],
  canCreateBrandAccount: false,
  hasPayoutSetupToPort: false,
  canPortBankPayoutSetup: true,
  willCopyBankPayout: false,
  promotedNavItems,
  lazyLoadOffscreenDiscoverImages: false,
  dashboardOmnibar: false,
  policies: {
    affiliate_requests_onboarding_form: { update: true },
    direct_affiliate: { create: true, update: true },
    collaborator: { create: true, update: true },
    product: { create: true },
    product_review_response: { update: true },
    balance: { index: true, export: true },
    checkout_offer_code: { create: true },
    checkout_form: { update: true },
    upsell: { create: true },
    settings_payments_user: { show: true },
    settings_main_user: { update_username: true },
    settings_profile: { manage_social_connections: true, update: true },
    settings_third_party_analytics_user: { update: true },
    installment: { create: true },
    workflow: { create: true },
    utm_link: { index: true },
    community: { index: true },
    churn: { show: true },
    page: { index: true, create: true },
  },
});

// Mirrors DashboardNav::PROMOTABLE_ITEMS.
const ALL_PROMOTABLE = [
  "profile",
  "pages",
  "collaborators",
  "checkout",
  "emails",
  "workflows",
  "analytics",
  "affiliates",
  "community",
  "library",
];

const renderNav = ({
  promoted = [],
  path = "/dashboard",
  withUser,
  navigation,
}: {
  promoted?: string[];
  path?: string;
  withUser?: (user: LoggedInUser) => void;
  navigation?: OmnibarNavigation;
} = {}) => {
  window.history.replaceState({}, "", path);
  const user = buildUser(promoted);
  withUser?.(user);
  return render(
    <DomainSettingsProvider
      value={{
        scheme: "https",
        appDomain: "gumroad.com",
        rootDomain: "gumroad.com",
        shortDomain: "gum.co",
        discoverDomain: "discover.gumroad.com",
        thirdPartyAnalyticsDomain: "analytics.gumroad.com",
        apiDomain: "api.gumroad.com",
      }}
    >
      <LoggedInUserProvider value={user}>
        <CurrentSellerProvider value={seller}>
          <Nav title="Dashboard" navigation={navigation} />
        </CurrentSellerProvider>
      </LoggedInUserProvider>
    </DomainSettingsProvider>,
  );
};

// Scoped to the scroll region so the header logo and the pinned footer (Help, account popover)
// don't show up as nav rows.
const navScrollRegion = () => {
  const region = screen.getByRole("navigation", { name: "Main" }).querySelector(".overflow-y-auto");
  if (!(region instanceof HTMLElement)) throw new Error("Expected the nav links to have a scroll region");
  return region;
};

const clientRectAt = (top: number) => new DOMRect(0, top, 0, 0);

const navLinkNames = () =>
  [...navScrollRegion().querySelectorAll("a")]
    .filter((link) => !link.closest("[inert], [hidden], [aria-hidden='true']"))
    .map((link) => link.textContent.trim())
    .filter(Boolean);

describe("dashboard nav progressive disclosure", () => {
  it("shows only the core rows to a seller who has used nothing", () => {
    renderNav();

    expect(navLinkNames()).toEqual(["Home", "Products", "Sales", "Payouts", "Discover"]);
    expect(screen.getByRole("button", { name: "Everything else" })).toBeTruthy();
  });

  it("keeps every other destination reachable under Everything else", () => {
    renderNav();

    expect(screen.queryByRole("link", { name: "Workflows" })).toBeNull();

    fireEvent.click(screen.getByRole("button", { name: "Everything else" }));

    for (const name of ["Profile", "Pages", "Collaborators", "Checkout", "Emails", "Workflows", "Analytics"]) {
      expect(screen.getByRole("link", { name })).toBeTruthy();
    }
  });

  it("renders a promoted destination as a top-level row", () => {
    renderNav({ promoted: ["workflows", "analytics"] });

    expect(navLinkNames()).toEqual(["Home", "Products", "Workflows", "Sales", "Analytics", "Payouts", "Discover"]);
  });

  it("renders a promoted Library above Discover, inside the same section as every other row", () => {
    renderNav({ promoted: ["library"] });

    const names = navLinkNames();
    expect(names.indexOf("Library")).toBeLessThan(names.indexOf("Discover"));
    // Same <section> as the core rows — Library and Discover are not split off behind a gap.
    const section = (name: string) => within(navScrollRegion()).getByRole("link", { name }).closest("section");
    expect(section("Library")).toBe(section("Home"));
    expect(section("Discover")).toBe(section("Home"));
    expect(within(navScrollRegion()).getByRole("button", { name: "Everything else" }).closest("section")).toBe(
      section("Home"),
    );
  });

  it("keeps the page being viewed out of the overflow even before its promotion is recorded", () => {
    // The promotion write happens on the same request that renders this page, so without this the
    // seller would watch the row they just opened sit inside "Everything else".
    renderNav({ path: "/workflows" });

    expect(screen.getByRole("link", { name: "Workflows" })).toBeTruthy();
  });

  it("keeps the disclosure control inside the sidebar box, like every other row", () => {
    // `all-unset` clears box-sizing, so a `w-full` + `px-6` control renders 48px wider than the
    // 208px sidebar and the overhang is only hidden by the nav's overflow clip.
    renderNav();

    const control = screen.getByRole("button", { name: "Everything else" });
    expect(control.className).toContain("box-border");
  });

  it("turns a chevron when Everything else opens, instead of a static ellipsis", () => {
    renderNav();

    const control = screen.getByRole("button", { name: "Everything else" });
    const chevron = control.querySelector("svg");
    expect(chevron).not.toBeNull();
    expect(chevron?.classList.contains("rotate-90")).toBe(false);
    expect(chevron?.classList.contains("transition-transform")).toBe(true);

    fireEvent.click(control);

    expect(control.getAttribute("aria-expanded")).toBe("true");
    expect(control.querySelector("svg")?.classList.contains("rotate-90")).toBe(true);
  });

  it("slides the extra rows open instead of snapping them in", () => {
    renderNav();

    const control = screen.getByRole("button", { name: "Everything else" });
    const panel = document.getElementById(control.getAttribute("aria-controls") ?? "");
    expect(panel?.className).toContain("grid-rows-[0fr]");
    expect(panel?.className).toContain("transition-[grid-template-rows]");

    fireEvent.click(control);

    expect(panel?.className).toContain("grid-rows-[1fr]");
  });

  it("scrolls the disclosure to the top of the nav so the new rows are on screen", () => {
    vi.stubGlobal("requestAnimationFrame", (cb: FrameRequestCallback) => {
      cb(0);
      return 0;
    });
    renderNav();

    const region = navScrollRegion();
    const scrollTo = vi.fn();
    region.scrollTo = scrollTo;
    Object.defineProperty(region, "scrollTop", { configurable: true, value: 40, writable: true });
    vi.spyOn(region, "getBoundingClientRect").mockReturnValue(clientRectAt(80));
    const control = screen.getByRole("button", { name: "Everything else" });
    vi.spyOn(control, "getBoundingClientRect").mockReturnValue(clientRectAt(320));

    fireEvent.click(control);

    expect(scrollTo).toHaveBeenCalledWith({ top: 280, behavior: "smooth" });

    // The rAF scroll runs while the grid is still ~0fr and clamps, so the same scroll must be
    // re-issued once the grid-template-rows transition has given the rows their height.
    const panel = document.getElementById(control.getAttribute("aria-controls") ?? "");
    if (!panel) throw new Error("Expected the disclosure panel to exist");
    // happy-dom's TransitionEvent constructor drops propertyName, so define it on a plain Event.
    const transitionEnd = new Event("transitionend", { bubbles: true });
    Object.defineProperty(transitionEnd, "propertyName", { value: "grid-template-rows" });
    fireEvent(panel, transitionEnd);

    expect(scrollTo).toHaveBeenCalledTimes(2);
    expect(scrollTo).toHaveBeenLastCalledWith({ top: 280, behavior: "smooth" });
  });

  it("scrolls without animation when the user prefers reduced motion", () => {
    vi.stubGlobal("requestAnimationFrame", (cb: FrameRequestCallback) => {
      cb(0);
      return 0;
    });
    vi.stubGlobal("matchMedia", vi.fn().mockReturnValue({ matches: true }));
    renderNav();

    const region = navScrollRegion();
    const scrollTo = vi.fn();
    region.scrollTo = scrollTo;
    Object.defineProperty(region, "scrollTop", { configurable: true, value: 40, writable: true });
    vi.spyOn(region, "getBoundingClientRect").mockReturnValue(clientRectAt(80));
    const control = screen.getByRole("button", { name: "Everything else" });
    vi.spyOn(control, "getBoundingClientRect").mockReturnValue(clientRectAt(320));

    fireEvent.click(control);

    expect(scrollTo).toHaveBeenCalledWith({ top: 280, behavior: "auto" });
  });

  it("keeps the collapsed overflow inert so its rows are unreachable until it opens", () => {
    renderNav();

    const control = screen.getByRole("button", { name: "Everything else" });
    const panel = document.getElementById(control.getAttribute("aria-controls") ?? "");
    const wrapper = panel?.querySelector(".overflow-hidden");
    if (!(wrapper instanceof HTMLElement)) throw new Error("Expected the overflow wrapper to exist");
    expect(wrapper.hasAttribute("inert")).toBe(true);

    fireEvent.click(control);

    expect(wrapper.hasAttribute("inert")).toBe(false);
  });

  it("drops Everything else once nothing is left in it", () => {
    renderNav({ promoted: ALL_PROMOTABLE });

    expect(screen.queryByRole("button", { name: "Everything else" })).toBeNull();
    expect(screen.getByRole("link", { name: "Analytics" })).toBeTruthy();
  });

  it("does not render a row the user's policies forbid, even inside the overflow", () => {
    renderNav({
      promoted: ["community"],
      withUser: (user) => {
        user.policies.community.index = false;
      },
    });

    // Promotion records that the user opened a destination; it never grants access to one.
    fireEvent.click(screen.getByRole("button", { name: "Everything else" }));
    expect(screen.queryByRole("link", { name: "Community" })).toBeNull();
  });

  it("does not prefetch overflow rows, so the click that earns a row reaches the server", () => {
    renderNav();

    fireEvent.click(screen.getByRole("button", { name: "Everything else" }));

    // Inertia prefetches on hover and a later click ADOPTS that response instead of issuing its own
    // request — so a prefetching overflow row could be clicked without the server ever seeing the
    // visit that is supposed to promote it.
    expect(linkPropsByText.get("Workflows")?.prefetch).toBe(false);
    // A promoted row sits at the top level, where prefetching costs nothing: promoting an
    // already-recorded destination is a no-op.
    expect(linkPropsByText.get("Products")?.prefetch).not.toBe(false);
  });
});

describe("dashboard sidebar", () => {
  it.each([false, true])("uses one sidebar with the omnibar enabled (%s)", (enabled) => {
    renderNav({
      withUser: (user) => {
        user.dashboardOmnibar = enabled;
      },
    });
    const nav = screen.getByRole("navigation", { name: "Main" });
    expect(within(nav).getByRole("button", { name: "Everything else" })).toBeTruthy();
    expect(within(nav).getByRole("button", { name: "Toggle navigation" })).toBeTruthy();
  });

  it("opens one dialog from the shortcut", () => {
    renderNav({
      withUser: (user) => {
        user.dashboardOmnibar = true;
      },
    });
    fireEvent.keyDown(document, { key: "k", ctrlKey: true });
    const field = screen.getByRole("combobox");
    expect(screen.getByRole("dialog").contains(field)).toBe(true);
    expect(screen.getAllByRole("listbox")).toHaveLength(1);
  });

  it("puts the wordmark first in the phone bar, then search, create and the drawer", () => {
    renderNav({
      withUser: (user) => {
        user.dashboardOmnibar = true;
      },
    });
    const home = screen.getByRole("link", { name: "Gumroad home" });
    const bar = home.parentElement;
    if (!bar) throw new Error("Expected the phone navigation bar");

    expect(home.textContent).toBe("Gumroad");
    expect(home.querySelector("img")).toBeNull();
    expect(
      within(bar)
        .getAllByRole("button")
        .map((button) => button.getAttribute("aria-label")),
    ).toEqual(["Search", "Create", "Toggle navigation"]);
    // Search is a button like its neighbours, not a field that takes the bar's width.
    expect(within(bar).getByRole("button", { name: "Search" }).textContent).toBe("");
  });

  it("opens the phone search dialog on the tap", () => {
    renderNav({
      withUser: (user) => {
        user.dashboardOmnibar = true;
      },
    });
    const bar = screen.getByRole("link", { name: "Gumroad home" }).parentElement;
    if (!bar) throw new Error("Expected the phone navigation bar");

    fireEvent.click(within(bar).getByRole("button", { name: "Search" }));

    expect(within(screen.getByRole("dialog", { name: "Search" })).getByRole("combobox")).toBeTruthy();
  });
});

describe("dashboard sidebar sub-navigation", () => {
  const navigation: OmnibarNavigation = {
    settings: ["main", "payments", "billing"],
    destinations: [
      { nav_item: "products", section: "Products", title: "All products", href: "/products" },
      { nav_item: "products", section: "Products", title: "Affiliated", href: "/products/affiliated" },
      { nav_item: "products", section: "Products", title: "Piracy reports", href: "/dashboard/piracy_reports" },
      { nav_item: "emails", section: "Emails", title: "Published", href: "/emails/published" },
      { nav_item: "profile", section: "Profile", title: "About", href: "/profile?tab=about" },
      { nav_item: "profile", section: "Profile", title: "Design", href: "/profile?tab=design" },
      { nav_item: "settings", section: "Settings", title: "AI connectors", href: "/mcp", external: true },
    ],
  };
  const renderTrial = (path: string, promoted = ALL_PROMOTABLE) =>
    renderNav({
      path,
      promoted,
      navigation,
      withUser: (user) => {
        user.dashboardOmnibar = true;
      },
    });
  const rowsUnder = (section: string) =>
    within(screen.getByRole("list", { name: section }))
      .getAllByRole("link")
      .map((link) => link.textContent);
  const current = (name: string) => within(navScrollRegion()).getByRole("link", { name }).getAttribute("aria-current");

  it("lists a section's pages under its link only while the seller is in the section", () => {
    renderTrial("/products/affiliated");
    expect(rowsUnder("Products")).toEqual(["All products", "Affiliated", "Piracy reports"]);
    expect(screen.queryByRole("list", { name: "Emails" })).toBeNull();
  });

  it("marks the row as the page and the link above it as the section", () => {
    renderTrial("/products/affiliated");
    expect(current("Affiliated")).toBe("page");
    expect(current("All products")).toBeNull();
    expect(current("Products")).toBe("true");
  });

  it("keeps the link as the page where no row names it", () => {
    renderTrial("/products/abc/edit");
    expect(current("Products")).toBe("page");
    expect(within(screen.getByRole("list", { name: "Products" })).queryByRole("link", { current: "page" })).toBeNull();
  });

  // Piracy reports is a Products tab at a path the Products link does not match.
  it("opens and pins a section for one of its pages at a path of its own", () => {
    renderTrial("/dashboard/piracy_reports", []);
    expect(current("Products")).toBe("true");
    expect(current("Piracy reports")).toBe("page");
  });

  it("pins an unpromoted section while one of its pages is being viewed", () => {
    renderTrial("/emails/published", []);
    expect(navLinkNames()).toContain("Emails");
    expect(current("Published")).toBe("page");
  });

  it("lists the settings pages under Settings and opens the connector page in a new tab", () => {
    renderTrial("/settings/billing");
    expect(rowsUnder("Settings")).toEqual(["Payments", "Billing", "AI connectors\u00a0↗"]);
    expect(current("Billing")).toBe("page");
    expect(current("Settings")).toBe("true");
    expect(
      within(navScrollRegion())
        .getByRole("link", { name: /AI connectors/u })
        .getAttribute("target"),
    ).toBe("_blank");
  });

  it("switches between tabs of the page being viewed in place, so unsaved edits stay", () => {
    renderTrial("/profile");
    expect(current("About")).toBe("page");

    fireEvent.click(within(navScrollRegion()).getByRole("link", { name: "Design" }));

    expect(routerPush).toHaveBeenCalledWith({
      url: `${window.location.origin}/profile?tab=design`,
      preserveState: true,
      preserveScroll: true,
    });
  });

  it("leaves another page's rows to an ordinary visit", () => {
    renderTrial("/products");
    fireEvent.click(within(navScrollRegion()).getByRole("link", { name: "Affiliated" }));
    expect(routerPush).not.toHaveBeenCalled();
  });

  it("is not part of the sidebar outside the trial", () => {
    renderNav({ path: "/products/affiliated", promoted: ALL_PROMOTABLE, navigation });
    expect(screen.queryByRole("list", { name: "Products" })).toBeNull();
    expect(within(navScrollRegion()).queryByRole("link", { name: "Settings" })).toBeNull();
    expect(current("Products")).toBe("page");
  });
});

describe("dashboard create menu", () => {
  const createItems = () =>
    within(screen.getByRole("menu", { name: "Create" }))
      .getAllByRole("menuitem")
      .map((item) => [item.textContent, item.getAttribute("href")]);

  it("offers what the user may create from the phone bar", () => {
    renderNav({
      withUser: (user) => {
        user.dashboardOmnibar = true;
        user.policies.workflow.create = false;
      },
    });

    fireEvent.click(screen.getByRole("button", { name: "Create" }));

    expect(createItems()).toEqual([
      ["New product", "/products/new"],
      ["New email", "/emails/new"],
    ]);
  });

  it("is left out for a user who may create nothing", () => {
    renderNav({
      withUser: (user) => {
        user.dashboardOmnibar = true;
        user.policies.product.create = false;
        user.policies.installment.create = false;
        user.policies.workflow.create = false;
      },
    });
    expect(screen.queryByRole("button", { name: "Create" })).toBeNull();
  });

  it("is not part of the sidebar outside the trial", () => {
    renderNav();
    expect(screen.queryByRole("button", { name: "Create" })).toBeNull();
  });
});

describe("dashboard phone menu footer", () => {
  const footerControls = () => {
    const footer = screen.getByRole("navigation", { name: "Main" }).querySelector("footer");
    if (!footer) throw new Error("Expected the nav to have a footer");
    return [...footer.querySelectorAll("a, button")].map((control) => control.textContent.trim());
  };

  it("holds what the top bar holds on a wide screen", () => {
    renderNav({
      withUser: (user) => {
        user.dashboardOmnibar = true;
      },
    });
    expect(footerControls()).toEqual(["Help", "Notifications", "Feedback", "Gum"]);
  });

  it("keeps to help and the account outside the trial", () => {
    renderNav();
    expect(footerControls()).toEqual(["Help", "Gum"]);
  });
});

describe("dashboard nav search", () => {
  // The phone bar's search button renders here; the desktop field needs a host from the layout.
  const openSearch = () => {
    const [trigger] = screen.getAllByRole("button", { name: "Search" });
    if (!trigger) throw new Error("Expected a search trigger in the nav");
    fireEvent.click(trigger);
  };
  const optionNames = () => screen.queryAllByRole("option").map((option) => option.textContent);

  it("offers every destination, including the ones still under Everything else", () => {
    renderNav();
    expect(screen.queryByRole("link", { name: "Workflows" })).toBeNull();

    openSearch();

    expect(optionNames()).toEqual(
      expect.arrayContaining(["New product", "Products", "Payouts", "Workflows", "Settings", "Help"]),
    );
    for (const name of ["Home", "Workflows", "Settings", "Help"]) {
      fireEvent.change(screen.getByRole("combobox"), { target: { value: name } });
      expect(optionNames()).toContain(name);
    }
  });

  it("offers the create actions the user's policies allow", () => {
    renderNav({
      withUser: (user) => {
        user.policies.installment.create = false;
        user.policies.workflow.create = false;
      },
    });

    openSearch();

    expect(optionNames()).toContain("New product");
    expect(optionNames()).not.toContain("New email");
    expect(optionNames()).not.toContain("New workflow");
  });

  it("does not offer a destination the user's policies forbid", () => {
    renderNav({
      withUser: (user) => {
        user.policies.community.index = false;
      },
    });

    openSearch();

    fireEvent.change(screen.getByRole("combobox"), { target: { value: "community" } });
    expect(optionNames()).not.toContain("Community");
  });

  // Community's "Go back" returns to the page stored here, whichever way the seller got there.
  it("remembers where Community was opened from, as the nav row does", () => {
    sessionStorage.removeItem("communities:referrer");
    renderNav({ path: "/customers?query=ada" });

    openSearch();
    fireEvent.change(screen.getByRole("combobox"), { target: { value: "community" } });
    fireEvent.click(screen.getByRole("option", { name: "Community" }));

    expect(sessionStorage.getItem("communities:referrer")).toBe("/customers?query=ada");
  });

  it.each([true, false])("limits the microphone change to the omnibar trial (%s)", (trial) => {
    Reflect.set(window, "webkitSpeechRecognition", vi.fn());
    try {
      renderNav({
        withUser: (user) => {
          user.dashboardOmnibar = trial;
        },
      });
      openSearch();
      expect(screen.getByRole("combobox")).toBeTruthy();
      expect(!!screen.queryByRole("button", { name: "Dictate" })).toBe(!trial);
      fireEvent.keyDown(document, { key: "k", ctrlKey: true });
      expect(!!screen.queryByRole("dialog")).toBe(!trial);
    } finally {
      Reflect.deleteProperty(window, "webkitSpeechRecognition");
    }
  });
});
