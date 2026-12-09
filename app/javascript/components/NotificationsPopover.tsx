import { Bell } from "@boxicons/react";
import * as React from "react";

import { cast } from "$app/utils/cast";
import { classNames } from "$app/utils/classNames";
import { request, ResponseError } from "$app/utils/request";

import { type ActivityItem, ActivityItemSummary } from "$app/components/ActivityFeed";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { Popover, PopoverContent, PopoverTrigger } from "$app/components/Popover";

type Activity = { status: "loading" | "loaded" | "failed"; items: ActivityItem[] };

const loadActivity = async (abortSignal: AbortSignal) => {
  const response = await request({
    method: "GET",
    accept: "json",
    url: Routes.dashboard_activity_path(),
    abortSignal,
  });
  if (!response.ok) throw new ResponseError();
  return cast<{ items: ActivityItem[] }>(await response.json()).items;
};

const focusRing =
  "focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-current focus-visible:outline-solid";

/**
 * The seller's recent sales and followers, loaded each time it opens. In the top bar the trigger is
 * a bell; the phone menu passes its own row as `children` and opens the list above it.
 */
export const NotificationsPopover = ({
  className,
  children,
  side = "bottom",
}: {
  className?: string;
  children?: React.ReactNode;
  side?: "top" | "bottom";
}) => {
  const [open, setOpen] = React.useState(false);
  const [attempt, setAttempt] = React.useState(0);
  const [activity, setActivity] = React.useState<Activity>({ status: "loading", items: [] });
  const headingId = React.useId();

  React.useEffect(() => {
    if (!open) return;
    const controller = new AbortController();
    // Items from the last time it was open stay on screen while the fresh ones load.
    setActivity((previous) => ({ ...previous, status: "loading" }));
    loadActivity(controller.signal).then(
      (items) => setActivity({ status: "loaded", items }),
      () => {
        if (!controller.signal.aborted) setActivity((previous) => ({ ...previous, status: "failed" }));
      },
    );
    return () => controller.abort();
  }, [open, attempt]);

  return (
    <Popover open={open} onOpenChange={setOpen}>
      {children ? (
        <PopoverTrigger className={classNames(focusRing, className)}>{children}</PopoverTrigger>
      ) : (
        <PopoverTrigger
          aria-label="Notifications"
          title="Notifications"
          className={classNames(
            "grid size-10 shrink-0 place-items-center rounded text-foreground/75 hover:bg-active-bg hover:text-foreground",
            focusRing,
            className,
          )}
        >
          <Bell className="size-5" aria-hidden />
        </PopoverTrigger>
      )}
      <PopoverContent
        side={side}
        align="end"
        sideOffset={4}
        collisionPadding={8}
        showArrow={false}
        usePortal
        aria-labelledby={headingId}
        className="flex max-h-(--radix-popover-content-available-height) w-96 flex-col p-0 dashboard-weights shadow-none"
      >
        <h2 id={headingId} className="border-b border-border px-4 py-3 text-base font-medium">
          Notifications
        </h2>
        <div className="min-h-0 flex-1 overflow-y-auto" aria-busy={activity.status === "loading"}>
          {activity.items.length > 0 ? (
            <ul className="m-0 list-none p-0">
              {activity.items.map((item, index) => (
                <li key={index} className="flex gap-3 border-b border-border px-4 py-3 last:border-b-0">
                  <ActivityItemSummary item={item} />
                  <time dateTime={item.timestamp} className="ml-auto shrink-0 text-sm text-foreground/70">
                    {/* Rendered after a click, never on the server, so the browser's locale is safe here. */}
                    {new Date(item.timestamp).toLocaleDateString(undefined, { dateStyle: "medium" })}
                  </time>
                </li>
              ))}
            </ul>
          ) : null}
          <p
            role="status"
            className={
              activity.items.length > 0 && activity.status !== "failed"
                ? "sr-only"
                : "flex items-center gap-2 px-4 py-3 text-foreground/70"
            }
          >
            {activity.status === "loading" ? (
              <>
                <LoadingSpinner className="size-4" />
                Loading
              </>
            ) : activity.status === "failed" ? (
              <>
                Couldn't load your notifications.
                <button
                  type="button"
                  className="cursor-pointer underline all-unset"
                  onClick={() => setAttempt((count) => count + 1)}
                >
                  Try again
                </button>
              </>
            ) : activity.items.length === 0 ? (
              "New sales and followers will show up here."
            ) : (
              `${activity.items.length} notifications`
            )}
          </p>
        </div>
      </PopoverContent>
    </Popover>
  );
};
