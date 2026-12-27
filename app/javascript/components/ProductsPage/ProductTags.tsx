import * as React from "react";

import { Pill } from "$app/components/ui/Pill";

// Not positioned (no `relative` or `z-*`), so the cell's StretchedLink stays on top and gets the click.
export const ProductTags = ({ tags }: { tags?: string[] | undefined }) => {
  if (!tags) return null;
  if (!tags.length) return <small className="mt-2 block text-muted">No tags</small>;

  return (
    <ul role="list" aria-label="Tags" className="mt-2 flex list-none flex-wrap gap-1 p-0">
      {tags.map((tag) => (
        <Pill key={tag} asChild size="small">
          <li dir="auto">{tag}</li>
        </Pill>
      ))}
    </ul>
  );
};
