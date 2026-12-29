import * as React from "react";

import { classNames } from "$app/utils/classNames";

export const Radio = React.forwardRef<
  HTMLInputElement,
  { wrapperClassName?: string } & Omit<React.InputHTMLAttributes<HTMLInputElement>, "type">
>(({ className, wrapperClassName, ...props }, ref) => (
  <span className={classNames("relative inline-flex shrink-0 items-center justify-center", wrapperClassName)}>
    <input
      ref={ref}
      type="radio"
      className={classNames(
        "appearance-none",
        "size-6",
        "border border-border mobile-app:border-foreground/40",
        "bg-background",
        "text-base leading-snug",
        "shrink-0 cursor-pointer",
        "disabled:cursor-not-allowed disabled:opacity-30",
        "checked:bg-accent-with-text",
        "rounded-full",
        "peer",
        className,
      )}
      {...props}
    />
    <span className="pointer-events-none absolute hidden size-[0.65rem] rounded-full bg-accent-foreground peer-checked:block" />
  </span>
));
Radio.displayName = "Radio";
