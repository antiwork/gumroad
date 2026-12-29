import * as React from "react";

import { NumberInput } from "$app/components/NumberInput";
import { useProductEditContext } from "$app/components/ProductEdit/state";
import { ToggleSettingRow } from "$app/components/SettingRow";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { Switch } from "$app/components/ui/Switch";
import { WithTooltip } from "$app/components/WithTooltip";

export const DurationEditor = () => {
  const uid = React.useId();
  const { product, updateProduct, membershipLengthChoiceAvailable } = useProductEditContext();
  const [isOpen, setIsOpen] = React.useState(product.duration_in_months != null);

  return (
    <ToggleSettingRow
      value={isOpen}
      onChange={(open) => {
        if (!open)
          updateProduct({
            duration_in_months: null,
            ...(membershipLengthChoiceAvailable
              ? { membership_length_choice_enabled: false, membership_renews_by_default: false }
              : {}),
          });
        setIsOpen(open);
      }}
      label="Automatically end memberships after a number of months"
      dropdown={
        <Fieldset>
          <FieldsetTitle>
            <Label htmlFor={uid}>Number of months</Label>
          </FieldsetTitle>
          <WithTooltip
            tip="Any change in the length of your membership will only affect new members."
            position="bottom"
          >
            <NumberInput
              value={product.duration_in_months}
              onChange={(duration_in_months) => updateProduct({ duration_in_months })}
            >
              {(props) => <Input id={uid} placeholder="∞" {...props} />}
            </NumberInput>
          </WithTooltip>
          {membershipLengthChoiceAvailable ? (
            <>
              <Switch
                checked={!!product.membership_length_choice_enabled}
                onChange={(e) =>
                  updateProduct({
                    membership_length_choice_enabled: e.target.checked,
                    ...(e.target.checked ? {} : { membership_renews_by_default: false }),
                  })
                }
                label="Let buyers choose to keep renewing instead"
              />
              {product.membership_length_choice_enabled ? (
                <Switch
                  checked={!!product.membership_renews_by_default}
                  onChange={(e) => updateProduct({ membership_renews_by_default: e.target.checked })}
                  label='Select "Renews automatically" by default'
                />
              ) : null}
            </>
          ) : null}
        </Fieldset>
      }
    />
  );
};
