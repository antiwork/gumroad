import * as React from "react";

import { ProductLayoutName } from "$app/parsers/product";

import { LayoutChoice, LayoutPicker } from "$app/components/LayoutPicker";
import { Fieldset, FieldsetDescription } from "$app/components/ui/Fieldset";

const LAYOUTS: LayoutChoice<ProductLayoutName>[] = [
  {
    value: "classic",
    name: "Classic",
    description: "Wide cover on top, details below",
    drawing: (
      <>
        <path d="M9 7h102v26H9z" strokeWidth="1" />
        <path d="M9 42h42M9 51h58M9 59h50" />
        <path d="M78 42h16" />
        <path d="M78 49h33v11H78z" fill="currentColor" strokeWidth="1" />
      </>
    ),
  },
  {
    value: "side",
    name: "Side by side",
    description: "Cover on the left, buy button next to it",
    drawing: (
      <>
        <path d="M9 7h46v40H9z" strokeWidth="1" />
        <path d="M9 55h46M9 62h34" />
        <path d="M66 10h45M66 18h20" />
        <path d="M66 26h45v11H66z" fill="currentColor" strokeWidth="1" />
        <path d="M66 46h45M66 54h45" strokeWidth="1" />
      </>
    ),
  },
  {
    value: "centered",
    name: "Centered",
    description: "One narrow column, title in the middle",
    drawing: (
      <>
        <path d="M34 5h52v22H34z" strokeWidth="1" />
        <path d="M42 34h36" />
        <path d="M34 41h52v10H34z" fill="currentColor" strokeWidth="1" />
        <path d="M34 57h52M34 63h40" strokeWidth="1" />
      </>
    ),
  },
];

export const LayoutEditor = ({
  value,
  onChange,
  hasCovers,
}: {
  value: ProductLayoutName;
  onChange: (value: ProductLayoutName) => void;
  hasCovers: boolean;
}) => {
  const uid = React.useId();

  return (
    <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
      <h2 className="mobile-app:-mb-2">Layout</h2>
      <Fieldset>
        <LayoutPicker layouts={LAYOUTS} value={value} onChange={onChange} describedBy={`${uid}-help`} />
        <FieldsetDescription id={`${uid}-help`} aria-live="polite">
          {value === "side" && !hasCovers
            ? "Add a cover to see Side by side. Until then, your page looks like Classic."
            : "Changes how this product's page looks, not what's on it. You can switch back any time."}
        </FieldsetDescription>
      </Fieldset>
    </section>
  );
};
