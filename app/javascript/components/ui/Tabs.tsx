import { ChevronLeft, ChevronRight } from "@boxicons/react";
import { Slot } from "@radix-ui/react-slot";
import { cva, type VariantProps } from "class-variance-authority";
import * as React from "react";
import { createPortal } from "react-dom";

import { classNames } from "$app/utils/classNames";
import { selectAdjacentRadio, useRadioGroupTabStop } from "$app/utils/radioGroupKeyboard";

import { TextTabsContext, useIsBelowWide } from "$app/components/HeaderNavContext";
import { usePageSlots } from "$app/components/PageSlots";

// Wide screens only: a phone keeps the pills, which are easier to tap. The negative margins cancel
// the page header's padding, so the selected tab's bar sits on the header's bottom border.
// Important throughout: these override the pill's own classes, which come later in the stylesheet.
const textTabsClasses = {
  row: "lg:-my-2! lg:gap-6!",
  stacked: "lg:-mb-8! lg:gap-6!",
  // In the phone's menu: a list, like the destinations under it.
  menu: "flex-col! gap-0! overflow-visible!",
};
const wideTextTab =
  "lg:rounded-none! lg:border-0! lg:bg-transparent! lg:px-0! lg:hover:shadow-[inset_0_-0.125rem_0_var(--color-border)]";
const textTabClasses = {
  row: classNames(wideTextTab, "lg:py-5!"),
  stacked: classNames(wideTextTab, "lg:pt-0! lg:pb-4!"),
  menu: "rounded-none! border-0! bg-transparent! px-6! py-4! text-inherit! hover:text-accent",
};
const selectedTextTabClasses = {
  row: "lg:font-bold lg:shadow-[inset_0_-0.125rem_0_currentColor]!",
  stacked: "lg:font-bold lg:shadow-[inset_0_-0.125rem_0_currentColor]!",
  // Bold and a bar as well as the accent, so the state does not rest on colour alone.
  menu: "font-bold text-accent! shadow-[inset_0.25rem_0_0_var(--color-accent)]",
};

const tabsVariants = cva("", {
  variants: {
    variant: {
      pills: "flex gap-3 overflow-x-auto",
      buttons: "grid gap-3 md:auto-cols-fr md:grid-flow-col",
    },
  },
  defaultVariants: {
    variant: "pills",
  },
});

const tabVariants = cva("", {
  variants: {
    variant: {
      pills: "shrink-0 rounded-full border-transparent px-3 py-2 hover:border-border",
      // A Button inside the tab sets the halo to the store's offset, but this lift wins while hovered.
      buttons:
        "flex items-start gap-3 rounded-sm border-border px-4 py-3 text-left transition-all not-active:hover:-translate-1 not-active:hover:shadow lift-halo not-active:hover:[--lift-halo-offset:var(--spacing)]",
    },
    active: {
      true: "bg-background",
      false: "",
    },
  },
  compoundVariants: [
    {
      variant: "pills",
      active: true,
      className: "border-border text-foreground",
    },
    {
      variant: "buttons",
      active: true,
      // The important modifier is required: Tab wraps Button via asChild, so both class strings are
      // joined and Button's `border-border` can otherwise win the CSS-order fight.
      className: "border-indicator! ring-1 ring-indicator",
    },
  ],
  defaultVariants: {
    variant: "pills",
    active: false,
  },
});

const TabVariantContext = React.createContext<"pills" | "buttons">("pills");

// A Mac or a phone keeps its scrollbar hidden until the row is already being dragged, so nothing says
// a pill row continues past its edge. These say it, one per side that still has tabs past it, and
// each one goes away once that side runs out.
const SCROLL_EDGE_TOLERANCE_PX = 1;
// A page less a sliver, so the tab at the edge of one page is not the only one carried onto the next.
const SCROLL_PAGE_RATIO = 0.8;
const NO_EDGES = { start: false, end: false };

const useScrollEdges = (listRef: React.RefObject<HTMLDivElement | null>, enabled: boolean) => {
  const [edges, setEdges] = React.useState(NO_EDGES);

  React.useEffect(() => {
    const list = listRef.current;
    if (!enabled || !list) {
      setEdges(NO_EDGES);
      return;
    }
    // A tab's own width changes when a web font loads or a label changes, and neither resizes the row.
    const update = () => {
      const start = list.scrollLeft > SCROLL_EDGE_TOLERANCE_PX;
      const end = list.scrollLeft < list.scrollWidth - list.clientWidth - SCROLL_EDGE_TOLERANCE_PX;
      setEdges((edges) => (edges.start === start && edges.end === end ? edges : { start, end }));
    };
    update();
    if ("fonts" in document) void document.fonts.ready.then(update);
    list.addEventListener("scroll", update, { passive: true });
    const observer = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(update);
    observer?.observe(list);
    [...list.children].forEach((child) => observer?.observe(child));
    return () => {
      list.removeEventListener("scroll", update);
      observer?.disconnect();
    };
  }, [enabled, listRef]);

  return edges;
};

// How far in from an edge the tabs dim, so a label ends in a soft edge under the button rather than
// a letter cut in half by it. The first stretch is fully clear: the button is drawn over it, so a
// label must not read underneath the circle.
const EDGE_CLEAR_REM = 1.75;
const EDGE_FADE_REM = 1.75;
const edgeMask = ({ start, end }: { start: boolean; end: boolean }) => {
  if (!start && !end) return undefined;
  const from = `${EDGE_CLEAR_REM}rem`;
  const to = `${EDGE_CLEAR_REM + EDGE_FADE_REM}rem`;
  if (start && end) {
    return `linear-gradient(to right, transparent ${from}, black ${to}, black calc(100% - ${to}), transparent calc(100% - ${from}))`;
  }
  return start
    ? `linear-gradient(to right, transparent ${from}, black ${to})`
    : `linear-gradient(to left, transparent ${from}, black ${to})`;
};

const ScrollEdgeButton = ({
  side,
  onClick,
}: {
  side: "start" | "end";
  onClick: React.MouseEventHandler<HTMLButtonElement>;
}) => (
  <button
    type="button"
    onClick={onClick}
    // Named, not only drawn: a bare chevron reads as decoration to a screen reader.
    aria-label={side === "start" ? "Scroll tabs left" : "Scroll tabs right"}
    className={classNames(
      // text-foreground, not the inherited colour: a button with no colour of its own takes the
      // browser's buttontext, which is white on a dark color-scheme while bg-background stays light.
      "absolute top-1/2 z-1 grid size-7 -translate-y-1/2 place-items-center rounded-full border border-border bg-background text-foreground",
      side === "start" ? "left-0" : "right-0",
    )}
  >
    {side === "start" ? <ChevronLeft className="size-4" /> : <ChevronRight className="size-4" />}
  </button>
);

interface TabsProps extends React.HTMLProps<HTMLDivElement>, VariantProps<typeof tabsVariants> {
  children: React.ReactNode;
}

export const Tabs = React.forwardRef<HTMLDivElement, TabsProps>(
  ({ children, className, variant, role, onKeyDown, style, ...props }, ref) => {
    const listRef = React.useRef<HTMLDivElement>(null);
    React.useImperativeHandle<HTMLDivElement | null, HTMLDivElement | null>(ref, () => listRef.current);

    // A pill row scrolls sideways on narrow screens, so a selected tab past the edge would load hidden.
    // Align again once web fonts load, because they widen the labels after the first layout.
    React.useEffect(() => {
      const align = () => {
        const list = listRef.current;
        const selected = list?.querySelector<HTMLElement>('[role="tab"][aria-selected="true"]');
        if (!list || !selected) return;
        const listRect = list.getBoundingClientRect();
        const tabRect = selected.getBoundingClientRect();
        if (tabRect.right > listRect.right) list.scrollLeft += Math.ceil(tabRect.right - listRect.right);
        else if (tabRect.left < listRect.left) list.scrollLeft -= Math.ceil(listRect.left - tabRect.left);
      };
      align();
      if ("fonts" in document) void document.fonts.ready.then(align);
    }, []);

    const textTabsContext = React.useContext(TextTabsContext);
    const { navTabs } = usePageSlots();
    const isBelowWide = useIsBelowWide();
    const inPageHeader = (variant ?? "pills") === "pills" ? textTabsContext : null;
    // A phone has no room for a row of tabs under the bar, so they join the menu.
    const textTabs = inPageHeader && isBelowWide && navTabs ? "menu" : inPageHeader;
    const isRadioGroup = role === "radiogroup";
    useRadioGroupTabStop(listRef, isRadioGroup);

    // Only the pill row scrolls sideways; the buttons variant is a grid and the menu is a vertical list.
    const scrollsSideways = (variant ?? "pills") === "pills" && textTabs !== "menu";
    const edges = useScrollEdges(listRef, scrollsSideways);
    const boxRef = React.useRef<HTMLDivElement>(null);
    // The side whose button the reader pressed, so the focus can be handed on when that button goes.
    const pressedSide = React.useRef<"start" | "end" | null>(null);
    const scrollByPage = (side: "start" | "end") => {
      const list = listRef.current;
      if (!list) return;
      pressedSide.current = side;
      const reducedMotion =
        typeof window.matchMedia === "function" && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
      list.scrollBy({
        left: Math.round(list.clientWidth * SCROLL_PAGE_RATIO) * (side === "end" ? 1 : -1),
        behavior: reducedMotion ? "auto" : "smooth",
      });
    };
    // Reaching that side takes its own button away, and a removed button hands the focus back to the
    // page body: a reader on the keyboard would start again from the top. Hand it to whatever is left.
    // The row scrolls in steps, so this waits until the pressed side has actually run out; a mid-scroll
    // pass where that button still exists keeps the press recorded.
    React.useEffect(() => {
      const pressed = pressedSide.current;
      if (!pressed || edges[pressed]) return;
      pressedSide.current = null;
      if (document.activeElement !== document.body) return;
      const next =
        boxRef.current?.querySelector<HTMLElement>('button[aria-label^="Scroll tabs"]') ??
        boxRef.current?.querySelector<HTMLElement>('[role="tab"][aria-selected="true"]');
      next?.focus();
    }, [edges]);

    const mask = scrollsSideways ? edgeMask(edges) : undefined;
    const list = (
      <div
        role={role ?? "tablist"}
        onKeyDown={
          isRadioGroup
            ? (event: React.KeyboardEvent<HTMLDivElement>) => {
                onKeyDown?.(event);
                selectAdjacentRadio(event);
              }
            : onKeyDown
        }
        className={classNames(tabsVariants({ variant }), textTabs && textTabsClasses[textTabs], className)}
        {...props}
        style={scrollsSideways ? { maskImage: mask, WebkitMaskImage: mask } : style}
        ref={listRef}
      >
        {children}
      </div>
    );
    const tabs = (
      <TabVariantContext.Provider value={variant ?? "pills"}>
        {scrollsSideways ? (
          // The wrapper takes the caller's layout box (and nothing else), so the chevrons can sit over
          // the row's own edge rather than take a tab's worth of room from it.
          <div ref={boxRef} className="relative min-w-0" style={style}>
            {list}
            {edges.start ? <ScrollEdgeButton side="start" onClick={() => scrollByPage("start")} /> : null}
            {edges.end ? <ScrollEdgeButton side="end" onClick={() => scrollByPage("end")} /> : null}
          </div>
        ) : (
          list
        )}
      </TabVariantContext.Provider>
    );
    return textTabs === "menu" && navTabs
      ? createPortal(<TextTabsContext.Provider value="menu">{tabs}</TextTabsContext.Provider>, navTabs)
      : tabs;
  },
);
Tabs.displayName = "Tabs";

export const TabIcon = ({ children }: { children: React.ReactNode }) => (
  <div className="flex shrink-0 items-center text-xl">{children}</div>
);

interface TabProps extends Omit<React.HTMLProps<HTMLAnchorElement>, "selected"> {
  children: React.ReactNode;
  asChild?: boolean;
  isSelected: boolean;
}

export const Tab = ({ children, isSelected, className, asChild, ...props }: TabProps) => {
  const variant = React.useContext(TabVariantContext);
  const textTabsContext = React.useContext(TextTabsContext);
  const textTab = variant === "pills" ? textTabsContext : null;
  const Component = asChild ? Slot : "a";

  return (
    <Component
      className={classNames(
        "border no-underline",
        tabVariants({ variant, active: isSelected }),
        textTab && textTabClasses[textTab],
        textTab && isSelected && selectedTextTabClasses[textTab],
        className,
      )}
      role="tab"
      aria-selected={isSelected}
      {...props}
    >
      {children}
    </Component>
  );
};
