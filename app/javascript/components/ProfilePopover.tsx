import { ChevronDown } from "@boxicons/react";
import * as React from "react";

import { classNames } from "$app/utils/classNames";

import { Popover, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { Avatar } from "$app/components/ui/Avatar";
import { focusFirstMenuItem, moveMenuFocus } from "$app/components/ui/Menu";

type User = { name: string | null; email: string | null; avatarUrl: string };

const enhancedFocusRing =
  "focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-current focus-visible:outline-solid";

export const DashboardNavProfilePopover = ({
  children,
  user,
  enhanced = false,
  inBar = false,
}: {
  children: React.ReactNode;
  user: User | null;
  enhanced?: boolean;
  // In the top bar the trigger is the avatar alone, and the menu opens below it.
  inBar?: boolean;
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
          "group flex min-w-0 items-center all-unset",
          !enhanced &&
            "justify-between overflow-hidden border-t border-white/50 px-6 py-4 hover:text-accent dark:border-foreground/50",
          enhanced && enhancedFocusRing,
          enhanced && !inBar && "box-border h-11 w-full gap-1 overflow-hidden rounded px-3 hover:bg-white/15",
          inBar && "size-10 shrink-0 justify-center rounded-full hover:bg-active-bg",
        )}
      >
        {inBar ? (
          <Avatar className="w-8" src={user?.avatarUrl} alt="" />
        ) : (
          <>
            <div className={enhanced ? "flex min-w-0 flex-1 items-center gap-3" : "flex-1 truncate"}>
              <Avatar
                className={classNames("shrink-0 border-white! dark:border-foreground/35!", enhanced ? "w-6" : "mr-3")}
                src={user?.avatarUrl}
                alt={enhanced ? "" : "Your avatar"}
              />
              <span className="truncate">{user?.name || user?.email}</span>
            </div>
            <ChevronDown
              aria-hidden
              className={classNames("shrink-0 group-data-[state=open]:rotate-180", enhanced ? "size-4" : "size-5")}
            />
          </>
        )}
      </PopoverTrigger>
      <PopoverContent
        side={inBar ? "bottom" : "top"}
        align={inBar ? "end" : "start"}
        aria-label={enhanced ? "Account" : undefined}
        className={
          enhanced
            ? classNames(
                "max-h-(--radix-popover-content-available-height) overflow-y-auto p-0 shadow-none",
                inBar ? "w-64" : "w-(--radix-popover-trigger-width) max-w-64",
              )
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
