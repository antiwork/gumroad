import { ChevronDown } from "@boxicons/react";
import * as React from "react";

import { classNames } from "$app/utils/classNames";

import { Popover, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { Avatar } from "$app/components/ui/Avatar";
import { focusFirstMenuItem, moveMenuFocus } from "$app/components/ui/Menu";

type User = { name: string | null; email: string | null; avatarUrl: string };

export const DashboardNavProfilePopover = ({
  children,
  user,
  enhanced = false,
  atTop = false,
}: {
  children: React.ReactNode;
  user: User | null;
  enhanced?: boolean;
  atTop?: boolean;
}) => {
  // The nav outlives a visit, so the menu closes itself once a row is chosen. Not for an account
  // row: switching reloads the page, and until then the menu stays to show what was chosen.
  const [open, setOpen] = React.useState(false);
  const closeOnChoice = (event: React.MouseEvent) => {
    if (event.target instanceof Element && event.target.closest("[role=menuitemradio]")) return;
    setOpen(false);
  };

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger
        aria-label={enhanced ? `${user?.name || user?.email || "Your"} account` : undefined}
        className={classNames(
          "group flex min-w-0 items-center overflow-hidden border-t border-white/50 px-6 py-4 all-unset hover:text-accent dark:border-foreground/50",
          enhanced
            ? "gap-1 focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-current focus-visible:outline-solid"
            : "justify-between",
          atTop && "h-11 w-full rounded border-0 px-3 py-0 hover:bg-active-bg hover:text-foreground",
        )}
      >
        <div
          className={classNames(
            enhanced ? "flex min-w-0 items-center gap-2" : "flex-1 truncate",
            atTop && "gap-3 font-medium",
          )}
        >
          <Avatar
            className={classNames(
              "shrink-0 border-white! dark:border-foreground/35!",
              !enhanced && "mr-3",
              atTop && "size-6",
            )}
            src={user?.avatarUrl}
            alt={enhanced ? "" : "Your avatar"}
          />
          <span className="truncate">{user?.name || user?.email}</span>
        </div>
        <ChevronDown
          aria-hidden
          className={classNames("shrink-0 group-data-[state=open]:rotate-180", enhanced ? "size-4" : "size-5")}
        />
      </PopoverTrigger>
      <PopoverContent
        side={atTop ? "bottom" : "top"}
        aria-label={enhanced ? "Account" : undefined}
        className={
          enhanced
            ? "max-h-(--radix-popover-content-available-height) w-(--radix-popover-trigger-width) max-w-64 overflow-y-auto p-0 shadow-none"
            : "border-0 px-2 py-1 shadow-none"
        }
        showArrow={!enhanced}
        arrowClassName="fill-white"
        collisionPadding={enhanced ? 8 : 0}
        sideOffset={enhanced ? 4 : 0}
        matchTriggerWidth={!enhanced}
        usePortal={enhanced}
        onOpenAutoFocus={enhanced ? focusFirstMenuItem : undefined}
        onKeyDown={enhanced ? moveMenuFocus : undefined}
        onClick={closeOnChoice}
      >
        {children}
      </PopoverContent>
    </Popover>
  );
};
