import { Book, Cog } from "@boxicons/react";
import { Link, usePage } from "@inertiajs/react";
import React from "react";

import MetaTags, { type MetaTag } from "$app/layouts/components/MetaTags";

import { Nav, type OmnibarNavigation } from "$app/components/client-components/Nav";
import { CurrentSellerProvider, parseCurrentSeller } from "$app/components/CurrentSeller";
import { useAppDomain } from "$app/components/DomainSettings";
import { type LoggedInUser, LoggedInUserProvider, parseLoggedInUser } from "$app/components/LoggedInUser";
import { PageSearchProvider } from "$app/components/PageSearch";
import Alert, { type AlertPayload } from "$app/components/server-components/Alert";
import { useFlashMessage } from "$app/components/useFlashMessage";
import { WithTooltip } from "$app/components/WithTooltip";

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
  const { flash, logged_in_user, current_seller, is_mobile_app_web_view, omnibar_navigation } =
    usePage<PageProps>().props;
  useFlashMessage(flash);
  const loggedInUser = parseLoggedInUser(logged_in_user);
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
        <Alert initial={null} />
        <PageSearchProvider enabled={enhanced}>
          <div
            id="inertia-shell"
            data-dashboard-omnibar={enhanced || undefined}
            className="flex h-dvh flex-col lg:flex-row"
          >
            {logged_in_user && !is_mobile_app_web_view ? (
              <Nav title="Dashboard" navigation={omnibar_navigation} searchHost={searchHost} />
            ) : null}
            <main
              scroll-region=""
              className="flex min-w-0 flex-1 flex-col overflow-y-auto [contain:paint] dashboard-omnibar:[scrollbar-gutter:stable]"
            >
              {enhanced ? <AppBar searchRef={setBarSearchHost} /> : null}
              {children}
            </main>
          </div>
        </PageSearchProvider>
      </CurrentSellerProvider>
    </LoggedInUserProvider>
  );
}

// Matches the `lg` breakpoint, where the app bar shows.
const desktopQuery = () => (typeof window.matchMedia === "function" ? window.matchMedia("(min-width: 64rem)") : null);

// Search has one fixed slot here, so it stays in place when the page title or actions change.
const AppBar = ({ searchRef }: { searchRef: React.RefCallback<HTMLDivElement> }) => {
  const routeParams = { host: useAppDomain() };
  return (
    <div className="hidden shrink-0 items-center justify-between gap-4 bg-background px-8 py-3 lg:flex">
      <div ref={searchRef} className="flex h-10 min-w-0" />
      <nav aria-label="Help and settings" className="-mr-2.5 flex gap-1">
        <AppBarLink
          text="Help"
          href={Routes.help_center_root_url(routeParams)}
          icon={<Book pack="filled" className="size-5" />}
        />
        <AppBarLink
          text="Settings"
          href={Routes.settings_main_url(routeParams)}
          icon={<Cog pack="filled" className="size-5" />}
        />
      </nav>
    </div>
  );
};

const AppBarLink = ({ text, href, icon }: { text: string; href: string; icon: React.ReactNode }) => {
  // Saved renders this layout on the seller's subdomain, where Inertia cannot visit the app domain.
  const Component = new URL(href, window.location.href).origin === window.location.origin ? Link : "a";
  return (
    <WithTooltip tip={text} position="bottom">
      <Component
        href={href}
        aria-label={text}
        className="grid size-10 place-items-center rounded text-foreground/75 hover:bg-body hover:text-foreground focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-current"
      >
        {icon}
      </Component>
    </WithTooltip>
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
