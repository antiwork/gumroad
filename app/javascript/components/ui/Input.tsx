import * as React from "react";

import { classNames } from "$app/utils/classNames";

import { useFieldset, stateBorderStyles } from "$app/components/ui/Fieldset";
import { useInputGroup } from "$app/components/ui/InputGroup";

export const baseInputStyles = classNames(
  "font-[inherit] py-3 px-4 text-base leading-snug text-foreground",
  "border border-border rounded block w-full bg-background placeholder:text-muted mobile-app:bg-active-bg",
  "focus:outline-2 focus:outline-indicator focus:outline-offset-0",
  // The app fills its fields, so one that cannot change loses the fill and gets a border.
  "mobile-app:disabled:bg-transparent mobile-app:disabled:border-dashed mobile-app:disabled:border-border",
  "opacity-100 disabled:cursor-not-allowed disabled:bg-active-bg forced-colors:disabled:border-dashed",
);

const inputGroupChildStyles =
  "border-none flex-1 bg-transparent shadow-none outline-none -mx-4 max-w-none mobile-app:bg-transparent";

export const Input = React.forwardRef<HTMLInputElement, React.InputHTMLAttributes<HTMLInputElement>>(
  ({ className, readOnly, ...props }, ref) => {
    const { isInsideInputGroup, disabled: inputGroupDisabled } = useInputGroup();
    const { state } = useFieldset();

    return (
      <input
        ref={ref}
        data-slot={isInsideInputGroup ? "input-group-control" : "input"}
        readOnly={readOnly}
        className={classNames(
          baseInputStyles,
          readOnly && "cursor-default bg-body focus:outline-none mobile-app:bg-transparent",
          isInsideInputGroup ? inputGroupChildStyles : stateBorderStyles[state],
          state === "default" && !readOnly && "mobile-app:border-transparent",
          // The disabled group owns the background and border, so its input must not add either again.
          inputGroupDisabled &&
            "disabled:bg-transparent forced-colors:disabled:border-none mobile-app:disabled:border-none",
          className,
        )}
        {...props}
      />
    );
  },
);
Input.displayName = "Input";
