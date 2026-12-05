/*
  We need a dedicated client-side navbar that uses Inertia’s components since they rely on browser-side APIs.
  The existing server-rendered navbar cannot be reused here because doing so would require disabling pre-rendering across the app, which isn’t desirable.

  Since we’re migrating incrementally to Inertia, both navbars will coexist for now - the server-side version for pre-rendered views,
  and the client-side version for Inertia-powered views. Once the migration is complete, the server-side navbar will be phased out.
*/

import {
  ArchiveAlt,
  Bank,
  BarChartBig,
  BookmarkHeart,
  Cart,
  ChevronRight,
  Cog,
  DollarCircle,
  Envelope,
  FileDetail,
  Gift,
  Handshake,
  HomeAlt2,
  MessageBubble,
  Search,
  Store,
  Workflow,
} from "@boxicons/react";
import { type LinkPrefetchOption } from "@inertiajs/core";
import { Link, router } from "@inertiajs/react";
import * as React from "react";

import { settingPaths, settingTitles, type SettingPage } from "$app/parsers/settings";
import { escapeRegExp } from "$app/utils";
import { classNames } from "$app/utils/classNames";
import { currentSubnavItem, isViewOfCurrentPage, type SubnavItem } from "$app/utils/dashboardNav";
import { type OmnibarAgent, type OmnibarShortcut } from "$app/utils/omnibar";
import { initTeamMemberReadOnlyAccess } from "$app/utils/team_member_read_only";

import NavbarFooter from "$app/components/client-components/Nav/footer";
import { CloseOnNavigate } from "$app/components/CloseOnNavigate";
import { CreateMenu, useCreateActions } from "$app/components/CreateMenu";
import { useCurrentSeller } from "$app/components/CurrentSeller";
import { useAppDomain, useDiscoverUrl } from "$app/components/DomainSettings";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { Nav as NavFramework, NavSection } from "$app/components/Nav";
import { OmnibarDialog, OmnibarTrigger, useOmnibar } from "$app/components/Omnibar";
import { usePageSearch } from "$app/components/PageSearch";
import { useRunOnce } from "$app/components/useRunOnce";

export type OmnibarNavigation = {
  settings: SettingPage[];
  // `nav_item` is the key of the sidebar link the destination is listed under.
  destinations: {
    nav_item: string;
    title: string;
    href: string;
    section: string;
    keywords?: string;
    external?: true;
  }[];
};

type Props = {
  searchHost?: HTMLElement | null;
  navigation?: OmnibarNavigation | undefined;
  title: string;
  compact?: boolean;
};

const matchesCurrentPath = ({
  href,
  additionalPatterns = [],
  exactHrefMatch,
}: {
  href: string;
  additionalPatterns?: string[] | undefined;
  exactHrefMatch?: boolean | undefined;
}) => {
  const currentPath = window.location.pathname + window.location.search;

  return [href, ...additionalPatterns].some((pattern) => {
    const patternPath = pattern.includes("://") ? new URL(pattern).pathname + new URL(pattern).search : pattern;
    const escaped = escapeRegExp(patternPath);
    return new RegExp(exactHrefMatch ? `^${escaped}/?$` : escaped, "u").test(currentPath);
  });
};

const currentSubnavRow = (subnav: SubnavItem[] | undefined) =>
  subnav ? currentSubnavItem(subnav, new URL(window.location.href)) : null;

// The seller's subdomain renders this nav too, and Inertia cannot visit the app domain from there.
const isSameOrigin = (href: string) => new URL(href, window.location.href).origin === window.location.origin;

export const ClientNavLink = ({
  text,
  icon,
  badge,
  href,
  exactHrefMatch,
  additionalPatterns = [],
  onClick,
  prefetch = "hover",
  subnav,
}: {
  text: string;
  icon?: React.ReactNode;
  badge?: React.ReactNode;
  href: string;
  exactHrefMatch?: boolean;
  additionalPatterns?: string[];
  onClick?: (event: React.MouseEvent) => void;
  prefetch?: boolean | LinkPrefetchOption | LinkPrefetchOption[];
  // The section's own pages, listed under the link while the seller is in the section.
  subnav?: SubnavItem[] | undefined;
}) => {
  const currentRow = currentSubnavRow(subnav);
  // A row below names the page being viewed, so the link is the current section rather than the page.
  const ariaCurrent = currentRow
    ? "true"
    : matchesCurrentPath({ href, additionalPatterns, exactHrefMatch })
      ? "page"
      : undefined;

  const linkProps = {
    "aria-current": ariaCurrent,
    href,
    title: text,
    ...(onClick && { onClick }),
    className: classNames(
      "dashboard-nav-row flex items-center truncate border-y border-white/50 border-b-transparent px-6 py-4 no-underline last:border-b-white/50 hover:text-accent dark:border-foreground/50 dark:border-b-transparent dark:last:border-b-foreground/50",
      { "text-accent": !!ariaCurrent },
    ),
  } as const;
  const content = (
    <>
      {icon}
      <span className="ml-4">{text}</span>
      {badge ? (
        <>
          <span className="flex-1" />
          {badge}
        </>
      ) : null}
    </>
  );

  return (
    <>
      {isSameOrigin(href) ? (
        <Link {...linkProps} prefetch={prefetch}>
          {content}
        </Link>
      ) : (
        <a {...linkProps}>{content}</a>
      )}
      {subnav?.length && ariaCurrent ? <Subnav label={text} items={subnav} current={currentRow} /> : null}
    </>
  );
};

const Subnav = ({ label, items, current }: { label: string; items: SubnavItem[]; current: SubnavItem | null }) => (
  <ul aria-label={label} className="mb-2 grid list-none gap-px p-0">
    {items.map((item) => {
      const isCurrent = item === current;
      const className = classNames(
        "relative flex min-h-11 items-center rounded py-1.5 pr-3 pl-12 leading-5 no-underline hover:bg-white/15 focus-visible:outline-2 focus-visible:-outline-offset-2 lg:min-h-9",
        // The bar marks the page: the fill alone is too faint against the sidebar to carry the state.
        isCurrent
          ? "bg-white/15 font-medium before:absolute before:start-0 before:h-4 before:w-[3px] before:rounded-full before:bg-accent forced-colors:before:bg-[Highlight]"
          : "text-white/75 hover:text-white dark:text-foreground/75 dark:hover:text-foreground",
      );
      return (
        <li key={item.href}>
          {item.external ? (
            <a href={item.href} target="_blank" rel="noreferrer" className={className}>
              {item.title}
              <span aria-hidden="true">&nbsp;↗</span>
            </a>
          ) : isSameOrigin(item.href) ? (
            <Link
              href={item.href}
              aria-current={isCurrent ? "page" : undefined}
              className={className}
              onClick={(event) => {
                // Another tab of the page being viewed: switch in place, so unsaved edits stay.
                if (!isViewOfCurrentPage(item.href, new URL(window.location.href))) return;
                event.preventDefault();
                router.push({ url: item.href, preserveState: true, preserveScroll: true });
              }}
            >
              {item.title}
            </Link>
          ) : (
            <a href={item.href} className={className}>
              {item.title}
            </a>
          )}
        </li>
      );
    })}
  </ul>
);

// Keys match DashboardNav::CORE_ITEMS / PROMOTABLE_ITEMS — the server records promotions under these
// names, so renaming one here needs the same rename in app/models/dashboard_nav.rb.
const CORE_ITEMS = ["home", "products", "sales", "payouts", "discover"];

type NavItem = {
  key: string;
  // The existing per-row authorization gate, independent of promotion: a row the user may not open
  // does not appear even inside "Everything else".
  visible: boolean;
  href: string;
  exactHrefMatch?: boolean;
  additionalPatterns?: string[];
  text: string;
  // Other words a seller might type for this destination in the search bar.
  keywords: string;
  icon: React.ReactNode;
  // Runs before the visit, whether it starts from the row or from the search bar.
  onClick?: () => void;
  subnav?: SubnavItem[] | undefined;
};

const renderItem = ({ key, visible: _visible, keywords: _keywords, ...link }: NavItem) => (
  <ClientNavLink key={key} {...link} />
);

// Overflow rows must NOT prefetch. Inertia prefetches on hover and a later click adopts that
// in-flight or cached response instead of issuing its own request, so the visit that is supposed to
// earn the row would never reach the server. Once promoted the row moves up here, where hover
// prefetch is free again because promoting an already-recorded item is a no-op.
const renderOverflowItem = ({ key, visible: _visible, keywords: _keywords, ...link }: NavItem) => (
  <ClientNavLink key={key} {...link} prefetch={false} />
);

export const Nav = ({ navigation, searchHost = null, ...props }: Props) => {
  const routeParams = { host: useAppDomain() };
  const dashboardRoot = Routes.root_url(routeParams);
  const loggedInUser = useLoggedInUser();
  const currentSeller = useCurrentSeller();
  const discoverUrl = useDiscoverUrl();
  const teamMemberships = loggedInUser?.teamMemberships;

  React.useEffect(() => {
    const selectedTeamMembership = teamMemberships?.find((teamMembership) => teamMembership.is_selected);
    // Only initialize the code if loggedInUser's team membership role has some read-only access
    // It applies to all roles except Owner and Admin
    if (selectedTeamMembership?.has_some_read_only_access) {
      initTeamMemberReadOnlyAccess();
    }
  }, []);

  // Removes the param set when switching accounts
  useRunOnce(() => {
    const url = new URL(window.location.href);
    const accountSwitched = url.searchParams.get("account_switched");
    if (accountSwitched) {
      url.searchParams.delete("account_switched");
      window.history.replaceState(window.history.state, "", url.toString());
    }
  });

  const navItems: NavItem[] = [
    {
      key: "home",
      keywords: "dashboard overview",
      visible: true,
      text: "Home",
      icon: <HomeAlt2 pack="filled" className="size-5" />,
      href: Routes.dashboard_url(routeParams),
      exactHrefMatch: true,
    },
    {
      key: "profile",
      keywords: "store storefront",
      visible: !!currentSeller,
      text: "Profile",
      icon: <Store pack="filled" className="size-5" />,
      href: Routes.profile_url(routeParams),
      exactHrefMatch: true,
    },
    {
      // Pages sits alongside Profile: Profile jumps straight to the public storefront, while Pages
      // manages the full page tree (with the profile pinned as its home page).
      key: "pages",
      keywords: "landing links",
      visible: !!currentSeller && !!loggedInUser?.policies.page.index,
      text: "Pages",
      icon: <FileDetail pack="filled" className="size-5" />,
      href: Routes.pages_url(routeParams),
      additionalPatterns: ["/pages/"],
    },
    {
      key: "products",
      keywords: "bundles memberships",
      visible: true,
      text: "Products",
      icon: <ArchiveAlt pack="filled" className="size-5" />,
      href: Routes.products_url(routeParams),
      additionalPatterns: ["/bundles/"],
    },
    {
      key: "collaborators",
      keywords: "collabs partners",
      visible: !!loggedInUser?.policies.collaborator.create,
      text: "Collaborators",
      icon: <Handshake pack="filled" className="size-5" />,
      href: Routes.collaborators_url(routeParams),
    },
    {
      key: "checkout",
      keywords: "discounts offer codes upsells form",
      visible: true,
      text: "Checkout",
      icon: <Cart pack="filled" className="size-5" />,
      href: Routes.checkout_discounts_url(routeParams),
      additionalPatterns: [Routes.checkout_form_url(routeParams), Routes.checkout_upsells_url(routeParams)],
    },
    {
      key: "emails",
      keywords: "posts broadcasts newsletter followers subscribers",
      visible: true,
      text: "Emails",
      icon: <Envelope pack="filled" className="size-5" />,
      href: Routes.emails_url(routeParams),
      additionalPatterns: [Routes.followers_url(routeParams)],
    },
    {
      key: "workflows",
      keywords: "automation drip sequence",
      visible: true,
      text: "Workflows",
      icon: <Workflow pack="filled" className="size-5" />,
      href: Routes.workflows_url(routeParams),
    },
    {
      key: "sales",
      keywords: "customers buyers orders refunds",
      visible: true,
      text: "Sales",
      icon: <DollarCircle pack="filled" className="size-5" />,
      href: Routes.customers_url(routeParams),
    },
    {
      key: "analytics",
      keywords: "stats audience utm links churn",
      visible: true,
      text: "Analytics",
      icon: <BarChartBig pack="filled" className="size-5" />,
      href: Routes.sales_dashboard_url(routeParams),
      additionalPatterns: [
        Routes.audience_dashboard_url(routeParams),
        Routes.dashboard_utm_links_url(routeParams),
        Routes.churn_dashboard_url(routeParams),
      ],
    },
    {
      key: "affiliates",
      keywords: "referrals",
      visible: true,
      text: "Affiliates",
      icon: <Gift pack="filled" className="size-5" />,
      href: Routes.affiliates_url(routeParams),
    },
    {
      key: "payouts",
      keywords: "balance bank money payments",
      visible: !!loggedInUser?.policies.balance.index,
      text: "Payouts",
      icon: <Bank pack="filled" className="size-5" />,
      href: Routes.balance_url(routeParams),
    },
    {
      key: "community",
      keywords: "chat",
      visible: !!loggedInUser?.policies.community.index,
      text: "Community",
      icon: <MessageBubble pack="filled" className="size-5" />,
      href: Routes.communities_path(),
      onClick: () => {
        sessionStorage.setItem("communities:referrer", window.location.pathname + window.location.search);
      },
    },
    {
      key: "library",
      keywords: "purchases wishlists reviews",
      visible: currentSeller?.id === loggedInUser?.id,
      text: "Library",
      icon: <BookmarkHeart pack="filled" className="size-5" />,
      href: Routes.library_url(routeParams),
      additionalPatterns: [Routes.wishlists_url(routeParams), Routes.reviews_url(routeParams)],
    },
    {
      key: "discover",
      keywords: "marketplace browse",
      visible: true,
      text: "Discover",
      icon: <Search className="size-5" />,
      href: discoverUrl,
      exactHrefMatch: true,
    },
  ];

  const dashboardOmnibar = !!loggedInUser?.dashboardOmnibar;
  const destinations = dashboardOmnibar ? navigation : undefined;
  const subnavFor = (key: string): SubnavItem[] =>
    (destinations?.destinations ?? [])
      .filter((destination) => destination.nav_item === key)
      .map(({ title, href, external }) => ({
        title,
        href: new URL(href, dashboardRoot).href,
        ...(external && { external }),
      }));
  // A section's own pages count as the section, wherever they live: piracy reports are not under /products.
  const isCurrent = (item: NavItem) => matchesCurrentPath(item) || currentSubnavRow(item.subnav) !== null;

  const promoted = new Set(loggedInUser?.promotedNavItems ?? []);
  // The page being viewed is pinned regardless of its promotion state, which covers the render that
  // races the promotion write and keeps the current row out of the overflow.
  const isPinned = (item: NavItem) => CORE_ITEMS.includes(item.key) || promoted.has(item.key) || isCurrent(item);

  const visibleItems = navItems
    .filter((item) => item.visible)
    .map((item) => ({ ...item, subnav: subnavFor(item.key) }));
  const overflow = visibleItems.filter((item) => !isPinned(item));

  const settingsLinks = (destinations?.settings ?? []).filter((page) => page !== "main");
  const settingsSubnav: SubnavItem[] = [
    ...settingsLinks.map((page) => ({
      title: settingTitles[page],
      href: new URL(settingPaths[page](), dashboardRoot).href,
    })),
    ...subnavFor("settings"),
  ];

  const omnibar = useOmnibar(dashboardOmnibar);
  // Each opens the assistant's own chat with the question typed in; its Gumroad connector does the rest.
  const askQuestion = (question: string) => encodeURIComponent(`In my Gumroad store: ${question}`);
  const agents: OmnibarAgent[] = (loggedInUser?.askAgents ?? []).map((agent) =>
    agent === "claude"
      ? { id: agent, name: "Claude", href: (question) => `https://claude.ai/new?q=${askQuestion(question)}` }
      : { id: agent, name: "ChatGPT", href: (question) => `https://chatgpt.com/?q=${askQuestion(question)}` },
  );
  const pageSearch = usePageSearch();
  // The search bar offers every destination, including the ones still under "Everything else".
  // Shortcuts carry `id`, not `key`: dashboard_nav_spec.rb reads every `key: "…"` line in this
  // file as a nav item the server must know.
  const pages: OmnibarShortcut[] = [
    ...visibleItems.map(({ key, text, href, keywords, onClick }) => ({
      id: key,
      showOnEmpty: !dashboardOmnibar || ["products", "sales", "payouts"].includes(key),
      title: text,
      href,
      keywords,
      onSelect: onClick,
    })),
    {
      id: "settings",
      showOnEmpty: !dashboardOmnibar,
      title: "Settings",
      href: Routes.settings_main_url(routeParams),
      keywords: "account preferences",
    },
    ...(destinations?.settings ?? [])
      .filter((page) => page !== "main")
      .map((page) => ({
        id: `settings-${page}`,
        title: settingTitles[page],
        href: new URL(settingPaths[page](), dashboardRoot).href,
        section: "Settings",
      })),
    ...(destinations?.destinations ?? []).map(({ nav_item: _navItem, ...item }) => ({
      ...item,
      id: item.href,
      href: new URL(item.href, dashboardRoot).href,
    })),
    {
      showOnEmpty: !dashboardOmnibar,
      id: "help",
      title: "Help",
      href: Routes.help_center_root_url(routeParams),
      keywords: "support docs",
    },
  ];
  const actions = useCreateActions();

  const pinned = visibleItems.filter(isPinned);
  const panel = {
    pages,
    actions,
    pageSearch,
    agents,
    onClose: omnibar.hide,
    query: omnibar.query,
    setQuery: omnibar.setQuery,
  };
  return (
    <>
      <NavFramework
        // On desktop the top bar holds help, feedback and the account.
        footer={<NavbarFooter showAccountLinks={!dashboardOmnibar || !searchHost} />}
        dashboardOmnibar={dashboardOmnibar}
        headerAction={
          dashboardOmnibar ? (
            <>
              {/* On a phone the field shows at all times, so search is not behind an icon. */}
              <OmnibarTrigger
                variant="field"
                onOpen={omnibar.show}
                canAsk={agents.length > 0}
                className="flex h-10 min-w-0 flex-1"
              />
              <CreateMenu onDark className="ml-1" />
            </>
          ) : (
            <OmnibarTrigger variant="icon" onOpen={omnibar.show} canAsk={agents.length > 0} />
          )
        }
        search={
          dashboardOmnibar ? null : (
            <OmnibarTrigger variant="field" onOpen={omnibar.show} className="mx-6 mb-6 hidden lg:flex" />
          )
        }
        {...props}
      >
        <CloseOnNavigate />
        <NavSection>
          {pinned.map(renderItem)}
          {overflow.length > 0 ? <EverythingElse>{overflow.map(renderOverflowItem)}</EverythingElse> : null}
        </NavSection>
        {dashboardOmnibar ? (
          <NavSection>
            <ClientNavLink
              text="Settings"
              icon={<Cog pack="filled" className="size-5" />}
              href={Routes.settings_main_url(routeParams)}
              subnav={settingsSubnav}
            />
          </NavSection>
        ) : null}
      </NavFramework>
      <OmnibarDialog
        open={omnibar.open}
        onOpen={omnibar.show}
        inlineHost={dashboardOmnibar ? searchHost : null}
        legacy={!dashboardOmnibar}
        {...panel}
      />
    </>
  );
};

// The escape hatch for destinations a seller has not used yet. Collapsed by default so the sidebar
// stays short, and the open state is per-render only: the list shrinks as rows get promoted out of
// it, so persisting "open" would work against the thing it exists to fix.
const EverythingElse = ({ children }: { children: React.ReactNode }) => {
  const [open, setOpen] = React.useState(false);
  const listId = React.useId();
  const buttonRef = React.useRef<HTMLButtonElement>(null);

  const scrollDisclosureToTop = () => {
    const button = buttonRef.current;
    const scroller = button?.closest(".overflow-y-auto");
    if (!(button instanceof HTMLElement) || !(scroller instanceof HTMLElement)) return;
    const offset = button.getBoundingClientRect().top - scroller.getBoundingClientRect().top;
    scroller.scrollTo({
      top: scroller.scrollTop + offset,
      behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth",
    });
  };

  const toggle = () => {
    const next = !open;
    setOpen(next);
    // The rAF scroll starts while the grid is still at ~0fr, so the scroll target clamps to the
    // pre-expansion height; the transitionend handler below re-issues it once the rows are tall.
    if (next) requestAnimationFrame(scrollDisclosureToTop);
  };

  return (
    <>
      <button
        ref={buttonRef}
        type="button"
        aria-expanded={open}
        aria-controls={listId}
        onClick={toggle}
        className={classNames(
          // Same box as every other nav row: `all-unset` would otherwise drop border-box and the
          // row would overhang the sidebar. Bottom border is transparent so this doesn't paint a
          // double rule against the next row; the last overflow item (or this button, when closed)
          // still needs an explicit bottom edge because the following node is a sibling, not a
          // last-child row.
          "dashboard-nav-row box-border flex w-full cursor-pointer items-center truncate border-y border-white/50 border-b-transparent px-6 py-4 text-left all-unset hover:text-accent dark:border-foreground/50 dark:border-b-transparent",
          !open && "border-b-white/50 dark:border-b-foreground/50",
        )}
      >
        <ChevronRight
          aria-hidden="true"
          className={classNames(
            "size-5 shrink-0 transition-transform duration-200 ease-out motion-reduce:transition-none",
            open && "rotate-90",
          )}
        />
        <span className="ml-4">Everything else</span>
      </button>
      <div
        id={listId}
        onTransitionEnd={(event) => {
          if (open && event.target === event.currentTarget && event.propertyName === "grid-template-rows")
            scrollDisclosureToTop();
        }}
        className={classNames(
          "grid transition-[grid-template-rows] duration-200 ease-out motion-reduce:transition-none",
          open ? "grid-rows-[1fr]" : "grid-rows-[0fr]",
        )}
      >
        <div className="min-h-0 overflow-hidden" inert={!open || undefined} aria-hidden={!open}>
          {children}
        </div>
      </div>
    </>
  );
};
