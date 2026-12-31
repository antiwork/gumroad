import * as React from "react";

import { getErrors, useState } from "$app/components/Checkout/payment";
import { FieldsetDescription } from "$app/components/ui/Fieldset";

/** Says what is wrong under a field, as Stripe does under its own. */
export const useFieldError = (field: string, words: string) => {
  const [state] = useState();
  const id = React.useId();
  const isShown = getErrors(state).has(field);

  return {
    describedBy: isShown ? id : undefined,
    message: isShown ? <FieldsetDescription id={id}>{words}</FieldsetDescription> : null,
  };
};
