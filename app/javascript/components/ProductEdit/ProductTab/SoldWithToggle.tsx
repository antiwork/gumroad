import * as React from "react";

import type { SoldWith } from "$app/components/Product/SoldWithNotice";
import { Alert } from "$app/components/ui/Alert";
import { FieldsetDescription } from "$app/components/ui/Fieldset";
import { Switch } from "$app/components/ui/Switch";

const MAX_NAMES = 3;

const mainProducts = ({ any, products }: SoldWith) => {
  if (any) return "any other product of yours";
  const names = products.slice(0, MAX_NAMES).map(({ name }) => name);
  if (products.length > MAX_NAMES) names.push(`${products.length - MAX_NAMES} more`);
  return new Intl.ListFormat("en", { type: "conjunction" }).format(names);
};

// A new tab keeps the unsaved edits.
const UpsellsLink = ({ children }: { children: string }) => (
  <a href={Routes.checkout_upsells_path()} target="_blank" rel="noreferrer">
    {children}
  </a>
);

export const SoldWithToggle = ({
  enabled,
  onChange,
  soldWith,
}: {
  enabled: boolean;
  onChange: (enabled: boolean) => void;
  soldWith: SoldWith;
}) => {
  const uid = React.useId();
  const isOffered = soldWith.any || soldWith.products.length > 0;

  return (
    <div className="grid gap-2">
      <Switch
        checked={enabled}
        onChange={(evt) => onChange(evt.target.checked)}
        label="Sell only with other products"
        aria-describedby={`${uid}-description`}
      />
      <FieldsetDescription id={`${uid}-description`}>
        Buyers can't buy this product on its own. They can only add it at checkout when they buy a product whose upsell
        offers it.
      </FieldsetDescription>
      {/* Always mounted, so a screen reader announces what turning the switch on means. */}
      <div role="status" className="wrap-break-word empty:hidden">
        {!enabled ? null : isOffered ? (
          <FieldsetDescription>
            Offered at checkout with {mainProducts(soldWith)}. <UpsellsLink>Manage upsells</UpsellsLink>
          </FieldsetDescription>
        ) : (
          <Alert role="none" variant="warning">
            No active upsell offers this product, so nobody can add it at checkout. Create one, or resume a paused one.{" "}
            <UpsellsLink>Go to Upsells</UpsellsLink>
          </Alert>
        )}
      </div>
    </div>
  );
};
