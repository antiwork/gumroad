import { router } from "@inertiajs/react";
import * as React from "react";

import { Button } from "$app/components/Button";
import { Modal } from "$app/components/Modal";
import { Alert } from "$app/components/ui/Alert";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Label } from "$app/components/ui/Label";

type SkipReason = "shipping" | "email" | "account_email" | "other";

export type SkippedBuyers = {
  count: number;
  groups: { reason: SkipReason; count: number; buyers: { id: string; label: string }[] }[];
};

const ContactSupportLink = () => <a href={Routes.help_center_root_path()}>contact support</a>;

const SKIP_REASONS: Record<SkipReason, { title: string; advice: React.ReactNode }> = {
  shipping: {
    title: "No shipping address",
    advice:
      "To give them the other products, remove any product that needs a shipping address, save your changes, and update again. New buyers won't get that product either.",
  },
  email: {
    title: "Email address isn't valid",
    advice: "Open the sale, correct the email, and update again.",
  },
  account_email: {
    title: "Email address isn't valid, and you can't edit it",
    advice: (
      <>
        These customers have a Gumroad account. To correct their email, <ContactSupportLink />.
      </>
    ),
  },
  other: {
    title: "Something went wrong",
    advice: (
      <>
        Update again. If you still see these customers here, <ContactSupportLink />.
      </>
    ),
  },
};

const SkippedBuyersNotice = ({ count, groups }: SkippedBuyers) => (
  <Alert role="status" variant="warning">
    <div className="flex flex-col gap-4">
      <div>
        <strong>
          {count === 1
            ? "1 earlier customer didn't get the bundle's products"
            : `${count} earlier customers didn't get the bundle's products`}
        </strong>
        <p>We haven't emailed them.{groups.length === 0 ? " The seller can see who and why on this page." : null}</p>
      </div>
      {groups.map(({ reason, count, buyers }) => (
        <div key={reason} className="break-words">
          <strong>{SKIP_REASONS[reason].title}:</strong>{" "}
          {buyers.map(({ id, label }, index) => (
            <React.Fragment key={id}>
              {index > 0 ? ", " : null}
              <a href={Routes.customer_sale_path(id)}>{label}</a>
            </React.Fragment>
          ))}
          {buyers.length === 0
            ? `${count} ${count === 1 ? "customer" : "customers"}`
            : count > buyers.length
              ? ` and ${count - buyers.length} more`
              : null}
          <p>{SKIP_REASONS[reason].advice}</p>
        </div>
      ))}
    </div>
  </Alert>
);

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
      {skippedBuyers ? <SkippedBuyersNotice {...skippedBuyers} /> : null}
      <Alert role="status" variant="info">
        <div className="flex flex-col gap-4">
          <strong>
            {onlyPreBundlePurchases
              ? "Customers who bought this product before it became a bundle don't have access to the products in your bundle."
              : "Some of your customers don't have access to the latest content in your bundle."}
          </strong>
          {!skippedBuyers || !onlyPreBundlePurchases
            ? "Would you like to give them access and send them an email notification?"
            : skippedBuyers.groups.length > 0
              ? "Fixed the problem? Update again to include these customers."
              : "After the seller fixes the problem, update again to include these customers."}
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
