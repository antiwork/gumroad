import * as React from "react";

import { getErrors, isProcessing, useState } from "$app/components/Checkout/payment";
import { getWithdrawalConsent } from "$app/components/Checkout/withdrawalConsent";
import { Card } from "$app/components/ui/Card";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Fieldset, FieldsetDescription } from "$app/components/ui/Fieldset";
import { Label } from "$app/components/ui/Label";

// UK Consumer Contracts Regulations 2013 reg 37 and EU Directive 2011/83 art 16(m): two separate
// confirmations, each unticked by default and each required. Keep them as two boxes; never merge
// them, pre-tick them or tick one from the other.
const STATEMENT_ORDER = ["immediate_supply", "loss_of_right"] as const;

export const WITHDRAWAL_CONSENT_ERROR = "Confirm this to continue.";

const ProductNames = ({ names }: { names: string[] }) => (
  <>
    {names.map((name, index) => (
      <React.Fragment key={`${index}-${name}`}>
        {index === 0 ? null : index === names.length - 1 ? " and " : ", "}
        <strong className="font-bold break-words">{name}</strong>
      </React.Fragment>
    ))}
  </>
);

export const WithdrawalConsentField = ({ className }: { className?: string | undefined }) => {
  const [state, dispatch] = useState();
  const uid = React.useId();
  const consent = getWithdrawalConsent(state);

  if (!consent) return null;

  const errors = getErrors(state);
  const disabled = isProcessing(state);
  // When only part of the cart is covered, the buyer must see which products the two boxes are about.
  const namesCoveredProducts = !consent.coversWholeCart && consent.productNames.length > 0;

  return (
    <Card>
      <div className={className}>
        <section
          className="flex grow flex-col gap-4"
          aria-labelledby={`${uid}-title`}
          aria-describedby={`${uid}-intro`}
        >
          <div className="flex flex-col gap-1">
            <h4 id={`${uid}-title`} className="text-base sm:text-lg">
              Immediate delivery
            </h4>
            <p id={`${uid}-intro`} className="text-muted">
              You get {namesCoveredProducts ? <ProductNames names={consent.productNames} /> : "your purchase"} as soon
              as you pay. Please confirm two things first.
            </p>
          </div>
          {STATEMENT_ORDER.map((name) => {
            const key = consent.keys[name];
            const hasError = errors.has(`customFields.${key}`);
            const errorId = `${uid}-${name}-error`;
            return (
              <Fieldset key={name} state={hasError ? "danger" : undefined}>
                <Label className="items-start">
                  <Checkbox
                    checked={state.customFieldValues[key] === "true"}
                    aria-required
                    aria-invalid={hasError}
                    aria-describedby={hasError ? errorId : undefined}
                    onChange={(e) => dispatch({ type: "set-custom-field", key, value: e.target.checked ? "true" : "" })}
                    style={{ margin: 0 }}
                    disabled={disabled}
                  />
                  {/* One span: Label is inline-flex with a gap, so loose siblings get crushed. */}
                  <span className="min-w-0">{consent.statements[name]}</span>
                </Label>
                {hasError ? <FieldsetDescription id={errorId}>{WITHDRAWAL_CONSENT_ERROR}</FieldsetDescription> : null}
              </Fieldset>
            );
          })}
          <small className="text-muted">
            Your other legal rights stay the same, for example if a product is faulty.
          </small>
        </section>
      </div>
    </Card>
  );
};
