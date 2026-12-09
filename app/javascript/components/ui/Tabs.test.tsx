// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { selectAdjacentRadio } from "$app/utils/radioGroupKeyboard";

import { Button } from "$app/components/Button";
import { Tab, Tabs } from "$app/components/ui/Tabs";

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
});

const rect = (left: number, right: number) => new DOMRect(left, 0, right - left, 0);

const RadioGroup = ({
  values,
  initial = null,
  disabled = [],
  onSelect,
}: {
  values: string[];
  initial?: string | null;
  disabled?: string[];
  onSelect?: () => void;
}) => {
  const [selected, setSelected] = React.useState(initial);
  return (
    <Tabs role="radiogroup" aria-label="Version">
      {values.map((value) => (
        <Tab key={value} isSelected={selected === value} asChild>
          <Button
            role="radio"
            aria-checked={selected === value}
            disabled={disabled.includes(value)}
            onClick={() => {
              onSelect?.();
              setSelected(value);
            }}
          >
            {value}
          </Button>
        </Tab>
      ))}
    </Tabs>
  );
};

const radio = (name: string) => screen.getByRole("radio", { name });
const tabIndexes = () => screen.getAllByRole("radio").map((element) => element.tabIndex);
const checked = (name: string) => radio(name).getAttribute("aria-checked");

describe("Tabs", () => {
  it("scrolls a selected tab past the right edge into view", () => {
    vi.spyOn(Element.prototype, "getBoundingClientRect").mockImplementation(function (this: Element) {
      if (this.getAttribute("role") === "tablist") return rect(0, 300);
      if (this.getAttribute("aria-selected") === "true") return rect(280, 400);
      return rect(0, 100);
    });

    render(
      <Tabs>
        <Tab isSelected={false}>All products</Tab>
        <Tab isSelected>Piracy reports</Tab>
      </Tabs>,
    );

    expect(screen.getByRole("tablist").scrollLeft).toBe(100);
  });

  it("leaves the row alone when the selected tab is already visible", () => {
    vi.spyOn(Element.prototype, "getBoundingClientRect").mockImplementation(function (this: Element) {
      if (this.getAttribute("role") === "tablist") return rect(0, 300);
      return rect(0, 100);
    });

    render(
      <Tabs>
        <Tab isSelected>All products</Tab>
      </Tabs>,
    );

    expect(screen.getByRole("tablist").scrollLeft).toBe(0);
  });
});

describe("Tabs radiogroup", () => {
  it("keeps one tab stop per group: the checked radio", () => {
    render(<RadioGroup values={["One", "Two", "Three"]} initial="Two" />);

    expect(tabIndexes()).toEqual([-1, 0, -1]);
  });

  it("falls back to the first radio when nothing is checked", () => {
    render(<RadioGroup values={["One", "Two", "Three"]} />);

    expect(tabIndexes()).toEqual([0, -1, -1]);
  });

  it("skips disabled radios when picking the tab stop", () => {
    render(<RadioGroup values={["One", "Two"]} disabled={["One"]} />);

    expect(tabIndexes()).toEqual([-1, 0]);
  });

  it("moves focus and selection with the arrow keys", () => {
    render(<RadioGroup values={["One", "Two", "Three"]} initial="One" />);

    fireEvent.keyDown(radio("One"), { key: "ArrowDown" });
    expect(document.activeElement).toBe(radio("Two"));
    expect(checked("Two")).toBe("true");
    expect(checked("One")).toBe("false");
    expect(tabIndexes()).toEqual([-1, 0, -1]);

    fireEvent.keyDown(radio("Two"), { key: "ArrowUp" });
    expect(document.activeElement).toBe(radio("One"));

    fireEvent.keyDown(radio("One"), { key: "ArrowRight" });
    expect(document.activeElement).toBe(radio("Two"));
  });

  it("wraps around the ends and jumps with Home and End", () => {
    render(<RadioGroup values={["One", "Two", "Three"]} initial="One" />);

    fireEvent.keyDown(radio("One"), { key: "ArrowLeft" });
    expect(document.activeElement).toBe(radio("Three"));

    fireEvent.keyDown(radio("Three"), { key: "Home" });
    expect(document.activeElement).toBe(radio("One"));

    fireEvent.keyDown(radio("One"), { key: "End" });
    expect(document.activeElement).toBe(radio("Three"));

    fireEvent.keyDown(radio("Three"), { key: "ArrowUp" });
    expect(document.activeElement).toBe(radio("Two"));
    expect(checked("Two")).toBe("true");
  });

  it("skips disabled radios while arrowing", () => {
    render(<RadioGroup values={["One", "Two", "Three"]} initial="One" disabled={["Two"]} />);

    fireEvent.keyDown(radio("One"), { key: "ArrowDown" });

    expect(document.activeElement).toBe(radio("Three"));
    expect(checked("Three")).toBe("true");
  });

  it("does not re-activate the radio the buyer is already on", () => {
    const onSelect = vi.fn();
    render(<RadioGroup values={["One", "Two"]} initial="One" onSelect={onSelect} />);

    fireEvent.keyDown(radio("One"), { key: "Home" });
    expect(onSelect).not.toHaveBeenCalled();

    fireEvent.keyDown(radio("One"), { key: "ArrowUp" });
    expect(onSelect).toHaveBeenCalledTimes(1);

    fireEvent.keyDown(radio("Two"), { key: "ArrowDown" });
    expect(onSelect).toHaveBeenCalledTimes(2);

    fireEvent.keyDown(radio("One"), { key: "End" });
    expect(onSelect).toHaveBeenCalledTimes(3);

    fireEvent.keyDown(radio("Two"), { key: "End" });
    expect(onSelect).toHaveBeenCalledTimes(3);
  });

  it("does not re-activate a native radio input that is already checked", () => {
    const onClick = vi.fn();
    render(
      <div role="radiogroup" onKeyDown={selectAdjacentRadio}>
        <input type="radio" role="radio" name="size" aria-label="Small" defaultChecked onClick={onClick} />
        <input type="radio" role="radio" name="size" aria-label="Large" />
      </div>,
    );

    fireEvent.keyDown(screen.getByRole("radio", { name: "Small" }), { key: "Home" });
    expect(onClick).not.toHaveBeenCalled();
  });

  it("leaves Alt, Ctrl and Meta arrow shortcuts to the browser", () => {
    render(<RadioGroup values={["One", "Two"]} initial="One" />);
    radio("One").focus();

    for (const modifier of ["altKey", "ctrlKey", "metaKey"]) {
      const notCancelled = fireEvent.keyDown(radio("One"), { key: "ArrowRight", [modifier]: true });

      expect(notCancelled).toBe(true);
      expect(document.activeElement).toBe(radio("One"));
      expect(checked("One")).toBe("true");
    }
  });

  it("leaves a nested radiogroup's radios to that group", () => {
    render(
      <Tabs role="radiogroup" aria-label="Outer">
        <Tab isSelected asChild>
          <Button role="radio" aria-checked>
            One
          </Button>
        </Tab>
        <div role="radiogroup" aria-label="Inner">
          <Button role="radio" aria-checked={false}>
            Nested
          </Button>
        </div>
        <Tab isSelected={false} asChild>
          <Button role="radio" aria-checked={false}>
            Two
          </Button>
        </Tab>
      </Tabs>,
    );

    expect(radio("Nested").hasAttribute("tabindex")).toBe(false);

    fireEvent.keyDown(radio("One"), { key: "ArrowDown" });
    expect(document.activeElement).toBe(radio("Two"));
  });

  it("leaves a tablist's tabs alone", () => {
    render(
      <Tabs>
        <Tab isSelected={false}>All products</Tab>
        <Tab isSelected>Piracy reports</Tab>
      </Tabs>,
    );
    const allProducts = screen.getByRole("tab", { name: "All products" });
    const piracyReports = screen.getByRole("tab", { name: "Piracy reports" });

    expect(allProducts.hasAttribute("tabindex")).toBe(false);
    expect(piracyReports.hasAttribute("tabindex")).toBe(false);

    fireEvent.keyDown(allProducts, { key: "ArrowRight" });

    expect(allProducts.getAttribute("aria-selected")).toBe("false");
    expect(piracyReports.getAttribute("aria-selected")).toBe("true");
  });
});

describe("Tabs scroll affordance", () => {
  // happy-dom does no layout, so the test says how wide the row is and how much of it is hidden.
  const layOut = (list: HTMLElement, clientWidth: number, scrollWidth: number) => {
    Object.defineProperty(list, "clientWidth", { configurable: true, value: clientWidth });
    Object.defineProperty(list, "scrollWidth", { configurable: true, value: scrollWidth });
  };
  const scrollTo = (list: HTMLElement, scrollLeft: number) => {
    list.scrollLeft = scrollLeft;
    fireEvent.scroll(list);
  };
  const marks = () => ({
    start: screen.queryByRole("button", { name: "Scroll tabs left" }),
    end: screen.queryByRole("button", { name: "Scroll tabs right" }),
  });

  const renderRow = () =>
    render(
      <Tabs aria-label="Pages">
        <Tab isSelected={false}>Purchases</Tab>
        <Tab isSelected>Subscriptions</Tab>
        <Tab isSelected={false}>Saved</Tab>
      </Tabs>,
    );

  it("marks only the sides that still have tabs past them", () => {
    renderRow();
    const list = screen.getByRole("tablist");
    layOut(list, 300, 1100);

    scrollTo(list, 0);
    expect(marks().start).toBeNull();
    expect(marks().end).not.toBeNull();

    scrollTo(list, 400);
    expect(marks().start).not.toBeNull();
    expect(marks().end).not.toBeNull();

    // At the far end the row has nothing left to reveal, so the last mark goes too.
    scrollTo(list, 800);
    expect(marks().start).not.toBeNull();
    expect(marks().end).toBeNull();
  });

  it("marks nothing while the row still fits", () => {
    renderRow();
    const list = screen.getByRole("tablist");
    layOut(list, 300, 300);

    scrollTo(list, 0);

    expect(marks().start).toBeNull();
    expect(marks().end).toBeNull();
  });

  it("keeps the tabs clear of the button it draws over them, then fades them out", () => {
    renderRow();
    const list = screen.getByRole("tablist");
    layOut(list, 300, 1100);

    // The button covers the first stretch of the edge, so the mask is fully clear there and only
    // starts fading past it; a label must not read as a cut letter under the circle.
    scrollTo(list, 0);
    expect(list.style.maskImage).toBe("linear-gradient(to left, transparent 1.75rem, black 3.5rem)");

    scrollTo(list, 400);
    expect(list.style.maskImage).toContain("transparent 1.75rem, black 3.5rem");
    expect(list.style.maskImage).toContain("black calc(100% - 3.5rem), transparent calc(100% - 1.75rem)");
  });

  it("scrolls most of a page towards the side that was pressed", () => {
    const scrollBy = vi.spyOn(Element.prototype, "scrollBy").mockImplementation(() => {});
    renderRow();
    const list = screen.getByRole("tablist");
    layOut(list, 300, 1100);
    scrollTo(list, 200);

    fireEvent.click(screen.getByRole("button", { name: "Scroll tabs right" }));
    expect(scrollBy).toHaveBeenLastCalledWith({ left: 240, behavior: "smooth" });

    fireEvent.click(screen.getByRole("button", { name: "Scroll tabs left" }));
    expect(scrollBy).toHaveBeenLastCalledWith({ left: -240, behavior: "smooth" });
  });

  it("jumps instead of gliding when the reader asked for less motion", () => {
    const realMatchMedia = window.matchMedia.bind(window);
    vi.stubGlobal("matchMedia", (query: string) =>
      query.includes("prefers-reduced-motion")
        ? { matches: true, addEventListener: vi.fn(), removeEventListener: vi.fn() }
        : realMatchMedia(query),
    );
    const scrollBy = vi.spyOn(Element.prototype, "scrollBy").mockImplementation(() => {});
    renderRow();
    const list = screen.getByRole("tablist");
    layOut(list, 300, 1100);
    scrollTo(list, 0);

    fireEvent.click(screen.getByRole("button", { name: "Scroll tabs right" }));

    expect(scrollBy).toHaveBeenLastCalledWith({ left: 240, behavior: "auto" });
  });

  it("leaves the buttons variant alone: its tabs wrap instead of scrolling", () => {
    render(
      <Tabs variant="buttons">
        <Tab isSelected>Monthly</Tab>
        <Tab isSelected={false}>Yearly</Tab>
      </Tabs>,
    );
    const list = screen.getByRole("tablist");
    layOut(list, 300, 1100);
    scrollTo(list, 0);

    expect(marks().start).toBeNull();
    expect(marks().end).toBeNull();
  });

  it("hands the keyboard focus to the mark that is left when the pressed one goes", () => {
    renderRow();
    const list = screen.getByRole("tablist");
    layOut(list, 300, 1100);
    scrollTo(list, 200);

    const right = screen.getByRole("button", { name: "Scroll tabs right" });
    right.focus();
    // The click takes the row to its end, so the right mark goes and the left one stays.
    fireEvent.click(right);
    scrollTo(list, 800);

    expect(marks().end).toBeNull();
    expect(document.activeElement).toBe(screen.getByRole("button", { name: "Scroll tabs left" }));
  });

  it("keeps the caller's style on the box that holds the row, and the row's classes on the row", () => {
    const ref = React.createRef<HTMLDivElement>();
    render(
      <Tabs ref={ref} className="gap-0.5" style={{ gridColumn: 1 }}>
        <Tab isSelected>Purchases</Tab>
      </Tabs>,
    );
    const list = screen.getByRole("tablist");

    // The marks sit over the row's edges, so the row lives in a box that takes the caller's layout.
    expect(list.parentElement?.style.gridColumn).toBe("1");
    expect(list.className).toContain("gap-0.5");
    // Everything else still reaches the row itself, the element a caller holds.
    expect(ref.current).toBe(list);
  });
});

describe("Tabs hover halo", () => {
  // The buttons variant lifts the tab up and left, so it has to carry the halo that keeps a pointer
  // resting on its right or bottom edge inside it.
  it("pairs the lift with the halo", () => {
    render(
      <Tabs variant="buttons">
        <Tab isSelected={false}>All products</Tab>
        <Tab isSelected>Piracy reports</Tab>
      </Tabs>,
    );

    const tab = screen.getByRole("tab", { name: "All products" });

    expect(tab.className).toContain("not-active:hover:-translate-1");
    expect(tab.className.split(" ")).toContain("lift-halo");
    // A Button inside the tab sets the halo to the store's offset, while the tab's `-translate-1` is the
    // lift that applies, so the halo is pinned back to that lift under the same condition.
    expect(tab.className).toContain("not-active:hover:[--lift-halo-offset:var(--spacing)]");
  });
});
