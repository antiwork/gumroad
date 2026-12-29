import * as React from "react";

import { Skeleton } from "$app/components/Skeleton";

import { EditorHeader } from "./EditorHeader";

// What the product editor shows while its code and data are still arriving.
//
// The shape deliberately matches the real editor — a header with the product title and its action
// buttons, the four tabs, the form on the left, the product preview on the right — so the page
// feels like it is filling in rather than replacing itself. Before this, a click on a product
// showed the previous page until everything was ready, which is what made sellers think their
// click had done nothing (gumroad-private#1469).
export const ProductEditLoadingSkeleton = ({ title }: { title?: string | null }) => (
  <div aria-busy="true" aria-live="polite">
    <span className="sr-only">Loading product…</span>
    <EditorHeader
      title={title ?? ""}
      sections={
        <div className="flex gap-2">
          {["Product", "Content", "Receipt", "Share"].map((tab) => (
            <Skeleton key={tab} className="h-8 w-16" />
          ))}
        </div>
      }
      sectionPicker={<Skeleton className="h-11 w-28" />}
      actions={<Skeleton className="h-11 w-32" />}
    />

    <div className="lg:grid lg:grid-cols-[1fr_30vw]">
      <div className="flex flex-col gap-6 p-4 md:p-8 mobile-app:gap-4">
        {/* Name, pricing, description: the three sections at the top of the Product tab. */}
        <div className="flex flex-col gap-2">
          <Skeleton className="h-4 w-16" />
          <Skeleton className="h-10 w-full" />
        </div>
        <div className="flex flex-col gap-2">
          <Skeleton className="h-4 w-12" />
          <Skeleton className="h-10 w-40" />
        </div>
        <div className="flex flex-col gap-2">
          <Skeleton className="h-4 w-24" />
          <Skeleton className="h-40 w-full" />
        </div>
      </div>

      <div className="hidden border-l border-border p-4 lg:block">
        <Skeleton className="h-8 w-full" />
        <Skeleton className="mt-4 aspect-square w-full" />
      </div>
    </div>
  </div>
);
