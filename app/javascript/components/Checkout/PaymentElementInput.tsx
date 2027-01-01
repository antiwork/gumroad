import { Elements, PaymentElement, useElements, useStripe } from "@stripe/react-stripe-js";
import {
  Stripe,
  StripeElements,
  StripeElementsOptions,
  StripePaymentElementChangeEvent,
  StripePaymentElementOptions,
} from "@stripe/stripe-js";
import * as React from "react";

import { paymentElementBillingDetailsCollection } from "$app/data/card_payment_method_data";
import { classNames } from "$app/utils/classNames";
import { getCheckoutStripeInstance } from "$app/utils/stripe_loader";

import { mergeStripeAppearance } from "$app/components/Checkout/appearance";
import {
  getCheckoutThemeColors,
  useCheckoutAppearance,
  useCheckoutTheme,
  useCheckoutStripeFonts,
  useNeutralCheckoutThemeColors,
} from "$app/components/Checkout/checkoutTheme";
import { useHoldsBackReady, useIsFramed } from "$app/components/Checkout/EmbeddedCheckoutFrame";
import {
  STRIPE_ELEMENTS_MODE_FOR_SETUP_INTENT,
  paymentMethodTypesForMountCurrency,
  type PaymentElementConfig,
  type PaymentElementClientConfirmConfig,
} from "$app/components/Checkout/payment";
import { type PaymentElementApplePayOption } from "$app/components/Checkout/paymentElementApplePayOption";
import { useFont } from "$app/components/DesignSettings";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { showAlert } from "$app/components/server-components/Alert";
import { Fieldset } from "$app/components/ui/Fieldset";

export type PaymentElementController = { stripe: Stripe; elements: StripeElements; mountCurrency: string };

// Server-confirm and client-confirm integrations share the Payment Element. Only server-confirm's
// configuration sets payment_method_creation: "manual"; see mayChangeLane for the exception.
type CheckoutPaymentElementOptions = PaymentElementConfig | PaymentElementClientConfirmConfig;

type PaymentElementWallets = NonNullable<StripePaymentElementOptions["wallets"]> & { link?: "auto" | "never" };

// When the payment_element_wallets rollout flag is off, Apple Pay and Google Pay are pinned to
// "never" — that was the Phase-1 duplication guard while the separate Payment Request Button
// rendered next to the element, and it stays in place for sellers not yet on the flag. When the
// flag is on, the Payment Request Button is not mounted for the cart (that suppression lives in
// PaymentForm.tsx), so the element itself can show the wallet buttons without duplicates.
// See antiwork/gumroad#5768 (and #5362 for the original duplication guard).
const paymentElementWallets = (stripeLinkEnabled: boolean, walletsEnabled: boolean): PaymentElementWallets => ({
  applePay: walletsEnabled ? "auto" : "never",
  googlePay: walletsEnabled ? "auto" : "never",
  link: stripeLinkEnabled ? "auto" : "never",
});

// Mirrors Checkout::PaymentMethodResolver::ACH_PAYMENT_METHOD_TYPE server-side.
const ACH_PAYMENT_METHOD_TYPE = "us_bank_account";

const CONTACT_PREFILL_DEBOUNCE_MS = 800;

const stripeAccountIdFor = (options: CheckoutPaymentElementOptions) =>
  "stripe_connect_account_id" in options ? options.stripe_connect_account_id : null;

// Stripe binds Elements to one account. Reset the cached amount and currency with it
// so a new account never starts with the previous account's quote.
export const PaymentElementInput = (props: React.ComponentProps<typeof AccountPaymentElementInput>) => (
  <AccountPaymentElementInput key={stripeAccountIdFor(props.elementsOptions) ?? "platform"} {...props} />
);

const AccountPaymentElementInput = ({
  amount,
  mountCurrency,
  elementsOptions,
  mayChangeLane = false,
  setupFutureUsage,
  walletsEnabled,
  flatLayout,
  tabs,
  applePayOption,
  disabled,
  defaultEmail,
  defaultName,
  defaultCountry,
  hasShippingCart,
  invalid,
  onReady,
  onChange,
  onFocus,
}: {
  amount: number | null;
  // Mounts the element in this currency instead of elementsOptions.currency (from
  // getStripePaymentElementMountCurrency). Used by the buyer-currency presentment lane, where
  // the currency comes from the checkout's FX quote (browser state) rather than from the
  // server-rendered config. When set, `amount` must be minor units of this currency. Like
  // `amount`, null means "not knowable right now" and keeps the last mounted currency (see
  // mountedCurrency below) — a currency change remounts the element (it's part of the provider
  // key, because Stripe does not allow currency updates on a live element), which wipes any
  // card details the buyer already entered, so it must only happen on real transitions, never
  // while a surcharge refresh is merely in flight.
  mountCurrency?: string | null | undefined;
  elementsOptions: CheckoutPaymentElementOptions;
  // Accepting another seller's product in this cart moves it from client-confirm to server-confirm
  // after the buyer has typed a card. With this set, the element is created so that both lanes can
  // use it, and the move reaches it as an update instead of a remount that wipes the card.
  mayChangeLane?: boolean | undefined;
  // Stripe requires the confirmation token to carry the same future-use contract as the deferred PaymentIntent.
  setupFutureUsage?: "off_session" | undefined;
  // Per-seller rollout flag (payment_element_wallets): show Apple Pay/Google Pay inside the
  // Payment Element instead of via the separate Payment Request Button.
  walletsEnabled: boolean;
  // Render the element with the accordion layout so it acts as checkout's payment-method
  // selector (the flat payment-methods list — see PaymentMethodsSection in PaymentForm.tsx).
  // Independent of walletsEnabled since the layout was decoupled from the wallet rollout:
  // a wallet-suppressed cart (disable_wallets) still renders the flat accordion, just without
  // wallet rows. When false the element is purely an internal card form (tabs layout, tabs
  // hidden) — the pre-flat-list behavior.
  flatLayout: boolean;
  // The flat list as tabs, for a framed checkout without boxes: Stripe draws no tab for a lone method.
  tabs?: boolean | undefined;
  // Apple Pay recurring declaration (merchant-token rollout): describes the cart's recurring
  // agreement on the Apple Pay sheet so Apple issues a device-independent merchant token. The
  // caller derives it from cart state (see paymentElementApplePayOption.ts) and memoizes it on
  // its content so option updates only reach the mounted element when the declaration actually
  // changes. Undefined leaves the element's options untouched (flags off / client-confirm lane).
  applePayOption?: PaymentElementApplePayOption | undefined;
  disabled?: boolean | undefined;
  defaultEmail: string;
  defaultName: string;
  // Prefill for the country the Payment Element's own address form starts on when a selection
  // has the element collect the full billing details ("element-full" — UPI on digital carts).
  // Checkout's GeoIP-detected country is the best guess, and prefilling it means the buyer's
  // pane opens on the right country's address format instead of Stripe's default.
  defaultCountry: string;
  // Whether the cart requires shipping, i.e. whether checkout's own form is collecting a full
  // street address. Drives which billing-details fields the element renders for methods that
  // need an address (see paymentElementBillingDetailsCollection).
  hasShippingCart: boolean;
  invalid?: boolean;
  onReady: (controller: PaymentElementController | null) => void;
  onChange?: ((event: StripePaymentElementChangeEvent) => void) | undefined;
  // Fires when the buyer focuses any field inside the element. Used by the flat payment-methods layout
  // (see PaymentMethodsSection in PaymentForm.tsx) to re-select the card/wallet lane when the
  // buyer returns to the element after picking PayPal — clicks inside the element's iframe never
  // reach the surrounding DOM, so this Stripe event is the only reliable interaction signal.
  onFocus?: (() => void) | undefined;
}) => {
  const [mountedAmount, setMountedAmount] = React.useState(amount);

  React.useEffect(() => {
    if (amount !== null) setMountedAmount(amount);
  }, [amount]);

  const [mountedCurrency, setMountedCurrency] = React.useState(mountCurrency ?? null);

  React.useEffect(() => {
    if (mountCurrency != null) setMountedCurrency(mountCurrency);
  }, [mountCurrency]);

  // The prefill values handed to the element as defaultValues, debounced so the mounted
  // element isn't updated on every keystroke of checkout's email/name fields. Two freezing
  // policies:
  // - Link's email prefill FREEZES once the buyer touches the element: Link reacts to its
  //   email default by re-running lookup UI, which would disrupt an in-progress interaction.
  // - The name prefill keeps FOLLOWING checkout's Full name field even after a touch: it only
  //   materializes when a pane that collects a name renders its fields (the UPI element-full
  //   pane) — nothing on the card/Link surface reacts to it, and freezing it caused the
  //   reviewed bug where a buyer who touched the element before typing their name got an
  //   empty Name field in the UPI pane (PR #6191 review).
  const [linkPrefillEmail, setLinkPrefillEmail] = React.useState(defaultEmail);
  const [prefillName, setPrefillName] = React.useState(defaultName);
  const paymentElementTouchedRef = React.useRef(false);
  const handlePaymentElementTouched = React.useCallback(() => {
    paymentElementTouchedRef.current = true;
  }, []);
  React.useEffect(() => {
    const handle = setTimeout(() => {
      if (elementsOptions.stripe_link_enabled && !paymentElementTouchedRef.current) {
        setLinkPrefillEmail(defaultEmail);
      }
      setPrefillName(defaultName);
    }, CONTACT_PREFILL_DEBOUNCE_MS);
    return () => clearTimeout(handle);
  }, [defaultEmail, defaultName, elementsOptions.stripe_link_enabled]);

  return (
    <Fieldset
      state={invalid ? "danger" : undefined}
      aria-label="Card information"
      // Stripe sizes the element's iframe as `width: calc(100% + 8px); margin: 0 -4px` — a 4px
      // bleed on each side that its inner UI offsets back, so focus rings can render outside the
      // rows without clipping. Our global base rule (`* { max-width: 100% }` in _global.scss)
      // clamps the iframe back to the container width while the -4px left margin still applies,
      // shifting the element's content 4px left and leaving it 8px narrower than the container —
      // which made the accordion rows visibly narrower than the flat PayPal row below. Lift the
      // clamp for the element's iframes so Stripe's intended geometry (content edges flush with
      // the container) applies. Scoped to flatLayout to leave the legacy card form
      // byte-identical to production.
      className={flatLayout ? "[&_iframe]:max-w-none" : undefined}
    >
      {elementsOptions.stripe_elements_mode === STRIPE_ELEMENTS_MODE_FOR_SETUP_INTENT || mountedAmount !== null ? (
        <StripePaymentElementProvider
          amount={mountedAmount}
          currencyOverride={mountedCurrency}
          elementsOptions={elementsOptions}
          mayChangeLane={mayChangeLane}
          setupFutureUsage={setupFutureUsage}
          flatLayout={flatLayout}
        >
          <PaymentElementControllerInput
            amount={mountedAmount}
            mountCurrency={mountedCurrency ?? elementsOptions.currency}
            disabled={disabled}
            stripeLinkEnabled={elementsOptions.stripe_link_enabled}
            walletsEnabled={walletsEnabled}
            flatLayout={flatLayout}
            tabs={tabs}
            applePayOption={applePayOption}
            linkPrefillEmail={linkPrefillEmail}
            defaultName={prefillName}
            defaultCountry={defaultCountry}
            hasShippingCart={hasShippingCart}
            onReady={onReady}
            onChange={onChange}
            onFocus={onFocus}
            onTouched={handlePaymentElementTouched}
          />
        </StripePaymentElementProvider>
      ) : (
        <CardFieldsPlace compact={tabs} />
      )}
    </Fieldset>
  );
};

const FIELDS_SHOW_AFTER_MS = 1_000;

// Holds a place for the card fields until Stripe has them, so the page below does not jump. It is as tall as
// Stripe's skeleton or, in a frame, which has none, as the least that the fields take, which Stripe puts on one
// row where there is room. In pixels, because a given look can change the size of a rem while they load.
const CardFieldsPlace = ({
  compact,
  hasSkeleton = false,
  ready = false,
  children,
}: {
  compact: boolean | undefined;
  hasSkeleton?: boolean;
  ready?: boolean;
  children?: React.ReactNode;
}) => {
  const ref = React.useRef<HTMLDivElement>(null);
  const fieldsRef = React.useRef<HTMLDivElement>(null);
  const isFramed = useIsFramed();
  const [isFilled, setIsFilled] = React.useState(!isFramed);
  // Without a skeleton Stripe says that it is ready when only the first field shows. The others come a moment later.
  // An observer would tell their height too late here: Chrome can stop painting a frame that does not show yet.
  React.useEffect(() => {
    const [place, fields] = [ref.current, fieldsRef.current];
    if (!ready || isFilled || !place || !fields) return;
    const [readyAt, placeHeight, firstHeight] = [Date.now(), place.clientHeight, fields.clientHeight];
    const timer = setInterval(() => {
      const hasGrown = fields.clientHeight > firstHeight || fields.clientHeight >= placeHeight;
      if (hasGrown || Date.now() - readyAt >= FIELDS_SHOW_AFTER_MS) setIsFilled(true);
    }, 50);
    return () => clearInterval(timer);
  }, [ready, isFilled]);
  useHoldsBackReady(ready && !isFilled);
  const fieldsHeight = compact ? "min-h-[116px] @min-[752px]:min-h-[52px]" : "min-h-[232px] @min-[638px]:min-h-[146px]";
  const height = isFramed ? fieldsHeight : "min-h-[367px]";
  return (
    <div className={isFramed ? "@container" : undefined}>
      <div ref={ref} className={ready && isFilled ? undefined : classNames("relative flow-root", height)}>
        {hasSkeleton || ready ? null : (
          <div className="absolute inset-0 flex items-center justify-center">
            <LoadingSpinner />
          </div>
        )}
        <div ref={fieldsRef}>{children}</div>
      </div>
    </div>
  );
};

const LINK_SHOWS_AFTER_MS = 1_000;

const PaymentElementControllerInput = ({
  amount,
  mountCurrency,
  disabled,
  stripeLinkEnabled,
  walletsEnabled,
  flatLayout,
  tabs,
  applePayOption,
  linkPrefillEmail,
  defaultName,
  defaultCountry,
  hasShippingCart,
  onReady,
  onChange,
  onFocus,
  onTouched,
}: {
  amount: number | null;
  mountCurrency: string;
  disabled?: boolean | undefined;
  stripeLinkEnabled: boolean;
  walletsEnabled: boolean;
  flatLayout: boolean;
  tabs?: boolean | undefined;
  applePayOption?: PaymentElementApplePayOption | undefined;
  // The debounce-frozen email snapshot for Link's prefill (see PaymentElementInput):
  // deliberately stops following checkout's email field once the buyer touches the element,
  // so Link's own lookup UI isn't disrupted mid-interaction.
  linkPrefillEmail: string;
  // The (debounced) LIVE name from checkout's Full name field (state.fullName) — unlike the
  // Link email snapshot this keeps following the form after a touch. It feeds the element's
  // defaultValues, which only materialize when a pane that collects a name renders (the UPI
  // element-full pane) — see the defaultValues memo below.
  defaultName: string;
  defaultCountry: string;
  hasShippingCart: boolean;
  onReady: (controller: PaymentElementController | null) => void;
  onChange?: ((event: StripePaymentElementChangeEvent) => void) | undefined;
  onFocus?: (() => void) | undefined;
  onTouched: () => void;
}) => {
  const stripe = useStripe();
  const elements = useElements();
  const [ready, setReady] = React.useState(false);
  const [hasSkeleton, setHasSkeleton] = React.useState(false);
  // A load error destroys the element; react-stripe-js would still call update() on it for the
  // next option change (e.g. the debounced name prefill), which throws and blanks checkout.
  // Resets with the rest of this state when the provider's key remounts Elements.
  const [loadFailed, setLoadFailed] = React.useState(false);
  // Stripe says that the element is ready before Link's part is there, which is as tall as the card fields.
  const [waitsForLink, setWaitsForLink] = React.useState(useIsFramed() && stripeLinkEnabled);
  React.useEffect(() => {
    if (!ready || !waitsForLink) return;
    const timer = setTimeout(() => setWaitsForLink(false), LINK_SHOWS_AFTER_MS);
    return () => clearTimeout(timer);
  }, [ready, waitsForLink]);
  useHoldsBackReady((!ready || waitsForLink) && !loadFailed);
  // Which payment-method row the buyer currently has selected inside the element ("card",
  // "apple_pay", "google_pay", ...), reported by the element's change event. State (not a ref)
  // because it drives the fields option below, which must reach the mounted element via
  // element.update() when the selection flips between card and wallet.
  const [selectedType, setSelectedType] = React.useState("card");
  const billingDetailsCollection = paymentElementBillingDetailsCollection(selectedType, hasShippingCart);

  React.useEffect(() => {
    onReady(stripe && elements && ready && !loadFailed ? { stripe, elements, mountCurrency } : null);
    return () => onReady(null);
  }, [stripe, elements, ready, loadFailed, mountCurrency, onReady]);

  React.useEffect(() => {
    if (amount !== null && !loadFailed) elements?.update({ amount });
  }, [amount, elements, loadFailed]);

  // The element's defaultValues: Link's email prefill plus the name/country checkout already
  // knows. Stripe treats defaultValues as INITIAL values, applied only when a field first
  // renders — pushing them via element.update() after a field is on screen (or in the same
  // tick it renders) does nothing (verified in the browser-level UPI regression spec). That
  // limitation is why the pane's name field is pinned to "never" on every mode (see fields
  // below) and checkout keeps its own Full name field: a name typed before switching to UPI
  // could never be carried into a later-rendered pane field. The values here matter where
  // fields DO render with them from the start — Link's email lookup, and the pane's country
  // for the element-full address form, which is GeoIP-known at mount.
  const defaultValues = React.useMemo<StripePaymentElementOptions["defaultValues"] | undefined>(() => {
    const billingDetails = {
      ...(stripeLinkEnabled && linkPrefillEmail ? { email: linkPrefillEmail } : {}),
      ...(defaultName ? { name: defaultName } : {}),
      ...(defaultCountry ? { address: { country: defaultCountry } } : {}),
    };
    return Object.keys(billingDetails).length > 0 ? { billingDetails } : undefined;
  }, [stripeLinkEnabled, linkPrefillEmail, defaultCountry, defaultName]);

  if (loadFailed) return null;

  const paymentElement = (
    <PaymentElement
      options={{
        readOnly: disabled ?? false,
        // On the flat payment-methods list the element must actually show its payment-method
        // surface, so we use the accordion layout (each method — card, wallets when enabled,
        // local methods — renders as a row). Off the flat list the element is purely an internal
        // card form: it keeps the tabs layout, whose tabs are hidden via the ".Tab" appearance
        // rule in StripePaymentElementProvider — the exact pre-flat-list behavior.
        layout:
          flatLayout && !tabs ? { type: "accordion", radios: false, spacedAccordionItems: true } : { type: "tabs" },
        ...(defaultValues ? { defaultValues } : {}),
        // Checkout collects billing details in its own form, so each element field is only shown
        // when checkout does NOT already ask for it — nothing should be asked for twice. The
        // collection mode (see paymentElementBillingDetailsCollection) decides per selection:
        // - "form" (cards, Link, iDEAL): every field pinned to "never"; tokenization passes the
        //   form's values explicitly (see paymentElementBillingDetails in
        //   card_payment_method_data.ts). Stripe's client-side validation rejects
        //   createPaymentMethod/createConfirmationToken with an IntegrationError ("You specified
        //   "never" for fields.billing_details.name … but did not pass
        //   params.billing_details.name") whenever a field is "never" and no param is passed,
        //   which is why the override is mandatory on this mode.
        // - "element" (wallets): the whole block is "auto" — the wallet sheet supplies the
        //   buyer's verified billing details and tokenization deliberately passes no override.
        //   Nothing extra renders on the page (the sheet is its own surface).
        // - "element-full" (UPI on digital carts): Stripe requires billing_details.name and a
        //   full street address to CONFIRM a UPI payment, and checkout's digital form has no
        //   street-address fields. With everything pinned to "never" the confirm always failed
        //   server-side with parameter_missing and no last_payment_error — buyers could never
        //   complete a UPI purchase (the July 2026 UPI ramp-down, gumroad-private#933). On this
        //   mode Stripe's pane collects the full street address itself — with its own localized
        //   labels and validation — while checkout's Country/ZIP fields hide for the selection
        //   (see SharedInputs in PaymentForm.tsx) so nothing is asked for twice. Name and email
        //   stay "never": both remain checkout's own fields (the Full name field stays visible
        //   for UPI) and tokenization passes them alongside, exactly like "form" mode. Name
        //   deliberately does NOT move into the pane: the pane's fields only apply defaultValues
        //   present when they first render, so a name typed into checkout before switching to
        //   UPI could not be carried over — the buyer would retype a name checkout already knew
        //   (PR #6191 review).
        // The switch reaches the mounted element through react-stripe-js's option diffing
        // (element.update) as soon as the change event reports the row selection — before
        // tokenization, which only starts from the pay click.
        fields: {
          billingDetails:
            billingDetailsCollection === "element"
              ? "auto"
              : billingDetailsCollection === "element-full"
                ? { name: "never", email: "never", phone: "never", address: "auto" }
                : {
                    name: "never",
                    email: "never",
                    phone: "never",
                    address: {
                      country: "never",
                      postalCode: "never",
                      state: "never",
                      city: "never",
                      line1: "never",
                      line2: "never",
                    },
                  },
        },
        wallets: paymentElementWallets(stripeLinkEnabled, walletsEnabled),
        // The recurring declaration attaches to the PaymentElement's own options (that's where
        // Stripe's typings put `applePay`), not to the Elements provider. react-stripe-js diffs
        // these options on every render and pushes real changes to the mounted element via
        // element.update(), so cart edits that change the declaration update the sheet without a
        // remount — and the provider's mode+currency key already remounts everything when the
        // element switches between payment and setup mode.
        ...(applePayOption ? { applePay: applePayOption } : {}),
      }}
      onLoaderStart={() => setHasSkeleton(true)}
      onReady={() => setReady(true)}
      onLoadError={() => {
        setLoadFailed(true);
        showAlert("Sorry, we couldn't load the payment form. Please refresh the page and try again.", "error");
      }}
      onFocus={() => {
        onTouched();
        onFocus?.();
      }}
      onChange={(event) => {
        setSelectedType(event.value.type);
        onChange?.(event);
      }}
    />
  );
  return (
    <CardFieldsPlace compact={tabs} hasSkeleton={hasSkeleton} ready={ready}>
      {paymentElement}
    </CardFieldsPlace>
  );
};

const StripePaymentElementProvider = ({
  amount,
  currencyOverride,
  elementsOptions,
  mayChangeLane,
  setupFutureUsage,
  flatLayout,
  children,
}: {
  amount: number | null;
  currencyOverride?: string | null | undefined;
  elementsOptions: CheckoutPaymentElementOptions;
  mayChangeLane: boolean;
  setupFutureUsage?: "off_session" | undefined;
  flatLayout: boolean;
  children: React.ReactNode;
}) => {
  const [stripePromise] = React.useState(() => getCheckoutStripeInstance(stripeAccountIdFor(elementsOptions)));
  const isFramed = useIsFramed();
  const currency = currencyOverride ?? elementsOptions.currency;
  const paymentMethodTypes = React.useMemo(
    () => paymentMethodTypesForMountCurrency(elementsOptions, currency, amount),
    [elementsOptions, currency, amount],
  );
  // Only a cap crossing remounts (Stripe rejects a session listing a method above its cap); other
  // list changes, e.g. Klarna after a cart edit, reach the live element via elements.update().
  const capDroppedKey = paymentMethodTypesForMountCurrency(elementsOptions, currency, null)
    .filter((method) => !paymentMethodTypes.includes(method))
    .join(",");
  // Creation options, captured together. Later amounts reach the live element via elements.update(),
  // but a remount (see key) must not reuse an amount in the previous currency's units or one above
  // a newly listed method's cap.
  const [creation, setCreation] = React.useState({ currency, capDroppedKey, amount });
  if (creation.currency !== currency || creation.capDroppedKey !== capDroppedKey) {
    setCreation({ currency, capDroppedKey, amount });
  }
  const initialAmount = creation.amount;
  const serverConfirm = "payment_method_creation" in elementsOptions;
  const wantsManualCreation = serverConfirm || mayChangeLane;
  // Stripe takes a new currency and method list on a live element, and keeps the typed card, but it
  // lets only an element created with manual payment method creation make a payment method. So a new
  // currency or a dropped method remounts, except on a manual element that an accepted offer moves to
  // the other lane, and later in the card-only lane it moved to.
  const remountKey = `${currency}-${capDroppedKey}`;
  const [mounted, setMounted] = React.useState({
    key: remountKey,
    manualCreation: wantsManualCreation,
    remountKey,
    serverConfirm,
    changedLane: false,
  });
  // A manual element serves both lanes, so it is kept when the cart stops needing one.
  const needsManualCreation = wantsManualCreation && !mounted.manualCreation;
  if (mounted.remountKey !== remountKey || mounted.serverConfirm !== serverConfirm || needsManualCreation) {
    const changedLane = mounted.serverConfirm !== serverConfirm || (serverConfirm && mounted.changedLane);
    const movedByOffer = mayChangeLane && mounted.manualCreation && changedLane;
    const remounts = needsManualCreation || (mounted.remountKey !== remountKey && !movedByOffer);
    setMounted({
      key: remounts ? remountKey : mounted.key,
      manualCreation: remounts ? wantsManualCreation : mounted.manualCreation,
      remountKey,
      serverConfirm,
      // An offer can also replace the product that made it, so this holds for every element that stays.
      changedLane: changedLane && !remounts,
    });
  }
  const { manualCreation, changedLane: keptAcrossLanes } = mounted;
  const font = useFont();
  const checkoutTheme = useCheckoutTheme();
  const givenAppearance = useCheckoutAppearance()?.stripe ?? null;
  const neutralColors = useNeutralCheckoutThemeColors();
  const colors = React.useMemo(
    () => (checkoutTheme ? getCheckoutThemeColors(checkoutTheme) : neutralColors),
    [checkoutTheme, neutralColors],
  );
  const fontFamily =
    checkoutTheme?.font_family ?? `${font.name}, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif`;
  const stripeFonts = useCheckoutStripeFonts(font);
  const borderRadius = checkoutTheme?.border_radius ?? "4px";
  const spacingUnit = checkoutTheme?.spacing ?? "0.25rem";

  const options = React.useMemo<StripeElementsOptions>(() => {
    // Stripe's fields keep the gaps of ours, which Tailwind sizes in multiples of the same unit.
    const spaces = (count: number) => `${Number((parseFloat(spacingUnit) * count).toFixed(4))}rem`;
    return {
      mode: elementsOptions.stripe_elements_mode,
      currency,
      ...(initialAmount === null ? {} : { amount: initialAmount }),
      ...(setupFutureUsage ? { setupFutureUsage } : {}),
      paymentMethodTypes,
      // The deferred intent carries payment_method_options[us_bank_account][verification_method]
      // = instant (Order::PreparePaymentIntentService#ach_payment_method_options). Stripe refuses a
      // confirm whose Elements session asks for a different value ("The provided verification_method
      // (instant) does not match the expected (automatic)"), so the two must move together. Only
      // sent when the mounted list actually offers ACH: Stripe rejects options for a method the
      // session does not list.
      ...(paymentMethodTypes.includes(ACH_PAYMENT_METHOD_TYPE)
        ? { paymentMethodOptions: { us_bank_account: { verification_method: "instant" as const } } }
        : // elements.update() keeps an option that is left out, so an element kept across lanes clears it.
          keptAcrossLanes
          ? { paymentMethodOptions: {} }
          : {}),
      // Only an element created with "manual" can make the payment method server-confirm needs. It can
      // also make a confirmation token, so a cart that may change lanes starts with it.
      ...(manualCreation ? { paymentMethodCreation: "manual" as const } : {}),
      // Stripe's skeleton is taller than the fields, so a frame that follows our height would grow and shrink again.
      ...(isFramed ? { loader: "never" as const } : {}),
      fonts: stripeFonts,
      appearance: mergeStripeAppearance(givenAppearance, {
        variables: {
          fontFamily,
          fontSizeBase: "1rem",
          fontSizeSm: "0.875rem",
          fontLineHeight: "1.375",
          spacingUnit,
          gridRowSpacing: spaces(4),
          gridColumnSpacing: spaces(4),
          colorText: colors.text,
          colorTextPlaceholder: colors.placeholder,
          colorBackground: colors.background,
          colorDanger: colors.danger,
          colorPrimary: colors.text,
          borderRadius,
          focusOutline: `2px solid ${colors.indicator}`,
          focusBoxShadow: "none",
        },
        rules: {
          // Off the flat payment-methods list the element uses the tabs layout purely as an
          // internal card form, so the tabs themselves are hidden. On the flat list the element
          // switches to the accordion layout and must show its payment-method rows, so the tabs
          // rule is dropped and the accordion items are styled to match our inputs.
          ...(flatLayout
            ? {
                ".AccordionItem": {
                  borderColor: colors.border,
                  boxShadow: "none",
                  borderRadius,
                  // Match the flat PayPal row appended below the element (p-4 in
                  // FlatPayPalRow), so every payment-method row has the same height.
                  padding: spaces(4),
                },
              }
            : {
                ".Tab": {
                  display: "none",
                },
              }),
          ".TabLabel": {
            fontSize: "1rem",
            fontWeight: "400",
          },
          ".Input": {
            borderColor: colors.border,
            boxShadow: "none",
            minHeight: "3rem",
            padding: `${spaces(3)} ${spaces(4)}`,
          },
          ".Input:focus": {
            boxShadow: "none",
          },
          ".AccordionItem--selected": {
            borderColor: colors.indicator,
          },
          ".RadioIconOuter--checked": {
            stroke: colors.indicator,
          },
          ".RadioIconInner--checked": {
            fill: colors.indicator,
          },
          ".Label": {
            color: colors.text,
            fontSize: "1rem",
            fontWeight: "400",
            marginBottom: spaces(2),
          },
        },
      }),
    };
  }, [
    borderRadius,
    colors,
    currency,
    elementsOptions,
    flatLayout,
    fontFamily,
    givenAppearance,
    initialAmount,
    isFramed,
    keptAcrossLanes,
    manualCreation,
    paymentMethodTypes,
    setupFutureUsage,
    spacingUnit,
    stripeFonts,
  ]);

  return (
    // The key includes the effective mount currency so a currency change (e.g. the buyer-currency
    // FX quote arriving after the initial USD mount, or disappearing when the buyer opts to save
    // their card) remounts Elements — Stripe supports amount updates on a live element but not
    // currency changes. Future-use setup and cap-dropped methods are also creation-time configuration.
    <Elements
      stripe={stripePromise}
      options={options}
      key={`${elementsOptions.stripe_elements_mode}-${mounted.key}-${setupFutureUsage ?? "none"}-${manualCreation ? "manual" : "automatic"}`}
    >
      {children}
    </Elements>
  );
};
