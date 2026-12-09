import * as React from "react";

import { classNames } from "$app/utils/classNames";

// The row that ends a form with its submit button. It stays at the bottom of the scrolling page, so
// a long form can be saved from anywhere on it.
export const FormActions = ({
  children,
  className,
  inFieldColumn = false,
}: {
  children: React.ReactNode;
  className?: string;
  // Lines the buttons up with the fields of the FormSections above.
  inFieldColumn?: boolean;
}) => {
  const ref = React.useRef<HTMLDivElement>(null);

  // While the row is pinned, pad the scroller by its height so focus moves and scrollIntoView stop
  // above it instead of underneath.
  React.useEffect(() => {
    const row = ref.current;
    const scroller = row?.closest("main");
    if (!row || !scroller) return;
    const pad = () => {
      scroller.style.scrollPaddingBottom = getComputedStyle(row).position === "sticky" ? `${row.offsetHeight}px` : "";
    };
    pad();
    const observer = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(pad);
    observer?.observe(row);
    return () => {
      observer?.disconnect();
      scroller.style.scrollPaddingBottom = "";
    };
  }, []);

  return (
    <div
      ref={ref}
      className={classNames(
        "sticky bottom-0 z-10 border-t border-border bg-background p-4 md:px-8",
        inFieldColumn && "lg:grid lg:grid-cols-[25%_1fr] lg:gap-x-16",
        className,
      )}
    >
      <div className={classNames("flex flex-wrap gap-2 max-sm:*:flex-1", inFieldColumn && "lg:col-start-2")}>
        {children}
      </div>
    </div>
  );
};
