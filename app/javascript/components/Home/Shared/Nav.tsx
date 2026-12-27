import { Link, usePage } from "@inertiajs/react";
import * as React from "react";

import { LoggedInUser } from "$app/types/user";
import { classNames } from "$app/utils/classNames";

import logoSvg from "$assets/images/logo.svg";

type PageProps = {
  current_user?: LoggedInUser;
};

const NavLink = ({
  href,
  children,
  onClick,
  isActive,
  isInertia = false,
}: {
  href: string;
  children: React.ReactNode;
  onClick?: ((event: React.MouseEvent) => void) | undefined;
  isActive: boolean;
  isInertia?: boolean;
}) => {
  const className = classNames(
    "flex w-full items-center justify-center border bg-black p-4 text-lg text-white no-underline transition-all duration-200 hover:border-black lg:w-auto lg:rounded-full lg:py-2 lg:px-4 dark:text-white lg:dark:hover:border-white/35 whitespace-nowrap",
    isActive
      ? "border-black lg:bg-black lg:text-white dark:lg:bg-white dark:lg:text-black"
      : "border-transparent lg:bg-transparent lg:text-black dark:lg:text-white",
  );

  // Implemented conditional rendering for links to use standard <a> tags for non-Inertia routes.
  // This avoids the suboptimal double request (XHR failure + full reload) that occurs when an Inertia Link is used for a non-Inertia destination.
  if (isInertia) {
    return (
      <Link href={href} className={className} {...(onClick && { onClick })}>
        {children}
      </Link>
    );
  }

  return (
    <a href={href} className={className} {...(onClick && { onClick })}>
      {children}
    </a>
  );
};

const NavButton = ({
  href,
  children,
  context,
  onClick,
  external = false,
}: {
  href: string;
  children: string;
  context?: "primary" | undefined;
  onClick?: ((event: React.MouseEvent) => void) | undefined;
  external?: boolean | undefined;
}) => {
  let modifier1 = "";
  if (children === "Dashboard") {
    modifier1 = "lg:bg-black lg:text-white lg:hover:bg-pink dark:lg:bg-pink dark:lg:text-black dark:lg:hover:bg-white";
  } else if (context !== "primary") {
    modifier1 =
      "lg:border-l-black lg:bg-white lg:text-black lg:hover:bg-pink dark:lg:border-l-white/35 dark:lg:bg-black dark:lg:text-white";
  } else {
    modifier1 = "lg:bg-black lg:text-white lg:hover:bg-pink";
  }

  let modifier2 = "";
  if (context === "primary" && children !== "Dashboard") {
    // Bare `dark:` so the mobile-menu button isn't black-on-black in dark mode, plus the
    // `dark:lg:` set: modifier1 applies `lg:bg-black`, and whether a single-variant `dark:`
    // utility beats a single-variant `lg:` one is a stylesheet-order coin flip. The
    // double-variant form always wins at desktop.
    modifier2 =
      "dark:bg-pink dark:text-black dark:hover:bg-white dark:lg:bg-pink dark:lg:text-black dark:lg:hover:bg-white";
  } else {
    modifier2 = "dark:lg:hover:bg-white dark:lg:hover:text-black";
  }

  const className = classNames(
    "flex w-full items-center justify-center h-full border-black bg-black p-4 text-lg text-white no-underline transition-colors duration-200 hover:bg-pink hover:text-black lg:w-auto lg:border-l lg:py-2 lg:px-6 whitespace-nowrap",
    modifier1,
    modifier2,
  );

  if (external) {
    return (
      <a href={href} className={className} {...(onClick && { onClick })}>
        {children}
      </a>
    );
  }

  return (
    <Link href={href} className={className} {...(onClick && { onClick })}>
      {children}
    </Link>
  );
};

const AuthButtons = ({
  user,
  onClick,
}: {
  user?: LoggedInUser | undefined;
  onClick?: ((event: React.MouseEvent) => void) | undefined;
}) => {
  if (user) {
    return (
      <NavButton href={Routes.dashboard_url()} context="primary" {...(onClick && { onClick })} external>
        Dashboard
      </NavButton>
    );
  }

  return (
    <>
      <NavButton href={Routes.login_path()} {...(onClick && { onClick })}>
        Log in
      </NavButton>
      <NavButton href={Routes.signup_path()} context="primary" {...(onClick && { onClick })}>
        Start selling
      </NavButton>
    </>
  );
};

export const HomeNav = () => {
  const [mobileMenuOpen, setMobileMenuOpen] = React.useState(false);
  const { url, props } = usePage<PageProps>();
  const user = props.current_user;

  const toggleMobileMenu = () => setMobileMenuOpen((prev) => !prev);
  const closeMobileMenu = () => setMobileMenuOpen(false);

  const isCurrentPage = (path: string): boolean => {
    if (path === Routes.gumroad_blog_root_path()) {
      return url.startsWith(path);
    }
    if (path === Routes.about_path()) {
      return url === path || url === Routes.root_path();
    }
    return url === path;
  };

  const LINKS = [
    { href: Routes.discover_path(), label: "Discover", isInertia: true },
    { href: Routes.gumroad_blog_root_path(), label: "Blog", isInertia: true },
    { href: Routes.pricing_path(), label: "Pricing" },
    { href: Routes.features_path(), label: "Features" },
    { href: Routes.about_path(), label: "About" },
  ];

  return (
    <>
      <div className="sticky top-0 right-0 left-0 z-50 flex h-20 justify-between border-b border-black bg-white pr-4 pl-4 lg:pr-0 lg:pl-8 dark:border-b-white/35 dark:bg-black">
        <div className="flex items-center gap-2">
          <Link href={Routes.root_path()} className="flex items-center">
            <img src={logoSvg} loading="lazy" alt="" className="h-7 lg:h-8 dark:invert" />
          </Link>
        </div>

        <div className="override hidden lg:flex lg:items-center">
          <div className="flex flex-col items-center justify-center lg:flex-row lg:gap-1 lg:px-6">
            {LINKS.map(({ href, label, isInertia }) => (
              <NavLink key={href} href={href} isActive={isCurrentPage(href)} isInertia={!!isInertia}>
                {label}
              </NavLink>
            ))}
          </div>
          <div className="flex flex-col lg:h-full lg:flex-row">
            <AuthButtons user={user} />
          </div>
        </div>

        <div className="flex items-center lg:hidden">
          <button
            className="relative flex h-8 w-8 flex-col items-center justify-center all-unset focus:outline-hidden"
            onClick={toggleMobileMenu}
            aria-label="Toggle navigation menu"
          >
            <div
              className={classNames(
                "mb-1 h-0.5 w-8 origin-center bg-black transition-transform duration-200 dark:bg-white",
                { "translate-y-1.5 rotate-45": mobileMenuOpen },
              )}
            />
            <div
              className={classNames(
                "mt-1 h-0.5 w-8 origin-center bg-black transition-transform duration-200 dark:bg-white",
                { "-translate-y-1.5 -rotate-45": mobileMenuOpen },
              )}
            />
          </button>
        </div>
      </div>

      {mobileMenuOpen ? (
        <div
          className="override fixed top-20 right-0 left-0 z-50 flex max-h-[calc(100%-5rem)] flex-col justify-between overflow-y-auto overscroll-contain border-b border-black bg-black dark:border-white/35"
          id="mobile-menu"
        >
          <div className="flex flex-col items-center justify-center lg:flex-row lg:gap-1 lg:px-6">
            {LINKS.map(({ href, label, isInertia }) => (
              <NavLink
                key={href}
                href={href}
                onClick={closeMobileMenu}
                isActive={isCurrentPage(href)}
                isInertia={!!isInertia}
              >
                {label}
              </NavLink>
            ))}
          </div>
          <div className="flex flex-col lg:h-full lg:flex-row">
            <AuthButtons user={user} onClick={closeMobileMenu} />
          </div>
        </div>
      ) : null}
    </>
  );
};
