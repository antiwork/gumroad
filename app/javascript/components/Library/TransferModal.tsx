import * as React from "react";

import { createLibraryTransfer } from "$app/data/library";
import { asyncVoid } from "$app/utils/promise";
import { assertResponseError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { Modal } from "$app/components/Modal";
import { showAlert } from "$app/components/server-components/Alert";
import { Alert } from "$app/components/ui/Alert";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { Radio } from "$app/components/ui/Radio";

export type PendingTransfer = {
  to_email: string;
  // null when the transfer covers the whole Library.
  product_name: string | null;
};

export const TransferModal = ({
  purchaseId,
  productName,
  pendingTransfer,
  returnFocusTo,
  onClose,
  onSent,
}: {
  purchaseId: string;
  productName: string;
  pendingTransfer: PendingTransfer | null;
  returnFocusTo: HTMLElement | null;
  onClose: () => void;
  onSent: () => void;
}) => {
  const uid = React.useId();
  const [email, setEmail] = React.useState("");
  const [everything, setEverything] = React.useState(false);
  const [error, setError] = React.useState<string | null>(null);
  const [isSending, setIsSending] = React.useState(false);

  const send = asyncVoid(async () => {
    if (isSending) return;
    const to_email = email.trim();
    setError(null);
    setIsSending(true);
    try {
      await createLibraryTransfer(everything ? { to_email, everything: true } : { to_email, purchase_id: purchaseId });
      showAlert(`Transfer sent. We emailed ${to_email} a link to accept it.`, "success");
      onSent();
    } catch (e) {
      assertResponseError(e);
      setError(e.message);
    } finally {
      setIsSending(false);
    }
  });

  // Closing mid-request would hide the server's answer.
  const close = () => {
    if (!isSending) onClose();
  };

  return (
    <Modal
      open
      onClose={close}
      // Modal has no Dialog.Trigger, so Radix would drop focus to the body on close.
      onCloseAutoFocus={(event) => {
        event.preventDefault();
        returnFocusTo?.focus();
      }}
      title="Transfer to another email"
      className="w-140 max-w-[calc(100vw-2rem)] max-sm:p-4"
      footer={
        <>
          <Button onClick={close} disabled={isSending}>
            Cancel
          </Button>
          <Button color="accent" type="submit" form={`${uid}-form`} disabled={isSending}>
            {isSending ? "Sending..." : "Send transfer"}
          </Button>
        </>
      }
    >
      <form
        id={`${uid}-form`}
        className="flex flex-col gap-4"
        aria-describedby={error ? `${uid}-error` : undefined}
        onSubmit={(e) => {
          e.preventDefault();
          send();
        }}
      >
        <Fieldset>
          <FieldsetTitle>
            <Label htmlFor={`${uid}-email`}>Recipient's email</Label>
          </FieldsetTitle>
          <Input
            id={`${uid}-email`}
            type="email"
            required
            autoFocus
            autoComplete="off"
            value={email}
            onChange={(e) => setEmail(e.target.value)}
            aria-describedby={error ? `${uid}-error` : undefined}
          />
        </Fieldset>
        <Fieldset>
          <FieldsetTitle>What to transfer</FieldsetTitle>
          <Label>
            <Radio name={`${uid}-scope`} checked={!everything} onChange={() => setEverything(false)} />
            <span className="min-w-0 wrap-anywhere">Only {productName}</span>
          </Label>
          <Label>
            <Radio name={`${uid}-scope`} checked={everything} onChange={() => setEverything(true)} />
            Everything in my Library
          </Label>
        </Fieldset>
        <ul className="list-disc pl-5">
          <li>Nothing changes until they accept. Then it moves from your Library to theirs.</li>
          <li>Memberships renew on their card, not yours.</li>
          <li>They also get the receipts, which can show your name, address and the last 4 digits of your card.</li>
          <li>A product bought in a bundle moves with the whole bundle.</li>
        </ul>
        {pendingTransfer ? (
          <Alert role="status" variant="warning" className="wrap-anywhere">
            This replaces your pending transfer to {pendingTransfer.to_email}.
          </Alert>
        ) : null}
        {error ? (
          <Alert id={`${uid}-error`} variant="danger">
            {error}
          </Alert>
        ) : null}
      </form>
    </Modal>
  );
};
