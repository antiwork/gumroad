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
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { InputGroup } from "$app/components/ui/InputGroup";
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

  return (
    <Card id={panelId}>
      <CardContent className="flex-col items-stretch gap-4">
        <div className="flex flex-wrap items-end justify-between gap-4">
          <Fieldset className="grow">
            <Label htmlFor={`${uid}-search`}>Find a product</Label>
            <Input
              id={`${uid}-search`}
              type="search"
              value={query}
              onChange={(event) => setQuery(event.target.value)}
            />
          </Fieldset>
          <Button onClick={onClose}>Done</Button>
        </div>

        <Fieldset>
          <Label>
            <Checkbox
              ref={allRef}
              checked={allChecked}
              onChange={(event) =>
                setProducts((prev) => prev.map((product) => ({ ...product, selected: event.target.checked })))
              }
            />
            All products
          </Label>
          <div className="max-h-80 overflow-y-auto pl-1">
            <Fieldset>
              {shown.map(({ id, name: productName, unique_permalink, selected }) => (
                <Label key={id}>
                  <Checkbox
                    checked={selected}
                    onChange={(event) =>
                      setProducts((prev) =>
                        prev.map((product) =>
                          product.unique_permalink === unique_permalink
                            ? { ...product, selected: event.target.checked }
                            : product,
                        ),
                      )
                    }
                  />
                  {productName}
                </Label>
              ))}
              {shown.length === 0 ? <span className="text-muted">No product matches “{query.trim()}”.</span> : null}
            </Fieldset>
          </div>
          <div>
            <Button
              onClick={() =>
                setProducts((prev) => prev.map((product) => ({ ...product, selected: !product.selected })))
              }
            >
              Toggle selected
            </Button>
          </div>
        </Fieldset>

        <Fieldset>
          <FieldsetTitle>Saved selections</FieldsetTitle>
          {saved.length > 0 ? (
            <ul className="flex max-h-40 flex-col gap-2 overflow-y-auto">
              {saved.map((selection) => (
                <li key={selection.name} className="flex flex-wrap items-center justify-between gap-2">
                  <span>
                    {selection.name} ({selection.permalinks.length}{" "}
                    {selection.permalinks.length === 1 ? "product" : "products"})
                  </span>
                  <div className="flex gap-2">
                    <Button onClick={() => apply(selection)} aria-label={`Apply saved selection ${selection.name}`}>
                      Apply
                    </Button>
                    <Button onClick={() => remove(selection)} aria-label={`Delete saved selection ${selection.name}`}>
                      Delete
                    </Button>
                  </div>
                </li>
              ))}
            </ul>
          ) : (
            <span className="text-muted">
              No saved selections yet. Choose the products you want, then save them under a name to reuse them.
            </span>
          )}
          <InputGroup>
            <Input
              aria-label="Name for this selection"
              value={name}
              maxLength={MAX_SELECTION_NAME_LENGTH}
              placeholder="e.g. Season 1"
              onChange={(event) => setName(event.target.value)}
            />
            <Button onClick={save} disabled={!name.trim() || current.length === 0}>
              Save selection
            </Button>
          </InputGroup>
          {/* The name is capped, so the cap is on screen: typing that stops with no warning reads as lost input. */}
          <span className="text-muted">
            {current.length} of {products.length} products selected. Names can be up to {MAX_SELECTION_NAME_LENGTH}{" "}
            characters; reusing a name replaces its products.
          </span>
        </Fieldset>
      </CardContent>
    </Card>
  );
};
