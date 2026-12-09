// A row the sidebar lists under one of its links. `external` rows leave the dashboard in a new tab.
export type SubnavItem = { title: string; href: string; external?: true };

const withoutTrailingSlash = (path: string) => (path.length > 1 ? path.replace(/\/+$/u, "") : path);

/**
 * The row for the page at `location`, or null on a page none of them names. Rows that share a path
 * differ by query parameters; a location carrying none of those is the first such row, the path's
 * default view.
 */
export const currentSubnavItem = (items: SubnavItem[], location: URL): SubnavItem | null => {
  const path = withoutTrailingSlash(location.pathname);
  const onPath = items.flatMap((item) => {
    if (item.external) return [];
    const url = new URL(item.href, location.href);
    return url.origin === location.origin && withoutTrailingSlash(url.pathname) === path
      ? [{ item, params: Array.from(url.searchParams) }]
      : [];
  });
  const matching = onPath.filter(({ params }) =>
    params.every(([name, value]) => location.searchParams.get(name) === value),
  );
  const mostSpecific = matching.reduce<(typeof matching)[number] | undefined>(
    (best, candidate) => (!best || candidate.params.length > best.params.length ? candidate : best),
    undefined,
  );
  return (mostSpecific ?? onPath[0])?.item ?? null;
};

/** True when `href` is another view of the page being viewed, so the page can switch to it in place. */
export const isViewOfCurrentPage = (href: string, location: URL) => {
  const url = new URL(href, location.href);
  return (
    url.origin === location.origin &&
    withoutTrailingSlash(url.pathname) === withoutTrailingSlash(location.pathname) &&
    url.searchParams.has("tab")
  );
};
