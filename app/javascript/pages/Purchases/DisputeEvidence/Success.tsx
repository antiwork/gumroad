import { usePage } from "@inertiajs/react";
import * as React from "react";

import { NavigationButton } from "$app/components/Button";
import { Card, CardContent } from "$app/components/ui/Card";

type Props = {
  is_paypal: boolean;
  seller_response_due_at_formatted: string | null;
  purchase_for_dispute_evidence_id: string;
};

export default function Success() {
  const { is_paypal, seller_response_due_at_formatted, purchase_for_dispute_evidence_id } = usePage<Props>().props;
  const deadline =
    seller_response_due_at_formatted === null ? "the deadline" : `the deadline, ${seller_response_due_at_formatted}`;

  return (
    <Card className="mx-auto my-8 max-w-2xl">
      <CardContent asChild>
        <header>
          Dispute evidence
          <h2 className="grow">Submit additional information</h2>
        </header>
      </CardContent>
      <CardContent>
        <p>Thank you! We've saved your response.</p>
        <p>
          {is_paypal
            ? `You can come back and add files or revise what you wrote until ${deadline}. After that, we send it to PayPal.`
            : `We send it to our payment processor at ${deadline}. Until then you can come back and add files or revise what you wrote.`}
        </p>
        <NavigationButton href={Routes.purchase_dispute_evidence_path(purchase_for_dispute_evidence_id)}>
          Add to your response
        </NavigationButton>
      </CardContent>
    </Card>
  );
}

Success.publicLayout = true;
