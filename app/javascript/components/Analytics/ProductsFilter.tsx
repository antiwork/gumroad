import { ChevronDown } from "@boxicons/react";
import * as React from "react";

import { type Product } from "$app/components/Analytics";
import {
  MAX_SELECTION_NAME_LENGTH,
  loadSavedSelections,
  removeSelection,
  saveSelection,
  type SavedProductSelection,
} from "$app/components/Analytics/savedProductSelections";
import { Button } from "$app/components/Button";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { Card, CardContent } from "$app/components/ui/Card";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";

export type ProductOption = Product & { selected: boolean };

const selectedPermalinks = (products: ProductOption[]) =>
  products.filter((product) => product.selected).map((product) => product.unique_permalink);

// The trigger that opens the filter. It sits in the page header with the other actions; the filter
// itself is a panel in the page body (`ProductsFilter`), not a popover over the chart, because an
// open popover covered part of the timeline the seller was reading (gp#5492). Its accessible name
// stays "Select products..." so the control reads the same to a screen reader and to the specs.
export const ProductsFilterButton = ({
  products,
  panelId,
  open,
  onToggle,
}: {
  products: ProductOption[];
  panelId: string;
  open: boolean;
  onToggle: () => void;
}) => {
  const count = selectedPermalinks(products).length;
  return (
    <Button
      aria-label="Select products..."
      aria-expanded={open}
      aria-controls={panelId}
      onClick={onToggle}
      className="justify-between whitespace-nowrap"
    >
      <span className="truncate">
        {count === products.length ? "All products" : `${count} of ${products.length} products`}
      </span>
      <ChevronDown className={open ? "size-5 rotate-180" : "size-5"} />
    </Button>
  );
};

// The filter panel: one checkbox per product, a name box to find a product in a long catalogue, and
// the saved selections a seller with a series of products applies in one click instead of re-checking
// each installment by hand.
export const ProductsFilter = ({
  panelId,
  products,
  setProducts,
  onClose,
}: {
  panelId: string;
  products: ProductOption[];
  setProducts: React.Dispatch<React.SetStateAction<ProductOption[]>>;
  onClose: () => void;
}) => {
  const sellerId = useLoggedInUser()?.id ?? null;
  const [saved, setSaved] = React.useState<SavedProductSelection[]>(() => loadSavedSelections(sellerId));
  const [query, setQuery] = React.useState("");
  const [name, setName] = React.useState("");
  const uid = React.useId();

  const allChecked = products.length > 0 && products.every((product) => product.selected);
  const someChecked = !allChecked && products.some((product) => product.selected);
  const allRef = React.useRef<HTMLInputElement>(null);
  // The browser draws the mixed state from the DOM property only, not from a JSX attribute.
  React.useEffect(() => {
    if (allRef.current) allRef.current.indeterminate = someChecked;
  }, [someChecked]);

  const shown = React.useMemo(() => {
    const needle = query.trim().toLowerCase();
    if (!needle) return products;
    return products.filter((product) => product.name.toLowerCase().includes(needle));
  }, [products, query]);

  const current = selectedPermalinks(products);
  const apply = (selection: SavedProductSelection) => {
    const permalinks = new Set(selection.permalinks);
    setProducts((prev) => prev.map((product) => ({ ...product, selected: permalinks.has(product.unique_permalink) })));
  };
  const save = () => {
    if (!name.trim() || current.length === 0) return;
    setSaved(saveSelection(sellerId, name, current));
    setName("");
  };
  const remove = (selection: SavedProductSelection) => setSaved(removeSelection(sellerId, selection.name));

  const canSave = name.trim() !== "" && current.length > 0;
  const toggleOne = (permalink: string, checked: boolean) =>
    setProducts((prev) =>
      prev.map((product) => (product.unique_permalink === permalink ? { ...product, selected: checked } : product)),
    );

  // Layout (gp#5492 design pass): a titled panel whose header carries the live count and the one way
  // out, then two columns on wide screens — what to show (search, checkboxes) and what to reuse (saved
  // selections). Controls inside are small and quiet so the checkboxes, not the chrome, carry the panel.
  return (
    <Card id={panelId} aria-labelledby={`${uid}-title`} role="region">
      <CardContent>
        <div>
          <h2 id={`${uid}-title`} className="font-bold">
            Filter by product
          </h2>
          <p className="text-sm text-muted" aria-live="polite">
            {current.length} of {products.length} selected
          </p>
        </div>
        <Button size="sm" onClick={onClose}>
          Done
        </Button>
      </CardContent>
      <CardContent className="items-start">
        <div className="grid w-full gap-8 md:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]">
          <section className="flex flex-col gap-3" aria-label="Products">
            <Input
              type="search"
              aria-label="Search products"
              placeholder="Search products"
              value={query}
              onChange={(event) => setQuery(event.target.value)}
            />
            <div className="flex flex-col gap-2">
              <Label className="border-b border-border pb-2">
                <Checkbox
                  ref={allRef}
                  checked={allChecked}
                  onChange={(event) =>
                    setProducts((prev) => prev.map((product) => ({ ...product, selected: event.target.checked })))
                  }
                />
                All products
              </Label>
              <div className="flex max-h-72 flex-col gap-2 overflow-y-auto">
                {shown.map(({ id, name: productName, unique_permalink, selected }) => (
                  <Label key={id}>
                    <Checkbox
                      checked={selected}
                      onChange={(event) => toggleOne(unique_permalink, event.target.checked)}
                    />
                    {productName}
                  </Label>
                ))}
                {shown.length === 0 ? (
                  <span className="text-sm text-muted">No product matches “{query.trim()}”.</span>
                ) : null}
              </div>
            </div>
            <div>
              <Button
                size="sm"
                onClick={() =>
                  setProducts((prev) => prev.map((product) => ({ ...product, selected: !product.selected })))
                }
              >
                Invert selection
              </Button>
            </div>
          </section>

          <section className="flex flex-col gap-3" aria-labelledby={`${uid}-saved`}>
            <h3 id={`${uid}-saved`} className="font-bold">
              Saved selections
            </h3>
            {saved.length > 0 ? (
              <ul className="m-0 flex max-h-48 list-none flex-col overflow-y-auto p-0">
                {saved.map((selection) => (
                  <li
                    key={selection.name}
                    className="flex items-center justify-between gap-3 border-b border-border py-2 first:pt-0"
                  >
                    <div className="min-w-0">
                      <div className="truncate">{selection.name}</div>
                      <div className="text-sm text-muted">
                        {selection.permalinks.length} {selection.permalinks.length === 1 ? "product" : "products"}
                      </div>
                    </div>
                    <div className="flex shrink-0 items-center gap-3">
                      <button
                        type="button"
                        className="cursor-pointer border-0 bg-transparent p-0 text-sm text-muted underline hover:text-current"
                        onClick={() => remove(selection)}
                        aria-label={`Delete saved selection ${selection.name}`}
                      >
                        Delete
                      </button>
                      <Button
                        size="sm"
                        onClick={() => apply(selection)}
                        aria-label={`Apply saved selection ${selection.name}`}
                      >
                        Apply
                      </Button>
                    </div>
                  </li>
                ))}
              </ul>
            ) : (
              <p className="text-sm text-muted">Name the products you check to switch back to them in one click.</p>
            )}
            <form
              className="flex flex-col gap-2"
              onSubmit={(event) => {
                event.preventDefault();
                save();
              }}
            >
              <div className="flex gap-2">
                <Input
                  aria-label="Name for this selection"
                  className="grow"
                  value={name}
                  maxLength={MAX_SELECTION_NAME_LENGTH}
                  placeholder="Name, e.g. Season 1"
                  onChange={(event) => setName(event.target.value)}
                />
                <Button type="submit" className="shrink-0 whitespace-nowrap" disabled={!canSave}>
                  Save
                </Button>
              </div>
              {/* The name is capped, so the cap is on screen: typing that stops with no warning reads as lost input. */}
              <p className="text-sm text-muted">
                {current.length === 0
                  ? "Check at least one product to save."
                  : `Up to ${MAX_SELECTION_NAME_LENGTH} characters. Reusing a name replaces it.`}
              </p>
            </form>
          </section>
        </div>
      </CardContent>
    </Card>
  );
};
