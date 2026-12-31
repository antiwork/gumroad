import { CreditCard } from "@boxicons/react";
import { CardElement, Elements } from "@stripe/react-stripe-js";
import { StripeCardElement, StripeCardElementChangeEvent } from "@stripe/stripe-js";
import * as React from "react";

import { cardTypeNames, SavedCreditCard } from "$app/parsers/card";
import { getStripeInstance } from "$app/utils/stripe_loader";

import { Button } from "$app/components/Button";
import {
  getCheckoutCardElementStyle,
  useCheckoutAppearance,
  useCheckoutTheme,
  useCheckoutStripeFonts,
  useNeutralCheckoutThemeColors,
} from "$app/components/Checkout/checkoutTheme";
import { ManageRow } from "$app/components/Checkout/ManageRow";
import { useFont } from "$app/components/DesignSettings";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { InputGroup } from "$app/components/ui/InputGroup";
import { Label } from "$app/components/ui/Label";
import { LinkButton } from "$app/components/ui/LinkButton";

export const CreditCardInput = ({
  disabled,
  savedCreditCard,
  invalid,
  error,
  onReady,
  useSavedCard,
  setUseSavedCard,
  onChange,
  enableLink = false,
  savedCardAsRow = false,
}: {
  disabled?: boolean;
  savedCreditCard: SavedCreditCard | null;
  invalid?: boolean;
  // Why the card was refused.
  error?: string | undefined;
  onReady: (element: StripeCardElement) => void;
  useSavedCard: boolean;
  setUseSavedCard: (value: boolean) => void;
  onChange?: (evt: StripeCardElementChangeEvent) => void;
  enableLink?: boolean;
  // The saved card is a line with a button, and the fields come only for another card.
  savedCardAsRow?: boolean;
}) => {
  const checkoutTheme = useCheckoutTheme();
  const appearance = useCheckoutAppearance();
  const neutralColors = useNeutralCheckoutThemeColors();
  const font = useFont();
  const baseStripeStyle = checkoutTheme
    ? getCheckoutCardElementStyle(checkoutTheme, appearance)
    : {
        fontFamily: `${font.name}, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif`,
        color: neutralColors.text,
        iconColor: neutralColors.placeholder,
        "::placeholder": { color: neutralColors.placeholder },
      };

  const savedCardName = savedCreditCard
    ? `${cardTypeNames[savedCreditCard.type]} •••• ${savedCreditCard.number.slice(-4)}`
    : "";
  const marked = invalid || !!error;
  const state = marked ? "danger" : undefined;
  const savedCardRow =
    savedCreditCard && savedCardAsRow ? (
      <Fieldset state={useSavedCard ? state : undefined}>
        <ManageRow
          title={useSavedCard ? savedCardName : "New card"}
          detail={
            useSavedCard
              ? savedCreditCard.expiration_date && `Expires ${savedCreditCard.expiration_date}`
              : `Replaces ${savedCardName}`
          }
        >
          <Button
            size="sm"
            className="min-h-11 px-4"
            disabled={disabled}
            onClick={() => setUseSavedCard(!useSavedCard)}
          >
            {useSavedCard ? "Change card" : "Keep old card"}
          </Button>
        </ManageRow>
        {useSavedCard && error ? <FieldsetDescription role="alert">{error}</FieldsetDescription> : null}
      </Fieldset>
    ) : null;
  if (savedCardRow && useSavedCard) return savedCardRow;

  const fields = (
    <Fieldset state={state}>
      <FieldsetTitle>
        <Label>Card information</Label>
        {savedCreditCard && !savedCardAsRow ? (
          <LinkButton className="font-normal" disabled={disabled} onClick={() => setUseSavedCard(!useSavedCard)}>
            {useSavedCard ? "Use a different card?" : "Use saved card"}
          </LinkButton>
        ) : null}
      </FieldsetTitle>
      {savedCreditCard && useSavedCard ? (
        <InputGroup readOnly aria-label="Saved credit card">
          <CreditCard className="size-5" />
          <span>{savedCreditCard.number}</span>
          <span style={{ marginLeft: "auto" }}>{savedCreditCard.expiration_date}</span>
        </InputGroup>
      ) : (
        <InputGroup disabled={disabled} aria-label="Card information" aria-invalid={marked}>
          <StripeElementsProvider>
            <CardElement
              // As high as a line of text in any other field: Stripe's own line is lower.
              className="flex min-h-[1lh] flex-1 flex-col justify-center"
              options={{
                style: { base: baseStripeStyle ?? {} },
                hidePostalCode: true,
                disabled: disabled ?? false,
                disableLink: !enableLink,
                hideIcon: true,
              }}
              onReady={onReady}
              {...(onChange ? { onChange } : {})}
            />
          </StripeElementsProvider>
        </InputGroup>
      )}
      {error ? <FieldsetDescription role="alert">{error}</FieldsetDescription> : null}
    </Fieldset>
  );
  return (
    <>
      {savedCardRow}
      {fields}
    </>
  );
};

export const StripeElementsProvider = ({ children }: { children: React.ReactNode }) => {
  const [stripePromise] = React.useState(getStripeInstance);
  const font = useFont();

  // Since Stripe Elements are rendered in iframes, we need to explicitly pass in the font source & input styles
  const stripeFonts = useCheckoutStripeFonts(font);

  return (
    <Elements stripe={stripePromise} options={{ fonts: stripeFonts }}>
      {children}
    </Elements>
  );
};
