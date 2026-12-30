import * as React from "react";

import { ProfileLayoutName } from "$app/parsers/profile";

import { LayoutChoice, LayoutPicker } from "$app/components/LayoutPicker";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";

const LAYOUTS: LayoutChoice<ProfileLayoutName>[] = [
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
    <LayoutPicker layouts={LAYOUTS} value={value} onChange={onChange} disabled={disabled} />
    <FieldsetDescription>
      Changes how your profile looks, not what's on it. You can switch back any time.
    </FieldsetDescription>
  </Fieldset>
);
