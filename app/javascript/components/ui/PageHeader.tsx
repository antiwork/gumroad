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
  }
>(({ title, actions, children, className, showTitleOnMobile = false, empty = false }, ref) => {
  const enhanced = useHasPageSearchHost();
  return (
    <header
      className={classNames(
        "flex flex-col gap-4 border-b border-border p-4 md:p-8",
        className,
        enhanced &&
          "dashboard-page-header dashboard-weights lg:border-foreground/25 lg:bg-background lg:pt-1 lg:pb-5 lg:has-[[role=tablist]]:pb-0",
      )}
      ref={ref}
    >
      <div
        className={classNames(
          "flex items-center justify-between gap-2 sm:min-h-8",
          // As tall as a default control with or without actions, so the tabs hold their place.
          // On a phone the actions take a full row below the title, so a long title cannot squeeze them.
          enhanced && "max-md:min-h-12 max-sm:flex-col max-sm:items-stretch lg:min-h-12 lg:gap-6",
        )}
      >
        <h1
          className={classNames(
            "line-clamp-2 text-2xl",
            !showTitleOnMobile && !enhanced && "hidden! sm:block!",
            enhanced && "lg:min-w-0 lg:text-[2rem] lg:leading-10 lg:font-medium lg:wrap-anywhere",
          )}
        >
          {title}
        </h1>
        <div
          className={classNames(
            "grid flex-1 grid-cols-2 gap-2 has-[>*:only-child]:grid-cols-1 sm:flex sm:flex-none md:-my-2",
            enhanced && "empty:hidden lg:my-0 lg:min-w-0 lg:flex-wrap lg:items-center lg:justify-end",
          )}
        >
          {empty && enhanced ? null : actions}
        </div>
      </div>
      {children}
    </header>
  );
});

PageHeader.displayName = "PageHeader";
