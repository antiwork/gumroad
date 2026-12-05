import { router } from "@inertiajs/react";
import * as React from "react";

import { searchOmnibarProducts, searchOmnibarSales } from "$app/data/omnibar";
import {
  buildOmnibarGroups,
  isSearchable,
  moveActiveId,
  nextActiveId,
  type OmnibarItem,
  type OmnibarAgent,
  type OmnibarResults,
  type OmnibarShortcut,
} from "$app/utils/omnibar";

import { type PageSearch } from "$app/components/PageSearch";
import { normalizeSearchQuery } from "$app/components/Search";

const SEARCH_DELAY_MS = 250;
// What a keydown reports while an input method is composing, in browsers that end the composition
// before the Enter that commits it.
export const isComposing = (event: KeyboardEvent) => event.isComposing || event.keyCode === 229;

const focusDestination = (subsection: boolean) => {
  const main = document.querySelector("main");
  if (!main || document.querySelector('[role="dialog"][data-state="open"]')) return;
  // Settings pages share a header. A panel or content heading names the selected subsection.
  const targets = Array.from(main.querySelectorAll<HTMLElement>('h1, h2, [role="tabpanel"]')).filter((element) => {
    if (element.closest("[inert]")) return false;
    const { height } = element.getBoundingClientRect();
    // Where the sidebar names the page its title is a pixel tall, and still the heading to land on.
    return element.matches("h1") ? height > 0 : height > 1;
  });
  const target =
    (subsection && targets.find((element) => element.matches('h2, [role="tabpanel"]'))) || targets[0] || main;
  target.tabIndex = -1;
  // The heading takes focus for screen readers and for the next Tab. It is not a control, so it shows no ring.
  target.classList.add("outline-none");
  target.focus();
};

const visit = (href: string, newTab: boolean, onSuccess?: () => void) => {
  const callbacks = onSuccess ? { onSuccess } : {};
  const url = new URL(href, window.location.href);
  if (newTab) window.open(href, "_blank", "noopener");
  else if (url.origin !== window.location.origin) window.location.assign(href);
  else if (url.pathname === window.location.pathname && url.searchParams.has("tab")) {
    router.push({ url: href, preserveState: true, preserveScroll: true, ...callbacks });
  } else router.visit(href, callbacks);
};

export type PanelProps = {
  query: string;
  setQuery: (value: string) => void;
  onClose: () => void;
  pages: OmnibarShortcut[];
  actions: OmnibarShortcut[];
  pageSearch?: PageSearch | null;
  agents?: OmnibarAgent[];
};

export const useOmnibarResults = ({
  query,
  setQuery,
  onClose,
  pages,
  actions,
  pageSearch,
  agents = [],
  legacy = false,
  open = true,
}: PanelProps & { legacy?: boolean; open?: boolean }) => {
  const [firstAgent] = agents;
  const fieldLabel = firstAgent
    ? `Search products, sales and pages, or ask ${firstAgent.name}`
    : "Search products, sales and pages";
  const [search, setSearch] = React.useState<OmnibarResults & { query: string }>({ query: "" });
  const [activeId, setActiveId] = React.useState<string | null>(null);
  // Enter pressed before any row exists opens the first one that arrives.
  const pendingEnter = React.useRef(false);
  const uid = React.useId();
  const listId = `${uid}-list`;
  const optionId = (id: string) => `${uid}-${id}`;

  const trimmed = query.trim();
  const searchable = isSearchable(query);
  // Results for an earlier query say nothing about this one.
  const results: OmnibarResults = search.query === trimmed ? search : {};
  const searching = searchable && (results.products === undefined || results.sales === undefined);

  React.useEffect(() => {
    if (!searchable) return;
    const controller = new AbortController();
    const settle = (group: OmnibarResults) => {
      if (controller.signal.aborted) return;
      setSearch((previous) => ({ ...(previous.query === trimmed ? previous : { query: trimmed }), ...group }));
    };
    const timeout = window.setTimeout(() => {
      // Two requests, so a slow sales index never holds back the products.
      void searchOmnibarProducts(trimmed, controller.signal).then(
        (products) => settle({ products }),
        () => settle({ products: null }),
      );
      void searchOmnibarSales(trimmed, controller.signal).then(
        (sales) => settle({ sales }),
        () => settle({ sales: null }),
      );
    }, SEARCH_DELAY_MS);
    return () => {
      window.clearTimeout(timeout);
      controller.abort();
    };
  }, [searchable, trimmed]);

  const groups = React.useMemo(
    () =>
      buildOmnibarGroups({
        rankDestinations: !legacy,
        query,
        pages,
        actions,
        results,
        searchLinks: {
          sales: (value) => Routes.customers_path({ query: value }),
          products: (value) => Routes.products_path({ query: value }),
        },
        pageSearch: pageSearch
          ? { label: pageSearch.label, onSearch: pageSearch.onSearch, active: pageSearch.value !== "" }
          : null,
        agents,
      }),
    [legacy, query, pages, actions, results.products, results.sales, pageSearch, agents],
  );
  const items = groups.flatMap((group) => group.items);
  const activeItemId = nextActiveId(items, activeId);

  const select = (item: OmnibarItem, newTab = false) => {
    // A row that filters the page being viewed has nowhere to go, in this tab or a new one.
    if (!newTab || item.stay) {
      item.onSelect?.();
      onClose();
    }
    if (item.stay) {
      if (!legacy) requestAnimationFrame(() => focusDestination(false));
    } else {
      visit(
        item.href,
        newTab || item.external === true,
        legacy ? undefined : () => focusDestination(item.kind === "page" && !!item.detail),
      );
    }
  };

  React.useEffect(() => {
    if (activeItemId) document.getElementById(optionId(activeItemId))?.scrollIntoView({ block: "nearest" });
  }, [activeItemId]);

  React.useEffect(() => {
    if (!open) {
      pendingEnter.current = false;
      setActiveId(null);
      return;
    }
    if (!pendingEnter.current) return;
    const [first] = items;
    if (first) select(first);
    if (first || !searching) pendingEnter.current = false;
  });

  const found = (results.products?.length ?? 0) + (results.sales?.length ?? 0);
  const note = !searchable
    ? items.length === 0
      ? "Keep typing to search your products and sales."
      : null
    : searching
      ? null
      : results.products === null && results.sales === null
        ? "Couldn't search your products and sales. You can still jump to a page."
        : results.sales === null
          ? "Sales can't be searched right now. Products and pages still can."
          : results.products === null
            ? "Products can't be searched right now. Sales and pages still can."
            : found === 0 && (legacy || !items.some((item) => item.kind === "page"))
              ? `No products or sales match “${trimmed}”.`
              : null;

  const optionProps = (item: OmnibarItem) => ({
    id: optionId(item.id),
    role: "option",
    "aria-selected": item.id === activeItemId,
    tabIndex: -1,
    href: item.href,
    onClick: (event: React.MouseEvent<HTMLAnchorElement>) => {
      if (!item.stay && (event.metaKey || event.ctrlKey || event.shiftKey || event.button !== 0)) return;
      event.preventDefault();
      select(item);
    },
    onMouseMove: () => setActiveId(item.id),
  });
  const inputProps = {
    type: "text",
    role: "combobox",
    "aria-label": fieldLabel,
    "aria-autocomplete": "list" as const,
    "aria-activedescendant": activeItemId ? optionId(activeItemId) : undefined,
    autoComplete: "off",
    value: query,
    onChange: (event: React.ChangeEvent<HTMLInputElement>) => {
      pendingEnter.current = false;
      setQuery(normalizeSearchQuery(event.target.value));
    },
    onKeyDown: (event: React.KeyboardEvent<HTMLInputElement>) => {
      // Enter and the arrows belong to an input method while it is composing.
      if (isComposing(event.nativeEvent)) return;
      if (event.key === "ArrowDown" || event.key === "ArrowUp") {
        event.preventDefault();
        setActiveId(moveActiveId(items, activeItemId, event.key === "ArrowDown" ? 1 : -1));
      } else if (event.key === "Enter") {
        event.preventDefault();
        const item = items.find(({ id }) => id === activeItemId);
        if (item) select(item, event.metaKey || event.ctrlKey);
        else pendingEnter.current = searching;
      }
    },
  };
  return { uid, listId, fieldLabel, searching, groups, items, activeItemId, note, inputProps, optionProps };
};
