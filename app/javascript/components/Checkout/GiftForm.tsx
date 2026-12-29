import * as React from "react";

import { Button } from "$app/components/Button";
import { useState, getErrors, isProcessing } from "$app/components/Checkout/payment";
import { useFieldError } from "$app/components/Checkout/useFieldError";
import { Modal } from "$app/components/Modal";
import { Alert } from "$app/components/ui/Alert";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { LinkButton } from "$app/components/ui/LinkButton";
import { Switch } from "$app/components/ui/Switch";
import { Textarea } from "$app/components/ui/Textarea";

export const GiftForm = ({ isMembership, className }: { isMembership: boolean; className?: string | undefined }) => {
  const giftEmailUID = React.useId();
  const giftNoteUID = React.useId();
  const [cancellingPresetGift, setCancellingPresetGift] = React.useState(false);

  const [state, dispatch] = useState();
  const { gift } = state;
  const hasError = getErrors(state).has("gift");
  const error = useFieldError("gift", "Enter a valid email address.");
  // Toggling the gift option changes what gets charged (free trials are charged immediately
  // when gifted), which invalidates the locked FX quote — so like the tip and address fields,
  // these controls lock while a payment is in flight to keep the confirmed totals stable.
  const processing = isProcessing(state);

  return (
    <div className={`flex flex-col gap-4 ${className}`}>
      <Label className="flex w-full grow items-center gap-4">
        <Switch
          checked={!!gift}
          disabled={processing}
          onChange={(e) => {
            if (gift?.type === "anonymous") {
              e.preventDefault();
              setCancellingPresetGift(true);
            } else {
              dispatch({
                type: "set-value",
                gift: gift ? null : { type: "normal", email: "", note: "", hideGifter: false },
              });
            }
          }}
        />
        <h4>Give as a gift?</h4>
      </Label>

      {gift ? (
        <div className="flex w-full flex-col gap-4">
          {isMembership ? (
            <Alert variant="info">
              Note: Free trials will be charged immediately. The membership will not auto-renew. The recipient must
              update the payment method to renew the membership.
            </Alert>
          ) : null}
          {gift.type === "normal" ? (
            <Fieldset state={hasError ? "danger" : undefined}>
              <FieldsetTitle>
                <Label htmlFor={giftEmailUID}>Recipient email</Label>
              </FieldsetTitle>
              <Input
                id={giftEmailUID}
                type="email"
                value={gift.email}
                disabled={processing}
                onChange={(evt) => dispatch({ type: "set-value", gift: { ...gift, email: evt.target.value } })}
                aria-invalid={hasError}
                aria-describedby={error.describedBy}
              />
              {error.message}
            </Fieldset>
          ) : (
            <Alert variant="info">
              {gift.name}'s email has been hidden for privacy purposes.{" "}
              <LinkButton onClick={() => setCancellingPresetGift(true)}>Cancel gift option</LinkButton>
              <Modal
                open={cancellingPresetGift}
                onClose={() => setCancellingPresetGift(false)}
                footer={
                  <>
                    <Button onClick={() => setCancellingPresetGift(false)}>No, cancel</Button>
                    <Button
                      color="primary"
                      disabled={processing}
                      onClick={() => {
                        dispatch({ type: "set-value", gift: null });
                        setCancellingPresetGift(false);
                      }}
                    >
                      Yes, reset
                    </Button>
                  </>
                }
                title="Reset gift option?"
              >
                To gift this wishlist again, you will need to return to the wishlist page and select "Gift this
                product".
              </Modal>
            </Alert>
          )}
          <Fieldset className="w-full">
            <FieldsetTitle>
              <Label htmlFor={giftNoteUID}>Message (optional)</Label>
            </FieldsetTitle>
            <Textarea
              id={giftNoteUID}
              value={gift.note}
              disabled={processing}
              onChange={(evt) => dispatch({ type: "set-value", gift: { ...gift, note: evt.target.value } })}
              className="w-full"
            />
          </Fieldset>
          <Label className="flex w-full grow items-center gap-4">
            <Switch
              checked={!!gift.hideGifter}
              disabled={processing}
              onChange={() => dispatch({ type: "set-value", gift: { ...gift, hideGifter: !gift.hideGifter } })}
            />
            Stay anonymous to the recipient
          </Label>
        </div>
      ) : null}
    </div>
  );
};
