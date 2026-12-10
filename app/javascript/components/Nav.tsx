import { CheckCircle, Menu, X } from "@boxicons/react";
import * as React from "react";

import { escapeRegExp } from "$app/utils";
import { classNames } from "$app/utils/classNames";
import { assertResponseError, request, ResponseError } from "$app/utils/request";

import { TeamMembership } from "$app/components/LoggedInUser";
import { Logo } from "$app/components/Logo";
import { usePageSlotRefs } from "$app/components/PageSlots";
import { showAlert } from "$app/components/server-components/Alert";
import { Avatar } from "$app/components/ui/Avatar";
import { MenuItem, MenuItemRadio } from "$app/components/ui/Menu";
import { useOriginalLocation } from "$app/components/useOriginalLocation";

import logo from "$assets/images/logo-g.svg";

type NavContextValue = {
  open: boolean;
  close: () => void;
};

const NavContext = React.createContext<NavContextValue | undefined>(undefined);

export const useNav = () => React.useContext(NavContext);

interface BaseNavLinkProps {
  text: string;
  icon?: React.ReactNode;
  badge?: React.ReactNode;
  href: string;
  exactHrefMatch?: boolean;
  additionalPatterns?: string[];
  component?: string | React.ComponentType<Record<string, unknown>>;
  onClick?: (ev: React.MouseEvent<HTMLAnchorElement>) => void;
}

const BaseNavLink = ({
  text,
  icon,
  badge,
  href,
  exactHrefMatch,
  additionalPatterns = [],
  component = "a",
  ...props
}: BaseNavLinkProps) => {
  const { href: originalHref } = new URL(typeof window !== "undefined" ? window.location.href : useOriginalLocation());
  const ariaCurrent = [href, ...additionalPatterns].some((pattern) => {
    const escaped = escapeRegExp(pattern);
    return new RegExp(exactHrefMatch ? `^${escaped}/?$` : escaped, "u").test(originalHref);
  })
    ? "page"
    : undefined;

  const Component = component === "a" ? "a" : component;

  return (
    <Component
      aria-current={ariaCurrent}
      href={href}
      title={text}
      className={classNames(
        "flex items-center truncate border-y border-white/50 border-b-transparent px-6 py-4 no-underline last:border-b-white/50 hover:text-accent dark:border-foreground/50 dark:border-b-transparent dark:last:border-b-foreground/50",
        { "text-accent": !!ariaCurrent },
      )}
      {...props}
    >
      {icon}
      <span className="ml-4">{text}</span>
      {badge ? (
        <>
          <span className="flex-1" />
          {badge}
        </>
      ) : null}
    </Component>
  );
};

interface NavLinkProps extends BaseNavLinkProps {
  onClick?: (ev: React.MouseEvent<HTMLAnchorElement>) => void;
}

export const NavLink = ({ onClick, ...props }: NavLinkProps) => (
  <BaseNavLink {...props} {...(onClick && { onClick })} />
);

interface InertiaNavLinkProps extends BaseNavLinkProps {
  prefetch?: boolean;
}

export const InertiaNavLink = ({ prefetch = false, ...props }: InertiaNavLinkProps) => (
  <BaseNavLink {...props} {...(prefetch && { prefetch })} />
);

export const NavLinkDropdownItem = ({
  text,
  icon,
  href,
  onClick,
  component: Component = "a",
}: {
  text: string;
  icon: React.ReactNode;
  href: string;
  onClick?: (ev: React.MouseEvent<HTMLAnchorElement>) => void;
  component?: "a" | React.ComponentType<Record<string, unknown>>;
}) => (
  <MenuItem asChild>
    <Component href={href} onClick={onClick} className="min-w-0 no-underline">
      {icon}
      <span className="min-w-0 flex-1 truncate" title={text}>
        {text}
      </span>
    </Component>
  </MenuItem>
);

type Props = {
  children: React.ReactNode;
  title: string;
  footer: React.ReactNode;
  // Search has two homes: beside the menu button on a phone, under the logo on a wide screen.
  headerAction?: React.ReactNode;
  search?: React.ReactNode;
  className?: string;
  // The header nav's phone bar: the wordmark, a search field, the menu button.
  // `searchExpanded` gives the field the whole bar while search is opening or open.
  phoneBar?: { search: React.ReactNode; searchExpanded: boolean };
  // The phone bar kept from the top bar trial: the wordmark in place of the logo and the page's title,
  // which the page then shows itself.
  wordmark?: boolean;
};

// A part of the phone bar that slides shut and fades as the search field takes the bar.
const collapsible = (collapsed: boolean, collapsedMargin: string) =>
  classNames(
    "flex shrink-0 items-center overflow-hidden transition-[max-width,opacity,margin] duration-200 motion-reduce:transition-none",
    collapsed ? ["max-w-0 opacity-0", collapsedMargin] : "max-w-40",
  );

export const Nav = ({ title, children, footer, headerAction, search, className, phoneBar, wordmark }: Props) => {
  const slotRefs = usePageSlotRefs();
  const [open, setOpen] = React.useState(false);
  const [showScrollFade, setShowScrollFade] = React.useState(false);
  const scrollContainerRef = React.useRef<HTMLDivElement>(null);
  const close = React.useCallback((): void => setOpen(false), []);
  const toggle = React.useCallback((): void => setOpen((prev) => !prev), []);
  const contextValue = React.useMemo<NavContextValue>(() => ({ open, close }), [open, close]);
  const updateScrollFade = React.useCallback(() => {
    const scrollContainer = scrollContainerRef.current;
    if (!scrollContainer) {
      setShowScrollFade(false);
      return;
    }

    setShowScrollFade(
      scrollContainer.scrollHeight > scrollContainer.clientHeight &&
        scrollContainer.scrollHeight - scrollContainer.scrollTop - scrollContainer.clientHeight > 1,
    );
  }, []);

  React.useLayoutEffect(() => {
    updateScrollFade();

    const scrollContainer = scrollContainerRef.current;
    if (!scrollContainer || typeof ResizeObserver === "undefined") return;

    const resizeObserver = new ResizeObserver(updateScrollFade);
    resizeObserver.observe(scrollContainer);
    scrollContainer.childNodes.forEach((child) => {
      if (child instanceof Element) resizeObserver.observe(child);
    });

    return () => resizeObserver.disconnect();
  }, [children, updateScrollFade]);

  return (
    <NavContext.Provider value={contextValue}>
      <nav
        aria-label="Main"
        className={classNames(
          "flex max-h-full flex-col overflow-x-hidden bg-black text-white lg:static lg:w-52 dark:text-foreground",
          { "fixed z-10 size-full": open },
          className,
        )}
      >
        {phoneBar ? (
          <div className="override flex items-center gap-3 p-4 text-lg leading-6 lg:hidden">
            <a
              href={Routes.root_url()}
              aria-label="Home"
              inert={phoneBar.searchExpanded}
              // The negative margin takes back the gap the collapsed part would still leave.
              className={classNames("no-underline", collapsible(phoneBar.searchExpanded, "-mr-3"))}
            >
              <Logo className="h-5" />
            </a>
            {phoneBar.search}
            <div
              inert={phoneBar.searchExpanded}
              className={classNames("gap-4", collapsible(phoneBar.searchExpanded, "-ml-3"))}
            >
              <button className="all-unset" aria-label="Toggle navigation" aria-expanded={open} onClick={toggle}>
                {open ? <X className="size-5" /> : <Menu className="size-5" />}
              </button>
            </div>
          </div>
        ) : wordmark ? (
          <div className="override flex h-16 items-center justify-between gap-3 pr-2 pl-4 lg:hidden">
            <a
              href={Routes.root_url()}
              aria-label="Gumroad home"
              className="flex min-h-11 shrink-0 items-center rounded no-underline focus-visible:outline-2 focus-visible:outline-offset-2"
            >
              <Logo className="h-6" />
            </a>
            <div className="flex shrink-0 items-center gap-1">
              {headerAction}
              <button
                type="button"
                className="grid size-11 cursor-pointer place-items-center rounded all-unset focus-visible:outline-2 focus-visible:outline-offset-2"
                aria-label="Toggle navigation"
                aria-expanded={open}
                onClick={toggle}
              >
                {open ? <X className="size-5" aria-hidden /> : <Menu className="size-5" aria-hidden />}
              </button>
            </div>
          </div>
        ) : (
          <div className="override grid grid-cols-[auto_1fr_auto] items-center gap-3 p-4 text-lg leading-6 lg:hidden">
            {/* As wide as the two buttons opposite, so the title between them stays centred. */}
            <a href={Routes.root_url()} className={classNames("no-underline", { "min-w-14": !!headerAction })}>
              <img src={logo} className="size-6" alt="Home" />
            </a>
            <h1 className="w-full truncate text-center text-base">{title}</h1>
            <div className="flex items-center gap-4">
              {headerAction}
              <button className="all-unset" aria-label="Toggle navigation" aria-expanded={open} onClick={toggle}>
                {open ? <X className="size-5" /> : <Menu className="size-5" />}
              </button>
            </div>
          </div>
        )}
        <header className="hidden p-6 lg:grid">
          <a href={Routes.root_url()} aria-label="Dashboard" className="no-underline">
            <Logo className="w-full text-[2.5rem] leading-[1.2]" />
          </a>
        </header>
        {search}
        <div className="relative flex min-h-0 flex-1 flex-col">
          <div ref={scrollContainerRef} className="min-h-0 flex-1 overflow-y-auto" onScroll={updateScrollFade}>
            {/* The tabs of the page being viewed, which a phone under the header nav keeps here. */}
            {phoneBar ? (
              <div
                ref={slotRefs?.setNavTabs}
                onClick={close}
                className={classNames(
                  "mb-4 border-b border-white/50 empty:hidden lg:hidden dark:border-foreground/50",
                  {
                    hidden: !open,
                  },
                )}
              />
            ) : null}
            {children}
          </div>
          {showScrollFade ? (
            <div
              aria-hidden
              className="pointer-events-none absolute inset-x-0 bottom-0 h-8 bg-gradient-to-t from-black"
            />
          ) : null}
        </div>
        <footer className={classNames("hidden lg:grid", { grid: open })}>{footer}</footer>
      </nav>
    </NavContext.Provider>
  );
};

export const NavSection = ({ children }: { children: React.ReactNode }) => {
  const nav = useNav();
  const isOpen = !!nav?.open;
  return <section className={classNames("mb-4 hidden lg:grid", { grid: isOpen })}>{children}</section>;
};

export const NavLinkDropdownMembershipItem = ({ teamMembership }: { teamMembership: TeamMembership }) => {
  const onClick = (ev: React.MouseEvent<HTMLAnchorElement>) => {
    const currentUrl = new URL(window.location.href);
    // It is difficult to tell if the account to be switched has access to the current page via policies in this context.
    // Pundit deals with that, and PunditAuthorization concern handles Pundit::NotAuthorizedError.
    // account_switched param is solely for the purpose of not showing the error message when redirecting to the
    // dashboard in case the user doesn't have access to the page.
    currentUrl.searchParams.set("account_switched", "true");
    ev.preventDefault();
    request({
      method: "POST",
      accept: "json",
      url: Routes.sellers_switch_path({ team_membership_id: teamMembership.id }),
    })
      .then((res) => {
        if (!res.ok) throw new ResponseError();
        window.location.href = currentUrl.toString();
      })
      .catch((e: unknown) => {
        assertResponseError(e);
        showAlert("Something went wrong.", "error");
      });
  };

  return (
    <MenuItemRadio checked={teamMembership.is_selected} asChild>
      <a href={Routes.sellers_switch_path()} onClick={onClick} className="min-w-0">
        <Avatar src={teamMembership.seller_avatar_url} alt={teamMembership.seller_name} />
        <span className="min-w-0 flex-1 truncate" title={teamMembership.seller_name}>
          {teamMembership.seller_name}
        </span>
        {teamMembership.is_selected ? <CheckCircle pack="filled" className="size-5 h-5 shrink-0 text-accent" /> : null}
      </a>
    </MenuItemRadio>
  );
};
