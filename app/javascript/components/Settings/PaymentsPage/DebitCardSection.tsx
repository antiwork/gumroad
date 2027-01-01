import * as React from "react";

import { SavedCreditCard } from "$app/parsers/card";
import type { PayoutDebitCardData } from "$app/types/payments";

import { PayoutCreditCard } from "$app/components/PayoutPage/CreditCard";
import { Alert } from "$app/components/ui/Alert";

const DebitCardSection = ({
  isFormDisabled,
  isBlockedByStripeConnect,
  savedCard,
  setDebitCard,
}: {
  isFormDisabled: boolean;
  isBlockedByStripeConnect: boolean;
  savedCard: SavedCreditCard | null;
  setDebitCard: (debitCard: PayoutDebitCardData) => void;
}) => (
  <>
    <section className="grid gap-8 mobile-app:gap-4">
      <PayoutCreditCard saved_card={savedCard} is_form_disabled={isFormDisabled} setDebitCard={setDebitCard} />
    </section>
    {isBlockedByStripeConnect ? (
      <section>
        <Alert variant="warning">
          You cannot change your payout method to card because you have a stripe account connected.
        </Alert>
      </section>
    ) : null}
  </>
);
export default DebitCardSection;
