import { BookmarkHeart } from "@boxicons/react";
import * as React from "react";

import { classNames } from "$app/utils/classNames";
import { getRootTaxonomy, getRootTaxonomyCss, Taxonomy } from "$app/utils/discover";

import { NavigationButton } from "$app/components/Button";
import { CartNavigationButton } from "$app/components/Checkout/CartNavigationButton";
import { useCurrentSeller } from "$app/components/CurrentSeller";
import { Nav } from "$app/components/Discover/Nav";
import { Search } from "$app/components/Discover/Search";
import { useDomains } from "$app/components/DomainSettings";
import { Logo } from "$app/components/Logo";
import { Avatar } from "$app/components/ui/Avatar";
import { Pill } from "$app/components/ui/Pill";
import { useIsAboveBreakpoint } from "$app/components/useIsAboveBreakpoint";

const UserActionButtons: React.FC = () => {
  const currentSeller = useCurrentSeller();

  if (currentSeller) {
    return (
      <>
        <NavigationButton href={Routes.library_url()} className="flex-1 lg:flex-none">
          <BookmarkHeart pack="filled" className="size-5" /> Library
        </NavigationButton>
        {currentSeller.has_published_products ? null : (
          <NavigationButton href={Routes.products_url()} color="primary" className="flex-1 lg:flex-none">
            Start selling
          </NavigationButton>
        )}
      </>
    );
  }

  return (
    <>
      <NavigationButton href={Routes.login_url()} className="flex-1 lg:flex-none">
        Log in
      </NavigationButton>
      <NavigationButton href={Routes.signup_url()} color="primary" className="flex-1 lg:flex-none">
        Start selling
      </NavigationButton>
    </>
  );
};

interface HeaderRowElementsProps {
  logoLink: React.ReactNode;
  searchBar: React.ReactNode;
  userActionButtons: React.ReactNode;
  cartButton: React.ReactNode;
  avatarElement: React.ReactNode;
  navElementNoFooter: React.ReactNode;
  navElementWithFooter: React.ReactNode;
}

const DesktopHeaderRows: React.FC<HeaderRowElementsProps> = ({
  logoLink,
  searchBar,
  userActionButtons,
  cartButton,
  avatarElement,
  navElementNoFooter,
}) => (
  <>
    <div className="flex w-full items-center gap-4">
      {logoLink}
      {searchBar}
      <div className="flex shrink-0 items-center space-x-4">
        {userActionButtons}
        {cartButton}
      </div>
    </div>
    <div className="flex w-full items-center justify-between gap-4">
      <div className="grow">{navElementNoFooter}</div>
      {avatarElement}
    </div>
  </>
);

const MobileHeaderRows: React.FC<HeaderRowElementsProps> = ({
  logoLink,
  searchBar,
  cartButton,
  avatarElement,
  navElementWithFooter,
}) => (
  <>
    <div className="flex w-full items-center justify-between gap-4">
      {logoLink}
      <div className="flex shrink-0 items-center gap-4">
        {avatarElement}
        {cartButton}
      </div>
    </div>
    <div className="flex w-full items-center gap-4">
      {searchBar}
      {navElementWithFooter}
    </div>
  </>
);

export const Layout: React.FC<{
  taxonomiesForNav: Taxonomy[];
  taxonomyPath?: string | undefined;
  showTaxonomy?: boolean;
  onTaxonomyChange?: (newTaxonomyPath?: string) => void;
  query?: string | undefined;
  setQuery?: (query: string) => void;
  className?: string;
  children: React.ReactNode;
  forceDomain?: boolean;
  rootHeading?: string | undefined;
}> = ({
  taxonomiesForNav,
  taxonomyPath,
  showTaxonomy,
  onTaxonomyChange,
  query,
  setQuery,
  className,
  children,
  forceDomain = false,
  rootHeading,
}) => {
  const { discoverDomain, appDomain } = useDomains();
  const isDesktop = useIsAboveBreakpoint("lg");
  const currentSeller = useCurrentSeller();

  const rootTaxonomy = getRootTaxonomy(taxonomyPath);

  setQuery ??= (query) => (window.location.href = Routes.discover_url({ host: discoverDomain, query }));

  onTaxonomyChange ??= (newTaxonomyPath) => {
    window.location.href = forceDomain
      ? newTaxonomyPath || Routes.discover_path()
      : Routes.discover_url({ host: discoverDomain, taxonomy: newTaxonomyPath });
  };

  const userActionButtons = <UserActionButtons />;

  const logoLink = (
    <a href={Routes.discover_url({ host: discoverDomain })} className="lg:shrink-0" aria-label="Gumroad">
      <Logo className="h-auto w-[245px]" />
    </a>
  );
  const searchBar = (
    <div className="min-w-0 grow">
      <Search query={query} setQuery={setQuery} />
    </div>
  );
  const cartButton = <CartNavigationButton className="link-button shrink-0" />;
  const avatarElement = currentSeller ? (
    <a href={Routes.dashboard_url({ host: appDomain })} aria-label="Dashboard" className="-m-3 shrink-0 p-3">
      <Avatar src={currentSeller.avatarUrl} />
    </a>
  ) : null;

  const navElementWithFooter = (
    <Nav
      wholeTaxonomy={taxonomiesForNav}
      currentTaxonomyPath={taxonomyPath}
      onClickTaxonomy={onTaxonomyChange}
      forceDomain={forceDomain}
      footer={<div className="flex gap-4 border-b p-4 pb-4">{userActionButtons}</div>}
    />
  );

  const navElementNoFooter = (
    <Nav
      wholeTaxonomy={taxonomiesForNav}
      currentTaxonomyPath={taxonomyPath}
      onClickTaxonomy={onTaxonomyChange}
      forceDomain={forceDomain}
      footer={undefined}
    />
  );

  const headerRowElementsProps: HeaderRowElementsProps = {
    logoLink,
    searchBar,
    userActionButtons,
    cartButton,
    avatarElement,
    navElementNoFooter,
    navElementWithFooter,
  };

  return (
    <div className={className}>
      <header
        className="hero relative z-20 border-t-0 border-b border-border bg-body px-4 py-8 lg:ps-16 lg:pe-16"
        style={showTaxonomy && rootTaxonomy ? getRootTaxonomyCss(rootTaxonomy) : undefined}
      >
        <div className="flex w-full flex-col gap-4">
          {isDesktop ? (
            <DesktopHeaderRows {...headerRowElementsProps} />
          ) : (
            <MobileHeaderRows {...headerRowElementsProps} />
          )}
        </div>

        {showTaxonomy && taxonomyPath ? (
          <>
            <TaxonomyCategoryBreadcrumbs
              taxonomyPath={taxonomyPath}
              taxonomies={taxonomiesForNav}
              onClickTaxonomy={onTaxonomyChange}
            />
            <SubcategoryLinks
              taxonomyPath={taxonomyPath}
              taxonomies={taxonomiesForNav}
              onClickTaxonomy={onTaxonomyChange}
            />
          </>
        ) : rootHeading ? (
          <h1 className="mt-4 text-xl leading-[1.3]">{rootHeading}</h1>
        ) : null}
      </header>
      {children}
    </div>
  );
};

const handleTaxonomyLinkClick = (
  e: React.MouseEvent<HTMLAnchorElement>,
  taxonomySlugPath: string,
  onClickTaxonomy: (taxonomySlugPath?: string) => void,
) => {
  if (e.ctrlKey || e.metaKey || e.shiftKey) return;
  e.preventDefault();
  onClickTaxonomy(taxonomySlugPath);
};

// Exported for tests. The trail is the page's <h1>, so its text has to stay equal to
// Discover::CategoryPagePresenter#heading, which the noscript crawl fallback renders.
export const TaxonomyCategoryBreadcrumbs = ({
  taxonomyPath,
  taxonomies,
  onClickTaxonomy,
}: {
  taxonomyPath: string;
  taxonomies: Taxonomy[];
  onClickTaxonomy: (taxonomySlugPath?: string) => void;
}) => (
  <div role="navigation" className="mt-4" aria-label="Breadcrumbs">
    <h1 itemScope itemType="https://schema.org/BreadcrumbList" className="text-xl leading-[1.3]">
      {taxonomyPath.split("/").map((slug, index, breadcrumbs) => {
        const taxonomySlugPath = breadcrumbs.slice(0, index + 1).join("/");
        const label = taxonomies.find((t) => t.slug === slug)?.label ?? slug;
        const isPage = index === breadcrumbs.length - 1;
        return (
          <React.Fragment key={taxonomySlugPath}>
            {index > 0 ? " " : null}
            {/* inline-block keeps each label and its separator on one line */}
            <span itemProp="itemListElement" itemScope itemType="https://schema.org/ListItem" className="inline-block">
              {index > 0 ? (
                <>
                  <span aria-hidden="true" className="mx-1">
                    /
                  </span>{" "}
                </>
              ) : null}
              <a
                href={`/${taxonomySlugPath}`}
                onClick={(e) => handleTaxonomyLinkClick(e, taxonomySlugPath, onClickTaxonomy)}
                aria-current={isPage ? "page" : undefined}
                itemProp="item"
                className={classNames({ "no-underline": isPage })}
              >
                <span itemProp="name">{label}</span>
              </a>
              <meta itemProp="position" content={(index + 1).toString()} />
            </span>
          </React.Fragment>
        );
      })}
    </h1>
  </div>
);

const SubcategoryLinks = ({
  taxonomyPath,
  taxonomies,
  onClickTaxonomy,
}: {
  taxonomyPath: string;
  taxonomies: Taxonomy[];
  onClickTaxonomy: (taxonomySlugPath?: string) => void;
}) => {
  // Slugs repeat across branches (e.g. "blender"), so resolve the path one level at a time.
  let currentKey: string | null = null;
  for (const slug of taxonomyPath.split("/")) {
    const parentKey: string | null = currentKey;
    const match: Taxonomy | undefined = taxonomies.find((t) => t.slug === slug && t.parent_key === parentKey);
    if (!match) return null;
    currentKey = match.key;
  }
  const children = taxonomies.filter((t) => t.parent_key === currentKey);
  if (children.length === 0) return null;

  return (
    <nav aria-label="Subcategories" className="mt-4">
      <ul className="-mx-4 flex max-w-none list-none gap-2 overflow-x-auto px-4 lg:mx-0 lg:flex-wrap lg:overflow-visible lg:px-0">
        {children.map((child) => {
          const childPath = `${taxonomyPath}/${child.slug}`;
          return (
            <li key={child.key} className="shrink-0">
              <Pill asChild>
                <a
                  href={`/${childPath}`}
                  onClick={(e) => handleTaxonomyLinkClick(e, childPath, onClickTaxonomy)}
                  className="no-underline hover:shadow"
                >
                  {child.label}
                </a>
              </Pill>
            </li>
          );
        })}
      </ul>
    </nav>
  );
};
