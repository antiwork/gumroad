import { HelpCircle } from "@boxicons/react";
import { Link, usePage } from "@inertiajs/react";
import React from "react";

import MetaTags, { type MetaTag } from "$app/layouts/components/MetaTags";
import { classNames } from "$app/utils/classNames";

import { Nav, type OmnibarNavigation } from "$app/components/client-components/Nav";
import { AccountPopover } from "$app/components/client-components/Nav/footer";
import { CreateMenu } from "$app/components/CreateMenu";
import { CurrentSellerProvider, parseCurrentSeller } from "$app/components/CurrentSeller";
import { useAppDomain } from "$app/components/DomainSettings";
import { FeedbackButton } from "$app/components/FeedbackButton";
import { type LoggedInUser, LoggedInUserProvider, parseLoggedInUser } from "$app/components/LoggedInUser";
import { NotificationsPopover } from "$app/components/NotificationsPopover";
import { PageSearchProvider } from "$app/components/PageSearch";
import Alert, { type AlertPayload } from "$app/components/server-components/Alert";
import { useFlashMessage } from "$app/components/useFlashMessage";

type PageProps = {
  omnibar_navigation?: OmnibarNavigation;
  _inertia_meta?: MetaTag[];
  flash?: AlertPayload | null;
  logged_in_user: LoggedInUser | null;
  current_seller: {
    id: number;
    email: string;
    name: string;
    avatar_url: string;
    has_published_products: boolean;
    can_publish_products: boolean;
    publish_blocked_reason: "no_payout_method" | "payout_setup_rejected" | null;
    no_payout_rail_in_compliance_country: boolean;
    legal_guardian_requirement_met: boolean;
    legal_guardian_unsupported: boolean;
    subdomain: string;
    is_buyer: boolean;
    time_zone: {
      name: string;
      offset: number;
    };
  };
  is_mobile_app_web_view?: boolean;
};

export default function Layout({ children }: { children: React.ReactNode }) {
  const { component, props } = usePage<PageProps>();
  const { flash, logged_in_user, current_seller, is_mobile_app_web_view, omnibar_navigation } = props;
  useFlashMessage(flash);
  const loggedInUser = parseLoggedInUser(logged_in_user);
  const isProductEditor = component === "Products/Edit";
  const enhanced = !!loggedInUser?.dashboardOmnibar && !is_mobile_app_web_view;
  const [barSearchHost, setBarSearchHost] = React.useState<HTMLDivElement | null>(null);
  const [isDesktop, setIsDesktop] = React.useState(() => desktopQuery()?.matches ?? false);
  React.useLayoutEffect(() => {
    const desktop = desktopQuery();
    if (!desktop) return;
    const sync = () => setIsDesktop(desktop.matches);
    sync();
    desktop.addEventListener("change", sync);
    return () => desktop.removeEventListener("change", sync);
  }, []);
  const searchHost = enhanced && isDesktop ? barSearchHost : null;

  return (
    <LoggedInUserProvider value={loggedInUser}>
      <CurrentSellerProvider value={parseCurrentSeller(current_seller)}>
        <MetaTags />
        <Alert
          initial={null}
          defaultPosition={isProductEditor ? "bottom" : "top"}
          // Leave the editor's fixed Edit/Preview switch reachable.
          className={isProductEditor ? "max-lg:[--toast-bottom:5rem]" : undefined}
        />
        <PageSearchProvider enabled={enhanced}>
          <div
            id="inertia-shell"
            data-dashboard-omnibar={enhanced || undefined}
            className="flex h-dvh flex-col lg:flex-row"
          >
            {logged_in_user && !is_mobile_app_web_view ? (
              <Nav title="Dashboard" navigation={omnibar_navigation} searchHost={searchHost} />
            ) : null}
            {enhanced ? (
              // One surface beside the sidebar: the bar stays put and the page scrolls under it.
              <div className="flex min-h-0 min-w-0 flex-1 flex-col bg-background">
                <AppBar searchRef={setBarSearchHost} />
                <main
                  scroll-region=""
                  className="flex min-w-0 flex-1 flex-col overflow-y-auto [contain:paint] [scrollbar-gutter:stable]"
                >
                  {children}
                </main>
              </div>
            ) : (
              <main scroll-region="" className="flex min-w-0 flex-1 flex-col overflow-y-auto [contain:paint]">
                {children}
              </main>
            )}
          </div>
        </PageSearchProvider>
      </CurrentSellerProvider>
    </LoggedInUserProvider>
  );
}

// Matches the `lg` breakpoint, where the app bar shows.
const desktopQuery = () => (typeof window.matchMedia === "function" ? window.matchMedia("(min-width: 64rem)") : null);

const barControl =
  "text-foreground/75 no-underline hover:bg-active-bg hover:text-foreground focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-current";

// Search takes the width the controls leave, so the field and its results have room for long names.
const AppBar = ({ searchRef }: { searchRef: React.RefCallback<HTMLDivElement> }) => {
  const helpHref = Routes.help_center_root_url({ host: useAppDomain() });
  // Saved renders this layout on the seller's subdomain, where Inertia cannot visit the app domain.
  const HelpLink = new URL(helpHref, window.location.href).origin === window.location.origin ? Link : "a";
  return (
    // Above the page, so the search results and the menus open over it.
    <header className="relative z-20 hidden h-16 shrink-0 items-center gap-1 border-b border-foreground/25 px-8 lg:flex">
      <div ref={searchRef} role="search" className="mr-3 flex h-10 min-w-0 flex-1" />
      <CreateMenu />
      <FeedbackButton
        className={classNames("ml-2 flex h-10 cursor-pointer items-center rounded px-3 all-unset", barControl)}
      />
      <NotificationsPopover />
      <HelpLink
        href={helpHref}
        aria-label="Help"
        title="Help"
        className={classNames("grid size-10 shrink-0 place-items-center rounded", barControl)}
      >
        <HelpCircle className="size-5" aria-hidden />
      </HelpLink>
      <AccountPopover inBar />
    </header>
  );
};

export function PublicLayout({ children }: { children: React.ReactNode }) {
  const { flash } = usePage<PageProps>().props;

  useFlashMessage(flash);

  return (
    <div>
      <MetaTags />
      <Alert initial={null} />
      {children}
    </div>
  );
}

export function LoggedInUserLayout({ children }: { children: React.ReactNode }) {
  const { flash, logged_in_user, current_seller } = usePage<PageProps>().props;

  useFlashMessage(flash);

  return (
    <LoggedInUserProvider value={parseLoggedInUser(logged_in_user)}>
      <CurrentSellerProvider value={parseCurrentSeller(current_seller)}>
        <MetaTags />
        <Alert initial={null} />
        {/* Product and profile pages lazy-load parts that have nothing to show in their place (rich
            text sections, the seller's section editor). The page stays blank until they arrive, so
            nothing renders half-built and then shifts. */}
        <React.Suspense fallback={null}>{children}</React.Suspense>
      </CurrentSellerProvider>
    </LoggedInUserProvider>
  );
}

export function StandaloneLayout({ children }: { children: React.ReactNode }) {
  const { flash, logged_in_user, current_seller } = usePage<PageProps>().props;

  useFlashMessage(flash);

  return (
    <LoggedInUserProvider value={parseLoggedInUser(logged_in_user)}>
      <CurrentSellerProvider value={parseCurrentSeller(current_seller)}>
        <MetaTags />
        <Alert initial={null} />
        <div className="flex min-h-screen flex-col lg:flex-row">
          <main className="flex flex-1 flex-col">{children}</main>
        </div>
      </CurrentSellerProvider>
    </LoggedInUserProvider>
  );
}
