import * as React from "react";

import { ProductNames } from "$app/components/Checkout/WithdrawalConsentField";

export const LuluNotice = ({ names }: { names: string[] }) =>
  names.length > 0 ? (
    <p>
      Lulu prints and ships <ProductNames names={[...new Set(names)]} />, so it gets the name and shipping address on
      your order.
    </p>
  ) : null;
