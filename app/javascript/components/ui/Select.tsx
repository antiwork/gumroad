import { ChevronDown } from "@boxicons/react";
import * as React from "react";

import { classNames } from "$app/utils/classNames";

import { stateBorderStyles, useFieldset } from "$app/components/ui/Fieldset";
import { baseInputStyles } from "$app/components/ui/Input";

export type SelectProps = { wrapperClassName?: string } & React.SelectHTMLAttributes<HTMLSelectElement>;

export const Select = React.forwardRef<HTMLSelectElement, SelectProps>(
  ({ className, wrapperClassName, children, ...props }, ref) => {
    const { state } = useFieldset();

    return (
      <div className={classNames("relative inline-grid", wrapperClassName)}>
        <select
          ref={ref}
          data-slot="select"
          className={classNames(
            baseInputStyles,
            // 44px clears the 20px chevron at `right-4`, with a gap before it.
            "appearance-none truncate bg-none pr-11",
            stateBorderStyles[state],
            state === "default" && "mobile-app:border-transparent",
            className,
          )}
          {...props}
        >
          {children}
        </select>
        <ChevronDown className="pointer-events-none absolute top-1/2 right-4 size-5 -translate-y-1/2 text-muted" />
      </div>
    );
  },
);
Select.displayName = "Select";
