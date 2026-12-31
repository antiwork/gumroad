import * as React from "react";

import { type RichContent } from "$app/parsers/richContent";

import { removeFromBundle } from "$app/components/BundleEdit/removeFromBundle";
import { Button } from "$app/components/Button";
import { RichContentView } from "$app/components/Download/RichContent";
import { PurchaseInfoProvider } from "$app/components/DownloadPage/WithContent";
import { Modal } from "$app/components/Modal";
import { showAlert } from "$app/components/server-components/Alert";
import { FieldsetDescription } from "$app/components/ui/Fieldset";

const hasLicenseKey = (node: RichContent): boolean =>
  node.type === "licenseKey" || (node.content?.some(hasLicenseKey) ?? false);

// The text a bundle's page still shows from before the product became a bundle. It can only be removed.
export const BundlePageText = ({
  bundleId,
  text,
  onRemoved,
}: {
  bundleId: string;
  text: RichContent;
  onRemoved: () => void;
}) => {
  const [isConfirming, setIsConfirming] = React.useState(false);
  const [isRemoving, setIsRemoving] = React.useState(false);
  const headingId = React.useId();

  const removeText = async () => {
    setIsRemoving(true);
    const isGone = await removeFromBundle("text", Routes.remove_text_bundle_content_path(bundleId));
    setIsRemoving(false);
    setIsConfirming(false);
    if (!isGone) return;
    showAlert("Text removed.", "success");
    onRemoved();
  };

  return (
    <section className="grid gap-4">
      <div className="grid gap-2">
        <h2 id={headingId}>Text</h2>
        <FieldsetDescription>Buyers still see this text from before the product became a bundle.</FieldsetDescription>
      </div>
      <div
        role="region"
        aria-labelledby={headingId}
        tabIndex={0}
        className="max-h-96 overflow-auto rounded-sm border border-border bg-background p-4"
      >
        <BundlePageTextView text={text} />
      </div>
      <div>
        <Button onClick={() => setIsConfirming(true)}>Remove text</Button>
      </div>
      {isConfirming ? (
        <Modal
          open
          allowClose={!isRemoving}
          onClose={() => setIsConfirming(false)}
          title="Remove this text?"
          footer={
            <>
              <Button disabled={isRemoving} onClick={() => setIsConfirming(false)}>
                Cancel
              </Button>
              <Button color="danger" disabled={isRemoving} onClick={() => void removeText()}>
                {isRemoving ? "Removing..." : "Remove"}
              </Button>
            </>
          }
        >
          {hasLicenseKey(text)
            ? "Buyers will no longer see it, and new buyers will not get a license key."
            : "Buyers will no longer see it."}{" "}
          You can't undo this. Your files and products will stay in the bundle.
        </Modal>
      ) : null}
    </section>
  );
};

// Shows the text as buyers see it. The disabled fieldset keeps its form fields from sending anything.
export const BundlePageTextView = ({ text }: { text: RichContent }) => (
  <fieldset disabled className="m-0 min-w-0 border-0 p-0">
    <PurchaseInfoProvider value={{ purchaseId: null, redirectId: "", token: "" }}>
      <RichContentView richContent={text} saleInfo={null} license={null} />
    </PurchaseInfoProvider>
  </fieldset>
);
