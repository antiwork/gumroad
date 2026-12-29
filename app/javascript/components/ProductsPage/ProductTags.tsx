import { shouldIntercept } from "@inertiajs/core";
import { usePage } from "@inertiajs/react";
import * as React from "react";

import { classNames } from "$app/utils/classNames";

import { type TagFilter } from "$app/components/ProductsPage/tagFilter";
import { Pill } from "$app/components/ui/Pill";

const TagLink = ({ tag, filter }: { tag: string; filter: TagFilter }) => {
  const { searchParams } = new URL(usePage().url, window.location.origin);
  searchParams.set("tag", tag);
  searchParams.delete("products_page");
  searchParams.delete("memberships_page");
  const active = tag === filter.value;

  return (
    <Pill asChild size="small" color={active ? "primary" : undefined}>
      <a
        href={`?${searchParams.toString()}`}
        aria-label={`Filter by tag: ${tag}`}
        aria-current={active ? "true" : undefined}
        dir="auto"
        className={classNames(
          "no-underline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-accent",
          !active && "hover:bg-active-bg",
        )}
        onClick={(event) => {
          if (!shouldIntercept(event)) return;
          event.preventDefault();
          filter.onChange(tag);
        }}
      >
        {tag}
      </a>
    </Pill>
  );
};

export const ProductTags = ({ tags, filter }: { tags?: string[] | undefined; filter?: TagFilter | undefined }) => {
  if (!tags) return null;
  if (!tags.length) return <small className="mt-2 block text-muted">No tags</small>;

  return (
    <ul role="list" aria-label="Tags" className="mt-2 flex list-none flex-wrap gap-1 p-0">
      {tags.map((tag) =>
        filter ? (
          // Above the cell's StretchedLink, which would otherwise take the click.
          <li key={tag} className="relative z-1 flex max-w-full">
            <TagLink tag={tag} filter={filter} />
          </li>
        ) : (
          // Not positioned (no `relative` or `z-*`), so the cell's StretchedLink stays on top and gets the click.
          <Pill key={tag} asChild size="small">
            <li dir="auto">{tag}</li>
          </Pill>
        ),
      )}
    </ul>
  );
};
