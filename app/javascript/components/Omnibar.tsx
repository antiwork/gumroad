import {
  ArchiveAlt,
  ArrowRight,
  MessageBubble,
  Plus,
  Search as SearchIcon,
  User as UserIcon,
  X,
} from "@boxicons/react";
import { router } from "@inertiajs/react";
import * as Dialog from "@radix-ui/react-dialog";
import * as React from "react";

import { searchOmnibarProducts, searchOmnibarSales } from "$app/data/omnibar";
import { classNames } from "$app/utils/classNames";
import {
  buildOmnibarGroups,
  isSearchable,
  moveActiveId,
  nextActiveId,
  type OmnibarAgent,
  type OmnibarItem,
  type OmnibarItemKind,
  type OmnibarResults,
  type OmnibarShortcut,
} from "$app/utils/omnibar";

import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { type PageSearch } from "$app/components/PageSearch";
import { normalizeSearchQuery } from "$app/components/Search";
import { Input } from "$app/components/ui/Input";
import { InputGroup } from "$app/components/ui/InputGroup";

const SEARCH_DELAY_MS = 250;
// What a keydown reports while an input method is composing, in browsers that end the composition
// before the Enter that commits it.
const IME_KEY_CODE = 229;

// The layouts add this class from the request's user agent, so it is right on the first render.
const isMac = () => typeof document !== "undefined" && document.body.classList.contains("mac");

// Off a Mac, Ctrl does not switch a Cyrillic or Greek layout to Latin, so the K key reports its
// own letter. The physical key stands in then, and only then: on Dvorak the printed K still wins.
const isKKey = (event: KeyboardEvent) => {
  const key = typeof event.key === "string" ? event.key : "";
  return key.toLowerCase() === "k" || (event.code === "KeyK" && !/^[a-z]$/iu.test(key));
};

export const useOmnibar = () => {
  const [open, setOpen] = React.useState(false);
  const [query, setQuery] = React.useState("");
  const show = React.useCallback(() => setOpen(true), []);
  const hide = React.useCallback(() => setOpen(false), []);
  React.useEffect(() => {
    if (!open) setQuery("");
  }, [open]);

  React.useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (!isKKey(event) || event.altKey || event.shiftKey) return;
      // Ctrl+K on a Mac deletes to the end of the line in every text field, so only ⌘K opens there.
      if (isMac() ? !event.metaKey || event.ctrlKey : !event.ctrlKey || event.metaKey) return;
      event.preventDefault();
      if (event.repeat) return;
      setOpen((previous) => !previous);
    };
    document.addEventListener("keydown", onKeyDown);
    return () => document.removeEventListener("keydown", onKeyDown);
  }, []);

  return { open, show, hide, query, setQuery };
};

const useOmnibarShortcut = () => {
  const [shortcut, setShortcut] = React.useState<{ label: string; keys: string } | null>(null);
  React.useEffect(() => {
    // A touch-only device has no keyboard to press the shortcut on.
    const hasKeyboard = typeof window.matchMedia !== "function" || window.matchMedia("(any-hover: hover)").matches;
    setShortcut(
      !hasKeyboard ? null : isMac() ? { label: "⌘K", keys: "Meta+K" } : { label: "Ctrl+K", keys: "Control+K" },
    );
  }, []);
  return shortcut;
};

const focusRing = "focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-current";
/** "field" looks like a search field and is placed by `className`; "icon" is the phone header's button. */
export const OmnibarTrigger = ({
  variant,
  onOpen,
  className,
  canAsk = false,
}: {
  variant: "field" | "icon";
  onOpen: () => void;
  className?: string;
  // With an assistant connected the bar takes questions too, and says so.
  canAsk?: boolean;
}) => {
  const shortcut = useOmnibarShortcut();

  const label = canAsk ? "Search or ask" : "Search";
  if (variant === "icon") {
    return (
      <button
        type="button"
        // The padding takes the target past 24px; the matching margin keeps the header's layout.
        className={classNames("-m-1 cursor-pointer rounded p-1 all-unset", focusRing, className)}
        aria-label={label}
        title={label}
        aria-haspopup="dialog"
        onClick={onOpen}
      >
        <SearchIcon className="size-5" aria-hidden />
      </button>
    );
  }

  return (
    <button
      type="button"
      className={classNames(
        "box-border flex min-w-0 cursor-pointer items-center gap-2 rounded border border-white/50 px-4 py-2 text-left all-unset hover:border-white dark:border-foreground/50 dark:hover:border-foreground",
        focusRing,
        className,
      )}
      aria-haspopup="dialog"
      aria-keyshortcuts={shortcut?.keys}
      onClick={onOpen}
    >
      <SearchIcon className="size-5 shrink-0" aria-hidden />
      <span className="flex-1 truncate">{label}</span>
      {shortcut ? (
        <kbd className="rounded bg-white/10 px-1.5 font-[inherit] text-sm whitespace-nowrap" aria-hidden>
          {shortcut.label}
        </kbd>
      ) : null}
    </button>
  );
};

const KindIcon = ({ kind }: { kind: OmnibarItemKind }) => {
  const Icon = {
    page: ArrowRight,
    action: Plus,
    product: ArchiveAlt,
    sale: UserIcon,
    search: SearchIcon,
    ask: MessageBubble,
  }[kind];
  return <Icon className="mx-0.5 size-4 shrink-0 text-foreground/70" aria-hidden />;
};

const visit = (href: string, newTab: boolean) => {
  const url = new URL(href, window.location.href);
  if (newTab) window.open(href, "_blank", "noopener");
  else if (url.origin !== window.location.origin) window.location.assign(href);
  else if (url.pathname === window.location.pathname && url.searchParams.has("tab")) {
    router.push({ url: href, preserveState: true, preserveScroll: true });
  } else router.visit(href);
};

type PanelProps = {
  query: string;
  setQuery: (value: string) => void;
  onClose: () => void;
  pages: OmnibarShortcut[];
  actions: OmnibarShortcut[];
  pageSearch?: PageSearch | null;
  agents?: OmnibarAgent[];
};

type HeaderField = {
  open: boolean;
  onOpen: () => void;
  inputRef: React.RefObject<HTMLInputElement>;
};

const OmnibarPanel = ({
  onClose,
  pages,
  actions,
  pageSearch,
  agents = [],
  header,
  query,
  setQuery,
}: PanelProps & { header?: HeaderField }) => {
  const open = header?.open ?? true;
  const shortcut = useOmnibarShortcut();
  const [firstAgent] = agents;
  const fieldLabel = firstAgent
    ? `Search products, sales and pages, or ask ${firstAgent.name}`
    : "Search products, sales and pages";
  const placeholder = firstAgent ? "Search or ask" : "Search dashboard";
  const [search, setSearch] = React.useState<OmnibarResults & { query: string }>({ query: "" });
  const [activeId, setActiveId] = React.useState<string | null>(null);
  // Enter pressed before any row exists opens the first one that arrives.
  const pendingEnter = React.useRef(false);
  const uid = React.useId();
  const listId = `${uid}-list`;
  const optionId = (id: string) => `${uid}-${id}`;

  const trimmed = query.trim();
  const searchable = open && isSearchable(query);
  // Results for an earlier query say nothing about this one.
  const results: OmnibarResults = search.query === trimmed ? search : {};
  const searching = searchable && (results.products === undefined || results.sales === undefined);

  React.useEffect(() => {
    if (open) return;
    pendingEnter.current = false;
    setActiveId(null);
    setSearch((previous) => (previous.query ? { query: "" } : previous));
  }, [open]);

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
      open
        ? buildOmnibarGroups({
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
          })
        : [],
    [open, query, pages, actions, results.products, results.sales, pageSearch, agents],
  );
  const items = groups.flatMap((group) => group.items);
  const activeItemId = nextActiveId(items, activeId);

  const select = (item: OmnibarItem, newTab = false) => {
    // A row that filters the page being viewed has nowhere to go, in this tab or a new one.
    if (!newTab || item.stay) {
      item.onSelect?.();
      onClose();
    }
    if (!item.stay) visit(item.href, newTab || item.external === true);
  };

  React.useEffect(() => {
    if (activeItemId) document.getElementById(optionId(activeItemId))?.scrollIntoView({ block: "nearest" });
  }, [activeItemId]);

  React.useEffect(() => {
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
            : found === 0 && !items.some((item) => item.kind === "page")
              ? `No products or sales match “${trimmed}”.`
              : null;

  return (
    <>
      <div
        className={classNames(
          "flex h-12 shrink-0 items-center",
          header ? "h-[calc(3rem-2px)]" : "border-b-2 border-transparent has-[input:focus-visible]:border-foreground",
        )}
      >
        <InputGroup
          className="h-full min-h-0 min-w-0 flex-1 cursor-text rounded-none border-0 bg-transparent pr-0 focus-within:outline-none"
          onClick={
            header
              ? () => {
                  header.inputRef.current?.focus();
                  header.onOpen();
                }
              : undefined
          }
        >
          <label htmlFor={uid} aria-hidden className="flex shrink-0 cursor-text">
            {searching ? <LoadingSpinner className="size-5" /> : <SearchIcon className="size-5 text-muted" />}
          </label>
          <Input
            id={uid}
            ref={header?.inputRef}
            className="mr-0 h-full min-w-0 py-0 pr-0 placeholder:text-foreground/65 focus:outline-none"
            aria-keyshortcuts={header ? shortcut?.keys : undefined}
            type="text"
            role="combobox"
            aria-label={fieldLabel}
            aria-expanded={header ? open : items.length > 0}
            aria-controls={open ? listId : undefined}
            aria-autocomplete="list"
            aria-activedescendant={activeItemId ? optionId(activeItemId) : undefined}
            autoComplete="off"
            placeholder={placeholder}
            value={query}
            onChange={(event) => {
              if (!open) header?.onOpen();
              pendingEnter.current = false;
              setQuery(normalizeSearchQuery(event.target.value));
            }}
            onKeyDown={(event) => {
              // Enter and the arrows belong to an input method while it is composing.
              if (event.nativeEvent.isComposing || event.nativeEvent.keyCode === IME_KEY_CODE) return;
              if (event.key === "ArrowDown" || event.key === "ArrowUp") {
                event.preventDefault();
                if (open) setActiveId(moveActiveId(items, activeItemId, event.key === "ArrowDown" ? 1 : -1));
                else header?.onOpen();
              } else if (event.key === "Enter") {
                event.preventDefault();
                if (!open) {
                  header?.onOpen();
                  return;
                }
                const item = items.find(({ id }) => id === activeItemId);
                if (item) select(item, event.metaKey || event.ctrlKey);
                else pendingEnter.current = searching;
              }
            }}
          />
        </InputGroup>
        {open ? (
          <button
            type="button"
            className={classNames(
              "grid h-full w-12 shrink-0 cursor-pointer place-items-center rounded text-foreground/70 all-unset hover:bg-active-bg hover:text-foreground",
              focusRing,
              "focus-visible:-outline-offset-2",
            )}
            aria-label="Close"
            onClick={() => {
              header?.inputRef.current?.focus();
              onClose();
            }}
          >
            <X className="size-4" aria-hidden />
          </button>
        ) : (
          <label
            htmlFor={uid}
            className="grid h-full w-12 shrink-0 cursor-text place-items-center"
            onClick={header?.onOpen}
          >
            {shortcut ? (
              <kbd
                aria-hidden
                className="rounded bg-active-bg px-1.5 font-[inherit] text-sm whitespace-nowrap text-foreground/70"
              >
                {shortcut.label}
              </kbd>
            ) : null}
          </label>
        )}
      </div>
      {open ? (
        <>
          <div className="min-h-0 flex-1 overflow-y-auto overscroll-contain border-t border-foreground/20 p-2">
            <div id={listId} role="listbox" aria-label="Results" className="grid gap-3">
              {groups.map((group, index) => {
                const headingId = `${uid}-group-${index}`;
                return (
                  <div key={group.title} role="group" aria-labelledby={headingId} className="grid">
                    <div
                      id={headingId}
                      role="presentation"
                      className="px-2 pt-1 pb-0.5 text-sm font-medium text-foreground/70"
                    >
                      {group.title}
                    </div>
                    {group.items.map((item) => {
                      const active = item.id === activeItemId;
                      return (
                        <a
                          key={item.id}
                          id={optionId(item.id)}
                          role="option"
                          aria-selected={active}
                          // Focus stays in the field; the rows are reached with the arrow keys.
                          tabIndex={-1}
                          href={item.href}
                          onClick={(event) => {
                            // A modified or middle click is the browser's own "open in a new tab".
                            if (!item.stay && (event.metaKey || event.ctrlKey || event.shiftKey || event.button !== 0))
                              return;
                            event.preventDefault();
                            select(item);
                          }}
                          onMouseMove={() => setActiveId(item.id)}
                          className={classNames(
                            "relative flex min-h-11 items-center gap-2 rounded px-2 py-2 leading-snug no-underline sm:min-h-10",
                            active &&
                              "bg-active-bg before:absolute before:inset-y-2 before:left-0 before:w-0.5 before:rounded-full before:bg-foreground forced-colors:outline-1 forced-colors:-outline-offset-1",
                          )}
                        >
                          <KindIcon kind={item.kind} />
                          <span
                            className={classNames(
                              "flex min-w-0 flex-1 flex-col",
                              item.kind === "page" && "flex-row items-baseline gap-2",
                            )}
                          >
                            <span className="line-clamp-2 min-w-0 flex-1 wrap-anywhere" title={item.title}>
                              {item.title}
                            </span>
                            {item.detail ? (
                              <span
                                className={classNames(
                                  "min-w-0 text-sm text-foreground/70",
                                  item.kind === "page" ? "max-w-1/2 truncate" : "line-clamp-2 wrap-anywhere",
                                )}
                                title={item.detail}
                              >
                                {item.detail}
                              </span>
                            ) : null}
                          </span>
                        </a>
                      );
                    })}
                  </div>
                );
              })}
            </div>
            {/* One live region: a note is shown, a bare result count is only announced. */}
            <p
              role="status"
              className={note || (searching && items.length === 0) ? "px-2 py-3 text-sm text-foreground/70" : "sr-only"}
            >
              {searching ? "Searching" : (note ?? `${items.length} ${items.length === 1 ? "result" : "results"}`)}
            </p>
          </div>
          {shortcut ? (
            <div
              aria-hidden
              className="hidden flex-wrap items-center gap-x-4 bg-body px-4 py-2 text-sm text-foreground/70 sm:flex"
            >
              {items.length > 0 ? (
                <>
                  <span>
                    <kbd className="font-[inherit]">↑↓</kbd> Move
                  </span>
                  <span>
                    <kbd className="font-[inherit]">↵</kbd> Open
                  </span>
                </>
              ) : null}
              <span>
                <kbd className="font-[inherit]">Esc</kbd> Close
              </span>
            </div>
          ) : null}
        </>
      ) : null}
    </>
  );
};

export const OmnibarHeader = ({
  open,
  onOpen,
  onClose,
  ...panel
}: PanelProps & { open: boolean; onOpen: () => void }) => {
  const shell = React.useRef<HTMLDivElement>(null);
  const inputRef = React.useRef<HTMLInputElement>(null);
  const returnFocus = React.useRef<HTMLElement | null>(null);

  React.useLayoutEffect(() => {
    if (open) {
      const focused = document.activeElement;
      returnFocus.current = focused instanceof HTMLElement && !shell.current?.contains(focused) ? focused : null;
      inputRef.current?.focus();
    } else {
      returnFocus.current?.focus();
      returnFocus.current = null;
    }
  }, [open]);

  React.useEffect(() => {
    if (!open) return;
    const dismissOutside = (event: Event) => {
      if (event.target instanceof Node && !shell.current?.contains(event.target)) {
        returnFocus.current = null;
        onClose();
      }
    };
    document.addEventListener("pointerdown", dismissOutside, true);
    document.addEventListener("focusin", dismissOutside);
    return () => {
      document.removeEventListener("pointerdown", dismissOutside, true);
      document.removeEventListener("focusin", dismissOutside);
    };
  }, [open, onClose]);

  return (
    <div className="relative h-12 min-w-0">
      <div
        ref={shell}
        className={classNames(
          "absolute inset-x-0 top-0 flex flex-col overflow-hidden rounded border border-border bg-background text-foreground focus-within:outline-2 focus-within:outline-indicator dark:border-foreground/60",
          open && "z-50 max-h-[min(70dvh,calc(100dvh-2rem))] shadow dark:shadow-none",
        )}
        onKeyDown={(event) => {
          if (
            open &&
            event.key === "Escape" &&
            !event.nativeEvent.isComposing &&
            event.nativeEvent.keyCode !== IME_KEY_CODE
          ) {
            event.preventDefault();
            event.stopPropagation();
            inputRef.current?.focus();
            onClose();
          }
        }}
      >
        <OmnibarPanel header={{ open, onOpen, inputRef }} onClose={onClose} {...panel} />
      </div>
    </div>
  );
};

export const OmnibarDialog = ({ open, onClose, ...panel }: PanelProps & { open: boolean }) => {
  // The bar opens from a plain button or a shortcut, so the dialog has no trigger to return to.
  const returnFocus = React.useRef<HTMLElement | null>(null);

  return (
    <Dialog.Root open={open} onOpenChange={(next) => (next ? undefined : onClose())}>
      <Dialog.Portal>
        <Dialog.Overlay className="fixed inset-0 z-50 bg-backdrop" />
        <Dialog.Content
          aria-describedby={undefined}
          className="fixed inset-x-0 top-0 z-51 mx-auto flex max-h-dvh w-full flex-col border-b border-border bg-background text-foreground sm:top-[10vh] sm:max-h-[70vh] sm:max-w-xl sm:rounded sm:border sm:shadow-lg dark:shadow-none"
          onOpenAutoFocus={() => {
            returnFocus.current = document.activeElement instanceof HTMLElement ? document.activeElement : null;
          }}
          onCloseAutoFocus={(event) => {
            event.preventDefault();
            returnFocus.current?.focus();
          }}
        >
          <Dialog.Title className="sr-only">Search</Dialog.Title>
          <OmnibarPanel onClose={onClose} {...panel} />
        </Dialog.Content>
      </Dialog.Portal>
    </Dialog.Root>
  );
};
