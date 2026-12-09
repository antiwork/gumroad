import * as React from "react";

import { classNames } from "$app/utils/classNames";

import { useHasPageSearchHost } from "$app/components/PageSearch";

export const PlaceholderAction = ({ children }: { children: React.ReactNode }) =>
  useHasPageSearchHost() ? children : null;

export const PageHeader = React.forwardRef<
  HTMLDivElement,
  {
    title: React.ReactNode;
    actions?: React.ReactNode;
    children?: React.ReactNode;
    className?: string;
    showTitleOnMobile?: boolean;
    empty?: boolean;
    // Stays at the top of the scrolling page.
    sticky?: boolean;
    // With the dashboard search bar, a wide screen's sidebar names the section and lists its tabs,
    // so the header shows neither. "tabs" keeps a title that names something the sidebar does not.
    inNav?: boolean | "tabs";
  }
>(({ title, actions, children, className, showTitleOnMobile = false, empty = false, sticky = false, inNav }, ref) => {
  const enhanced = useHasPageSearchHost();
  const titleInSidebar = enhanced && inNav === true;
  const tabsInSidebar = enhanced && !!inNav;
  return (
    <header
      className={classNames(
        "flex flex-col gap-4 border-b border-border p-4 md:p-8",
        sticky && "sticky top-0 z-10 bg-body",
        className,
        enhanced && "dashboard-page-header bg-background dashboard-weights lg:border-foreground/25 lg:py-5",
        enhanced && !tabsInSidebar && "lg:has-[[role=tablist]]:pb-0",
        // Only the actions are left, so they sit above the page with no rule between; a sticky header
        // keeps its rule, since the page scrolls under it.
        titleInSidebar && (sticky ? "lg:py-3" : "lg:border-b-0 lg:pt-6 lg:pb-0"),
        // No actions either: nothing to show, though the heading stays for assistive technology.
        titleInSidebar && "lg:has-[[data-page-actions]:empty]:border-b-0 lg:has-[[data-page-actions]:empty]:p-0",
      )}
      ref={ref}
    >
      <div
        className={classNames(
          "flex items-center justify-between gap-2 sm:min-h-8",
          // As tall as a default control with or without actions, so the tabs hold their place.
          // On a phone the actions take a full row below the title, so a long title cannot squeeze them.
          enhanced && "max-md:min-h-12 max-sm:flex-col max-sm:items-stretch lg:min-h-12 lg:gap-6",
          titleInSidebar && "lg:min-h-0 lg:justify-end",
        )}
      >
        <h1
          title={typeof title === "string" ? title : undefined}
          className={classNames(
            "line-clamp-2 text-2xl",
            // `max-sm:hidden!` rather than `sm:block!`, which would undo the two-line clamp.
            !showTitleOnMobile && !enhanced && "max-sm:hidden!",
            enhanced && "lg:min-w-0 lg:text-[2rem] lg:leading-10 lg:font-medium lg:wrap-anywhere",
            titleInSidebar && "lg:sr-only",
          )}
        >
          {title}
        </h1>
        <div
          data-page-actions=""
          className={classNames(
            "grid flex-1 grid-cols-2 gap-2 has-[>*:only-child]:grid-cols-1 sm:flex sm:flex-none md:-my-2",
            enhanced && "empty:hidden lg:my-0 lg:min-w-0 lg:flex-wrap lg:items-center lg:justify-end",
          )}
        >
          {empty && enhanced ? null : actions}
        </div>
      </div>
      {tabsInSidebar ? <div className="contents lg:hidden">{children}</div> : children}
    </header>
  );
});

PageHeader.displayName = "PageHeader";
