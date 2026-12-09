import { ArrowOutRightSquareHalf, Bell, Book, Cog, Group, Megaphone, Plus, Store } from "@boxicons/react";
import { Link } from "@inertiajs/react";
import React from "react";

import { classNames } from "$app/utils/classNames";

import { ClientNavLink } from "$app/components/client-components/Nav";
import { CreateBrandAccountModal } from "$app/components/CreateBrandAccountModal";
import { useCurrentSeller } from "$app/components/CurrentSeller";
import { useAppDomain } from "$app/components/DomainSettings";
import { FeedbackButton } from "$app/components/FeedbackButton";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { NavLink, NavLinkDropdownItem, NavLinkDropdownMembershipItem } from "$app/components/Nav";
import { NotificationsPopover } from "$app/components/NotificationsPopover";
import { DashboardNavProfilePopover } from "$app/components/ProfilePopover";
import { Menu, MenuItem } from "$app/components/ui/Menu";

export const AccountPopover = ({ inBar = false }: { inBar?: boolean }) => {
  const routeParams = { host: useAppDomain() };
  const loggedInUser = useLoggedInUser();
  const currentSeller = useCurrentSeller();
  const teamMemberships = loggedInUser?.teamMemberships;
  const enhanced = !!loggedInUser?.dashboardOmnibar;
  const iconClass = enhanced ? "size-5 shrink-0 text-foreground/75" : "mx-1 size-5 shrink-0";
  const [showCreateBrandAccountModal, setShowCreateBrandAccountModal] = React.useState(false);

  return (
    <>
      <DashboardNavProfilePopover user={currentSeller} enhanced={enhanced} inBar={inBar}>
        {inBar && currentSeller ? (
          // The trigger is an avatar alone, so the popover says whose account this is.
          <div className="grid px-4 pt-3 pb-1 dashboard-weights">
            <span className="truncate font-medium">{currentSeller.name || currentSeller.email}</span>
            {currentSeller.name ? (
              <span className="truncate text-sm text-foreground/70">{currentSeller.email}</span>
            ) : null}
          </div>
        ) : null}
        <Menu
          aria-label={enhanced ? "Account" : undefined}
          className={classNames(
            "flex flex-col border-0! shadow-none!",
            enhanced
              ? "p-1 dashboard-weights [&>[role^=menuitem]]:min-h-10 [&>[role^=menuitem]]:rounded-sm [&>[role^=menuitem]]:px-3"
              : "dark:border!",
          )}
        >
          {teamMemberships != null && teamMemberships.length > 0 ? (
            <>
              {teamMemberships.map((teamMembership) => (
                <NavLinkDropdownMembershipItem key={teamMembership.id} teamMembership={teamMembership} />
              ))}
              <hr className="my-2" />
            </>
          ) : null}
          {loggedInUser?.canCreateBrandAccount ? (
            <>
              <NavLinkDropdownItem
                text="New Gumroad"
                icon={<Plus pack="filled" className={iconClass} aria-hidden />}
                href="#"
                onClick={(ev) => {
                  ev.preventDefault();
                  setShowCreateBrandAccountModal(true);
                }}
              />
              <hr className="my-2" />
            </>
          ) : null}
          <NavLinkDropdownItem
            text="Settings"
            icon={<Cog pack="filled" className={iconClass} aria-hidden />}
            href={Routes.settings_main_url(routeParams)}
            component={Link}
          />
          <NavLinkDropdownItem
            text="Teams"
            icon={<Group pack="filled" className={iconClass} aria-hidden />}
            href={Routes.settings_team_url(routeParams)}
            component={Link}
          />
          <MenuItem asChild>
            <Link href={Routes.logout_url(routeParams)} method="delete" className="box-border all-unset">
              <ArrowOutRightSquareHalf pack="filled" className={iconClass} aria-hidden />
              <span className="min-w-0 truncate">Logout</span>
            </Link>
          </MenuItem>
        </Menu>
      </DashboardNavProfilePopover>
      <CreateBrandAccountModal
        open={showCreateBrandAccountModal}
        onClose={() => setShowCreateBrandAccountModal(false)}
      />
    </>
  );
};

function NavbarFooter({ showAccountLinks }: { showAccountLinks: boolean }) {
  const routeParams = { host: useAppDomain() };
  const currentSeller = useCurrentSeller();
  const enhanced = !!useLoggedInUser()?.dashboardOmnibar;

  return (
    <>
      {currentSeller?.isBuyer ? (
        <NavLink
          text="Start selling"
          icon={<Store pack="filled" className="size-5" />}
          href={Routes.dashboard_url(routeParams)}
        />
      ) : null}
      {showAccountLinks ? (
        <>
          <ClientNavLink
            text="Help"
            icon={<Book pack="filled" className="size-5" />}
            href={Routes.help_center_root_url(routeParams)}
          />
          {enhanced ? (
            <>
              <NotificationsPopover side="top" className="dashboard-nav-row flex w-full items-center">
                <Bell pack="filled" className="size-5" aria-hidden />
                <span>Notifications</span>
              </NotificationsPopover>
              <FeedbackButton className="dashboard-nav-row flex w-full cursor-pointer items-center all-unset">
                <Megaphone pack="filled" className="size-5" aria-hidden />
                <span>Feedback</span>
              </FeedbackButton>
            </>
          ) : null}
          <AccountPopover />
        </>
      ) : null}
    </>
  );
}

export default NavbarFooter;
