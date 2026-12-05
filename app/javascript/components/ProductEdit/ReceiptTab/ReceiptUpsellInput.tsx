import * as React from "react";

import { Fieldset, FieldsetDescription } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { Select } from "$app/components/ui/Select";

export type ReceiptUpsell = {
  enabled: boolean;
  product_id: string | null;
  text: string | null;
  text_max_length: number;
  options: { id: string; name: string }[];
};

export const ReceiptUpsellInput = ({
  value,
  onChange,
}: {
  value: ReceiptUpsell;
  onChange: (changes: { receipt_upsell_product_id?: string | null; receipt_upsell_text?: string | null }) => void;
}) => {
  const uid = React.useId();
  if (!value.enabled) return null;
  return (
    <Fieldset>
      <Label htmlFor={`${uid}-product`}>Offer another product on the receipt</Label>
      <Select
        id={`${uid}-product`}
        value={value.product_id ?? ""}
        onChange={(evt) => onChange({ receipt_upsell_product_id: evt.target.value || null })}
      >
        <option value="">No offer</option>
        {value.options.map((option) => (
          <option key={option.id} value={option.id}>
            {option.name}
          </option>
        ))}
      </Select>
      {value.product_id ? (
        <>
          <Label htmlFor={`${uid}-text`}>Offer headline</Label>
          <Input
            id={`${uid}-text`}
            type="text"
            maxLength={value.text_max_length}
            placeholder="You might also like"
            value={value.text ?? ""}
            onChange={(evt) => onChange({ receipt_upsell_text: evt.target.value })}
          />
        </>
      ) : null}
      <FieldsetDescription>Buyers see this product on their receipt email after they buy.</FieldsetDescription>
    </Fieldset>
  );
};
