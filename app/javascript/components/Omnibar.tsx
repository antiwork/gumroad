import {
  ArchiveAlt,
  ArrowRight,
  MessageBubble,
  Microphone,
  Plus,
  Search as SearchIcon,
  User as UserIcon,
  X,
} from "@boxicons/react";
import * as Dialog from "@radix-ui/react-dialog";
import * as React from "react";

import { classNames } from "$app/utils/classNames";
import { isDictationSupported, useDictation } from "$app/utils/dictation";
import { type OmnibarItemKind } from "$app/utils/omnibar";

import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { normalizeSearchQuery } from "$app/components/Search";
import { Input } from "$app/components/ui/Input";
import { InputGroup } from "$app/components/ui/InputGroup";
import { isComposing, type PanelProps, useOmnibarResults } from "$app/components/useOmnibarResults";

// The layouts add this class from the request's user agent, so it is right on the first render.
const isMac = () => typeof document !== "undefined" && document.body.classList.contains("mac");

// Off a Mac, Ctrl does not switch a Cyrillic or Greek layout to Latin, so the K key reports its
// own letter. The physical key stands in then, and only then: on Dvorak the printed K still wins.
const isKKey = (event: KeyboardEvent) => {
  const key = typeof event.key === "string" ? event.key : "";
  return key.toLowerCase() === "k" || (event.code === "KeyK" && !/^[a-z]$/iu.test(key));
};

export const useOmnibar = (toggleShortcut = true) => {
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
      setOpen((previous) => !toggleShortcut || !previous);
    };
    document.addEventListener("keydown", onKeyDown);
    return () => document.removeEventListener("keydown", onKeyDown);
  }, [toggleShortcut]);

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
    <div
      className={classNames(
        "box-border items-stretch rounded border border-white/50 hover:border-white dark:border-foreground/50 dark:hover:border-foreground",
        className,
      )}
    >
      <button
        type="button"
        className={classNames(
          "box-border flex min-w-0 flex-1 cursor-pointer items-center gap-2 rounded px-3 py-2 text-left all-unset",
          focusRing,
        )}
        aria-haspopup="dialog"
        aria-keyshortcuts={shortcut?.keys}
        onClick={onOpen}
      >
        <SearchIcon className="size-5 shrink-0" aria-hidden />
        <span className="flex-1 truncate">{label}</span>
        {shortcut ? (
          <kbd className="font-[inherit] text-sm whitespace-nowrap" aria-hidden>
            {shortcut.label}
          </kbd>
        ) : null}
      </button>
    </div>
  );
};

const KindIcon = ({
  kind,
  className = "mx-0.5 size-4 shrink-0 text-foreground/70",
}: {
  kind: OmnibarItemKind;
  className?: string;
}) => {
  const Icon = {
    page: ArrowRight,
    action: Plus,
    product: ArchiveAlt,
    sale: UserIcon,
    search: SearchIcon,
    ask: MessageBubble,
  }[kind];
  return <Icon className={className} aria-hidden />;
};

type HeaderField = {
  open: boolean;
  onOpen: () => void;
  inputRef: React.RefObject<HTMLInputElement>;
};

const OmnibarPanel = ({ header, ...props }: PanelProps & { header?: HeaderField }) => {
  const open = header?.open ?? true;
  const shortcut = useOmnibarShortcut();
  const placeholder = props.agents?.length ? "Search or ask" : "Search dashboard";
  const { onClose } = props;
  const { uid, listId, searching, groups, items, activeItemId, note, inputProps, optionProps } = useOmnibarResults({
    ...props,
    open,
    onOpen: header?.onOpen,
  });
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
            {...inputProps}
            aria-expanded={header ? open : items.length > 0}
            aria-controls={open ? listId : undefined}
            placeholder={placeholder}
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
                          {...optionProps(item)}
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
          if (open && event.key === "Escape" && !isComposing(event)) {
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

const SidebarPanel = (props: PanelProps) => {
  const { uid, listId, fieldLabel, searching, groups, items, activeItemId, note, inputProps, optionProps } =
    useOmnibarResults({ ...props, open: true, sidebar: true });
  const inputRef = React.useRef<HTMLInputElement>(null);
  const dictation = useDictation((text) => props.setQuery(normalizeSearchQuery(text)));
  const canDictate = React.useMemo(isDictationSupported, []);
  return (
    <>
      <div className="flex items-center gap-2 border-b border-border p-2">
        <InputGroup className="-outline-offset-2">
          {searching ? (
            <LoadingSpinner className="size-5" aria-label="Searching" />
          ) : (
            <SearchIcon className="size-5 shrink-0 text-muted" aria-hidden />
          )}
          <Input
            ref={inputRef}
            {...inputProps}
            aria-expanded={items.length > 0}
            aria-controls={listId}
            placeholder={dictation.listening ? "Listening…" : fieldLabel}
          />
        </InputGroup>
        {canDictate ? (
          <button
            type="button"
            aria-label="Dictate"
            aria-pressed={dictation.listening}
            className={classNames(
              "cursor-pointer rounded p-2 all-unset",
              focusRing,
              // Filled while listening, so the state does not rest on colour alone.
              dictation.listening && "bg-foreground text-background",
            )}
            onClick={() => {
              if (dictation.listening) dictation.stop();
              else dictation.start();
              inputRef.current?.focus();
            }}
          >
            <Microphone className="size-5" aria-hidden />
          </button>
        ) : null}
        <Dialog.Close className={classNames("cursor-pointer rounded p-2 all-unset", focusRing)} aria-label="Close">
          <X className="size-5" />
        </Dialog.Close>
      </div>
      <div className="min-h-0 flex-1 overflow-y-auto p-2">
        <div id={listId} role="listbox" aria-label="Results">
          {groups.map((group, index) => {
            const headingId = `${uid}-group-${index}`;
            return (
              <div key={group.title} role="group" aria-labelledby={headingId} className="grid">
                <div id={headingId} role="presentation" className="px-3 pt-3 pb-1 text-sm font-bold">
                  {group.title}
                </div>
                {group.items.map((item) => {
                  const active = item.id === activeItemId;
                  return (
                    <a
                      key={item.id}
                      {...optionProps(item)}
                      className={classNames(
                        "flex items-center gap-3 rounded px-3 py-2 no-underline",
                        // The outline marks the row without relying on the tint's 1.2:1 against the surface.
                        active && "bg-active-bg outline-1 -outline-offset-1 outline-foreground",
                      )}
                    >
                      <KindIcon kind={item.kind} className="size-5 shrink-0 text-muted" />
                      {/* Stacked on a phone, so the buyer and the product each get the row's width. */}
                      <span className="flex min-w-0 flex-1 flex-col sm:flex-row sm:items-center sm:gap-3">
                        <span className="min-w-0 truncate sm:flex-1">{item.title}</span>
                        {item.detail ? (
                          <span className="min-w-0 truncate text-sm sm:max-w-1/2">{item.detail}</span>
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
        <p role="status" className={note ? "px-3 py-3 text-sm" : "sr-only"}>
          {searching ? "Searching" : (note ?? `${items.length} ${items.length === 1 ? "result" : "results"}`)}
        </p>
        {dictation.error ? (
          <p role="alert" className="px-3 py-3 text-sm">
            {dictation.error === "blocked"
              ? "The microphone is blocked for this site. Allow it in your browser to search by voice."
              : "Couldn't hear that. Try the microphone again, or type."}
          </p>
        ) : null}
      </div>
      <div aria-hidden className="hidden gap-4 border-t border-border px-4 py-2 text-sm sm:flex">
        <span>↑↓ to move</span>
        <span>↵ to open</span>
        <span>esc to close</span>
      </div>
    </>
  );
};

export const OmnibarDialog = ({
  open,
  onClose,
  sidebar = false,
  ...panel
}: PanelProps & { open: boolean; sidebar?: boolean }) => {
  // The bar opens from a plain button or a shortcut, so the dialog has no trigger to return to.
  const returnFocus = React.useRef<HTMLElement | null>(null);

  return (
    <Dialog.Root open={open} onOpenChange={(next) => (next ? undefined : onClose())}>
      <Dialog.Portal>
        <Dialog.Overlay className="fixed inset-0 z-50 bg-backdrop" />
        <Dialog.Content
          aria-describedby={undefined}
          className={classNames(
            "fixed inset-x-0 top-0 z-51 mx-auto flex max-h-dvh w-full flex-col border-b border-border bg-background text-foreground sm:top-[10vh] sm:max-h-[70vh] sm:max-w-xl sm:rounded sm:border sm:shadow-lg",
            !sidebar && "dark:shadow-none",
          )}
          onOpenAutoFocus={() => {
            returnFocus.current = document.activeElement instanceof HTMLElement ? document.activeElement : null;
          }}
          onCloseAutoFocus={(event) => {
            event.preventDefault();
            returnFocus.current?.focus();
          }}
        >
          <Dialog.Title className="sr-only">Search</Dialog.Title>
          {sidebar ? <SidebarPanel onClose={onClose} {...panel} /> : <OmnibarPanel onClose={onClose} {...panel} />}
        </Dialog.Content>
      </Dialog.Portal>
    </Dialog.Root>
  );
};
