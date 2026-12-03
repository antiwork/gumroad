// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { type OmnibarProduct, type OmnibarSale } from "$app/data/omnibar";

import { OmnibarDialog, OmnibarTrigger, useOmnibar } from "$app/components/Omnibar";

const visit = vi.hoisted(() => vi.fn());
vi.mock("@inertiajs/react", () => ({ router: { visit } }));

const searchProducts = vi.fn<(query: string, signal: AbortSignal) => Promise<OmnibarProduct[]>>();
const searchSales = vi.fn<(query: string, signal: AbortSignal) => Promise<OmnibarSale[]>>();
vi.mock("$app/data/omnibar", () => ({
  searchOmnibarProducts: (query: string, signal: AbortSignal) => searchProducts(query, signal),
  searchOmnibarSales: (query: string, signal: AbortSignal) => searchSales(query, signal),
}));

beforeAll(() => {
  const withQuery = (path: string) => (params: { query: string }) =>
    `${path}?query=${encodeURIComponent(params.query)}`;
  Object.assign(globalThis, {
    Routes: { customers_path: withQuery("/customers"), products_path: withQuery("/products") },
  });
});

const widget: OmnibarProduct = { id: "p1", name: "Beautiful widget", url: "/products/p1/edit" };
const ada: OmnibarSale = {
  id: "s1",
  email: "ada@example.com",
  name: "Ada Lovelace",
  product_name: "Beautiful widget",
  url: "/customers/sale/s1",
};

const rememberReferrer = vi.fn();

beforeEach(() => {
  vi.useFakeTimers();
  visit.mockReset();
  rememberReferrer.mockReset();
  searchProducts.mockReset().mockResolvedValue([widget]);
  searchSales.mockReset().mockResolvedValue([ada]);
});

afterEach(() => {
  cleanup();
  vi.useRealTimers();
  vi.restoreAllMocks();
  document.body.className = "";
});

const pages = [
  { id: "products", title: "Products", href: "/products" },
  { id: "sales", title: "Sales", href: "/customers", keywords: "customers refunds" },
  { id: "payouts", title: "Payouts", href: "/payouts" },
  { id: "community", title: "Community", href: "/communities", onSelect: rememberReferrer },
  { id: "discover", title: "Discover", href: "https://discover.example.com/" },
];
const actions = [{ id: "new-product", title: "New product", href: "/products/new", keywords: "create" }];

const Harness = () => {
  const omnibar = useOmnibar();
  return (
    <>
      <OmnibarTrigger variant="field" onOpen={omnibar.show} />
      <OmnibarDialog
        query={omnibar.query}
        setQuery={omnibar.setQuery}
        open={omnibar.open}
        onClose={omnibar.hide}
        pages={pages}
        actions={actions}
      />
    </>
  );
};

const trigger = () => screen.getByRole("button", { name: /^Search(?: (?:⌘K|Ctrl\+K))?$/u });

const openBar = () => {
  render(<Harness />);
  trigger().focus();
  fireEvent.click(trigger());
  return screen.getByRole("combobox", { name: "Search products, sales and pages" });
};
const type = (input: HTMLElement, value: string) => fireEvent.change(input, { target: { value } });
const optionNames = () => screen.queryAllByRole("option").map((option) => option.textContent);
const activeOption = (input: HTMLElement) => {
  const id = input.getAttribute("aria-activedescendant");
  return id ? document.getElementById(id) : null;
};
// The search waits out its delay, then its promises settle.
const settleSearch = () => act(() => vi.advanceTimersByTimeAsync(300));
const deferred = <T,>() => {
  let settle: (value: T) => void = () => undefined;
  const promise = new Promise<T>((resolve) => {
    settle = resolve;
  });
  return {
    promise,
    resolve: (value: T) =>
      act(async () => {
        settle(value);
        await Promise.resolve();
      }),
  };
};

describe("desktop search button", () => {
  it("returns focus to the prior control when the shortcut closes the dialog", async () => {
    document.body.classList.add("mac");
    render(
      <>
        <button type="button">Outside</button>
        <Harness />
      </>,
    );
    const outside = screen.getByRole("button", { name: "Outside" });
    outside.focus();
    fireEvent.keyDown(outside, { key: "k", metaKey: true });
    const input = screen.getByRole("combobox");
    expect(document.activeElement).toBe(input);
    fireEvent.keyDown(input, { key: "k", metaKey: true });
    await act(() => vi.advanceTimersByTimeAsync(0));
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(document.activeElement).toBe(outside);
  });
});

const InlineHarness = () => {
  const omnibar = useOmnibar();
  const [host, setHost] = React.useState<HTMLDivElement | null>(null);
  return (
    <>
      <button type="button">Outside</button>
      <div ref={setHost} />
      <OmnibarDialog
        query={omnibar.query}
        setQuery={omnibar.setQuery}
        open={omnibar.open}
        onOpen={omnibar.show}
        onClose={omnibar.hide}
        inlineHost={host}
        pages={pages}
        actions={actions}
      />
    </>
  );
};

describe("inline search field", () => {
  const openWithShortcut = () => {
    document.body.classList.add("mac");
    const view = render(<InlineHarness />);
    const outside = screen.getByRole("button", { name: "Outside" });
    outside.focus();
    fireEvent.keyDown(outside, { key: "k", metaKey: true });
    return { ...view, outside, input: screen.getByRole("combobox") };
  };

  it("returns focus to the prior control when Escape closes it", () => {
    const { outside, input } = openWithShortcut();
    expect(document.activeElement).toBe(input);
    fireEvent.keyDown(input, { key: "Escape" });
    expect(input.getAttribute("aria-expanded")).toBe("false");
    expect(document.activeElement).toBe(outside);
  });

  it("closes on Escape when focus is on a result, and returns focus", () => {
    const { outside, input } = openWithShortcut();
    const [result] = screen.getAllByRole("option");
    result?.focus();
    if (result) fireEvent.keyDown(result, { key: "Escape" });
    expect(input.getAttribute("aria-expanded")).toBe("false");
    expect(document.activeElement).toBe(outside);
  });

  it("keeps focus in the field when it opened from the field and Escape closes a focused result", () => {
    render(<InlineHarness />);
    const input = screen.getByRole("combobox");
    input.focus();
    fireEvent.click(input);
    const [result] = screen.getAllByRole("option");
    result?.focus();
    if (result) fireEvent.keyDown(result, { key: "Escape" });
    expect(input.getAttribute("aria-expanded")).toBe("false");
    expect(document.activeElement).toBe(input);
  });

  it("stays open when Escape cancels text composition", () => {
    const { input } = openWithShortcut();
    fireEvent.keyDown(input, { key: "Escape", isComposing: true });
    expect(input.getAttribute("aria-expanded")).toBe("true");
  });

  it("leaves focus to the browser when Tab closes it", () => {
    const { input } = openWithShortcut();
    // A canceled Tab would trap focus in the field.
    expect(fireEvent.keyDown(input, { key: "Tab" })).toBe(true);
    expect(input.getAttribute("aria-expanded")).toBe("false");
    expect(document.activeElement).toBe(input);
  });

  it("stays closed when a modal hides the page", () => {
    document.body.classList.add("mac");
    const { container } = render(<InlineHarness />);
    container.setAttribute("aria-hidden", "true");
    const outside = screen.getByRole("button", { name: "Outside", hidden: true });
    outside.focus();
    fireEvent.keyDown(outside, { key: "k", metaKey: true });
    expect(screen.getByRole("combobox", { hidden: true }).getAttribute("aria-expanded")).toBe("false");
    expect(document.activeElement).toBe(outside);
  });
});

describe("Omnibar", () => {
  it("focuses the dialog input and lists the available places and actions", () => {
    const input = openBar();

    expect(document.activeElement).toBe(input);
    expect(input).toHaveProperty("placeholder", "Search");
    expect(optionNames()).toEqual(["New product", "Products", "Sales", "Payouts", "Community", "Discover"]);
    expect(within(screen.getByRole("group", { name: "Go to" })).getAllByRole("option")).toHaveLength(5);
    expect(activeOption(input)?.textContent).toBe("New product");
    expect(screen.getByRole("status").textContent).toBe("6 results");
  });

  it("narrows the places as the seller types, on other words for a place too", () => {
    const input = openBar();

    type(input, "refund");

    expect(optionNames()).toEqual(["Sales"]);
  });

  it("moves through the rows with the arrow keys and wraps", () => {
    const input = openBar();

    fireEvent.keyDown(input, { key: "ArrowDown" });
    expect(activeOption(input)?.textContent).toBe("Products");
    expect(activeOption(input)?.getAttribute("aria-selected")).toBe("true");

    fireEvent.keyDown(input, { key: "ArrowUp" });
    fireEvent.keyDown(input, { key: "ArrowUp" });
    expect(activeOption(input)?.textContent).toBe("Discover");
  });

  it("opens the active row on Enter and closes", () => {
    const input = openBar();

    fireEvent.keyDown(input, { key: "ArrowDown" });
    fireEvent.keyDown(input, { key: "Enter" });

    expect(visit).toHaveBeenCalledWith("/products", { onSuccess: expect.any(Function) });
    expect(screen.queryByRole("combobox")).toBeNull();
  });

  // Safari ends the composition before the Enter that commits it, and reports only the key code.
  it.each([{ isComposing: true }, { keyCode: 229 }])("leaves Enter to an input method (%o)", (init) => {
    const input = openBar();

    fireEvent.keyDown(input, { key: "Enter", ...init });

    expect(visit).not.toHaveBeenCalled();
    expect(screen.getByRole("combobox")).toBeTruthy();
  });

  it("opens a clicked row", () => {
    openBar();

    fireEvent.click(screen.getByRole("option", { name: "Payouts" }));

    expect(visit).toHaveBeenCalledWith("/payouts", { onSuccess: expect.any(Function) });
    expect(screen.queryByRole("combobox")).toBeNull();
  });

  it("leaves a ⌘-click to the browser so the row opens in a new tab", () => {
    openBar();

    fireEvent.click(screen.getByRole("option", { name: "Payouts" }), { metaKey: true });

    expect(visit).not.toHaveBeenCalled();
    expect(screen.getByRole("combobox")).toBeTruthy();
  });

  it("opens the active row in a new tab on ⌘+Enter and stays open", () => {
    const open = vi.spyOn(window, "open").mockReturnValue(null);
    const input = openBar();

    fireEvent.keyDown(input, { key: "Enter", metaKey: true });

    expect(open).toHaveBeenCalledWith("/products/new", "_blank", "noopener");
    expect(visit).not.toHaveBeenCalled();
    expect(screen.getByRole("combobox")).toBeTruthy();
  });

  it("leaves the app's router out of a destination on another host", () => {
    const assign = vi.spyOn(window.location, "assign").mockImplementation(() => undefined);
    openBar();

    fireEvent.click(screen.getByRole("option", { name: "Discover" }));

    expect(assign).toHaveBeenCalledWith("https://discover.example.com/");
    expect(visit).not.toHaveBeenCalled();
  });

  // The Community row stores where the seller came from, for its "Go back".
  it("runs a place's own handler before visiting it", () => {
    openBar();

    fireEvent.click(screen.getByRole("option", { name: "Community" }));

    expect(rememberReferrer).toHaveBeenCalledTimes(1);
    expect(visit).toHaveBeenCalledWith("/communities", { onSuccess: expect.any(Function) });
  });

  it("puts focus back on the button that opened it", async () => {
    const input = openBar();

    fireEvent.keyDown(input, { key: "Escape" });
    await act(() => vi.advanceTimersByTimeAsync(0));

    expect(screen.queryByRole("combobox")).toBeNull();
    expect(document.activeElement).toBe(trigger());
  });

  it("starts empty each time it opens", () => {
    const input = openBar();
    type(input, "pay");
    fireEvent.click(screen.getByRole("button", { name: "Close" }));

    fireEvent.click(trigger());

    expect(screen.getByRole("combobox")).toHaveProperty("value", "");
    expect(optionNames()).toHaveLength(6);
  });

  describe("searching the server", () => {
    it("asks for products and sales from two characters, after a pause", async () => {
      const input = openBar();

      type(input, "a");
      await settleSearch();
      expect(searchProducts).not.toHaveBeenCalled();

      type(input, "ad");
      type(input, "ada");
      expect(screen.getByRole("status").textContent).toBe("Searching");
      await settleSearch();

      expect(searchProducts.mock.calls.map(([query]) => query)).toEqual(["ada"]);
      expect(searchSales.mock.calls.map(([query]) => query)).toEqual(["ada"]);
      expect(within(screen.getByRole("group", { name: "Products" })).getByRole("option").textContent).toBe(
        "Beautiful widget",
      );
      expect(within(screen.getByRole("group", { name: "Sales" })).getByRole("option").textContent).toBe(
        "Ada Lovelaceada@example.com · Beautiful widget",
      );
      expect(optionNames().slice(-2)).toEqual(["Search sales for “ada”", "Search products for “ada”"]);
      expect(screen.getByRole("status").textContent).toBe("4 results");
    });

    it("shows products without waiting for sales", async () => {
      const sales = deferred<OmnibarSale[]>();
      searchSales.mockReturnValue(sales.promise);
      const input = openBar();

      type(input, "wid");
      await settleSearch();
      expect(optionNames()).toEqual(["Beautiful widget"]);

      await sales.resolve([ada]);
      expect(optionNames()).toEqual([
        "Beautiful widget",
        "Ada Lovelaceada@example.com · Beautiful widget",
        "Search sales for “wid”",
        "Search products for “wid”",
      ]);
    });

    it("does not show an answer to an earlier query", async () => {
      const first = deferred<OmnibarProduct[]>();
      searchProducts.mockReturnValueOnce(first.promise).mockResolvedValueOnce([]);
      searchSales.mockResolvedValue([]);
      const input = openBar();

      type(input, "wid");
      await settleSearch();
      type(input, "widgets");
      await settleSearch();
      await first.resolve([widget]);

      expect(screen.queryByRole("option", { name: "Beautiful widget" })).toBeNull();
      expect(screen.getByRole("status").textContent).toBe("No products or sales match “widgets”.");
    });

    it("cancels the request when the bar closes", async () => {
      const input = openBar();
      type(input, "wid");
      await settleSearch();

      fireEvent.click(screen.getByRole("button", { name: "Close" }));

      expect(searchProducts.mock.calls[0]?.[1].aborted).toBe(true);
      expect(searchSales.mock.calls[0]?.[1].aborted).toBe(true);
    });

    it("says so when the search fails, and still jumps to places", async () => {
      searchProducts.mockRejectedValue(new Error("offline"));
      searchSales.mockRejectedValue(new Error("offline"));
      const input = openBar();

      type(input, "pay");
      await settleSearch();

      expect(screen.getByRole("status").textContent).toBe(
        "Couldn't search your products and sales. You can still jump to a page.",
      );
      fireEvent.keyDown(input, { key: "Enter" });
      expect(visit).toHaveBeenCalledWith("/payouts", { onSuccess: expect.any(Function) });
    });

    it("says so when only sales could not be searched", async () => {
      searchSales.mockRejectedValue(new Error("index down"));
      const input = openBar();

      type(input, "wid");
      await settleSearch();

      expect(screen.getByRole("option", { name: "Beautiful widget" })).toBeTruthy();
      expect(screen.getByRole("status").textContent).toBe(
        "Sales can't be searched right now. Products and pages still can.",
      );
    });

    it("asks for more when one character matches no place", () => {
      const input = openBar();

      type(input, "z");

      expect(screen.getByRole("status").textContent).toBe("Keep typing to search your products and sales.");
      expect(input.getAttribute("aria-expanded")).toBe("true");
      expect(screen.getByRole("listbox").id).toBe(input.getAttribute("aria-controls"));
    });

    // "Copy" on an email link in a mail client puts the whole mailto: link on the clipboard.
    it("drops a pasted mailto: prefix", async () => {
      const input = openBar();

      type(input, "mailto:ada@example.com");
      await settleSearch();

      expect(input).toHaveProperty("value", "ada@example.com");
      expect(searchSales.mock.calls[0]?.[0]).toBe("ada@example.com");
    });

    describe("Enter before any row has arrived", () => {
      it("opens the first row when it arrives", async () => {
        const input = openBar();

        type(input, "wid");
        fireEvent.keyDown(input, { key: "Enter" });
        expect(visit).not.toHaveBeenCalled();
        await settleSearch();

        expect(visit).toHaveBeenCalledWith("/products/p1/edit", { onSuccess: expect.any(Function) });
        expect(screen.queryByRole("combobox")).toBeNull();
      });

      it("goes nowhere when nothing matched", async () => {
        searchProducts.mockResolvedValue([]);
        searchSales.mockResolvedValue([]);
        const input = openBar();

        type(input, "nobody@example.com");
        fireEvent.keyDown(input, { key: "Enter" });
        await settleSearch();

        expect(visit).not.toHaveBeenCalled();
        expect(screen.queryAllByRole("option")).toEqual([]);
        expect(screen.getByRole("status").textContent).toBe("No products or sales match “nobody@example.com”.");
      });

      it("is forgotten when the seller keeps typing", async () => {
        const input = openBar();

        type(input, "wid");
        fireEvent.keyDown(input, { key: "Enter" });
        type(input, "widg");
        await settleSearch();

        expect(visit).not.toHaveBeenCalled();
        expect(screen.getByRole("combobox")).toBeTruthy();
      });
    });
  });

  describe("keyboard shortcut", () => {
    const press = (init: KeyboardEventInit) => fireEvent.keyDown(document.body, { key: "k", code: "KeyK", ...init });

    it("clears the query when the shortcut closes and immediately reopens search", () => {
      const input = openBar();
      fireEvent.change(input, { target: { value: "billing" } });
      act(() => {
        press({ ctrlKey: true });
        press({ ctrlKey: true });
      });
      expect(screen.getByRole<HTMLInputElement>("combobox").value).toBe("");
    });

    it("toggles on Ctrl+K and keeps the key from the browser", () => {
      render(<Harness />);

      // fireEvent returns false when the handler prevented the default action.
      expect(press({ ctrlKey: true })).toBe(false);
      expect(screen.getByRole("combobox")).toBeTruthy();
      expect(press({ ctrlKey: true })).toBe(false);
      expect(screen.queryByRole("combobox")).toBeNull();
    });

    it("toggles on ⌘K on a Mac and ignores key repeat", () => {
      document.body.className = "mac";
      render(<Harness />);

      press({ metaKey: true });
      press({ metaKey: true, repeat: true });
      expect(screen.getByRole("combobox")).toBeTruthy();
      fireEvent.keyDown(screen.getByRole("combobox"), { key: "k", metaKey: true });
      expect(screen.queryByRole("combobox")).toBeNull();
    });

    // Ctrl+K deletes to the end of the line in every macOS text field.
    it("leaves Ctrl+K alone on a Mac", () => {
      document.body.className = "mac";
      render(<Harness />);

      expect(press({ ctrlKey: true })).toBe(true);
      expect(screen.queryByRole("combobox")).toBeNull();
    });

    it.each([{ ctrlKey: true, shiftKey: true }, { ctrlKey: true, altKey: true }, { metaKey: true }, {}])(
      "ignores %o off a Mac",
      (init) => {
        render(<Harness />);

        expect(press(init)).toBe(true);
        expect(screen.queryByRole("combobox")).toBeNull();
      },
    );

    // Ctrl does not switch a Cyrillic layout to Latin, so the K key reports "л".
    it("opens on the K key of a non-Latin layout", () => {
      render(<Harness />);

      press({ key: "л", ctrlKey: true });

      expect(screen.getByRole("combobox")).toBeTruthy();
    });

    it("follows the printed K, not its position, on another Latin layout", () => {
      render(<Harness />);

      press({ key: "t", ctrlKey: true });

      expect(screen.queryByRole("combobox")).toBeNull();
    });

    // Browser autofill dispatches a keydown that is not a KeyboardEvent and has no key.
    it("ignores a keydown with no key", () => {
      render(<Harness />);

      expect(() => document.dispatchEvent(new Event("keydown", { bubbles: true }))).not.toThrow();
      expect(screen.queryByRole("combobox")).toBeNull();
    });

    it("names the shortcut for the platform on the field", () => {
      document.body.className = "mac";
      render(<Harness />);

      expect(trigger().getAttribute("aria-keyshortcuts")).toBe("Meta+K");
      expect(screen.getByText("⌘K")).toBeTruthy();
    });
  });
});

describe("Omnibar extras", () => {
  it("filters the page being viewed without leaving it", () => {
    const onSearch = vi.fn();
    const Page = () => {
      const omnibar = useOmnibar();
      return (
        <>
          <OmnibarTrigger variant="field" onOpen={omnibar.show} />
          <OmnibarDialog
            query={omnibar.query}
            setQuery={omnibar.setQuery}
            open={omnibar.open}
            onClose={omnibar.hide}
            pages={pages}
            actions={actions}
            pageSearch={{ label: "Search products", value: "", onSearch }}
          />
        </>
      );
    };
    render(<Page />);
    fireEvent.click(trigger());
    const input = screen.getByRole("combobox");

    type(input, "wid");
    fireEvent.keyDown(input, { key: "Enter" });

    expect(onSearch).toHaveBeenCalledWith("wid");
    expect(visit).not.toHaveBeenCalled();
    expect(screen.queryByRole("combobox")).toBeNull();
  });

  it("hands a question to a connected assistant in a new tab", () => {
    const open = vi.spyOn(window, "open").mockReturnValue(null);
    const Page = () => {
      const omnibar = useOmnibar();
      return (
        <>
          <OmnibarTrigger variant="field" onOpen={omnibar.show} canAsk />
          <OmnibarDialog
            query={omnibar.query}
            setQuery={omnibar.setQuery}
            open={omnibar.open}
            onClose={omnibar.hide}
            pages={[]}
            actions={[]}
            agents={[{ id: "claude", name: "Claude", href: (question) => `https://claude.example/?q=${question}` }]}
          />
        </>
      );
    };
    render(<Page />);
    fireEvent.click(screen.getByRole("button", { name: "Search or ask" }));

    const input = screen.getByRole("combobox", { name: "Search products, sales and pages, or ask Claude" });
    expect(input).toHaveProperty("placeholder", "Search or ask");
    type(input, "x");
    fireEvent.click(screen.getByRole("option", { name: /Ask Claude “x”/u }));

    expect(open).toHaveBeenCalledWith("https://claude.example/?q=x", "_blank", "noopener");
    expect(visit).not.toHaveBeenCalled();
  });
});
