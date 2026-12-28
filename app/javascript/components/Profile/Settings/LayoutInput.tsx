import * as React from "react";

import { ProfileLayoutName } from "$app/parsers/profile";
import { classNames } from "$app/utils/classNames";
import { selectAdjacentRadio } from "$app/utils/radioGroupKeyboard";

import { Button } from "$app/components/Button";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";

const LAYOUTS: { value: ProfileLayoutName; name: string; description: string; drawing: React.ReactNode }[] = [
  {
    value: "classic",
    name: "Classic",
    description: "Slim header above a grid of products",
    drawing: (
      <>
        <circle cx="13" cy="10" r="4" />
        <path d="M22 10h24M80 10h31" />
        <path d="M0 20.5h120" strokeWidth="1" />
        <path d="M9 30h72" />
        <path d="M9 42h21v21H9zM36 42h21v21H36zM63 42h21v21H63zM90 42h21v21H90z" strokeWidth="1" />
      </>
    ),
  },
  {
    value: "centered",
    name: "Centered",
    description: "Large picture in the middle, big covers below",
    drawing: (
      <>
        <circle cx="60" cy="12" r="8" />
        <path d="M44 27h32M34 34h52" />
        <path d="M9 44h30v24H9zM45 44h30v24H45zM81 44h30v24H81z" strokeWidth="1" />
      </>
    ),
  },
  {
    value: "sidebar",
    name: "Sidebar",
    description: "You on the left, products in a list",
    drawing: (
      <>
        <circle cx="17" cy="16" r="8" />
        <path d="M9 32h22M9 39h16M9 46h20" />
        <path d="M40.5 0v68" strokeWidth="1" />
        <path d="M50 8h61v14H50zM50 28h61v14H50zM50 48h61v14H50z" strokeWidth="1" />
        <path d="M64 8v14M64 28v14M64 48v14" strokeWidth="1" />
      </>
    ),
  },
];

export const LayoutInput = ({
  value,
  onChange,
  disabled,
}: {
  value: ProfileLayoutName;
  onChange: (value: ProfileLayoutName) => void;
  disabled?: boolean;
}) => (
  <Fieldset>
    <FieldsetTitle>Layout</FieldsetTitle>
    <div
      className="grid grid-cols-1 gap-4 sm:grid-cols-3"
      role="radiogroup"
      aria-label="Layout"
      onKeyDown={selectAdjacentRadio}
    >
      {LAYOUTS.map((layout) => {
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
    <FieldsetDescription>
      Rearranges what is already on your profile. Your pages and sections stay as they are, so you can switch back any
      time.
    </FieldsetDescription>
  </Fieldset>
);
