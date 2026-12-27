import { router } from "@inertiajs/react";
import * as React from "react";

import { cancelLibraryTransfer } from "$app/data/library";
import { asyncVoid } from "$app/utils/promise";
import { assertResponseError } from "$app/utils/request";

import { type PendingTransfer } from "$app/components/Library/TransferModal";
import { showAlert } from "$app/components/server-components/Alert";
import { Alert } from "$app/components/ui/Alert";
import { LinkButton } from "$app/components/ui/LinkButton";

export const PendingTransferAlert = ({ transfer }: { transfer: PendingTransfer }) => {
  const [isCancelling, setIsCancelling] = React.useState(false);

  const cancel = asyncVoid(async () => {
    setIsCancelling(true);
    try {
      await cancelLibraryTransfer();
      showAlert("Transfer cancelled.", "success");
      // Stays disabled until the reload drops this alert, so a second click can't send another request.
      router.reload({ onFinish: () => setIsCancelling(false) });
    } catch (e) {
      setIsCancelling(false);
      assertResponseError(e);
      showAlert(e.message, "error");
    }
  });

  return (
    <Alert role="status" variant="info" className="mb-5 wrap-anywhere">
      Your transfer of {transfer.product_name ?? "everything in your Library"} to {transfer.to_email} is waiting for
      them to accept.{" "}
      <LinkButton onClick={cancel} disabled={isCancelling} className="disabled:cursor-not-allowed disabled:opacity-30">
        Cancel transfer
      </LinkButton>
    </Alert>
  );
};
