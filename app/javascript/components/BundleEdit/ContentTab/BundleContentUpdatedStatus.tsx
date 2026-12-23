import { router } from "@inertiajs/react";
import * as React from "react";

import { Button } from "$app/components/Button";
import { Modal } from "$app/components/Modal";
import { Alert } from "$app/components/ui/Alert";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Label } from "$app/components/ui/Label";

type BundleContentUpdatedStatusProps = {
  id: string;
  hasBundlePurchases: boolean;
  hasPreBundlePurchases: boolean;
};

export const BundleContentUpdatedStatus = ({
  id,
  hasBundlePurchases,
  hasPreBundlePurchases,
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
            They'll keep their original content. If you add more products later, click “Yes, update” to give these
            customers access to them too.
          </p>
          <strong>This can't be undone.</strong>
        </div>
      </Modal>
    </>
  );
};
