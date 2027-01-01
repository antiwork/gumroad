import { Apple, CreditCard, Google, Paypal } from "@boxicons/react";
import { loadScript as loadPaypal, PayPalNamespace } from "@paypal/paypal-js";
import { useStripe } from "@stripe/react-stripe-js";
import {
  CanMakePaymentResult,
  PaymentRequestPaymentMethodEvent,
  PaymentRequestShippingAddress,
  PaymentRequestShippingAddressEvent,
  StripeCardElement,
  StripeElements,
} from "@stripe/stripe-js";
import { DataCollector, PayPal } from "braintree-web";
import * as BraintreeClient from "braintree-web/client";
import * as BraintreeDataCollector from "braintree-web/data-collector";
import * as BraintreePaypal from "braintree-web/paypal";
import * as React from "react";

import { useBraintreeToken } from "$app/data/braintree_client_token_data";
import {
  createPaymentElementConfirmationToken,
  isWalletPaymentElementType,
  paymentElementBillingDetailsCollection,
  paymentElementRequiresFullName,
  preparePaymentRequestPaymentMethodData,
} from "$app/data/card_payment_method_data";
import { CardSetupRecaptcha, type RunCardSetupRecaptcha } from "$app/data/card_setup_recaptcha";
import { paymentElementOpensWindow } from "$app/data/payment_element_methods";
import {
  getPaymentMethodResult,
  getPaymentRequestPaymentMethodResult,
  getReusablePaymentMethodResult,
  getReusablePaymentRequestPaymentMethodResult,
  SelectedPaymentMethod,
} from "$app/data/payment_method_result";
import { createBillingAgreement, createBillingAgreementToken, createOneTimeOrder } from "$app/data/paypal";
import { PurchasePaymentMethod } from "$app/data/purchase";
import { assert, assertDefined } from "$app/utils/assert";
import { classNames } from "$app/utils/classNames";
import { checkEmailForTypos as checkEmailForTyposUtil } from "$app/utils/email";
import { isInAppBrowser } from "$app/utils/inAppBrowser";
import { asyncVoid } from "$app/utils/promise";
import { scrollIntoView } from "$app/utils/scrollIntoView";

import { Button } from "$app/components/Button";
import { persistAcknowledgedEmail } from "$app/components/Checkout/acknowledgedEmails";
import { getApplePayRecurringPaymentRequest } from "$app/components/Checkout/applePayRecurringPaymentRequest";
import { useCheckoutAppearance, useShouldInvertNativePayPalButton } from "$app/components/Checkout/checkoutTheme";
import { CreditCardInput, StripeElementsProvider } from "$app/components/Checkout/CreditCardInput";
import { CustomFields } from "$app/components/Checkout/CustomFields";
import { resolveHeldWalletPayment, type HeldWalletPayment } from "$app/components/Checkout/heldWalletPayment";
import { InAppBrowserNotice } from "$app/components/Checkout/InAppBrowserNotice";
import { LuluNotice } from "$app/components/Checkout/LuluNotice";
import {
  addressFields,
  canHoldPress,
  canUsePaypalOneTimeOrder,
  canUseStripePaymentElement,
  canUseStripePaymentElementClientConfirm,
  getErrors,
  getStripePaymentElementAmount,
  getStripePaymentElementMountCurrency,
  getChargeTodayPrice,
  getShippingCountryCodes,
  getTotalPrice,
  getUnshippableProducts,
  hasShipping,
  holdsPaymentElementWhileStale,
  isCardReadyToPay,
  isAbovePayPalMaximum,
  isProcessing,
  isSubmitDisabled,
  mayOfferOtherSellersProduct,
  PaymentMethodType,
  Product as CheckoutProduct,
  type State,
  paypalBillingAddressChangesTaxLocation,
  normalizePayPalCountryCode,
  paymentElementCollectsFullBillingDetails,
  requiresPaymentElementReusablePaymentMethod,
  requiresReusablePaymentMethodForCardCollection,
  requiresPayment,
  requiresReusablePaymentMethod,
  shouldSuppressClientConfirmWallets,
  clientConfirmSignedTotalWalletsAllowed,
  BUYER_CURRENCY_QUOTE_REFRESH_MESSAGE,
  PayRecapContext,
  usePayLabel,
  useState,
} from "$app/components/Checkout/payment";
import { getPaymentElementApplePayOption } from "$app/components/Checkout/paymentElementApplePayOption";
import { PaymentElementController, PaymentElementInput } from "$app/components/Checkout/PaymentElementInput";
import { useFieldError } from "$app/components/Checkout/useFieldError";
import { applyWalletBillingAddressToCheckout } from "$app/components/Checkout/walletBillingAddress";
import { needsWithdrawalConsent } from "$app/components/Checkout/withdrawalConsent";
import { WithdrawalConsentField } from "$app/components/Checkout/WithdrawalConsentField";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { Popover, PopoverAnchor, PopoverContent } from "$app/components/Popover";
import { showAlert } from "$app/components/server-components/Alert";
import { Skeleton } from "$app/components/Skeleton";
import { Alert } from "$app/components/ui/Alert";
import { Card, CardContent } from "$app/components/ui/Card";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { LinkButton } from "$app/components/ui/LinkButton";
import { Radio } from "$app/components/ui/Radio";
import { Select } from "$app/components/ui/Select";
import { useOnChange, useOnChangeSync } from "$app/components/useOnChange";
import {
  RECAPTCHA_CANCELLED_MESSAGE,
  RECAPTCHA_UNAVAILABLE_MESSAGE,
  RecaptchaCancelledError,
  RecaptchaDisclosure,
  RecaptchaUnavailableError,
  useRecaptcha,
} from "$app/components/useRecaptcha";
import { useRefToLatest } from "$app/components/useRefToLatest";
import { useRunOnce } from "$app/components/useRunOnce";

import { Product } from "./cartState";

const CountryInput = () => {
  const [state, dispatch] = useState();
  const uid = React.useId();
  const errors = getErrors(state);
  const countryError = useFieldError("country", "Choose a country.");
  const shippingCountryCodes = React.useMemo(() => getShippingCountryCodes(state), [state.products]);
  const unshippableProducts = getUnshippableProducts(state);

  // UnshippableProductsAlert explains this at the top of the shipping card.
  if (unshippableProducts.length > 0) return null;

  const unshippableCountryName =
    state.country === "" && state.unshippableCountry ? state.countries[state.unshippableCountry] : undefined;

  // A state or province from a list belongs to its own country, a county the buyer typed may stay.
  const stateIn = (country: string) => {
    if (country === "CA") return state.caProvinces[0];
    if (country === "US" || state.usStates.includes(state.state) || state.caProvinces.includes(state.state)) return "";
    return state.state;
  };

  return (
    <Fieldset state={errors.has("country") ? "danger" : undefined}>
      <FieldsetTitle>
        <Label htmlFor={`${uid}country`}>Country</Label>
      </FieldsetTitle>
      <Select
        id={`${uid}country`}
        aria-invalid={errors.has("country")}
        aria-describedby={unshippableCountryName ? `${uid}country-unshippable` : countryError.describedBy}
        value={state.country}
        onChange={(e) => dispatch({ type: "set-value", country: e.target.value, state: stateIn(e.target.value) })}
        disabled={isProcessing(state)}
      >
        {state.country === "" ? (
          <option value="" disabled>
            Choose a country
          </option>
        ) : null}
        {(shippingCountryCodes.size > 0 ? [...shippingCountryCodes] : Object.keys(state.countries)).map(
          (countryCode) => (
            <option key={state.countries[countryCode]} value={countryCode}>
              {state.countries[countryCode]}
            </option>
          ),
        )}
      </Select>
      {unshippableCountryName ? (
        // Muted text is below 4.5:1 and this is the only explanation of why the country was cleared.
        // Conditional because classNames merges, so it would also override the danger color.
        <FieldsetDescription
          id={`${uid}country-unshippable`}
          className={errors.has("country") ? undefined : "text-inherit"}
        >
          This order can't be shipped to your country ({unshippableCountryName}). Choose the country you're shipping to.
        </FieldsetDescription>
      ) : (
        countryError.message
      )}
    </Fieldset>
  );
};

const UnshippableProductsAlert = () => {
  const [state] = useState();
  const unshippableProducts = getUnshippableProducts(state);
  if (unshippableProducts.length === 0) return null;

  return (
    <Alert variant="danger">
      {unshippableProducts.map((product) => product.name).join(", ")} can't be shipped to any country right now.
      {unshippableProducts.length < state.products.length
        ? ` Remove ${unshippableProducts.length === 1 ? "it" : "them"} from your cart to buy the rest.`
        : null}
    </Alert>
  );
};

// Physical orders to these countries are taxed at checkout (or have no import step). Everywhere
// else the carrier may collect import VAT/duty on delivery, which Gumroad doesn't remit (gp#3730).
const COUNTRIES_WITHOUT_IMPORT_CHARGES = new Set(["US", "CA", "GB"]);

const ImportChargesNotice = () => {
  const [state] = useState();
  if (!state.country || COUNTRIES_WITHOUT_IMPORT_CHARGES.has(state.country)) return null;

  return (
    <Alert role="status" variant="info">
      Import taxes and duties may be charged by the carrier on delivery. They aren't included in this price.
    </Alert>
  );
};

const StateInput = () => {
  const [state, dispatch] = useState();
  const uid = React.useId();
  const errors = getErrors(state);

  let stateLabel: string;
  let states: string[] | null = null;
  switch (state.country) {
    case "US":
      stateLabel = "State";
      states = state.usStates;
      break;
    case "PH":
      stateLabel = "State";
      break;
    case "CA":
      stateLabel = "Province";
      states = state.caProvinces;
      break;
    default:
      stateLabel = "County";
      break;
  }
  const error = useFieldError("state", `${states ? "Choose a" : "Enter your"} ${stateLabel.toLowerCase()}.`);

  return (
    <Fieldset state={errors.has("state") ? "danger" : undefined}>
      <FieldsetTitle>
        <Label htmlFor={`${uid}state`}>{stateLabel}</Label>
      </FieldsetTitle>
      {(state.country === "US" || state.country === "CA") && states !== null ? (
        <Select
          id={`${uid}state`}
          value={state.state}
          aria-invalid={errors.has("state")}
          aria-describedby={error.describedBy}
          onChange={(e) => dispatch({ type: "set-value", state: e.target.value })}
          disabled={isProcessing(state)}
        >
          {/* Without an option of its own, such a value shows as the first state of the list. */}
          {states.includes(state.state) ? null : (
            <option value={state.state} disabled={!state.state}>
              {state.state || "Choose"}
            </option>
          )}
          {states.map((state) => (
            <option key={state} value={state}>
              {state}
            </option>
          ))}
        </Select>
      ) : (
        <Input
          id={`${uid}state`}
          type="text"
          aria-invalid={errors.has("state")}
          aria-describedby={error.describedBy}
          disabled={isProcessing(state)}
          value={state.state}
          onChange={(e) => dispatch({ type: "set-value", state: e.target.value })}
        />
      )}
      {error.message}
    </Fieldset>
  );
};

const ZipCodeInput = () => {
  const [state, dispatch] = useState();
  const uid = React.useId();
  const errors = getErrors(state);
  const label = state.country === "US" || state.country === "PH" ? "ZIP code" : "Postal";
  const error = useFieldError("zipCode", label === "ZIP code" ? "Enter your ZIP code." : "Enter your postal code.");

  return (
    <Fieldset state={errors.has("zipCode") ? "danger" : undefined}>
      <FieldsetTitle>
        <Label htmlFor={`${uid}zipCode`}>{label}</Label>
      </FieldsetTitle>
      <Input
        id={`${uid}zipCode`}
        type="text"
        aria-invalid={errors.has("zipCode")}
        aria-describedby={error.describedBy}
        value={state.zipCode}
        onChange={(e) => dispatch({ type: "set-value", zipCode: e.target.value })}
        disabled={isProcessing(state)}
      />
      {error.message}
    </Fieldset>
  );
};

export const SharedInputs = () => {
  const compact = useCheckoutAppearance()?.compact ?? false;
  const uid = React.useId();
  const loggedInUser = useLoggedInUser();
  const [state, dispatch] = useState();
  const errors = getErrors(state);
  const emailError = useFieldError("email", "Enter a valid email address.");
  const fullNameError = useFieldError("fullName", "Enter your full name.");

  const checkForEmailTypos = () => {
    if (state.acknowledgedEmails.has(state.email)) return;
    checkEmailForTyposUtil(state.email, (suggestion) => {
      dispatch({ type: "set-value", emailTypoSuggestion: suggestion.full });
    });
  };

  const rejectEmailTypoSuggestion = () => {
    // Persist here rather than in the reducer so the reducer stays free of side effects.
    persistAcknowledgedEmail(state.email);
    dispatch({ type: "acknowledge-email-typo", email: state.email });
  };

  const acceptEmailTypoSuggestion = () => {
    if (!state.emailTypoSuggestion) return;
    persistAcknowledgedEmail(state.emailTypoSuggestion);
    dispatch({ type: "set-value", email: state.emailTypoSuggestion });
    dispatch({ type: "acknowledge-email-typo", email: state.emailTypoSuggestion });
  };

  const [showVatIdInput, setShowVatIdInput] = React.useState(false);
  React.useEffect(
    () =>
      setShowVatIdInput((prevShowVatIdInput) =>
        state.surcharges.type === "loaded"
          ? state.surcharges.result.has_vat_id_input || state.surcharges.result.vat_id_valid
          : prevShowVatIdInput,
      ),
    [state.surcharges],
  );

  let vatLabel;
  switch (state.country) {
    case "AE":
    case "BH":
      vatLabel = "Business TRN ID (optional)";
      break;
    case "AU":
      vatLabel = "Business ABN ID (optional)";
      break;
    case "BY":
      vatLabel = "Business UNP ID (optional)";
      break;
    case "CL":
      vatLabel = "Business RUT ID (optional)";
      break;
    case "CO":
      vatLabel = "Business NIT ID (optional)";
      break;
    case "CR":
      vatLabel = "Business CPJ ID (optional)";
      break;
    case "EC":
      vatLabel = "Business RUC ID (optional)";
      break;
    case "EG":
      vatLabel = "Business TN ID (optional)";
      break;
    case "GE":
    case "KZ":
    case "MA":
    case "TH":
      vatLabel = "Business TIN ID (optional)";
      break;
    case "KE":
      vatLabel = "Business KRA PIN (optional)";
      break;
    case "KR":
      vatLabel = "Business BRN ID (optional)";
      break;
    case "RU":
      vatLabel = "Business INN ID (optional)";
      break;
    case "RS":
      vatLabel = "Business PIB ID (optional)";
      break;
    case "SG":
    case "IN":
      vatLabel = "Business GST ID (optional)";
      break;
    case "TR":
      vatLabel = "Business VKN ID (optional)";
      break;
    case "UA":
      vatLabel = "Business EDRPOU ID (optional)";
      break;
    case "CA":
      vatLabel = "Business QST ID (optional)";
      break;
    case "IS":
      vatLabel = "Business VSK ID (optional)";
      break;
    case "MX":
      vatLabel = "Business RFC ID (optional)";
      break;
    case "MY":
      vatLabel = "Business SST ID (optional)";
      break;
    case "NG":
      vatLabel = "Business FIRS TIN (optional)";
      break;
    case "NO":
      vatLabel = "Business MVA ID (optional)";
      break;
    case "OM":
      vatLabel = "Business VAT Number (optional)";
      break;
    case "NZ":
      vatLabel = "Business IRD ID (optional)";
      break;
    case "JP":
      vatLabel = "Business CN ID (optional)";
      break;
    case "VN":
      vatLabel = "Business MST ID (optional)";
      break;
    case "TZ":
      vatLabel = "Business TRA TIN (optional)";
      break;
    default:
      vatLabel = "Business VAT ID (optional)";
      break;
  }

  // When the Payment Element collects the buyer's full street address itself (UPI on digital
  // carts), checkout's own Country/ZIP fields hide so nothing is asked for twice, and the
  // pane's country drives the tax location once the payment tokenizes (see the client-confirm
  // submit effect). The Full name field stays visible: name remains checkout's own field for
  // every selection — the pane's name field is pinned to "never" (a name typed before switching
  // to UPI cannot be carried into the pane's defaultValues after it renders, so moving the
  // field would force the buyer to retype it — PR #6191 review) and tokenization passes the
  // form's name alongside.
  const elementCollectsFullBillingDetails = paymentElementCollectsFullBillingDetails(state);
  const payable = requiresPayment(state);
  const showCountryInput = !(hasShipping(state) || !payable) && !elementCollectsFullBillingDetails;
  const showFullNameInput = payable && !hasShipping(state);

  // These fields render inside the same box as the "Pay with" section (one card: email address,
  // then the payment methods right below) rather than a separate "Contact information" card, so
  // this component returns bare fieldsets for the caller's flex column.
  return (
    <>
      <Fieldset state={errors.has("email") ? "danger" : undefined}>
        <FieldsetTitle>
          <Label htmlFor={`${uid}email`}>Email address</Label>
        </FieldsetTitle>
        <div className="relative inline-block w-full">
          <Popover open={!!state.emailTypoSuggestion}>
            <PopoverAnchor>
              <Input
                id={`${uid}email`}
                type="email"
                aria-invalid={errors.has("email")}
                aria-describedby={emailError.describedBy}
                value={state.email}
                onChange={(evt) => dispatch({ type: "set-value", email: evt.target.value.toLowerCase() })}
                disabled={
                  (loggedInUser && loggedInUser.email !== null) ||
                  // Gumroad asks this address before the price goes up, so the seller's own page cannot change it.
                  state.products.some((product) => product.manage_session) ||
                  isProcessing(state)
                }
                onBlur={checkForEmailTypos}
              />
            </PopoverAnchor>
            {/* Open upward: on paid carts the payment methods (and on free carts the
                    pay/download button) sit right below the email field, and a downward
                    popover covers them, blocking the purchase until the buyer answers. */}
            <PopoverContent className="grid gap-2" matchTriggerWidth side="top">
              <div>Did you mean {state.emailTypoSuggestion}?</div>
              <div className="flex gap-2">
                <Button onClick={rejectEmailTypoSuggestion}>No</Button>
                <Button onClick={acceptEmailTypoSuggestion}>Yes</Button>
              </div>
            </PopoverContent>
          </Popover>
        </div>
        {emailError.message}
      </Fieldset>
      {showFullNameInput ? (
        <Fieldset state={errors.has("fullName") ? "danger" : undefined}>
          <FieldsetTitle>
            <Label htmlFor={`${uid}fullName`}>Full name</Label>
          </FieldsetTitle>
          <Input
            id={`${uid}fullName`}
            type="text"
            aria-invalid={errors.has("fullName")}
            aria-describedby={fullNameError.describedBy}
            value={state.fullName}
            onChange={(e) => dispatch({ type: "set-value", fullName: e.target.value })}
            disabled={isProcessing(state)}
          />
          {fullNameError.message}
        </Fieldset>
      ) : null}
      {showCountryInput ? (
        <div
          style={{
            display: "grid",
            // Without its boxes a compact form keeps the pair together on a phone 375 pixels wide.
            gridTemplateColumns: `repeat(auto-fit, minmax(min((${compact ? "18rem" : "20rem"} - 100%) * 1000, 100%), 1fr))`,
            gap: "var(--gridRowSpacing, var(--spacer-4)) var(--gridColumnSpacing, var(--spacer-4))",
          }}
        >
          <CountryInput />
          {state.country === "US" || state.country === "ES" ? <ZipCodeInput /> : null}
          {state.country === "CA" ? <StateInput /> : null}
        </div>
      ) : null}
      {showVatIdInput ? (
        <Fieldset state={errors.has("vatId") ? "danger" : undefined}>
          <FieldsetTitle>
            <Label htmlFor={`${uid}vatId`}>{vatLabel}</Label>
          </FieldsetTitle>
          <Input
            id={`${uid}vatId`}
            type="text"
            value={state.vatId}
            onChange={(e) => dispatch({ type: "set-value", vatId: e.target.value })}
            disabled={isProcessing(state)}
          />
        </Fieldset>
      ) : null}
    </>
  );
};

const PaymentMethodRadioRow = ({
  paymentMethod,
  label,
  icon,
}: {
  paymentMethod: PaymentMethodType;
  label: string;
  icon: React.ReactNode;
}) => {
  const uid = React.useId();
  const [state, dispatch] = useState();
  const selected = state.paymentMethod === paymentMethod;
  const disabled = !selected && isProcessing(state);

  return (
    <Label
      className={classNames(
        "flex cursor-pointer items-center gap-3 border-b-0 p-4",
        selected ? "bg-body" : "",
        disabled && "cursor-not-allowed opacity-50",
      )}
      htmlFor={`${uid}-${paymentMethod}`}
    >
      <Radio
        id={`${uid}-${paymentMethod}`}
        name={`${uid}-payment-method`}
        checked={selected}
        onChange={() => {
          if (paymentMethod !== state.paymentMethod) {
            dispatch({ type: "set-value", paymentMethod });
          }
        }}
        disabled={disabled}
      />
      {icon}
      <span className="min-w-0 font-medium [overflow-wrap:anywhere]">{label}</span>
    </Label>
  );
};

const useFail = () => {
  const [_, dispatch] = useState();
  return () => {
    showAlert("Sorry, something went wrong. You were not charged.", "error");
    dispatch({ type: "cancel", paymentFailed: true });
  };
};

// `run` is null when the CAPTCHA runs at the order step only.
type CardSetupSecurityCheck = { run: RunCardSetupRecaptcha | null; showError: (error: unknown) => void };
// Holds a ref, so a new callback does not re-render the payment methods.
const CardSetupSecurityCheckContext = React.createContext<React.RefObject<CardSetupSecurityCheck>>({ current: null });

/** Goes around the card form, so that saving a card can run the security check first. */
export const CardSetupSecurityCheckProvider = CardSetupSecurityCheckContext.Provider;

type Notify = (message: string, status: "error" | "warning") => void;

const showRecaptchaError = (error: unknown, notify: Notify) => {
  // The security check being unloadable (ad blocker / privacy extension / restricted
  // network) is fixable by the buyer, but only if we say so — a silent reset here
  // strands them with no way to complete checkout (see gumroad-private#927).
  if (error instanceof RecaptchaUnavailableError) {
    notify(RECAPTCHA_UNAVAILABLE_MESSAGE, "error");
  } else if (error instanceof RecaptchaCancelledError) {
    // The buyer closed the image challenge. By now a new card may already be saved
    // (the setup step can run before the check), so a silent reset looks like the payment
    // went through or was declined, when nothing was sent (gumroad-private#5742).
    notify(RECAPTCHA_CANCELLED_MESSAGE, "warning");
  } else {
    // A provider exception must not strand checkout after the wallet sheet closes.
    notify("We couldn't complete the security check. Please try again to finish your purchase.", "error");
  }
};

export const useStartPayment = () => {
  const [state, dispatch] = useState();

  React.useEffect(() => {
    // Shipping addresses used to be checked against a third-party address-verification service
    // here (with a suggested-correction dialog); that integration was removed, so validation now
    // proceeds straight to payment with the address exactly as the buyer entered it.
    if (state.status.type !== "validating") return;
    dispatch({ type: "start-payment" });
  }, [state.status.type]);
};

const CustomerDetails = ({ className }: { className?: string }) => {
  const isLoggedIn = !!useLoggedInUser();
  const [state, dispatch] = useState();
  const uid = React.useId();
  const errors = getErrors(state);
  const fullNameError = useFieldError("fullName", "Enter your full name.");
  const addressError = useFieldError("address", "Enter your street address.");
  const cityError = useFieldError("city", "Enter your city.");
  useStartPayment();

  return (
    <>
      {hasShipping(state) ? (
        <Card>
          <div className={className}>
            <div className="flex grow flex-col gap-[var(--gridRowSpacing,1rem)]">
              <div className="flex flex-col gap-1">
                <h4 className="text-base sm:text-lg">Shipping information</h4>
                <LuluNotice names={state.products.flatMap((product) => product.luluProductNames ?? [])} />
              </div>
              <UnshippableProductsAlert />
              <Fieldset state={errors.has("fullName") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}fullName`}>Full name</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}fullName`}
                  type="text"
                  aria-invalid={errors.has("fullName")}
                  aria-describedby={fullNameError.describedBy}
                  disabled={isProcessing(state)}
                  value={state.fullName}
                  onChange={(e) => dispatch({ type: "set-value", fullName: e.target.value })}
                />
                {fullNameError.message}
              </Fieldset>
              <Fieldset state={errors.has("address") ? "danger" : undefined}>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}address`}>Street address</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}address`}
                  type="text"
                  aria-invalid={errors.has("address")}
                  aria-describedby={addressError.describedBy}
                  disabled={isProcessing(state)}
                  value={state.address}
                  onChange={(e) => dispatch({ type: "set-value", address: e.target.value })}
                />
                {addressError.message}
              </Fieldset>
              <div className="grid gap-2 max-sm:grid-cols-2 max-sm:gap-y-4 sm:auto-cols-fr sm:grid-flow-col">
                <Fieldset state={errors.has("city") ? "danger" : undefined} className="max-sm:col-span-2">
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}city`}>City</Label>
                  </FieldsetTitle>
                  <Input
                    id={`${uid}city`}
                    type="text"
                    aria-invalid={errors.has("city")}
                    aria-describedby={cityError.describedBy}
                    disabled={isProcessing(state)}
                    value={state.city}
                    onChange={(e) => dispatch({ type: "set-value", city: e.target.value })}
                  />
                  {cityError.message}
                </Fieldset>
                <StateInput />
                <ZipCodeInput />
              </div>
              <CountryInput />
              <ImportChargesNotice />
              {isLoggedIn ? (
                <Label>
                  <Checkbox
                    title="Save shipping address to account"
                    checked={state.saveAddress}
                    onChange={(e) => dispatch({ type: "set-value", saveAddress: e.target.checked })}
                    disabled={isProcessing(state)}
                  />
                  Save address for future purchases
                </Label>
              ) : null}
            </div>
          </div>
        </Card>
      ) : null}
      {state.warning || (state.surcharges.type === "error" && state.buyerCurrencyRemint) ? (
        <Card>
          <div className={className}>
            <Alert role="status" variant="warning" className="grow">
              <div className="flex flex-col items-start gap-2">
                <span>{state.warning ?? BUYER_CURRENCY_QUOTE_REFRESH_MESSAGE}</span>
                {state.surcharges.type === "error" && state.buyerCurrencyRemint ? (
                  <Button onClick={() => dispatch({ type: "refresh-expired-buyer-currency-quote" })}>
                    Retry price update
                  </Button>
                ) : null}
              </div>
            </Alert>
          </div>
        </Card>
      ) : null}
    </>
  );
};

// The shared wallet billing-address tax-location logic lives in walletBillingAddress.ts —
// both wallet surfaces (Payment Request Button and Payment Element wallets) must go through
// applyWalletBillingAddressToCheckout so the tax-critical rules can never drift between them.

// Says why nothing happened: a press on Pay waited for a new price (see canHoldPress), and it was another one.
const ChangedTotalNotice = () => {
  const [state] = useState();
  if (state.heldPress !== "priceChanged") return null;
  return (
    <Alert role="status" variant="warning">
      {requiresPayment(state)
        ? "The total changed, so you haven't been charged yet. Check it, then press Pay."
        : "The total changed. Check it, then press Get."}
    </Alert>
  );
};

const PayButton = ({
  className,
  isTestPurchase,
  card = true,
}: {
  className?: string;
  isTestPurchase?: boolean;
  card?: boolean;
}) => {
  const [state, dispatch] = useState();
  const payLabel = usePayLabel();

  // Only the free layout renders this and it shows no payment methods, so the selected lane must
  // not hide its one submit button (a saved-PayPal membership opens on the PayPal lane).
  const content = (
    <div className={`${className} flex-col !items-stretch gap-4`}>
      <ChangedTotalNotice />
      <Button
        color="primary"
        onClick={() => dispatch({ type: "offer" })}
        disabled={isSubmitDisabled(state)}
        className="w-full"
      >
        {payLabel}
      </Button>
      {isTestPurchase ? (
        <Alert variant="info">
          This will be a test purchase as you are the creator of at least one of the products. Your payment method will
          not be charged.
        </Alert>
      ) : null}
    </div>
  );

  if (card) {
    return <Card>{content}</Card>;
  }

  return content;
};

// Whether the payment method the buyer selected can be saved to their account. The client-confirm
// lane lists methods that cannot be kept (UPI, Pix, iDEAL...), and Apple Pay and Google Pay hand over
// a card for that one payment only, so just a card from the card form qualifies there. The other
// lanes only take cards.
const canSaveSelectedPaymentMethod = (state: State, paymentElementType: string) =>
  !canUseStripePaymentElementClientConfirm(state) ||
  (state.checkoutPayment.save_card_available && paymentElementType === "card");

const productsForApplePayAgreement = (state: State) => (state.gift ? [] : state.products);

export const CreditCardContent = ({
  onPaymentElementReadyChange,
  walletClickSubmitRef,
  flatPaymentMethodsList = false,
  paymentMethodsAppendix,
  savedCardAsRow = false,
}: {
  onPaymentElementReadyChange?: ((ready: boolean) => void) | undefined;
  // Set by this component to a function the card Pay button calls SYNCHRONOUSLY in its click
  // handler. Safari only opens the Apple Pay sheet inside a user-activation window, and Stripe's
  // deferred flow requires elements.submit() to run directly in the pay click for wallet
  // payments (the sheet itself opens later, at createPaymentMethod/createConfirmationToken).
  // Checkout reaches tokenization through async effects several ticks after the click, so the
  // click handler triggers the submit here and tokenization reuses the in-flight promise.
  walletClickSubmitRef?: React.MutableRefObject<(() => void) | null> | undefined;
  // The flat payment-methods layout (flat_payment_methods — see PaymentMethodsSection): this component stays
  // mounted even while PayPal is checkout's selected payment method (the element's accordion IS
  // the payment-method list, and unmounting it would wipe entered card details). Interacting
  // with the element (focusing a field or picking one of its rows) re-selects the card/wallet
  // lane, and the save-card checkbox only shows while that lane is selected.
  flatPaymentMethodsList?: boolean;
  // Rendered directly below the Payment Element in the flat layout — the PayPal row, styled to
  // read as one more accordion item so Card / Apple Pay / PayPal form a single flat list.
  paymentMethodsAppendix?: React.ReactNode;
  savedCardAsRow?: boolean;
}) => {
  const [state, dispatch] = useState();
  const fail = useFail();
  const isLoggedIn = !!useLoggedInUser();
  // In a checkout without boxes, rows are only for a list that PayPal completes.
  const asTabs = useCheckoutAppearance()?.compact === true && !paymentMethodsAppendix;

  const cardElementRef = React.useRef<StripeCardElement | null>(null);
  const paymentElementRef = React.useRef<PaymentElementController | null>(null);
  const [paymentElementReady, setPaymentElementReady] = React.useState(false);
  const [useSavedCard, setUseSavedCard] = React.useState(!!state.savedCreditCard);
  const [keepOnFile, setKeepOnFile] = React.useState(isLoggedIn);

  // Mirror the save-card intent into checkout state: saving a card charges through the
  // canonical path in PR 1, so the cart must stop displaying buyer-currency totals.
  const willSaveCard = !useSavedCard && isLoggedIn && keepOnFile;
  React.useEffect(() => {
    dispatch({ type: "set-value", willSaveCard });
  }, [dispatch, willSaveCard]);

  // Same reason, for the other direction: paying with a card on file stays on the server-confirm
  // path, which charges canonical USD even on a forced-currency cart, so the summary needs to know.
  React.useEffect(() => {
    dispatch({ type: "set-value", usingSavedCard: useSavedCard });
  }, [dispatch, useSavedCard]);

  const [cardError, setCardError] = React.useState(false);
  // CardElement says whether the card is complete only when that changes.
  const cardElementCompleteRef = React.useRef(false);
  // The buyer types a card or takes the other one: what was refused is not what they pay with now.
  const markCard = (invalid: boolean) => {
    setCardError(invalid);
    if (state.cardRefusal) dispatch({ type: "set-value", cardRefusal: undefined });
  };

  // The in-flight elements.submit() started synchronously by the pay-button click for a wallet
  // payment (see walletClickSubmitRef above). Consumed (and cleared) by the tokenization
  // effects below so Stripe keeps Safari's user-activation window for the Apple Pay sheet.
  const pendingWalletSubmitRef = React.useRef<ReturnType<StripeElements["submit"]> | null>(null);
  // The Payment Element's change event reports which payment-method row the buyer selected
  // (`value.type` — "card", "apple_pay", "google_pay", ...). We remember it in a ref so that at
  // submit time tokenization knows whether a wallet is paying — wallet submissions must keep the
  // wallet sheet's own billing details instead of the checkout form's (see
  // card_payment_method_data.ts). A ref (not state) because it's only read inside the submit
  // effect and shouldn't cause re-renders. Defaults to "card": with wallets disabled the element
  // only ever shows the card form.
  const paymentElementTypeRef = React.useRef("card");
  // A tokenized wallet payment held back because the wallet's billing address changed checkout's
  // tax location (see the submit effect below). A ref, not state: it's produced inside the async
  // submit effect and consumed by the resolution effect — it never drives rendering itself (the
  // resolution effect re-runs on the surcharges/status changes that decide its fate).
  const heldWalletPaymentRef = React.useRef<HeldWalletPayment<PurchasePaymentMethod> | null>(null);
  const cardSetupSecurityCheck = React.useContext(CardSetupSecurityCheckContext);
  // Outlives a declined card, so the buyer can try another without a second CAPTCHA.
  const cardSetupRecaptchaRef = React.useRef<CardSetupRecaptcha | null>(null);
  // The order spends the pass, except when it only records that the card setup failed. A one-time
  // card never went through the setup, so a pass left over from another card does not cover it.
  const takeRecaptchaPass = (paymentMethod: PurchasePaymentMethod) => {
    const recaptcha = cardSetupRecaptchaRef.current;
    if (!recaptcha?.pass || paymentMethod.type !== "new") return undefined;
    const { token } = recaptcha.pass;
    const { cardParams } = paymentMethod.cardParamsResult;
    if (cardParams.status === "error") return token;
    return cardParams.reusable ? token : undefined;
  };
  // Dropped only once the order takes it. When a field is invalid instead, the buyer corrects it and
  // submits again with the same pass.
  React.useEffect(() => {
    if (state.status.type !== "finished" || !state.status.recaptchaPass) return;
    const { paymentMethod, recaptchaPass } = state.status;
    if (paymentMethod.type !== "new" || paymentMethod.cardParamsResult.cardParams.status === "error") return;
    const recaptcha = cardSetupRecaptchaRef.current;
    if (recaptcha?.pass?.token === recaptchaPass) recaptcha.pass = null;
  }, [state.status]);
  const useStripePaymentElement = canUseStripePaymentElement(state);
  const useStripePaymentElementClientConfirm = canUseStripePaymentElementClientConfirm(state);
  const fitsPaymentElement = useStripePaymentElement || useStripePaymentElementClientConfirm;
  const usesPaymentElement = fitsPaymentElement || holdsPaymentElementWhileStale(state);
  const stripePaymentElementConfig = usesPaymentElement ? state.checkoutPayment.elements_options : null;
  // CardElement renders Link's inline "save my information" signup under the card fields; a seller
  // can switch that off in checkout settings. Lanes with no card_element config (the element lane
  // when the buyer picks their saved card) keep Link on, as they always have.
  const cardElementLinkEnabled =
    state.checkoutPayment.integration === "card_element"
      ? state.checkoutPayment.stripe_link_enabled
      : state.checkoutPayment.elements_options.stripe_link_enabled;
  const suppressClientConfirmWallets = shouldSuppressClientConfirmWallets(state);
  const paymentElementWalletsEnabled =
    state.checkoutPayment.payment_element_wallets &&
    !suppressClientConfirmWallets &&
    ((getStripePaymentElementMountCurrency(state) ?? "usd") === "usd" || clientConfirmSignedTotalWalletsAllowed(state));

  // When the Payment Element renders Apple Pay, describe the cart's recurring agreement on the
  // sheet so Apple issues a device-independent merchant token (MPAN) — the exact same declaration
  // the Payment Request Button path builds below (getApplePayOption in useStripePaymentRequest),
  // via the same shared builder, so the two wallet surfaces can't drift. Applies to both element
  // modes the server-confirm lane uses: "payment" (subscriptions — regular recurring billing) and
  // "setup" (free trials / preorders — the builder emits the zero-amount trialBilling line there).
  // The only recurring client-confirm lane is UPI Autopay registration, whose server config
  // disables wallets, so this lane never has an Apple Pay agreement to declare.
  //
  // The builder computes the end date from "now", so it returns a fresh object every call; the
  // useMemo below keys on the declaration's content (end-date excluded, same reasoning as the
  // PRB's applePayRecurringDeclarationKey) so the options object keeps its identity between
  // renders and react-stripe-js only pushes an element.update() when the declaration really
  // changed — e.g. the cart flips between recurring-eligible and not, or the renewal price moves.
  const paymentElementApplePayOption =
    state.checkoutPayment.integration === "payment_element"
      ? getPaymentElementApplePayOption({
          products: productsForApplePayAgreement(state),
          managementURL: Routes.library_url(),
          requestApplePayMerchantTokens: state.checkoutPayment.request_apple_pay_merchant_tokens,
          paymentElementWallets: paymentElementWalletsEnabled,
        })
      : undefined;
  const paymentElementApplePayOptionKey = JSON.stringify(paymentElementApplePayOption ?? null, (key, value: unknown) =>
    key === "recurringPaymentEndDate" ? undefined : value,
  );
  const memoizedPaymentElementApplePayOption = React.useMemo(
    () => paymentElementApplePayOption,
    // Intentionally keyed on the serialized content instead of the object, see the comment above.
    [paymentElementApplePayOptionKey],
  );
  const stripePaymentElementAmount = getStripePaymentElementAmount(state);
  // The element's mount currency — the FX quote's currency on the buyer-currency presentment
  // lane (stripePaymentElementAmount then carries the quote's local-currency total), canonical
  // USD otherwise, or null while an in-flight surcharge refresh makes it unknowable so the
  // input keeps its current mount instead of remounting and wiping entered card details.
  const stripePaymentElementMountCurrency = fitsPaymentElement ? getStripePaymentElementMountCurrency(state) : null;
  const handlePaymentElementReady = React.useCallback((controller: PaymentElementController | null) => {
    paymentElementRef.current = controller;
    // A fresh (re)mounted element always starts on the card form, but the ref outlives element
    // remounts (mode/currency switches, toggling a saved card). Without this reset, a buyer who
    // selected Apple Pay before a remount would still be recorded as paying by wallet even
    // though the remounted element is showing the card form — and the card submission would then
    // skip the checkout-form billing details it depends on. Reset to the safe default and let
    // the element's change event re-establish any wallet selection. The mirrored checkout state
    // resets too, so form fields hidden for a UPI selection (see SharedInputs) reappear when a
    // remount lands the buyer back on the card form.
    paymentElementTypeRef.current = "card";
    dispatch({ type: "set-value", paymentElementType: "card" });
    setPaymentElementReady(controller !== null);
  }, []);

  React.useEffect(() => {
    if (!usesPaymentElement) handlePaymentElementReady(null);
  }, [handlePaymentElementReady, usesPaymentElement]);

  // Flat layout only: the buyer touched the Payment Element (focused a field or picked one of
  // its rows) while PayPal was checkout's selected payment method — that interaction IS the
  // "select the card/wallet lane" gesture in a single flat list, so switch back. Clicks inside
  // the element's iframe never reach the surrounding DOM, so the element's own focus/change
  // events are the only reliable signal.
  const reclaimCardLane = React.useCallback(() => {
    if (!flatPaymentMethodsList) return;
    if (state.paymentMethod !== "paypal" || isProcessing(state)) return;
    dispatch({ type: "set-value", paymentMethod: "card" });
  }, [flatPaymentMethodsList, state, dispatch]);

  // Flat layout only: the whole list is one payment-method selector, so only one row may be
  // expanded at a time. Picking PayPal collapses the element's expanded accordion row (Card /
  // Apple Pay / Google Pay), exactly like picking one of the element's own rows collapses its
  // siblings. Stripe's collapse() deselects the element's payment method without unmounting it,
  // so entered card details survive; interacting with the element again re-expands the clicked
  // row (and reclaimCardLane above switches checkout back to the card/wallet lane).
  // paymentElementReady is a dependency so a remounted element (currency/mode switch while
  // PayPal is selected) gets re-collapsed too — a fresh mount always renders expanded.
  const paymentMethodIsPayPal = state.paymentMethod === "paypal";
  React.useEffect(() => {
    if (!flatPaymentMethodsList || !paymentMethodIsPayPal || !paymentElementReady) return;
    paymentElementRef.current?.elements.getElement("payment")?.collapse();
  }, [flatPaymentMethodsList, paymentMethodIsPayPal, paymentElementReady]);

  // Expose the synchronous click-time wallet submit to the pay button (see walletClickSubmitRef
  // in the props above). Runs in the click handler itself: when a wallet row is selected on a
  // mounted element, kick off elements.submit() immediately so Stripe captures the click's
  // user-activation for opening the Apple Pay sheet later in the flow. Card submissions are
  // unaffected (tokenization keeps calling elements.submit() itself).
  React.useEffect(() => {
    if (!walletClickSubmitRef) return;
    walletClickSubmitRef.current = () => {
      // Every pay click starts from a clean slate. The ref is normally consumed (and cleared) by
      // the tokenization effect once status reaches "starting", but a wallet click that fails
      // checkout validation never gets there — without this reset, that stale wallet submit
      // would be reused by the NEXT attempt (even a card one), skipping the current element's
      // submit/validation and coupling the new attempt to the old wallet sheet.
      pendingWalletSubmitRef.current = null;
      const controller = paymentElementRef.current;
      if (!controller || !isWalletPaymentElementType(paymentElementTypeRef.current)) return;
      pendingWalletSubmitRef.current = controller.elements.submit();
      // Swallow here only to avoid an unhandled-rejection warning; tokenization awaits this same
      // promise and handles the error for real.
      pendingWalletSubmitRef.current.catch(() => {});
    };
    return () => {
      walletClickSubmitRef.current = null;
    };
  }, [walletClickSubmitRef]);

  // A press on Pay that another field refuses never gets as far as the card, so the card is checked
  // here too and the buyer sees everything that is missing at once. A wallet or Link is left alone:
  // there, submit() starts its own window.
  useOnChange(() => {
    if (state.paymentMethod !== "card" || useSavedCard) return;
    if (!usesPaymentElement) {
      if (!cardElementCompleteRef.current) setCardError(true);
      return;
    }
    if (paymentElementOpensWindow(paymentElementTypeRef.current)) return;
    paymentElementRef.current?.elements.submit().then(
      ({ error }) => {
        if (error) setCardError(true);
      },
      () => {},
    );
  }, [state.validationFailedCount]);

  React.useEffect(() => {
    onPaymentElementReadyChange?.(
      isCardReadyToPay({ useSavedCard, useStripePaymentElement: usesPaymentElement, paymentElementReady }),
    );
  }, [onPaymentElementReadyChange, useSavedCard, usesPaymentElement, paymentElementReady]);

  React.useEffect(() => {
    dispatch({
      type: "add-payment-method",
      paymentMethod: {
        type: "card",
        button: null,
      },
    });
  }, []);

  React.useEffect(() => {
    if (state.status.type !== "starting" || state.paymentMethod !== "card") return;
    (async () => {
      if (!useSavedCard && usesPaymentElement && !paymentElementReady) return;

      // Selections in "element-full" collection mode (UPI on digital carts — see
      // paymentElementBillingDetailsCollection) have Stripe's pane collect the buyer's full
      // street address itself; checkout's Country/ZIP fields are hidden for them. The Full
      // name field stays checkout's own (validated in
      // validatePaymentMethodIndependentFields) and Stripe's element-side validation blocks
      // submission until the pane's address is complete — elements.submit() inside
      // tokenization surfaces any missing pane field as a field-level error.
      // UPI and Pix (see paymentElementRequiresFullName) cannot be confirmed without the
      // checkout form's billing_details.name. Require it here instead of letting Stripe reject
      // the confirm later with a generic failure the buyer cannot act on.
      if (
        !useSavedCard &&
        usesPaymentElement &&
        paymentElementRequiresFullName(paymentElementTypeRef.current) &&
        !state.fullName
      ) {
        showAlert("Please enter your full name — it's required for this payment method.", "warning");
        return dispatch({ type: "cancel" });
      }

      // Client-confirm checkout mints a ConfirmationToken; saved cards stay on server-confirm.
      if (useStripePaymentElementClientConfirm && !useSavedCard) {
        const controller = assertDefined(
          paymentElementRef.current,
          "`paymentElementRef.current` should be defined when confirming via the Payment Element",
        );
        const pendingSubmit = pendingWalletSubmitRef.current;
        pendingWalletSubmitRef.current = null;
        const tokenResult = await createPaymentElementConfirmationToken({
          stripe: controller.stripe,
          elements: controller.elements,
          email: state.email,
          fullName: state.fullName,
          zipCode: state.zipCode,
          country: state.country,
          state: state.state,
          city: state.city,
          address: state.address,
          billingDetailsCollection: paymentElementBillingDetailsCollection(
            paymentElementTypeRef.current,
            hasShipping(state),
          ),
          pendingSubmit,
        });
        if (tokenResult.status === "error") {
          setCardError(true);
          // Stripe handles inline validation and wallet-dismissal errors itself.
          if (tokenResult.stripe_error.type !== "validation_error" && tokenResult.stripe_error.message) {
            showAlert(tokenResult.stripe_error.message, "error");
            return dispatch({ type: "cancel", paymentFailed: true });
          }
          return dispatch({ type: "cancel" });
        }
        // A wallet paid through the Payment Element: adopt the wallet sheet's billing address as
        // checkout's tax location (same shared rules as the Payment Request Button path) before
        // the purchase params are posted. Skipped for shippable carts, where the shipping
        // address governs the tax location — matching the Payment Request Button behavior.
        const mountedElementConfig = assertDefined(
          stripePaymentElementConfig,
          "`stripePaymentElementConfig` should be defined when confirming via the Payment Element",
        );
        const clientConfirmPaymentMethod: PurchasePaymentMethod = {
          type: "payment-element-client-confirm",
          confirmationTokenId: tokenResult.confirmationTokenId,
          cardCountry: tokenResult.cardCountry,
          walletType: tokenResult.wallet?.type ?? null,
          mountCurrency: controller.mountCurrency,
          // Same config object the Element was mounted from, so the token always describes the
          // mounted method list rather than whatever the current props say.
          methodListToken:
            "payment_method_list_token" in mountedElementConfig ? mountedElementConfig.payment_method_list_token : null,
          selectedMethodType: paymentElementTypeRef.current,
          keepOnFile: isLoggedIn && keepOnFile && canSaveSelectedPaymentMethod(state, paymentElementTypeRef.current),
        };
        if (tokenResult.wallet && !hasShipping(state)) {
          const taxLocationChanged = applyWalletBillingAddressToCheckout(
            tokenResult.wallet.billingAddress,
            state,
            dispatch,
          );
          // The wallet's billing address changed the tax location, invalidating the surcharges
          // quote — the server may now calculate a different total than the wallet sheet showed.
          // Hold the tokenized payment instead of submitting; the held-payment effect below
          // resumes it once surcharges reload, and only if the total the buyer approved still
          // matches. `state` here is the pre-change snapshot, so the recorded approved amount is
          // exactly what the wallet sheet displayed.
          if (taxLocationChanged) {
            heldWalletPaymentRef.current = {
              paymentMethod: clientConfirmPaymentMethod,
              approvedAmount: getStripePaymentElementAmount(state),
              approvedTotal: getTotalPrice(state),
            };
            return;
          }
        }
        // The name on the tokenized payment method is checkout's own form name (the pane's name
        // field is pinned to "never" — see paymentElementBillingDetailsOverride). Echo whatever
        // actually landed on the PaymentMethod back into state so the purchase payload always
        // matches it.
        if (tokenResult.elementBillingFullName) {
          dispatch({ type: "set-value", fullName: tokenResult.elementBillingFullName });
        }
        // Adopt the pane's address as checkout's tax location too. The same held-submission rule
        // applies when it changes the tax location.
        if (tokenResult.elementBillingAddress && !hasShipping(state)) {
          const taxLocationChanged = applyWalletBillingAddressToCheckout(
            tokenResult.elementBillingAddress,
            state,
            dispatch,
          );
          if (taxLocationChanged) {
            heldWalletPaymentRef.current = {
              paymentMethod: clientConfirmPaymentMethod,
              approvedAmount: getStripePaymentElementAmount(state),
              approvedTotal: getTotalPrice(state),
            };
            return;
          }
        }
        return dispatch({ type: "set-payment-method", paymentMethod: clientConfirmPaymentMethod });
      }

      if (!useSavedCard && !useStripePaymentElement && !cardElementRef.current) {
        setCardError(true);
        return dispatch({ type: "cancel" });
      }
      const serverConfirmPendingSubmit = pendingWalletSubmitRef.current;
      pendingWalletSubmitRef.current = null;
      const selectedPaymentMethod: SelectedPaymentMethod = useSavedCard
        ? { type: "saved" }
        : useStripePaymentElement
          ? {
              type: "payment-element",
              ...assertDefined(
                paymentElementRef.current,
                "`paymentElementRef.current` should be defined when the payment method is a Payment Element card",
              ),
              zipCode: state.zipCode,
              keepOnFile,
              email: state.email,
              fullName: state.fullName,
              country: state.country,
              state: state.state,
              city: state.city,
              address: state.address,
              billingDetailsCollection: paymentElementBillingDetailsCollection(
                paymentElementTypeRef.current,
                hasShipping(state),
              ),
              pendingSubmit: serverConfirmPendingSubmit,
            }
          : {
              type: "card",
              element: assertDefined(
                cardElementRef.current,
                "`cardElementRef.current` should be defined when the payment method is an unsaved card",
              ),
              zipCode: state.zipCode,
              keepOnFile,
              email: state.email,
            };

      const useReusablePaymentMethod = requiresReusablePaymentMethodForCardCollection(state, useStripePaymentElement);
      const mandateReliabilitySetup =
        !useStripePaymentElement &&
        !!state.checkoutPayment.india_card_mandate_reliability &&
        !requiresReusablePaymentMethod(state) &&
        requiresPaymentElementReusablePaymentMethod(state);
      const cardSetupRecaptcha = cardSetupSecurityCheck.current?.run
        ? (cardSetupRecaptchaRef.current ??= new CardSetupRecaptcha(
            (options) =>
              cardSetupSecurityCheck.current?.run?.(options) ?? Promise.reject(new RecaptchaUnavailableError()),
          ))
        : null;
      const paymentMethod = await (useReusablePaymentMethod
        ? getReusablePaymentMethodResult(selectedPaymentMethod, {
            products: state.products,
            billingInfo: {
              country: state.country,
              state: state.state,
              postal_code: state.zipCode,
            },
            ...(mandateReliabilitySetup ? { mandateReliabilitySetup: true } : {}),
            recaptcha: cardSetupRecaptcha,
          })
        : getPaymentMethodResult(selectedPaymentMethod));

      if (
        paymentMethod.type === "new" &&
        paymentMethod.cardParamsResult.cardParams.status === "error" &&
        paymentMethod.cardParamsResult.cardParams.stripe_error.type === "validation_error"
      ) {
        setCardError(true);
        return dispatch({ type: "cancel" });
      }
      // A wallet paid through the Payment Element (server-confirm lane): adopt the wallet
      // sheet's billing address as checkout's tax location (same shared rules as the Payment
      // Request Button path) before the purchase params are posted. Skipped for shippable
      // carts, where the shipping address governs the tax location.
      if (
        paymentMethod.type === "new" &&
        paymentMethod.cardParamsResult.type === "cc" &&
        paymentMethod.cardParamsResult.cardParams.wallet &&
        !hasShipping(state)
      ) {
        const taxLocationChanged = applyWalletBillingAddressToCheckout(
          paymentMethod.cardParamsResult.cardParams.wallet.billingAddress,
          state,
          dispatch,
        );
        // Same held-submission rule as the client-confirm wallet lane above: a tax-location
        // change invalidates the surcharges quote, so hold the tokenized payment until the
        // reload confirms the total still matches what the wallet sheet showed the buyer.
        if (taxLocationChanged) {
          heldWalletPaymentRef.current = {
            paymentMethod,
            approvedAmount: getStripePaymentElementAmount(state),
            approvedTotal: getTotalPrice(state),
          };
          return;
        }
      }
      // Same PaymentMethod-name echo as the client-confirm lane above (the name is checkout's
      // own form value passed at tokenization — see paymentElementBillingDetailsOverride).
      if (
        paymentMethod.type === "new" &&
        paymentMethod.cardParamsResult.type === "cc" &&
        paymentMethod.cardParamsResult.cardParams.elementBillingFullName
      ) {
        dispatch({
          type: "set-value",
          fullName: paymentMethod.cardParamsResult.cardParams.elementBillingFullName,
        });
      }
      // Adopt the pane-collected address for tax calculation, matching the client-confirm lane.
      if (
        paymentMethod.type === "new" &&
        paymentMethod.cardParamsResult.type === "cc" &&
        paymentMethod.cardParamsResult.cardParams.elementBillingAddress &&
        !hasShipping(state)
      ) {
        const taxLocationChanged = applyWalletBillingAddressToCheckout(
          paymentMethod.cardParamsResult.cardParams.elementBillingAddress,
          state,
          dispatch,
        );
        if (taxLocationChanged) {
          heldWalletPaymentRef.current = {
            paymentMethod,
            approvedAmount: getStripePaymentElementAmount(state),
            approvedTotal: getTotalPrice(state),
          };
          return;
        }
      }
      dispatch({ type: "set-payment-method", paymentMethod, recaptchaPass: takeRecaptchaPass(paymentMethod) });
    })().catch((error: unknown) => {
      if (!(error instanceof RecaptchaUnavailableError || error instanceof RecaptchaCancelledError)) return fail();
      cardSetupSecurityCheck.current?.showError(error);
      dispatch({ type: "cancel" });
    });
  }, [paymentElementReady, state.status.type, usesPaymentElement]);

  // Resolves a held wallet payment as checkout state settles (see the submit effect above for
  // why one exists). Re-runs whenever surcharges or the submission status move: while the
  // reload for the wallet's tax location is in flight, keep waiting; once it lands, submit the
  // held payment only if the recalculated total still matches the one the buyer approved on the
  // wallet sheet. On a mismatch the buyer must re-confirm — the Payment Element's amount has
  // already been updated to the recalculated total by the amount effect in
  // PaymentElementInput.tsx (it tracks getStripePaymentElementAmount), so the next wallet sheet
  // shows the new total. Charging a total the buyer never saw is never an option.
  React.useEffect(() => {
    const held = heldWalletPaymentRef.current;
    if (!held) return;
    const resolution = resolveHeldWalletPayment(state, held);
    if (resolution.type === "wait") return;
    heldWalletPaymentRef.current = null;
    if (resolution.type === "continue") {
      dispatch({
        type: "set-payment-method",
        paymentMethod: resolution.paymentMethod,
        recaptchaPass: takeRecaptchaPass(resolution.paymentMethod),
      });
    } else if (resolution.type === "confirm-delivery") {
      dispatch({ type: "cancel" });
      dispatch({ type: "validate" });
    } else if (resolution.type === "re-confirm") {
      dispatch({ type: "cancel" });
      showAlert(
        "Your total changed after applying your payment method's billing address. Please review the updated total and try again.",
        "warning",
      );
    }
    // "abort": the submission was cancelled or failed elsewhere while holding — just drop it.
  }, [state.surcharges, state.status.type]);

  return (
    // In the flat payment-methods layout a click anywhere in the card area (the saved-card box, the
    // element's surrounding padding) re-selects the card/wallet lane from PayPal. Focus/change
    // events inside the element's iframe are handled separately (see reclaimCardLane); the
    // PayPal row itself stops propagation so selecting it doesn't immediately bounce back.
    <div
      className="flex flex-col gap-[var(--gridRowSpacing,1rem)]"
      onClick={flatPaymentMethodsList ? reclaimCardLane : undefined}
    >
      {stripePaymentElementConfig && !useSavedCard ? (
        <div className="flex flex-col gap-[var(--gridRowSpacing,1rem)]">
          {state.savedCreditCard && paymentElementReady ? (
            <LinkButton
              className="-mt-10 self-end font-normal"
              disabled={isProcessing(state)}
              onClick={() => setUseSavedCard(true)}
            >
              Use saved card
            </LinkButton>
          ) : null}
          <PaymentElementInput
            amount={stripePaymentElementAmount}
            mountCurrency={stripePaymentElementMountCurrency}
            elementsOptions={stripePaymentElementConfig}
            mayChangeLane={mayOfferOtherSellersProduct(state)}
            setupFutureUsage={
              state.checkoutPayment.integration === "payment_element_client_confirm" &&
              state.checkoutPayment.recurring_upi_registration
                ? "off_session"
                : undefined
            }
            walletsEnabled={paymentElementWalletsEnabled}
            flatLayout={state.checkoutPayment.flat_payment_methods}
            tabs={asTabs}
            applePayOption={memoizedPaymentElementApplePayOption}
            disabled={isProcessing(state)}
            defaultEmail={state.email}
            defaultName={state.fullName}
            defaultCountry={state.country}
            hasShippingCart={hasShipping(state)}
            onReady={handlePaymentElementReady}
            invalid={cardError}
            onFocus={reclaimCardLane}
            onChange={(evt) => {
              paymentElementTypeRef.current = evt.value.type;
              // Mirror the selection into checkout state so the form can react to it — the
              // Full name and Country/ZIP fields hide while a selection has the element
              // collect the full billing details (UPI on digital carts, see SharedInputs).
              // Dispatched unconditionally: guarding on the render-closure `state` could skip
              // the second of two change events landing before a re-render flush, stranding
              // state on the stale type. An identical value is a no-op assignment in the
              // reducer, so redundant dispatches cost nothing.
              dispatch({ type: "set-value", paymentElementType: evt.value.type });
              if (evt.complete) setCardError(false);
              // A change means the buyer is interacting with the element — reclaim the
              // card/wallet lane from PayPal. Ignore the empty card-form event a freshly
              // (re)mounted element can emit without any interaction, so a background remount
              // (e.g. a currency switch) can't silently steal the buyer's PayPal selection.
              // Also ignore collapsed events: selecting PayPal programmatically collapses the
              // element (see the collapse effect above), and that collapse's own change event
              // must not bounce the selection straight back to card.
              if (!evt.collapsed && (!evt.empty || isWalletPaymentElementType(evt.value.type))) reclaimCardLane();
            }}
          />
        </div>
      ) : (
        <CreditCardInput
          savedCreditCard={state.savedCreditCard}
          disabled={isProcessing(state)}
          onReady={(element) => {
            cardElementRef.current = element;
            cardElementCompleteRef.current = false;
          }}
          invalid={cardError}
          error={state.cardRefusal}
          useSavedCard={useSavedCard}
          setUseSavedCard={(value) => {
            setUseSavedCard(value);
            markCard(false);
          }}
          onChange={(evt) => {
            cardElementCompleteRef.current = evt.complete;
            markCard(!!evt.error);
          }}
          enableLink={cardElementLinkEnabled}
          savedCardAsRow={savedCardAsRow}
        />
      )}
      {paymentMethodsAppendix}
      {!useSavedCard &&
      isLoggedIn &&
      (!flatPaymentMethodsList || state.paymentMethod === "card") &&
      canSaveSelectedPaymentMethod(state, state.paymentElementType) ? (
        <Label className="flex items-center gap-2">
          <Checkbox
            disabled={isProcessing(state)}
            checked={keepOnFile}
            onChange={(evt) => setKeepOnFile(evt.target.checked)}
          />
          Save card for future purchases
        </Label>
      ) : null}
    </div>
  );
};

// Names each paid item when the cart mixes free and paid lines, so a free download can't carry a charge unnoticed.
const PayRecapLines = () => {
  const recap = React.useContext(PayRecapContext);
  if (!recap || recap.paidLines.length === 0) return null;
  const pending = recap.paidLines.some((line) => line.price == null);
  return (
    <div className="text-sm" data-checkout-pay-recap="true" aria-busy={pending}>
      You are paying for:{" "}
      {recap.paidLines.map((line, index) => (
        <React.Fragment key={index}>
          {index > 0 ? ", " : null}
          {line.name}{" "}
          {line.price != null ? (
            `(${line.price})`
          ) : (
            <Skeleton className="inline-block w-10 align-middle" aria-hidden="true" />
          )}
        </React.Fragment>
      ))}
    </div>
  );
};

const CreditCardPayButtonContent = ({
  disabled = false,
  isTestPurchase,
  onPayClick,
}: {
  disabled?: boolean;
  isTestPurchase?: boolean;
  // Called synchronously in the Pay click, before the submission pipeline starts — used to
  // capture the click's user-activation for wallet payments (see walletClickSubmitRef).
  onPayClick?: (() => void) | undefined;
}) => {
  const [state, dispatch] = useState();
  const payLabel = usePayLabel();

  return (
    <div className="flex flex-col gap-[var(--gridRowSpacing,1rem)]">
      <PayRecapLines />
      <ChangedTotalNotice />
      <Button
        color="primary"
        onClick={() => {
          // Without a quote this click only requests a new one, so it must not open a wallet sheet. A press
          // that can be held never opens one.
          if (state.surcharges.type === "loaded" || canHoldPress(state)) onPayClick?.();
          dispatch({ type: "offer" });
        }}
        disabled={disabled || isSubmitDisabled(state)}
      >
        {payLabel}
      </Button>
      {isTestPurchase ? (
        <Alert variant="info">
          This will be a test purchase as you are the creator of at least one of the products. Your payment method will
          not be charged.
        </Alert>
      ) : null}
    </div>
  );
};

const BraintreePayPal = ({ token }: { token: string }) => {
  const [state, dispatch] = useState();
  const fail = useFail();
  const payLabel = usePayLabel();

  const [braintree, setBraintree] = React.useState<{ paypal: PayPal; dataCollector: DataCollector } | null>(null);
  useRunOnce(
    asyncVoid(async () => {
      const client = await BraintreeClient.create({ authorization: token });
      const [paypal, dataCollector] = await Promise.all([
        BraintreePaypal.create({ client }),
        BraintreeDataCollector.create({ client, paypal: true }),
      ]);
      setBraintree({ paypal, dataCollector });
    }),
  );

  useOnChangeSync(() => {
    if (state.status.type !== "starting") return;
    // Use a layout effect because `braintree?.paypal.tokenize` needs to be called synchronously
    braintree?.paypal.tokenize({ flow: "vault", enableShippingAddress: hasShipping(state) }, (error, result) => {
      if (!result) {
        if (error?.code === "PAYPAL_POPUP_CLOSED") dispatch({ type: "cancel" });
        else fail();
        return;
      }
      (async () => {
        dispatch({
          type: "set-value",
          fullName: `${result.details.firstName} ${result.details.lastName}`,
          ...(state.email ? {} : { email: result.details.email }),
        });
        if (hasShipping(state)) {
          const address = result.details.shippingAddress;
          dispatch({
            type: "set-value",
            fullName: address.recipientName,
            address: `${address.line1} ${address.line2}`,
            city: address.city,
            country: address.countryCode,
            state: address.state || address.city,
            zipCode: address.postalCode,
          });
        }
        const selectedPaymentMethod: SelectedPaymentMethod = {
          type: "paypal-braintree",
          nonce: result.nonce,
          keepOnFile: true,
          deviceData: braintree.dataCollector.deviceData,
        };
        dispatch({
          type: "set-payment-method",
          paymentMethod: await (requiresReusablePaymentMethod(state)
            ? getReusablePaymentMethodResult(selectedPaymentMethod, { products: state.products })
            : getPaymentMethodResult(selectedPaymentMethod)),
        });
      })().catch(fail);
    });
  }, [state.status.type]);

  return (
    <div className="flex flex-col gap-[var(--gridRowSpacing,1rem)]">
      <PayRecapLines />
      <Button color="paypal" onClick={() => dispatch({ type: "offer" })} disabled={isSubmitDisabled(state)}>
        <Paypal pack="brands" className="size-5" />
        {payLabel}
      </Button>
    </div>
  );
};

type PayPalButtonsOptions = Parameters<NonNullable<PayPalNamespace["Buttons"]>>[0];

const paypalOrderRequest = (state: State) => {
  const product = state.products[0];
  assert(product != null, "One-time PayPal order requires a product");
  return {
    permalink: product.permalink,
    priceCents: product.price,
    quantity: product.quantity,
    country: state.country,
    state: state.state,
    postalCode: state.zipCode,
    vatId: state.vatId,
    affiliateId: product.affiliateId,
    recommendedBy: product.recommended_by,
  };
};

const paypalOrderKey = (state: State) =>
  JSON.stringify([state.products[0]?.paypalOrderMerchantId, paypalOrderRequest(state)]);

const NativePayPal = ({
  implementation,
  oneTimeOrder,
  onOneTimeOrderFailed,
}: {
  implementation: PayPalNamespace;
  oneTimeOrder: boolean;
  onOneTimeOrderFailed: (state: State) => void;
}) => {
  const [state, dispatch] = useState();
  const fail = useFail();
  const shouldInvert = useShouldInvertNativePayPalButton();

  const ref = React.useRef<HTMLDivElement>(null);

  const [payPromise, setPayPromise] = React.useState<{ resolve: () => void; reject: (e: Error) => void } | null>(null);

  React.useEffect(() => {
    if (!payPromise) return;
    if (state.status.type === "input") payPromise.reject(new Error());
    else payPromise.resolve();
    setPayPromise(null);
  }, [state.status.type, payPromise]);

  const stateRef = useRefToLatest(state);

  const [paymentMethod, setPaymentMethod] = React.useState<null | PurchasePaymentMethod>(null);

  React.useEffect(() => {
    if (!paymentMethod || state.status.type !== "starting") return;
    dispatch({ type: "set-payment-method", paymentMethod });
  }, [paymentMethod, state.status.type]);

  useRunOnce(() => {
    if (!ref.current) return;
    const buttonsOptions: PayPalButtonsOptions = oneTimeOrder
      ? {
          style: { color: "black", label: "pay", tagline: false },
          createOrder: async () => {
            const current = stateRef.current;
            let order: Awaited<ReturnType<typeof createOneTimeOrder>>;
            try {
              order = await createOneTimeOrder(paypalOrderRequest(current));
            } catch (error) {
              onOneTimeOrderFailed(current);
              throw error;
            }
            if (order.totalCents !== getChargeTodayPrice(stateRef.current)) {
              onOneTimeOrderFailed(current);
              throw new Error("PayPal order total does not match the checkout total");
            }
            return order.id;
          },
          onApprove: async (data, actions) => {
            const current = stateRef.current;
            const order = await actions.order?.get();
            const payer = order?.payment_source?.paypal ?? order?.payer;
            const address = payer?.address ?? order?.payer?.address;
            if (!address?.country_code) {
              onOneTimeOrderFailed(current);
              throw new Error("PayPal did not return a billing address");
            }
            const billingAddress = {
              country: normalizePayPalCountryCode(address.country_code),
              zipCode: address.postal_code,
              state: address.admin_area_1,
            };
            const taxLocationChanged = paypalBillingAddressChangesTaxLocation(billingAddress, stateRef.current);
            dispatch({
              type: "set-paypal-billing-address",
              ...billingAddress,
              fullName: `${payer?.name?.given_name ?? ""} ${payer?.name?.surname ?? ""}`.trim(),
              ...(stateRef.current.email ? {} : payer?.email_address == null ? {} : { email: payer.email_address }),
            });
            // Same rule as the billing-agreement flow: a different tax location invalidates the
            // total the buyer approved, so drop the payment and let them review it.
            if (taxLocationChanged) {
              setPaymentMethod(null);
              return;
            }
            const selectedPaymentMethod: SelectedPaymentMethod = {
              type: "paypal-native",
              info: {
                kind: "oneTime",
                orderId: data.orderID,
                email: payer?.email_address ?? "",
                country: normalizePayPalCountryCode(address.country_code),
              },
              keepOnFile: null,
            };

            setPaymentMethod(await getPaymentMethodResult(selectedPaymentMethod));
          },
          onError: fail,
          onCancel: () => dispatch({ type: "cancel" }),
          onClick: (_, actions) =>
            new Promise<void>((resolve, reject) => {
              setPayPromise({ resolve, reject });
              dispatch({ type: "offer" });
            }).then(actions.resolve, actions.reject),
        }
      : {
          style: { color: "black", label: "pay", tagline: false },
          createBillingAgreement: () => createBillingAgreementToken({ shipping: hasShipping(state) }),
          onApprove: async (data) => {
            assert(data.billingToken != null, "Billing token missing");
            const result = await createBillingAgreement(data.billingToken);
            const billingAddress = {
              country: normalizePayPalCountryCode(result.payer.payer_info.billing_address.country_code),
              zipCode: result.payer.payer_info.billing_address.postal_code,
              state: result.payer.payer_info.billing_address.state,
            };
            const taxLocationChanged = paypalBillingAddressChangesTaxLocation(billingAddress, stateRef.current);
            dispatch({
              type: "set-paypal-billing-address",
              ...billingAddress,
              fullName: `${result.payer.payer_info.first_name ?? ""} ${result.payer.payer_info.last_name ?? ""}`,
              ...(stateRef.current.email ? {} : { email: result.payer.payer_info.email }),
            });
            if (result.shipping_address) {
              const address = result.shipping_address;
              dispatch({
                type: "set-value",
                country: normalizePayPalCountryCode(address.country_code),
                state: address.state || address.city,
                zipCode: address.postal_code,
                city: address.city,
                fullName: address.recipient_name,
                address: address.line1 + (address.line2 ?? ""),
              });
            }
            if (taxLocationChanged) {
              setPaymentMethod(null);
              return;
            }
            const selectedPaymentMethod: SelectedPaymentMethod = {
              type: "paypal-native",
              info: {
                kind: "billingAgreement",
                billingToken: data.billingToken,
                agreementId: result.id,
                email: result.payer.payer_info.email,
                country: normalizePayPalCountryCode(result.payer.payer_info.billing_address.country_code),
              },
              keepOnFile: null,
            };

            setPaymentMethod(
              await (requiresReusablePaymentMethod(state)
                ? getReusablePaymentMethodResult(selectedPaymentMethod, { products: state.products })
                : getPaymentMethodResult(selectedPaymentMethod)),
            );
          },
          onError: fail,
          onCancel: () => dispatch({ type: "cancel" }),
          onClick: (_, actions) =>
            new Promise<void>((resolve, reject) => {
              setPayPromise({ resolve, reject });
              dispatch({ type: "offer" });
            }).then(actions.resolve, actions.reject),
        };
    void implementation.Buttons?.(buttonsOptions).render(ref.current);
  });

  return (
    <>
      <div
        ref={ref}
        className={classNames(isProcessing(state) && "hidden")}
        style={shouldInvert ? { filter: "invert(1) grayscale(1)" } : undefined}
      />
      {isProcessing(state) ? <LoadingSpinner /> : null}
    </>
  );
};

const usePayPalImplementation = () => {
  const [state] = useState();
  const cardFundingDisabled =
    state.products.length > 0 && state.products.every((product: CheckoutProduct) => product.paypalCardFundingDisabled);
  const [refusedOrderKey, setRefusedOrderKey] = React.useState<string | null>(null);
  const merchantId =
    canUsePaypalOneTimeOrder(state) && paypalOrderKey(state) !== refusedOrderKey
      ? state.products[0]?.paypalOrderMerchantId
      : null;
  const onOneTimeOrderFailed = React.useCallback((state: State) => setRefusedOrderKey(paypalOrderKey(state)), []);
  const options = React.useMemo(
    () => ({
      clientId: state.paypalClientId ?? "",
      vault: !merchantId,
      ...(merchantId ? { merchantId } : {}),
      ...(cardFundingDisabled ? { disableFunding: "card" as const } : {}),
    }),
    [state.paypalClientId, merchantId, cardFundingDisabled],
  );
  const [loaded, setLoaded] = React.useState<{ options: typeof options; paypal: PayPalNamespace | null } | null>(null);
  React.useEffect(() => {
    if (!options.clientId) return;
    let cancelled = false;
    asyncVoid(async () => {
      const paypal = await loadPaypal(options);
      if (!cancelled) setLoaded({ options, paypal });
    })();
    return () => {
      cancelled = true;
    };
  }, [options]);
  const nativePaypal = loaded?.options === options ? loaded.paypal : null;
  const braintreeToken = useBraintreeToken(true);
  const implementation = state.products.reduce<Product["supports_paypal"]>((impl, item) => {
    if (impl === "native" && item.supportsPaypal === "native" && nativePaypal) return "native";
    if (impl !== null && item.supportsPaypal !== null && braintreeToken.type === "available") return "braintree";
    return null;
  }, "native");

  return { implementation, nativePaypal, braintreeToken, oneTimeOrder: !!merchantId, onOneTimeOrderFailed };
};

const PayPalContent = ({
  implementation,
  nativePaypal,
  braintreeToken,
  oneTimeOrder,
  onOneTimeOrderFailed,
}: ReturnType<typeof usePayPalImplementation>) => {
  const [state, dispatch] = useState();

  React.useEffect(() => {
    if (!implementation) return;
    dispatch({
      type: "add-payment-method",
      paymentMethod: {
        type: "paypal",
        button: null,
      },
    });
  }, [implementation]);

  // Use a layout effect because the Braintree modal has to be opened synchronously
  useOnChangeSync(() => {
    if (state.paymentMethod !== "paypal") return;
    if (state.status.type === "validating") dispatch({ type: "start-payment" });
    if (state.status.type !== "input") return;
    const errors = state.status.errors;
    const error = errors.has("email")
      ? "Please provide a valid email address."
      : errors.has("fullName")
        ? "Please enter your full name."
        : hasShipping(state) && addressFields.some((field) => errors.has(field))
          ? "The shipping address you have entered is in an invalid format."
          : null;
    if (error) showAlert(error, "error");
  }, [state.status.type]);

  if (!implementation) return null;

  // PayPal's frames are light. In a dark checkout the browser would paint a black box behind them.
  return (
    <div className="flex flex-col items-center gap-4" style={{ colorScheme: "light" }}>
      {nativePaypal && implementation === "native" ? <PayRecapLines /> : null}
      {nativePaypal && implementation === "native" ? (
        <NativePayPal
          implementation={nativePaypal}
          oneTimeOrder={oneTimeOrder}
          onOneTimeOrderFailed={onOneTimeOrderFailed}
        />
      ) : braintreeToken.type === "available" ? (
        <BraintreePayPal token={braintreeToken.token} />
      ) : null}
    </div>
  );
};

const useStripePaymentRequest = (disabled: boolean) => {
  const [state, dispatch] = useState();
  const stripe = useStripe();
  const fail = useFail();

  const [shippingAddressChangeEvent, setShippingAddressChangeEvent] =
    React.useState<PaymentRequestShippingAddressEvent | null>(null);
  const [paymentMethodEvent, setPaymentMethodEvent] = React.useState<PaymentRequestPaymentMethodEvent | null>(null);
  const [paymentMethods, setPaymentMethods] = React.useState<CanMakePaymentResult | null>(null);

  // The wallet sheet's total mirrors the checkout table's "Payment today" row (the cart total
  // minus future installment payments) so the sheet always shows the same number the buyer just
  // read at checkout. The amount actually charged is decided server-side.
  const getTotalItem = () => ({ amount: getChargeTodayPrice(state) ?? 0, label: "Gumroad" });
  const stateRef = useRefToLatest(state);

  // When the cart contains a subscription, describe the recurring agreement on the Apple Pay
  // sheet. This makes Apple issue a merchant token (MPAN) — a token tied to the buyer's card and
  // Gumroad rather than to the physical device — so renewals keep working after the buyer wipes
  // or replaces their phone. Behind a per-seller flag while we verify token issuance in
  // production; without the flag the sheet stays a plain one-time request and Apple issues a
  // device token, exactly as before.
  //
  // Reads `state` directly (NOT stateRef): this is called during render from the useMemo below,
  // and stateRef only catches up in an effect AFTER render — inside the memo it still holds the
  // previous products, which would rebuild the PaymentRequest from exactly the stale declaration
  // the rebuild was meant to discard (e.g. switching an item from installments to pay-in-full
  // kept declaring the installment plan).
  const getApplePayOption = () => {
    if (!state.checkoutPayment.request_apple_pay_merchant_tokens) return null;
    return getApplePayRecurringPaymentRequest(productsForApplePayAgreement(state), Routes.library_url());
  };

  // Stripe's PaymentRequest#update can change an existing recurring declaration but not remove
  // one, so whenever cart edits change what the recurring agreement should say — the cart flips
  // between recurring-eligible and not, one membership is swapped for another, or the renewal
  // price changes — rebuild the PaymentRequest from scratch instead of letting a stale recurring
  // agreement linger on the Apple Pay sheet. The key serializes the declaration's content so any
  // change to it triggers a rebuild; the end date is excluded because it's computed from "now"
  // (so it would differ on every call) and every change that moves it also changes another field
  // in the declaration (the billing agreement text spells out the number of payments).
  const applePayRecurringDeclarationKey = JSON.stringify(getApplePayOption(), (key, value: unknown) =>
    key === "recurringPaymentEndDate" ? undefined : value,
  );

  const paymentRequest = React.useMemo(() => {
    if (!stripe || disabled) return null;
    const applePayRecurringPaymentRequest = getApplePayOption();
    const paymentRequest = stripe.paymentRequest({
      country: "US",
      currency: "usd",
      total: getTotalItem(),
      requestPayerEmail: true,
      requestShipping: state.products.some((item) => item.requireShipping),
      requestPayerName: true,
      ...(applePayRecurringPaymentRequest
        ? { applePay: { recurringPaymentRequest: applePayRecurringPaymentRequest } }
        : {}),
    });
    const getAddress = (address: PaymentRequestShippingAddress) => ({
      state: (address.region || address.city) ?? "",
      address: address.addressLine?.join(", ") ?? "",
      city: address.city ?? "",
      fullName: address.recipient ?? "",
      zipCode: address.postalCode ?? "",
      country: address.country ?? "",
    });
    paymentRequest.canMakePayment().then(setPaymentMethods, () => setPaymentMethods(null));
    paymentRequest.on("shippingaddresschange", (e) => {
      dispatch({ type: "set-value", ...getAddress(e.shippingAddress) });
      setShippingAddressChangeEvent(e);
    });
    paymentRequest.on("cancel", () => {
      // Apple Pay throws if a closed sheet gets an answer, so a quote that loads later must not send one.
      setShippingAddressChangeEvent(null);
      dispatch({ type: "cancel" });
    });
    paymentRequest.on("paymentmethod", (e) =>
      (async () => {
        const state = stateRef.current;
        if (hasShipping(state) && e.shippingAddress) dispatch({ type: "set-value", ...getAddress(e.shippingAddress) });
        if (!hasShipping(state) && e.paymentMethod.billing_details.address?.country) {
          // Tax-critical: adopt the wallet sheet's billing address as checkout's tax location.
          // The rules (and the reasoning behind them) live in applyWalletBillingAddressToCheckout,
          // which the Payment Element wallet path shares so the two surfaces can't drift.
          applyWalletBillingAddressToCheckout(e.paymentMethod.billing_details.address, state, dispatch);
        }
        dispatch({ type: "set-value", fullName: e.payerName, ...(state.email ? {} : { email: e.payerEmail }) });
        // The wallet's country can require consent boxes that weren't on the page when the buyer pressed Pay.
        const country = hasShipping(state)
          ? e.shippingAddress?.country
          : e.paymentMethod.billing_details.address?.country;
        if (needsWithdrawalConsent({ ...state, country: country ?? state.country })) {
          e.complete("fail");
          // The browser may show the sheet again after a failure, on top of the boxes.
          if (paymentRequest.isShowing()) paymentRequest.abort();
          dispatch({ type: "cancel" });
          dispatch({ type: "validate" });
          return;
        }
        setPaymentMethodEvent(e);
        const selectedPaymentMethod = preparePaymentRequestPaymentMethodData(e);
        const shippingAddress = hasShipping(state) && e.shippingAddress ? getAddress(e.shippingAddress) : null;
        const billingAddress = e.paymentMethod.billing_details.address;
        const useReusablePaymentMethod = requiresReusablePaymentMethodForCardCollection(state, false);
        const mandateReliabilitySetup =
          !!state.checkoutPayment.india_card_mandate_reliability &&
          !requiresReusablePaymentMethod(state) &&
          requiresPaymentElementReusablePaymentMethod(state);
        dispatch({
          type: "set-payment-method",
          paymentMethod: useReusablePaymentMethod
            ? await getReusablePaymentRequestPaymentMethodResult(selectedPaymentMethod, {
                products: state.products,
                email: state.email || e.payerEmail || null,
                billingInfo: shippingAddress
                  ? {
                      country: shippingAddress.country,
                      state: shippingAddress.state,
                      postal_code: shippingAddress.zipCode,
                    }
                  : {
                      country: billingAddress?.country ?? state.country,
                      state: billingAddress?.state ?? state.state,
                      postal_code: billingAddress?.postal_code ?? state.zipCode,
                    },
                ...(mandateReliabilitySetup ? { mandateReliabilitySetup: true } : {}),
              })
            : getPaymentRequestPaymentMethodResult(selectedPaymentMethod),
        });
      })().catch(fail),
    );
    return paymentRequest;
  }, [stripe, disabled, applePayRecurringDeclarationKey]);

  // Use a layout effect because `paymentRequest.show` needs to be called synchronously
  useOnChangeSync(() => {
    if (state.paymentMethod !== "stripePaymentRequest") return;
    if (state.status.type === "validating") dispatch({ type: "start-payment" });
    else if (state.status.type === "starting") paymentRequest?.show();
    else if (paymentMethodEvent) {
      const errors = getErrors(state);
      if (state.status.type === "captcha") paymentMethodEvent.complete("success");
      else if (state.status.type === "input") {
        if (errors.has("email")) paymentMethodEvent.complete("invalid_payer_email");
        else if (errors.has("fullName")) paymentMethodEvent.complete("invalid_payer_name");
        else if (addressFields.some((field) => errors.has(field)))
          paymentMethodEvent.complete("invalid_shipping_address");
        else paymentMethodEvent.complete("fail");
      } else return;
      setPaymentMethodEvent(null);
    }
  }, [state.status.type]);

  React.useEffect(() => {
    if (!paymentRequest) return;
    if (shippingAddressChangeEvent) {
      // Checkout clears a country the cart can't ship to and never requests a quote for it, so waiting
      // would leave the sheet unanswered until Stripe's 30-second limit.
      const awaitingQuote =
        state.country !== "" && (state.surcharges.type === "pending" || state.surcharges.type === "loading");
      if (awaitingQuote) return;
      shippingAddressChangeEvent.updateWith(
        state.surcharges.type === "loaded"
          ? {
              status: "success",
              shippingOptions: [
                {
                  id: "standard",
                  label: "Standard Shipping",
                  detail: "",
                  amount: state.surcharges.result.shipping_rate_cents,
                },
              ],
              total: getTotalItem(),
            }
          : { status: "invalid_shipping_address" },
      );
      setShippingAddressChangeEvent(null);
    } else if (
      // This guard prevents us from updating the total while the Apple
      // Pay payment sheet is open, which throws an error. We need this
      // because the surcharges are reloaded after we update the ZIP code
      // to the Apple Pay billing ZIP code during payment.
      (state.status.type === "input" || state.status.type === "validating") &&
      state.surcharges.type === "loaded"
    ) {
      const applePayRecurringPaymentRequest = getApplePayOption();
      paymentRequest.update({
        total: getTotalItem(),
        // Keep the renewal amount on the Apple Pay sheet in sync when discounts, taxes, or cart
        // edits change prices after the payment request was created.
        ...(applePayRecurringPaymentRequest
          ? { applePay: { recurringPaymentRequest: applePayRecurringPaymentRequest } }
          : {}),
      });
    }
  }, [state.surcharges, shippingAddressChangeEvent]);

  const canPay = !disabled && paymentMethods && (paymentMethods.googlePay || paymentMethods.applePay);
  const isGooglePay = !disabled && (paymentMethods?.googlePay ?? false);
  const isApplePay = !disabled && (paymentMethods?.applePay ?? false);

  React.useEffect(() => {
    if (disabled && state.paymentMethod === "stripePaymentRequest") {
      dispatch({ type: "set-value", paymentMethod: "card" });
    }
  }, [disabled, state.paymentMethod]);

  React.useEffect(() => {
    if (!canPay) return;
    dispatch({
      type: "add-payment-method",
      paymentMethod: {
        type: "stripePaymentRequest",
        button: null,
      },
    });
  }, [canPay]);

  return { canPay: !!canPay, isGooglePay, isApplePay };
};

const StripePaymentRequestContent = () => {
  const [state, dispatch] = useState();
  const payLabel = usePayLabel();

  return (
    <div className="flex flex-col gap-[var(--gridRowSpacing,1rem)]">
      <PayRecapLines />
      <Button color="primary" onClick={() => dispatch({ type: "offer" })} disabled={isSubmitDisabled(state)}>
        {payLabel}
      </Button>
    </div>
  );
};

const StripePaymentRequestRadioOption = ({ canPay, isGooglePay }: { canPay: boolean; isGooglePay: boolean }) => {
  if (!canPay) return null;

  const label = isGooglePay ? "Google Pay" : "Apple Pay";
  const icon = isGooglePay ? <Google pack="brands" className="size-5" /> : <Apple pack="brands" className="size-5" />;

  return (
    <div className="border-t border-border">
      <PaymentMethodRadioRow paymentMethod="stripePaymentRequest" label={label} icon={icon} />
    </div>
  );
};

const StripePaymentRequestPayButton = ({ canPay }: { canPay: boolean }) => {
  const [state] = useState();

  if (!canPay || state.paymentMethod !== "stripePaymentRequest") return null;

  return <StripePaymentRequestContent />;
};

// PayPal rendered as one more row of the flat payment-methods list (flat_payment_methods —
// see PaymentMethodsSection; wallet rows appear only when payment_element_wallets is also on). The element's
// accordion already lists Card / Apple Pay / Google Pay as bordered rounded rows (the
// ".AccordionItem" appearance rule in PaymentElementInput.tsx), so this row copies that look —
// same border, radius, and padding — and sits directly below the element, making the whole
// list read as one selector: Card / wallets / PayPal. The element's rows never change border
// color when selected (selection shows as the row expanding), so this row keeps the plain
// border too — selecting PayPal collapses the element's rows (see the collapse effect in
// CreditCardContent) and surfaces the PayPal button, which is the selection cue.
const FlatPayPalRow = () => {
  const [state, dispatch] = useState();
  const selected = state.paymentMethod === "paypal";
  const disabled = !selected && isProcessing(state);

  return (
    <button
      type="button"
      role="radio"
      aria-checked={selected}
      data-slot="payment-method"
      disabled={disabled}
      className={classNames(
        // all-unset resets box-sizing to content-box, which would make w-full + padding + border
        // overflow the parent — box-border restores the border-box sizing every other row uses.
        "box-border flex w-full cursor-pointer items-center gap-3 rounded border border-border p-4 text-left all-unset",
        disabled && "cursor-not-allowed opacity-50",
      )}
      onClick={(e) => {
        // The surrounding CreditCardContent container treats clicks as "re-select the
        // card/wallet lane" in this layout; picking PayPal must not bounce straight back.
        e.stopPropagation();
        if (state.paymentMethod !== "paypal") dispatch({ type: "set-value", paymentMethod: "paypal" });
      }}
    >
      <Paypal pack="brands" className="size-5" />
      <span className="font-medium">PayPal</span>
    </button>
  );
};

// Keeping the saved account submits no new payment method, so the subscription goes on charging
// its existing billing agreement — the same path a saved card takes.
const SavedPayPalPayButtonContent = ({ isTestPurchase }: { isTestPurchase: boolean }) => {
  const [state, dispatch] = useState();

  React.useEffect(() => {
    if (state.status.type === "starting" && state.paymentMethod === "paypal")
      dispatch({ type: "set-payment-method", paymentMethod: { type: "saved" } });
  }, [state.status.type]);

  return <CreditCardPayButtonContent isTestPurchase={isTestPurchase} />;
};

const PaymentMethodsSection = ({
  isTestPurchase,
  abovePay,
}: {
  isTestPurchase: boolean;
  abovePay: React.ReactNode;
}) => {
  const [state, dispatch] = useState();
  const paypal = usePayPalImplementation();
  // Hiding or showing PayPal can remount the card field, so the last quoted answer holds while a new quote loads.
  const lastQuoteAbovePayPalMaximum = React.useRef(false);
  if (getChargeTodayPrice(state) !== null) lastQuoteAbovePayPalMaximum.current = isAbovePayPalMaximum(state);
  // A PayPal payment already under way keeps its button mounted; the server refuses it if the total grew too large.
  const payingWithPayPal = isProcessing(state) && state.paymentMethod === "paypal";
  const abovePayPalMaximum = !payingWithPayPal && lastQuoteAbovePayPalMaximum.current;
  const isPayPalAvailable = !!paypal.implementation && !abovePayPalMaximum;
  React.useEffect(() => {
    if (abovePayPalMaximum && state.paymentMethod === "paypal") dispatch({ type: "set-value", paymentMethod: "card" });
  }, [abovePayPalMaximum, state.paymentMethod]);
  const suppressClientConfirmWallets = shouldSuppressClientConfirmWallets(state);
  // The Payment Request Button is disabled when the Payment Element renders wallets itself
  // (payment_element_wallets — see antiwork/gumroad#5768): showing both would give the buyer two
  // Apple Pay buttons. Carts on the CardElement fallback lane never mount a Payment Element, and
  // the presenter always sends payment_element_wallets: false for them, so they keep the button.
  const { canPay, isGooglePay } = useStripePaymentRequest(
    state.checkoutPayment.disable_wallets ||
      state.checkoutPayment.payment_element_wallets ||
      suppressClientConfirmWallets,
  );
  const [paymentElementReady, setPaymentElementReady] = React.useState(false);
  const handlePaymentElementReadyChange = React.useCallback((ready: boolean) => setPaymentElementReady(ready), []);
  // Bridges the card Pay button's click to CreditCardContent's click-time wallet submit — see
  // walletClickSubmitRef on CreditCardContent for why wallet payments must submit the element
  // synchronously in the click.
  const walletClickSubmitRef = React.useRef<(() => void) | null>(null);
  const handleCardPayClick = React.useCallback(() => walletClickSubmitRef.current?.(), []);

  const [useSavedPayPal, setUseSavedPayPal] = React.useState(true);
  // The saved account needs no PayPal SDK, so it stays selectable while the SDK loads or is
  // unavailable; only switching to a different account needs PayPal's button.
  const showPayPal = isPayPalAvailable || (!!state.savedPayPal && !abovePayPalMaximum);
  const payWithSavedPayPal = !!state.savedPayPal && (useSavedPayPal || !isPayPalAvailable);
  const hasMultiplePaymentMethods = showPayPal || canPay;
  const usesPaymentElement =
    canUseStripePaymentElement(state) ||
    canUseStripePaymentElementClientConfirm(state) ||
    holdsPaymentElementWhileStale(state);
  // The element can't mount before a first quote, so after a failed one Pay must not wait for it.
  const cardPayDisabled = usesPaymentElement && !paymentElementReady && state.surcharges.type !== "error";

  // Flat payment-methods list (flat_payment_methods, server-owned): the element's accordion IS
  // the payment-method selector — Card (plus wallets and local methods where enabled) renders
  // as its rows — so the outer "Card" radio row is dropped entirely and PayPal is appended as
  // one more matching row below the element (see FlatPayPalRow). No nesting, no duplicate
  // "Card". The element stays mounted while PayPal is selected (unmounting would wipe entered
  // card details); interacting with it re-selects the card/wallet lane. Originally keyed on
  // payment_element_wallets (antiwork/gumroad#5790) and since decoupled: wallet-suppressed
  // carts (disable_wallets — e.g. buyer-currency presentment) get the same flat list without
  // wallet rows.
  if (usesPaymentElement && state.checkoutPayment.flat_payment_methods) {
    return (
      <>
        <CreditCardContent
          onPaymentElementReadyChange={handlePaymentElementReadyChange}
          walletClickSubmitRef={walletClickSubmitRef}
          flatPaymentMethodsList
          paymentMethodsAppendix={isPayPalAvailable ? <FlatPayPalRow /> : null}
        />
        {abovePay}
        {state.paymentMethod === "paypal" ? <PayPalContent {...paypal} /> : null}
        {state.paymentMethod === "card" ? (
          <CreditCardPayButtonContent
            disabled={cardPayDisabled}
            isTestPurchase={isTestPurchase}
            onPayClick={handleCardPayClick}
          />
        ) : null}
      </>
    );
  }

  if (usesPaymentElement && !hasMultiplePaymentMethods) {
    return (
      <>
        <CreditCardContent
          onPaymentElementReadyChange={handlePaymentElementReadyChange}
          walletClickSubmitRef={walletClickSubmitRef}
        />
        {abovePay}
        {state.paymentMethod === "card" ? (
          <CreditCardPayButtonContent
            disabled={cardPayDisabled}
            isTestPurchase={isTestPurchase}
            onPayClick={handleCardPayClick}
          />
        ) : null}
      </>
    );
  }

  return (
    <>
      <div className="overflow-hidden rounded border border-border">
        {hasMultiplePaymentMethods ? (
          <PaymentMethodRadioRow paymentMethod="card" label="Card" icon={<CreditCard className="size-5" />} />
        ) : (
          <div className="flex items-center gap-3 bg-body p-4">
            <CreditCard className="size-5" />
            <span className="font-medium">Card</span>
          </div>
        )}
        {state.paymentMethod === "card" ? (
          <div className={hasMultiplePaymentMethods ? "bg-body p-4 pt-0" : "bg-body px-4 pb-4"}>
            <CreditCardContent
              onPaymentElementReadyChange={handlePaymentElementReadyChange}
              walletClickSubmitRef={walletClickSubmitRef}
            />
          </div>
        ) : null}
        {showPayPal ? (
          <div className="border-t border-border">
            <PaymentMethodRadioRow
              paymentMethod="paypal"
              label={state.savedPayPal ? `PayPal · ${state.savedPayPal.visual || "saved account"}` : "PayPal"}
              icon={<Paypal pack="brands" className="size-5 shrink-0" />}
            />
            {state.paymentMethod === "paypal" && state.savedPayPal && isPayPalAvailable ? (
              <div className="bg-body px-4 pb-4">
                <LinkButton disabled={isProcessing(state)} onClick={() => setUseSavedPayPal(!useSavedPayPal)}>
                  {useSavedPayPal ? "Use a different PayPal account" : "Keep the saved PayPal account"}
                </LinkButton>
              </div>
            ) : null}
          </div>
        ) : null}
        <StripePaymentRequestRadioOption canPay={canPay} isGooglePay={isGooglePay} />
      </div>
      {abovePay}
      {state.paymentMethod === "paypal" ? (
        payWithSavedPayPal ? (
          <SavedPayPalPayButtonContent isTestPurchase={isTestPurchase} />
        ) : (
          <PayPalContent {...paypal} />
        )
      ) : null}
      {state.paymentMethod === "card" ? (
        <CreditCardPayButtonContent
          disabled={cardPayDisabled}
          isTestPurchase={isTestPurchase}
          onPayClick={handleCardPayClick}
        />
      ) : null}
      <StripePaymentRequestPayButton canPay={canPay} />
    </>
  );
};

// Hidden controls (`display: none`, `visibility: hidden`) cannot take focus, so scrolling to one
// would leave the buyer staring at a page with nothing visibly wrong. The visibility check must be
// asked for by name — an argless checkVisibility() accepts `visibility: hidden` elements — and the
// older engines only know the legacy `checkVisibilityCSS` spelling. `checkVisibility` is
// unimplemented in the test DOM; treating that as visible keeps the scan honest there.
const isFocusable = (input: HTMLInputElement | HTMLSelectElement) =>
  !input.disabled &&
  (typeof input.checkVisibility === "function"
    ? input.checkVisibility({ visibilityProperty: true, checkVisibilityCSS: true })
    : true);

export const useFocusOnInvalidField = (formRef: React.RefObject<HTMLDivElement>) => {
  const [state] = useState();

  // Keyed on validationFailedCount because a refused submit goes "input" → "input" (see the
  // State field's comment in payment.ts).
  React.useEffect(() => {
    if (state.status.type !== "input") return;
    const root = formRef.current;
    if (!root) return;
    // Widen past this form to the checkout root so tip and gift errors — which render above it —
    // are reachable, but no further: an unrelated invalid control elsewhere on the page would
    // otherwise win document order and steal the buyer's focus. The preview dashboard renders
    // PaymentForm with no checkout ancestor, hence the fallback.
    const scope = root.closest("[data-checkout-scope]") ?? root;
    // Stripe nests the input inside aria-invalid, hence the descendant query selector. Selects
    // matter too: the US/CA State field is a native select, invisible to an input-only scan.
    const selector = "input[aria-invalid=true], select[aria-invalid=true], [aria-invalid=true] input";
    const invalidInput = [...scope.querySelectorAll<HTMLInputElement | HTMLSelectElement>(selector)].find(isFocusable);
    if (!invalidInput) return;
    scrollIntoView(invalidInput, { behavior: "smooth", block: "center" });
    invalidInput.focus({ preventScroll: true });
  }, [state.status.type, state.validationFailedCount]);
};

/** Skips payment for a free purchase, and runs the security check: before the order, or through `cardSetup` when a card is saved. */
export const useSecurityCheck = (isFreePurchase: boolean, notify: Notify = showAlert) => {
  const [state, dispatch] = useState();
  const recaptcha = useRecaptcha({
    siteKey: state.recaptchaKey,
    scoreBased: state.recaptchaScoreBased,
    action: "checkout",
  });
  // A score key can only ever score the session — there is nothing for a buyer it scores as risky
  // to do about it. The challenge key can escalate to an interactive challenge, so it is mounted
  // alongside for the retry the server offers after a score-only refusal (gumroad-private#1590).
  // Only the score cohort can be refused that way; everyone else already runs the challenge key.
  const challengeRecaptcha = useRecaptcha({
    siteKey: state.recaptchaScoreBased ? state.recaptchaChallengeKey : null,
    action: "checkout",
  });

  const isLocalEnvironment = process.env.NODE_ENV === "development" || process.env.NODE_ENV === "test";
  const cardSetup = useRefToLatest<CardSetupSecurityCheck>({
    run:
      state.recaptchaBeforeCardSetup && state.recaptchaKey !== null
        ? ({ challenge }) => (challenge ? challengeRecaptcha : recaptcha).execute()
        : null,
    showError: (error) => showRecaptchaError(error, notify),
  });

  React.useEffect(() => {
    if (state.status.type === "starting" && isFreePurchase) {
      dispatch({ type: "set-payment-method", paymentMethod: { type: "not-applicable" } });
    }

    if (state.status.type === "captcha") {
      if (state.status.recaptchaPass || (isLocalEnvironment && state.recaptchaKey === null)) {
        dispatch({ type: "set-recaptcha-response" });
      } else {
        const usesChallengeKey =
          state.status.challengeOffer || (state.recaptchaScoreBased && state.recaptchaScoreAtCardSetupOnly);
        (usesChallengeKey ? challengeRecaptcha : recaptcha)
          .execute()
          .then((recaptchaResponse) => dispatch({ type: "set-recaptcha-response", recaptchaResponse }))
          .catch((e: unknown) => {
            showRecaptchaError(e, notify);
            dispatch({ type: "cancel" });
          });
      }
    }
  }, [state.status.type]);

  return {
    cardSetup,
    containers: (
      <>
        {recaptcha.container}
        {challengeRecaptcha.container}
      </>
    ),
  };
};

export const PaymentForm = ({
  className,
  notice,
  showCustomFields = true,
  borderless = false,
  shareUrl = null,
  refusal = null,
}: React.HTMLAttributes<HTMLDivElement> & {
  notice?: string | null;
  showCustomFields?: boolean;
  borderless?: boolean;
  shareUrl?: string | null;
  // HTML from the server, like the message of a refused line on the receipt.
  refusal?: string | null;
}) => {
  const [state] = useState();
  const loggedInUser = useLoggedInUser();
  const compact = useCheckoutAppearance()?.compact ?? false;
  const isTestPurchase = loggedInUser && state.products.find((product) => product.testPurchase);
  const isFreePurchase = isTestPurchase || !requiresPayment(state);

  const paymentFormRef = React.useRef<HTMLDivElement | null>(null);
  useFocusOnInvalidField(paymentFormRef);

  // The notice sits above the payment methods, which can be off screen from the pay button on a phone.
  const inAppBrowserNoticeRef = React.useRef<HTMLDivElement | null>(null);
  React.useEffect(() => {
    if (state.paymentFailedCount > 0 && inAppBrowserNoticeRef.current)
      scrollIntoView(inAppBrowserNoticeRef.current, { block: "center" });
  }, [state.paymentFailedCount]);

  const refusalRef = React.useRef<HTMLDivElement | null>(null);
  React.useEffect(() => {
    if (refusal && refusalRef.current) scrollIntoView(refusalRef.current, { block: "nearest" });
  }, [refusal]);
  const refusalAlert = refusal ? (
    <Alert ref={refusalRef} variant="danger">
      <div dangerouslySetInnerHTML={{ __html: refusal }} />
    </Alert>
  ) : null;

  const { cardSetup, containers } = useSecurityCheck(!!isFreePurchase);

  return (
    <div
      className={classNames(
        "flex flex-col gap-6",
        compact && "gap-[var(--gridRowSpacing,1rem)] border-t border-border pt-[var(--gridRowSpacing,1rem)]",
        className,
      )}
      aria-label="Payment form"
      ref={paymentFormRef}
    >
      {showCustomFields ? <CustomFields className="p-4 sm:p-5" /> : null}
      <WithdrawalConsentField className="p-4 sm:p-5" />
      <CustomerDetails className="flex flex-wrap items-center justify-between gap-4 p-4 sm:p-5" />
      {!isFreePurchase ? (
        // One box for the whole payment step: the buyer's email address (plus name/country when
        // the selected payment method doesn't collect them) sits directly above "Pay with", so
        // contact details and payment methods read as a single flow instead of two cards.
        <Card borderless={borderless}>
          <CardContent className="sm:p-5">
            <div className="flex grow flex-col gap-[var(--gridRowSpacing,1rem)]">
              <SharedInputs />
              <h4 className={compact ? "sr-only" : "text-base sm:text-lg"}>Pay with</h4>
              {state.paymentFailedCount > 0 && isInAppBrowser() ? (
                <div ref={inAppBrowserNoticeRef}>
                  <InAppBrowserNotice url={shareUrl} />
                </div>
              ) : null}
              <CardSetupSecurityCheckProvider value={cardSetup}>
                <StripeElementsProvider>
                  <PaymentMethodsSection isTestPurchase={!!isTestPurchase} abovePay={compact ? refusalAlert : null} />
                </StripeElementsProvider>
              </CardSetupSecurityCheckProvider>
              {compact ? null : refusalAlert}
            </div>
          </CardContent>
          {notice ? (
            <CardContent className="sm:p-5">
              <Alert variant="info" className="grow">
                {notice}
              </Alert>
            </CardContent>
          ) : null}
        </Card>
      ) : (
        // Free purchases skip the payment methods but still need the contact fields — keep the
        // same one-box shape: email (plus any other shared fields) with the download CTA below.
        <Card borderless={borderless}>
          <CardContent className="sm:p-5">
            <div className="flex grow flex-col gap-[var(--gridRowSpacing,1rem)]">
              <SharedInputs />
              {compact ? refusalAlert : null}
              <PayButton className="flex" card={false} isTestPurchase={!!isTestPurchase} />
              {compact ? null : refusalAlert}
            </div>
          </CardContent>
        </Card>
      )}
      {containers}
      {state.recaptchaKey != null ? <RecaptchaDisclosure className={classNames(compact && "text-center")} /> : null}
    </div>
  );
};
