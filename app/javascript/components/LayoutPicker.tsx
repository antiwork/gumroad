import * as React from "react";

import { classNames } from "$app/utils/classNames";
import { selectAdjacentRadio } from "$app/utils/radioGroupKeyboard";

import { Button } from "$app/components/Button";

export type LayoutChoice<Value extends string> = {
  value: Value;
  name: string;
  description: string;
  // Drawn in a 120 by 68 box.
  drawing: React.ReactNode;
};

export const LayoutPicker = <Value extends string>({
  layouts,
  value,
  onChange,
  disabled,
  describedBy,
}: {
  layouts: LayoutChoice<Value>[];
  value: Value;
  onChange: (value: Value) => void;
  disabled?: boolean | undefined;
  describedBy?: string;
}) => (
  <div
    className="grid grid-cols-1 gap-4 sm:grid-cols-3"
    role="radiogroup"
    aria-label="Layout"
    aria-describedby={describedBy}
    onKeyDown={selectAdjacentRadio}
  >
    {layouts.map((layout) => {
      const isSelected = layout.value === value;
      return (
        <Button
          role="radio"
          key={layout.value}
          aria-checked={isSelected}
          tabIndex={isSelected ? 0 : -1}
          onClick={() => onChange(layout.value)}
          disabled={disabled}
          className={classNames(
            "items-start! justify-start! gap-4! text-left sm:flex-col sm:gap-3!",
            isSelected && "border-accent! ring-1 ring-accent",
          )}
        >
          <svg
            aria-hidden
            viewBox="0 0 120 68"
            fill="none"
            stroke="currentColor"
            strokeWidth="2"
            className="w-24 shrink-0 rounded-sm border border-border sm:w-full"
          >
            {layout.drawing}
          </svg>
          <div>
            <h4 className="font-bold">{layout.name}</h4>
            {layout.description}
          </div>
        </Button>
      );
    })}
  </div>
);
