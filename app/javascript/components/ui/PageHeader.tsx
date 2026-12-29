import * as React from "react";
import { createPortal } from "react-dom";

import { classNames } from "$app/utils/classNames";

import { HeaderNavContext, isSectionTitle, PhoneBarContext, TextTabsContext } from "$app/components/HeaderNavContext";
import { usePageSlots } from "$app/components/PageSlots";

/**
 * Wraps a page action the header nav already offers on every page ("New product"), so wide
 * screens do not show it twice. A phone's bar has no create button, so there the page keeps it,
 * in a box of its own because `PageHeader` sizes the direct children of its actions.
 */
export const InHeaderNav = ({ children }: { children: React.ReactNode }) =>
  React.useContext(HeaderNavContext) ? (
    <div data-in-header-nav className="contents max-sm:grid lg:hidden">
      {children}
    </div>
  ) : (
    children
  );

// A wide screen does not show what InHeaderNav wraps, so there it does not count as a control.
const EMPTY_ON_WIDE =
  "lg:[&:not(:has(:is(a,button,input,select,[role=tab]):not([data-in-header-nav],[data-in-header-nav]_*)))]:hidden";

// Actions that do not fit on one line take the next one, so no label is squeezed. On a phone every
// line is also filled, with equal widths where the labels allow it. Icon buttons stay square there,
// and one at the end comes first so that it is not left alone on the last line. The widths grow from
// 3rem, as from 0 a button's padding would make it wider than one in a wrapper.
const ACTIONS = classNames(
  "flex flex-wrap gap-2 max-sm:items-center max-sm:[&>*]:min-w-fit",
  "max-sm:[&>*:not(.size-12,:has(.size-12))]:flex-[1_1_3rem]",
  "max-sm:[&>*:last-child:is(.size-12,:has(.size-12))]:order-first",
);

/**
 * For an empty page's placeholder: an action its page header would have carried, shown only where
 * the header leaves it out (see `empty`).
 */
export const PlaceholderAction = ({ children }: { children: React.ReactNode }) =>
  React.useContext(HeaderNavContext) ? children : null;

export const PageHeader = React.forwardRef<
  HTMLDivElement,
  {
    title: React.ReactNode;
    actions?: React.ReactNode;
    children?: React.ReactNode;
    className?: string;
    showTitleOnMobile?: boolean;
    // The page has nothing to list yet. Under the header nav its actions are then left out: there
    // is nothing for them to act on, and the page's placeholder carries the one that matters.
    empty?: boolean;
  }
>(({ title, actions: allActions, children, className, showTitleOnMobile = false, empty = false }, ref) => {
  const headerNav = React.useContext(HeaderNavContext);
  // The phone bar kept from the top bar trial shows the wordmark, not the page's title, so the page shows it.
  const titleOnPhone = React.useContext(PhoneBarContext);
  // On a wide screen the header already names the section. The heading stays for screen readers,
  // and the tabs take its place on the row, opposite the actions.
  const titleInHeader = headerNav && isSectionTitle(title);
  const actions = headerNav && empty ? null : allActions;
  // Any other page is one thing being viewed or edited (a product, a form). Its title shows at
  // every width, and its buttons sit in a bar pinned under the page, where a form ends.
  const { footer } = usePageSlots();
  const actionsInFooter = headerNav && !titleInHeader && footer !== null;
  // Hidden while it holds no control: a search that is not filtering renders nothing.
  const hiddenWhileEmpty = classNames("[&:not(:has(:is(a,button,input,select,[role=tab])))]:hidden", EMPTY_ON_WIDE);

  return (
    <header
      className={classNames(
        "flex flex-col gap-4 border-b border-border p-4 md:p-8",
        titleInHeader &&
          "lg:min-h-16 lg:flex-row-reverse lg:flex-wrap lg:items-center lg:justify-between lg:gap-y-2 lg:py-2",
        // On a wide screen the title is hidden, so a header holding no control is an empty box.
        titleInHeader && EMPTY_ON_WIDE,
        className,
      )}
      ref={ref}
    >
      <div
        className={classNames(
          // On a phone the actions go under the title when the two do not fit side by side.
          "flex flex-wrap items-center justify-between gap-x-2 gap-y-3 sm:min-h-8 sm:flex-nowrap mobile-app:gap-y-4",
          titleInHeader && "lg:ml-auto",
        )}
      >
        <h1
          title={typeof title === "string" ? title : undefined}
          className={classNames(
            // Takes nearly all the free space beside the actions, so they fill a line only when it is theirs.
            "line-clamp-2 grow-999 text-2xl sm:grow-0",
            // Under the header nav a phone's bar carries no title, so the page shows its own.
            !showTitleOnMobile && !headerNav && !titleOnPhone && "max-sm:hidden!",
            titleInHeader && "lg:sr-only!",
          )}
        >
          {title}
        </h1>
        <div
          className={classNames(
            ACTIONS,
            "flex-auto max-sm:empty:hidden sm:flex-none md:-my-2",
            // The row's own padding is the spacing here, and it holds when the tabs wrap under.
            titleInHeader && "lg:my-0 lg:items-center",
          )}
        >
          {actionsInFooter ? null : actions}
        </div>
      </div>
      {actionsInFooter && actions
        ? createPortal(
            <div
              role="group"
              aria-label="Page actions"
              className={classNames(
                ACTIONS,
                "border-t border-border bg-body px-4 py-3 sm:justify-end md:px-8 mobile-app:py-4",
                hiddenWhileEmpty,
              )}
            >
              {actions}
            </div>,
            footer,
          )
        : null}
      {titleInHeader && children ? (
        // One flex item, so the row holds the tabs on one side and the actions on the other. It
        // does not shrink: tabs that do not fit beside the actions take a line of their own.
        <div className="flex min-w-0 flex-col gap-4 lg:max-w-full lg:shrink-0 lg:grow">
          <TextTabsContext.Provider value="row">{children}</TextTabsContext.Provider>
        </div>
      ) : (
        <TextTabsContext.Provider value={headerNav ? "stacked" : null}>{children}</TextTabsContext.Provider>
      )}
    </header>
  );
});
PageHeader.displayName = "PageHeader";
