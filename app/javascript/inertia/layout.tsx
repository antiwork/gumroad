import { usePage } from "@inertiajs/react";
import React from "react";

import MetaTags, { type MetaTag } from "$app/layouts/components/MetaTags";

import { Nav } from "$app/components/client-components/Nav";
import { CurrentSellerProvider, parseCurrentSeller } from "$app/components/CurrentSeller";
import { HeaderNavContext, PhoneBarContext } from "$app/components/HeaderNavContext";
import { type LoggedInUser, LoggedInUserProvider, parseLoggedInUser } from "$app/components/LoggedInUser";
import { PageSearchProvider } from "$app/components/PageSearch";
import { PageSlotsProvider, usePageSlotRefs } from "$app/components/PageSlots";
import Alert, { type AlertPayload } from "$app/components/server-components/Alert";
import { useFlashMessage } from "$app/components/useFlashMessage";

type PageProps = {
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

const useMobileAppLook = (isMobileAppWebView = false) =>
  React.useLayoutEffect(() => {
    document.documentElement.toggleAttribute("data-mobile-app", isMobileAppWebView);
  }, [isMobileAppWebView]);

export default function Layout({ children }: { children: React.ReactNode }) {
  const { component, props } = usePage<PageProps>();
  const { flash, logged_in_user, current_seller, is_mobile_app_web_view } = props;
  useFlashMessage(flash);
  const loggedInUser = parseLoggedInUser(logged_in_user);
  useMobileAppLook(is_mobile_app_web_view);
  const isProductEditor = component === "Products/Edit";

  return (
    <LoggedInUserProvider value={loggedInUser}>
      <CurrentSellerProvider value={parseCurrentSeller(current_seller)}>
        <PageSlotsProvider>
          <MetaTags />
          <Alert
            initial={null}
            defaultPosition={isProductEditor ? "bottom" : "top"}
            // Leave the fixed Edit/Preview switch and the header nav's bottom bar reachable.
            className={
              isProductEditor
                ? loggedInUser?.headerNav
                  ? "max-lg:[--toast-bottom:9.5rem]"
                  : "max-lg:[--toast-bottom:5rem]"
                : undefined
            }
          />
          {/* The sidebar sits beside the page on a wide screen; the header variant stays above it. */}
          <PageSearchProvider>
            <div
              id="inertia-shell"
              className={
                loggedInUser?.headerNav
                  ? "flex h-screen flex-col supports-[height:100dvh]:h-dvh lg:[--dashboard-header-height:7rem]"
                  : "flex h-screen flex-col supports-[height:100dvh]:h-dvh lg:flex-row"
              }
            >
              {logged_in_user && !is_mobile_app_web_view ? <Nav title="Dashboard" /> : null}
              <main scroll-region="" className="flex flex-1 flex-col overflow-y-auto [contain:paint]">
                {/* Without the nav there is no search bar, so pages keep their own search. */}
                <HeaderNavContext.Provider
                  value={!!loggedInUser?.headerNav && !!logged_in_user && !is_mobile_app_web_view}
                >
                  {/* The phone bar kept from the top bar trial: the page shows its own title. */}
                  <PhoneBarContext.Provider
                    value={
                      !!loggedInUser?.dashboardTrial &&
                      !loggedInUser.headerNav &&
                      !!logged_in_user &&
                      !is_mobile_app_web_view
                    }
                  >
                    {children}
                  </PhoneBarContext.Provider>
                </HeaderNavContext.Provider>
                <PageFooterSlot />
              </main>
            </div>
          </PageSearchProvider>
        </PageSlotsProvider>
      </CurrentSellerProvider>
    </LoggedInUserProvider>
  );
}

// Where a form page's buttons go under the header nav: after the page, and pinned to the bottom
// of the scrolling area so they are in reach however long the form is.
const PageFooterSlot = () => {
  const refs = usePageSlotRefs();
  return <div ref={refs?.setFooter} className="sticky bottom-0 z-10 mt-auto empty:hidden" />;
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
  const { flash, logged_in_user, current_seller, is_mobile_app_web_view } = usePage<PageProps>().props;

  useFlashMessage(flash);
  useMobileAppLook(is_mobile_app_web_view);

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
