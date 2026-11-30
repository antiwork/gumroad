import { ChevronDown } from "@boxicons/react";
import { Link } from "@inertiajs/react";
import * as React from "react";

import { classNames } from "$app/utils/classNames";

import { matchesCurrentPath, type NavItem } from "$app/components/client-components/Nav";
import { AccountPopover } from "$app/components/client-components/Nav/footer";
import { Logo } from "$app/components/Logo";
import { Popover, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { focusFirstMenuItem, Menu, MenuItem, moveMenuFocus } from "$app/components/ui/Menu";

const linkClasses = "flex shrink-0 items-center px-3 no-underline hover:text-accent";
// The row of links clips what does not fit, so its rings are drawn inside the link. On a
// PopoverTrigger, add outline-solid: the trigger's own outline-none would otherwise hide the ring.
const insetRing = "focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-current";
// The bar marks the current page without relying on the accent colour alone.
const currentClasses = "text-accent shadow-[inset_0_-0.125rem_0_var(--color-accent)]";

/**
 * Which of a one-line row's children did not fit. The row wraps and clips, so a child that did
 * not fit sits on a later line: no widths to add up, and it holds for any font or zoom.
 */
export const useWrappedChildren = (keys: string[]) => {
  const ref = React.useRef<HTMLDivElement>(null);
  const [wrapped, setWrapped] = React.useState<string[]>([]);
  // The width the row keeps free after its last visible child, which a neighbour can close up.
  const [slack, setSlack] = React.useState(0);
  const signature = keys.join("|");

  React.useLayoutEffect(() => {
    const row = ref.current;
    if (!row) return;
    const measure = () => {
      const children = [...row.children].filter((child): child is HTMLElement => child instanceof HTMLElement);
      const firstLine = children[0]?.offsetTop ?? 0;
      const next = children.filter((child) => child.offsetTop > firstLine).map((child) => child.dataset.key ?? "");
      setWrapped((previous) => (previous.join("|") === next.join("|") ? previous : next));
      const shown = children.filter((child) => child.offsetTop <= firstLine).at(-1);
      setSlack(
        shown && next.length > 0
          ? Math.max(0, Math.floor(row.getBoundingClientRect().right - shown.getBoundingClientRect().right))
          : 0,
      );
    };
    measure();
    if (typeof ResizeObserver === "undefined") return;
    const observer = new ResizeObserver(measure);
    observer.observe(row);
    return () => observer.disconnect();
  }, [signature]);

  return [ref, wrapped, slack] as const;
};

// The header's "Everything else". Its rows do not prefetch: a prefetched visit would never reach
// the server, which is what promotes a destination.
const MoreMenu = ({ items, pull }: { items: NavItem[]; pull: number }) => {
  const [open, setOpen] = React.useState(false);
  // The page being viewed can be in here, and the bar would then mark nothing.
  const holdsCurrent = items.some(matchesCurrentPath);

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger
        // A transform, not a margin: a margin would change the row's width and so what fits in it.
        style={pull > 0 ? { transform: `translateX(-${pull}px)` } : undefined}
        className={classNames(
          "gap-1",
          linkClasses,
          "h-full shrink-0",
          insetRing,
          "focus-visible:outline-solid",
          holdsCurrent && currentClasses,
        )}
      >
        More
        <ChevronDown className="size-5" aria-hidden />
      </PopoverTrigger>
      <PopoverContent
        className="p-0 dark:shadow-none"
        aria-label="More destinations"
        onOpenAutoFocus={focusFirstMenuItem}
        onKeyDown={moveMenuFocus}
      >
        <Menu className="border-0 shadow-none">
          {items.map((item) => (
            <MenuItem key={item.key} asChild>
              <Link
                href={item.href}
                aria-current={matchesCurrentPath(item) ? "page" : undefined}
                className="no-underline aria-[current=page]:font-bold"
                onClick={() => {
                  item.onClick?.();
                  setOpen(false);
                }}
              >
                {item.text}
              </Link>
            </MenuItem>
          ))}
        </Menu>
      </PopoverContent>
    </Popover>
  );
};

export const HeaderNav = ({
  links,
  more,
  homeHref,
  search,
}: {
  links: NavItem[];
  more: NavItem[];
  homeHref: string;
  search: React.ReactNode;
}) => {
  const [rowRef, wrapped, slack] = useWrappedChildren(links.map((item) => item.key));
  const menuItems = [...links.filter((item) => wrapped.includes(item.key)), ...more];
  return (
    <nav
      aria-label="Main"
      className="hidden h-16 shrink-0 items-center gap-8 bg-black px-8 text-white lg:flex dark:text-foreground"
    >
      <a href={homeHref} aria-label="Gumroad dashboard" className="flex shrink-0 items-center no-underline">
        <Logo className="text-xl" />
      </a>
      <div className="flex h-full min-w-0 flex-1 items-center">
        <div
          ref={rowRef}
          className="flex h-full min-w-0 flex-wrap overflow-hidden"
          // A clipped row can still be scrolled, by find-in-page for one, to its hidden lines.
          onScroll={(event) => {
            event.currentTarget.scrollTop = 0;
          }}
        >
          {links.map((item) => {
            const current = matchesCurrentPath(item);
            return (
              <Link
                key={item.key}
                data-key={item.key}
                href={item.href}
                prefetch="hover"
                aria-current={current ? "page" : undefined}
                {...(item.onClick && { onClick: item.onClick })}
                className={classNames(
                  linkClasses,
                  "h-full",
                  insetRing,
                  current && currentClasses,
                  // On a clipped line, so in More instead. Invisible, not unmounted: it is still measured.
                  wrapped.includes(item.key) && "invisible",
                )}
              >
                {item.text}
              </Link>
            );
          })}
        </div>
        {menuItems.length > 0 ? <MoreMenu items={menuItems} pull={slack} /> : null}
      </div>
      <div className="flex shrink-0 items-center gap-4">
        {search}
        <AccountPopover placement="header" />
      </div>
    </nav>
  );
};
