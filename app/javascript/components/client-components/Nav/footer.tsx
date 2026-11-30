import { ArrowOutRightSquareHalf, Book, Cog, Group, Plus, Store } from "@boxicons/react";
import { Link } from "@inertiajs/react";
import React from "react";

import { classNames } from "$app/utils/classNames";

import { ClientNavLink } from "$app/components/client-components/Nav";
import { CreateBrandAccountModal } from "$app/components/CreateBrandAccountModal";
import { useCurrentSeller } from "$app/components/CurrentSeller";
import { useAppDomain } from "$app/components/DomainSettings";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { NavLink, NavLinkDropdownItem, NavLinkDropdownMembershipItem } from "$app/components/Nav";
import { DashboardNavProfilePopover } from "$app/components/ProfilePopover";
import { Menu, MenuItem } from "$app/components/ui/Menu";

/** The account menu: switch account, settings, log out. The header has no Help row, so its menu carries Help. */
export const AccountPopover = ({ placement }: { placement: "sidebar" | "header" }) => {
  const routeParams = { host: useAppDomain() };
  const loggedInUser = useLoggedInUser();
  const currentSeller = useCurrentSeller();
  const teamMemberships = loggedInUser?.teamMemberships;
  const [showCreateBrandAccountModal, setShowCreateBrandAccountModal] = React.useState(false);

  return (
    <>
      <DashboardNavProfilePopover user={currentSeller} placement={placement}>
        <Menu className={classNames("flex flex-col border-0! shadow-none!", placement === "sidebar" && "dark:border!")}>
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
                icon={<Plus pack="filled" className="mx-1 size-5 shrink-0" />}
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
            icon={<Cog pack="filled" className="mx-1 size-5" />}
            href={Routes.settings_main_url(routeParams)}
            component={Link}
          />
          <NavLinkDropdownItem
            text="Teams"
            icon={<Group pack="filled" className="mx-1 size-5" />}
            href={Routes.settings_team_url(routeParams)}
            component={Link}
          />
          {placement === "header" ? (
            <NavLinkDropdownItem
              text="Help"
              icon={<Book pack="filled" className="mx-1 size-5" />}
              href={Routes.help_center_root_url(routeParams)}
              component={Link}
            />
          ) : null}
          <MenuItem asChild>
            <Link href={Routes.logout_url(routeParams)} method="delete" className="all-unset">
              <ArrowOutRightSquareHalf pack="filled" className="mx-1 size-5" />
              Logout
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

function NavbarFooter() {
  const routeParams = { host: useAppDomain() };
  const currentSeller = useCurrentSeller();

  return (
    <>
      {currentSeller?.isBuyer ? (
        <NavLink
          text="Start selling"
          icon={<Store pack="filled" className="size-5" />}
          href={Routes.dashboard_url(routeParams)}
        />
      ) : null}
      <ClientNavLink
        text="Help"
        icon={<Book pack="filled" className="size-5" />}
        href={Routes.help_center_root_url(routeParams)}
      />
      <AccountPopover placement="sidebar" />
    </>
  );
}

export default NavbarFooter;
