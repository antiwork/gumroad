import * as React from "react";

import { Button } from "$app/components/Button";
import { hasSettledQuote, PayRecapContext, useState } from "$app/components/Checkout/payment";
import { Modal } from "$app/components/Modal";

// Shown when a quote that arrived after the buyer typed their email took a free trial off the
// cart. Rendered under PayRecapContext so the amount is the same string the Pay button shows.
export const FreeTrialRestartConfirmation = ({
  productNames,
  onConfirm,
  onCancel,
}: {
  productNames: string[] | null;
  onConfirm: () => void;
  onCancel: () => void;
}) => {
  const [state] = useState();
  const amount = React.useContext(PayRecapContext)?.amount ?? null;
  const names = productNames ?? [];
  const membership = names.length > 1 ? "memberships" : "membership";
  // A settled quote without an amount is a cart the Pay button does not restate either (a
  // deposit or installment next to the membership), so the summary carries the figure.
  const settled = hasSettledQuote(state);
  return (
    <Modal
      open={productNames !== null}
      onClose={onCancel}
      title="Free trial not available"
      footer={
        <>
          <Button onClick={onCancel}>Go back</Button>
          <Button color="primary" disabled={!settled} onClick={onConfirm}>
            {amount ? `Pay ${amount}` : "Pay"}
          </Button>
        </>
      }
    >
      <p>
        The free trial does not apply because you had {names.join(" and ")} before.{" "}
        {amount
          ? `Paying restarts your ${membership}, and you will be charged ${amount} today.`
          : `Paying restarts your ${membership}. ${settled ? "The order summary shows the amount due today." : "Updating total…"}`}
      </p>
    </Modal>
  );
};
