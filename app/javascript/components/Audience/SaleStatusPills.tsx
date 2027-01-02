import * as React from "react";

import { PurchaseHistoryItem } from "$app/data/customers";

import { Pill } from "$app/components/ui/Pill";

export const SaleStatusPills = ({ sale, className = "ml-2" }: { sale: PurchaseHistoryItem; className?: string }) => (
  <>
    {sale.subscription?.is_installment_plan ? (
      <Pill size="small" className={className}>
        Installments
      </Pill>
    ) : null}
    {sale.is_bundle_purchase ? (
      <Pill size="small" className={className}>
        Bundle
      </Pill>
    ) : null}
    {sale.subscription ? (
      !sale.subscription.is_installment_plan && sale.subscription.status !== "alive" ? (
        <Pill size="small" className={className}>
          {sale.subscription.status === "payment_method_update_required"
            ? "Payment update required"
            : sale.subscription.status === "pending_failure"
              ? "Failure pending"
              : "Inactive"}
        </Pill>
      ) : null
    ) : (
      <>
        {sale.partially_refunded ? (
          <Pill size="small" className={className}>
            Partially refunded
          </Pill>
        ) : null}
        {sale.refunded ? (
          <Pill size="small" className={className}>
            Refunded
          </Pill>
        ) : null}
        {sale.chargedback ? (
          <Pill size="small" className={className}>
            {sale.dispute_lost ? "Dispute lost" : "Chargedback"}
          </Pill>
        ) : null}
      </>
    )}
  </>
);
