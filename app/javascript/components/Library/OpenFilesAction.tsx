import * as React from "react";

import { Button } from "$app/components/Button";
import { ProductCardFooter } from "$app/components/ui/ProductCard";

// A picture of a button: the card's StretchedLink lies over it and takes the click, so keyboard and
// screen reader users meet one link per card. It lights up when that link is hovered or focused.
export const OpenFilesAction = () => (
  <ProductCardFooter aria-hidden="true" className="border-t border-border p-4 [footer:empty+&]:border-t-0">
    <Button
      asChild
      size="sm"
      color="primary"
      className="pointer-events-none flex-1 in-[article:has(header>a:is(:hover,:focus-visible))]:bg-accent-with-text in-[article:has(header>a:is(:hover,:focus-visible))]:text-accent-foreground"
    >
      <span>Open</span>
    </Button>
  </ProductCardFooter>
);
