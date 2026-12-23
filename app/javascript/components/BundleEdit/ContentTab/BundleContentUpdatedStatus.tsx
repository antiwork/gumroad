import { router } from "@inertiajs/react";
import * as React from "react";

import { Button } from "$app/components/Button";
import { Modal } from "$app/components/Modal";
import { Alert } from "$app/components/ui/Alert";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Label } from "$app/components/ui/Label";

export type SkippedBuyers = { count: number; buyers: { id: string; label: string; reason: string }[] };

type BundleContentUpdatedStatusProps = {
  id: string;
  hasBundlePurchases: boolean;
  hasPreBundlePurchases: boolean;
  skippedBuyers: SkippedBuyers | null;
};

export const BundleContentUpdatedStatus = ({
  id,
  hasBundlePurchases,
  hasPreBundlePurchases,
  skippedBuyers,
}: BundleContentUpdatedStatusProps) => {
  const [isLoading, setIsLoading] = React.useState(false);
  const [includeChecked, setIncludeChecked] = React.useState(false);
  const [isConfirming, setIsConfirming] = React.useState(false);

  const onlyPreBundlePurchases = hasPreBundlePurchases && !hasBundlePurchases;
  const includePreBundlePurchases = onlyPreBundlePurchases || (hasPreBundlePurchases && includeChecked);

  const updatePurchases = () => {
    router.post(
      Routes.update_purchases_content_bundle_content_path(id),
      { include_pre_bundle_purchases: includePreBundlePurchases },
      {
        preserveScroll: true,
        onStart: () => setIsLoading(true),
        onFinish: () => {
          setIsLoading(false);
          setIsConfirming(false);
        },
      },
    );
  };

  return (
    <>
      {skippedBuyers ? (
        <Alert role="status" variant="warning">
          <div className="flex flex-col gap-2">
            <strong>
              {skippedBuyers.count === 1
                ? "We couldn't give 1 earlier customer access."
                : `We couldn't give ${skippedBuyers.count} earlier customers access.`}
            </strong>
            {skippedBuyers.buyers.length > 0 ? (
              <ul className="list-disc pl-5">
                {skippedBuyers.buyers.map(({ id, label, reason }) => (
                  <li key={id} className="break-words">
                    <a href={Routes.customer_sale_path(id)}>{label}</a>: {reason}
                  </li>
                ))}
                {skippedBuyers.count > skippedBuyers.buyers.length ? (
                  <li>and {skippedBuyers.count - skippedBuyers.buyers.length} more</li>
                ) : null}
              </ul>
            ) : null}
          </div>
        </Alert>
      ) : null}
      <Alert role="status" variant="info">
        <div className="flex flex-col gap-4">
          <strong>
            {onlyPreBundlePurchases
              ? "Customers who bought this product before it became a bundle don't have access to the products in your bundle."
              : "Some of your customers don't have access to the latest content in your bundle."}
          </strong>
          Would you like to give them access and send them an email notification?
          {hasBundlePurchases && hasPreBundlePurchases ? (
            <Label>
              <Checkbox
                checked={includeChecked}
                onChange={(evt) => setIncludeChecked(evt.target.checked)}
                disabled={isLoading}
              />
              Also include customers who bought this product before it became a bundle
            </Label>
          ) : null}
          <Button
            color="primary"
            onClick={includePreBundlePurchases ? () => setIsConfirming(true) : updatePurchases}
            disabled={isLoading}
          >
            {isLoading ? "Updating..." : "Yes, update"}
          </Button>
        </div>
      </Alert>
      <Modal
        open={isConfirming}
        onClose={() => {
          if (!isLoading) setIsConfirming(false);
        }}
        title="Give earlier customers access?"
        footer={
          <>
            <Button onClick={() => setIsConfirming(false)} disabled={isLoading}>
              Cancel
            </Button>
            <Button color="primary" onClick={updatePurchases} disabled={isLoading}>
              {isLoading ? "Updating..." : "Yes, give access"}
            </Button>
          </>
        }
      >
        <div className="flex flex-col gap-4">
          <p>
            Customers who bought this product before it became a bundle will get access to the products now in the
            bundle. We'll email them to let them know.
          </p>
          <p>
            They'll keep their original content. When you update customers' access in the future, they'll be included.
          </p>
          <strong>This can't be undone.</strong>
        </div>
      </Modal>
    </>
  );
};
