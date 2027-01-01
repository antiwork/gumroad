import { DotsVerticalRounded } from "@boxicons/react";
import { Slot } from "@radix-ui/react-slot";
import * as React from "react";

import { classNames } from "$app/utils/classNames";

export const Rows = React.forwardRef<HTMLDivElement, React.HTMLProps<HTMLDivElement>>(
  ({ className, ...props }, ref) => (
    <div
      className={classNames(
        "rounded-sm border border-border bg-background mobile-app:rounded-3xl mobile-app:border-transparent",
        className,
      )}
      {...props}
      ref={ref}
    />
  ),
);
Rows.displayName = "Rows";

export const Row = React.forwardRef<
  HTMLDivElement,
  { className?: string; asChild?: boolean } & React.HTMLProps<HTMLDivElement>
>(({ className, asChild, ...props }, ref) => {
  const Component = asChild ? Slot : "div";
  return (
    <Component
      ref={ref}
      className={classNames(
        "grid items-center gap-4 border-border p-4 not-last:border-b sm:grid-cols-[minmax(30%,1fr)_auto]",
        // While dragging, react-sortablejs lifts the row out of its container; give the drag image a
        // solid background/shadow so it doesn't render transparent, and dim the placeholder it leaves.
        "[&.sortable-chosen]:rounded-sm [&.sortable-chosen]:bg-muted [&.sortable-chosen]:shadow [&.sortable-ghost]:opacity-50",
        className,
      )}
      {...props}
    />
  );
});
Row.displayName = "Row";

export const RowContent = ({
  className,
  asChild,
  ...props
}: React.HTMLProps<HTMLDivElement> & { asChild?: boolean }) => {
  const Component = asChild ? Slot : "div";
  return <Component className={classNames("flex items-center gap-2 max-sm:[&>svg]:shrink-0", className)} {...props} />;
};

export const RowActions = ({ className, ...props }: React.HTMLProps<HTMLDivElement>) => (
  <div className={classNames("flex flex-wrap items-center justify-end gap-2", className)} {...props} />
);

export const RowDetails = ({
  className,
  asChild,
  ...props
}: { asChild?: boolean } & React.HTMLProps<HTMLDivElement>) => {
  const Component = asChild ? Slot : "div";
  return <Component className={classNames("col-span-full", className)} {...props} />;
};

export const RowDragHandle = React.forwardRef<HTMLDivElement, React.HTMLProps<HTMLDivElement>>(
  ({ className, ...props }, ref) => (
    <div
      ref={ref}
      className={classNames("order-first -ml-4 cursor-move text-muted max-sm:shrink-0", className)}
      {...props}
    >
      <DotsVerticalRounded pack="filled" className="size-5" />
    </div>
  ),
);
RowDragHandle.displayName = "RowDragHandle";
