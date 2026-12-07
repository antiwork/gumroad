// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { cast } from "$app/utils/cast";

import { ProductsFilter, ProductsFilterButton, type ProductOption } from "$app/components/Analytics/ProductsFilter";
import { LoggedInUser, LoggedInUserProvider } from "$app/components/LoggedInUser";

const installLocalStorage = () => {
  const store = new Map<string, string>();
  vi.stubGlobal("localStorage", {
    getItem: (key: string) => store.get(key) ?? null,
    setItem: (key: string, value: string) => store.set(key, value),
    removeItem: (key: string) => store.delete(key),
    clear: () => store.clear(),
  });
  return store;
};

// Only the id is read by the filter; the rest of the prop bag is irrelevant here.
const user = (id: string) => cast<LoggedInUser>({ id });

const product = (name: string, id: string, selected = true): ProductOption => ({
  name,
  id,
  alive: true,
  unique_permalink: id,
  selected,
});

const initialProducts = () => [
  product("Season 1", "season-1"),
  product("Season 2", "season-2"),
  product("Bonus", "bonus"),
];

// Mirrors how the analytics page wires the button and the panel: the button lives in the header and
// the panel in the body, so opening the filter never covers the chart (gp#5492).
const Harness = ({ products: seed = initialProducts() }: { products?: ProductOption[] }) => {
  const [products, setProducts] = React.useState(seed);
  const [open, setOpen] = React.useState(true);
  const panelId = React.useId();
  return (
    <LoggedInUserProvider value={user("seller-1")}>
      <ProductsFilterButton
        products={products}
        panelId={panelId}
        open={open}
        onToggle={() => setOpen((value) => !value)}
      />
      {open ? (
        <ProductsFilter
          panelId={panelId}
          products={products}
          setProducts={setProducts}
          onClose={() => setOpen(false)}
        />
      ) : null}
      <output data-testid="selected">
        {products
          .filter((candidate) => candidate.selected)
          .map((candidate) => candidate.name)
          .join(",")}
      </output>
    </LoggedInUserProvider>
  );
};

const selected = () => screen.getByTestId("selected").textContent;

beforeEach(() => {
  installLocalStorage();
});
afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

describe("ProductsFilter", () => {
  it("names the trigger by how much of the catalogue is selected", () => {
    render(<Harness />);

    expect(screen.getByRole("button", { name: "Select products..." }).textContent).toContain("All products");

    fireEvent.click(screen.getByRole("checkbox", { name: "Season 2" }));

    expect(screen.getByRole("button", { name: "Select products..." }).textContent).toContain("2 of 3 products");
  });

  it("opens the panel in the page body and closes it from Done", () => {
    render(<Harness />);

    const trigger = screen.getByRole("button", { name: "Select products..." });
    expect(trigger.getAttribute("aria-expanded")).toBe("true");

    fireEvent.click(screen.getByRole("button", { name: "Done" }));

    expect(screen.queryByRole("checkbox", { name: "All products" })).toBeNull();
    expect(screen.getByRole("button", { name: "Select products..." }).getAttribute("aria-expanded")).toBe("false");
  });

  it("draws All products as mixed when only some products are selected", () => {
    render(<Harness />);

    const all = cast<HTMLInputElement>(screen.getByRole("checkbox", { name: "All products" }));
    expect(all.checked).toBe(true);
    expect(all.indeterminate).toBe(false);

    fireEvent.click(screen.getByRole("checkbox", { name: "Bonus" }));

    expect(all.checked).toBe(false);
    expect(all.indeterminate).toBe(true);
  });

  it("selects and clears every product from All products, and inverts the selection", () => {
    render(<Harness />);

    fireEvent.click(screen.getByRole("checkbox", { name: "All products" }));
    expect(selected()).toBe("");

    fireEvent.click(screen.getByRole("checkbox", { name: "All products" }));
    expect(selected()).toBe("Season 1,Season 2,Bonus");

    fireEvent.click(screen.getByRole("button", { name: "Toggle selected" }));
    expect(selected()).toBe("");
  });

  it("finds a product by name in a long catalogue", () => {
    render(<Harness />);

    fireEvent.change(screen.getByRole("searchbox", { name: "Find a product" }), { target: { value: "bon" } });

    expect(screen.queryByRole("checkbox", { name: "Season 1" })).toBeNull();
    expect(screen.getByRole("checkbox", { name: "Bonus" })).toBeTruthy();
  });

  it("says so when nothing matches the search", () => {
    render(<Harness />);

    fireEvent.change(screen.getByRole("searchbox", { name: "Find a product" }), { target: { value: "zzz" } });

    expect(screen.getByText(/No product matches/u)).toBeTruthy();
  });

  it("saves the current selection under a name and applies it again in one click", () => {
    render(<Harness />);

    fireEvent.click(screen.getByRole("checkbox", { name: "Season 1" }));
    fireEvent.change(screen.getByRole("textbox", { name: "Name for this selection" }), {
      target: { value: "No season 1" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Save selection" }));

    // Picking a product after the save, then applying the saved set, restores the saved set exactly.
    fireEvent.click(screen.getByRole("checkbox", { name: "Season 1" }));
    expect(selected()).toBe("Season 1,Season 2,Bonus");
    fireEvent.click(screen.getByRole("button", { name: "Apply saved selection No season 1" }));

    expect(selected()).toBe("Season 2,Bonus");
  });

  it("keeps the save button off until there is a name and a product", () => {
    render(<Harness products={[product("Season 1", "season-1", false), product("Season 2", "season-2", false)]} />);

    const save = cast<HTMLButtonElement>(screen.getByRole("button", { name: "Save selection" }));
    expect(save.disabled).toBe(true);

    fireEvent.change(screen.getByRole("textbox", { name: "Name for this selection" }), {
      target: { value: "Nothing" },
    });
    expect(save.disabled).toBe(true);

    fireEvent.click(screen.getByRole("checkbox", { name: "Season 1" }));
    expect(save.disabled).toBe(false);
  });

  it("says on screen that the selection name is capped", () => {
    render(<Harness />);

    expect(screen.getByText(/Names can be up to 40 characters/u)).toBeTruthy();
  });

  it("deletes a saved selection", () => {
    render(<Harness />);

    fireEvent.change(screen.getByRole("textbox", { name: "Name for this selection" }), {
      target: { value: "Season 1 only" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Save selection" }));
    expect(screen.getByRole("button", { name: "Apply saved selection Season 1 only" })).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Delete saved selection Season 1 only" }));

    expect(screen.queryByRole("button", { name: "Apply saved selection Season 1 only" })).toBeNull();
    expect(screen.getByText(/No saved selections yet/u)).toBeTruthy();
  });

  it("remembers a saved selection for the next visit", () => {
    const { unmount } = render(<Harness />);

    fireEvent.click(screen.getByRole("checkbox", { name: "Bonus" }));
    fireEvent.change(screen.getByRole("textbox", { name: "Name for this selection" }), {
      target: { value: "No bonus" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Save selection" }));
    unmount();

    render(<Harness />);

    expect(screen.getByText(/No bonus \(2 products\)/u)).toBeTruthy();
  });

  it("still shows the plain checkboxes when the browser refuses to store anything", () => {
    vi.stubGlobal("localStorage", {
      getItem: () => {
        throw new Error("denied");
      },
      setItem: () => {
        throw new Error("denied");
      },
    });

    render(<Harness />);

    fireEvent.change(screen.getByRole("textbox", { name: "Name for this selection" }), {
      target: { value: "Season 1 only" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Save selection" }));

    expect(screen.getByRole("button", { name: "Select products..." })).toBeTruthy();
    expect(screen.getByRole("checkbox", { name: "Season 1" })).toBeTruthy();
  });
});
