import { router } from "@inertiajs/react";
import * as React from "react";

import { Button } from "$app/components/Button";
import { Card, CardContent } from "$app/components/ui/Card";
import { DefinitionList } from "$app/components/ui/DefinitionList";

type Voucher = {
  entity: string | null;
  reference: string | null;
  amount_cents: number;
  expires_at: number | null;
  hosted_url: string | null;
};

export default function Multibanco({ voucher, cancel_url }: { voucher: Voucher; cancel_url: string }) {
  const [cancelling, setCancelling] = React.useState(false);
  const amount = new Intl.NumberFormat("en-PT", { style: "currency", currency: "EUR" }).format(
    voucher.amount_cents / 100,
  );
  const expiresAt = voucher.expires_at
    ? new Intl.DateTimeFormat("en-PT", { dateStyle: "long", timeStyle: "long" }).format(
        new Date(voucher.expires_at * 1000),
      )
    : null;

  return (
    <Card className="mx-auto my-8 max-w-2xl">
      <CardContent asChild>
        <header>
          <h2 className="grow">Pay with Multibanco</h2>
        </header>
      </CardContent>
      <CardContent>
        <p>
          Use these details in your banking app or at a Multibanco ATM. We’ll send you your purchase after your bank
          confirms payment.
        </p>
        <DefinitionList className="mt-4 gap-y-3">
          {Boolean(voucher.entity) && (
            <>
              <dt>Entity</dt>
              <dd className="font-semibold">{voucher.entity}</dd>
            </>
          )}
          {Boolean(voucher.reference) && (
            <>
              <dt>Reference</dt>
              <dd className="font-semibold">{voucher.reference}</dd>
            </>
          )}
          <dt>Amount</dt>
          <dd className="font-semibold">{amount}</dd>
          {Boolean(expiresAt) && (
            <>
              <dt>Pay by</dt>
              <dd className="font-semibold">{expiresAt}</dd>
            </>
          )}
        </DefinitionList>
        {Boolean(voucher.hosted_url) && (
          <p className="mt-4">
            <a href={voucher.hosted_url ?? undefined} target="_blank" rel="noopener noreferrer">
              View and save your voucher
            </a>
          </p>
        )}
        <p className="mt-4">
          Your bank may take a few days to confirm payment. Please pay only once. We’ll email you a receipt when your
          payment goes through.
        </p>
        <p className="mt-4">
          If you want to pay by card instead, cancel this voucher first. Do not pay it after canceling.
        </p>
        <Button
          className="mt-4"
          disabled={cancelling}
          onClick={() => {
            setCancelling(true);
            router.post(cancel_url, {}, { onFinish: () => setCancelling(false) });
          }}
        >
          Cancel voucher and choose another payment method
        </Button>
      </CardContent>
    </Card>
  );
}

Multibanco.publicLayout = true;
