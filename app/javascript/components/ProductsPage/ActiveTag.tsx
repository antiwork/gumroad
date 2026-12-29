import { X } from "@boxicons/react";
import * as React from "react";

import { Button } from "$app/components/Button";
import { type TagFilter } from "$app/components/ProductsPage/tagFilter";

export const ActiveTag = ({ filter }: { filter: TagFilter | undefined }) =>
  filter?.value ? (
    <div className="flex px-4 pt-4 md:-mb-4 md:px-8 md:pt-8">
      <Button
        size="sm"
        className="max-w-full"
        aria-label={`Clear filter by tag: ${filter.value}`}
        onClick={() => filter.onChange(null)}
      >
        <span className="truncate">
          Tag: <span dir="auto">{filter.value}</span>
        </span>
        <X className="size-5 shrink-0" aria-hidden />
      </Button>
    </div>
  ) : null;
