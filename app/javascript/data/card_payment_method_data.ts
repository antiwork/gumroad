import { PaymentRequestPaymentMethodEvent, Stripe, StripeCardElement, StripeElements } from "@stripe/stripe-js";

import { type CardSetupRecaptcha } from "$app/data/card_setup_recaptcha";
import {
  CardPaymentMethodParams,
  ElementCollectedBillingAddress,
  PaymentRequestPaymentMethodParams,
  ReusableCardPaymentMethodParams,
  ReusablePaymentRequestPaymentMethodParams,
  StripeErrorParams,
  WalletPaymentMethodDetails,
} from "$app/data/payment_method_params";
import { cast } from "$app/utils/cast";
import { request } from "$app/utils/request";
import { getStripeInstance } from "$app/utils/stripe_loader";

import { Product } from "$app/components/Checkout/payment";

type ReusableCCVariation<CardParams extends CardPaymentMethodParams | PaymentRequestPaymentMethodParams> =
  CardParams extends CardPaymentMethodParams
    ? ReusableCardPaymentMethodParams
    : CardParams extends PaymentRequestPaymentMethodParams
      ? ReusablePaymentRequestPaymentMethodParams
      : never;

type CardData = {
  cardElement: StripeCardElement | { token: string };
  email: string;
  zipCode?: string | null | undefined;
};
export const prepareCardPaymentMethodData = async (
  cardData: CardData,
): Promise<CardPaymentMethodParams | StripeErrorParams> => {
  const stripe = await getStripeInstance();

  // `postal_code: null` omits the field; `""` asserts a blank one, which Stripe forwards to the
  // issuer and AVS then checks against — so an absent ZIP must be null or every card without one
  // is verified against a value the buyer never gave. Mirrors paymentElementBillingDetails.
  const paymentMethodResult = await stripe.createPaymentMethod({
    type: "card",
    card: cardData.cardElement,
    billing_details: { address: { postal_code: cardData.zipCode || null }, email: cardData.email },
  });

  if (paymentMethodResult.error) {
    return { status: "error", stripe_error: paymentMethodResult.error };
  }
  return cardPaymentMethodParams(paymentMethodResult.paymentMethod);
};

export type PaymentElementCardData = {
  stripe: Stripe;
  elements: StripeElements;
  email: string;
  fullName: string | null;
  zipCode: string | null;
  country: string | null;
  state: string | null;
  city: string | null;
  address: string | null;
  // Who collects the buyer's billing details for the selected payment-method row — see
  // paymentElementBillingDetailsCollection below for the three modes and why each exists.
  billingDetailsCollection: PaymentElementBillingDetailsCollection;
  // Wallet submissions only: the elements.submit() promise from the call made synchronously in
  // the buyer's click (see the wallet submit chain in PaymentForm.tsx). Safari only lets the
  // Apple Pay sheet open inside a user-activation window, and checkout's submission pipeline
  // reaches tokenization in an async effect several ticks after the click — far too late — so
  // the click handler submits the element itself and hands the in-flight promise here for
  // tokenization to await instead of calling elements.submit() a second time.
  pendingSubmit?: ReturnType<StripeElements["submit"]> | null;
};

// Payment-method types the Payment Element reports (via its change event's `value.type`) when
// the buyer selects a wallet row instead of the card form. Detection happens on the change
// event — i.e. before tokenization — because the billing-details decision has to be made when
// calling createPaymentMethod/createConfirmationToken; once the PaymentMethod exists with
// overridden billing details there is no way to un-clobber the wallet's own values.
const WALLET_PAYMENT_ELEMENT_TYPES = ["apple_pay", "google_pay"];
export const isWalletPaymentElementType = (type: string) => WALLET_PAYMENT_ELEMENT_TYPES.includes(type);

// Who collects the buyer's billing details for a given Payment Element selection. Checkout has
// its own fields (email, full name, country, ZIP...) so anything our form collects stays pinned
// to "never" on the element — each piece of information should only be asked for once.
// - "form": checkout's own form collects everything and tokenization passes its values
//   explicitly (cards, Link, iDEAL — and UPI on shippable carts, where the shipping form
//   already collects the full street address).
// - "element": the element supplies everything and tokenization passes no override. Wallets
//   only — the Apple Pay / Google Pay sheet carries the buyer's verified billing details, and
//   nothing extra is rendered on the page.
// - "element-full": the element renders every billing field EXCEPT email — name and the full
//   street address — and checkout's own form hides its Full name and Country fields while this
//   mode is active (see SharedInputs in PaymentForm.tsx) so nothing is asked for twice. UPI on
//   non-shippable carts: Stripe requires `billing_details.name` and a full street address to
//   confirm a UPI payment, and the digital checkout form only collects email + name (+ ZIP for
//   US buyers) — with every field pinned to "never" the confirm always failed server-side with
//   `parameter_missing` and buyers could never complete a UPI purchase (the July 2026 UPI
//   ramp-down, gumroad-private#933). Email stays in checkout's form (it is the receipt/delivery
//   contact, not just a billing field, and Stripe does not need it to confirm UPI) and is
//   passed alongside at tokenization; everything else comes from Stripe's localized, validated
//   pane.
export type PaymentElementBillingDetailsCollection = "form" | "element" | "element-full";
export const paymentElementBillingDetailsCollection = (
  type: string,
  hasShippingCart: boolean,
): PaymentElementBillingDetailsCollection => {
  if (isWalletPaymentElementType(type)) return "element";
  if (type === "upi" && !hasShippingCart) return "element-full";
  return "form";
};

// Payment methods Stripe refuses to confirm without `billing_details.name`. Checkout only asks
// for the full name when it needs it (digital carts don't), so selecting one of these rows has
// to require it — otherwise the confirm fails server-side with `parameter_missing` and the buyer
// sees a generic error they can't act on (the July 2026 UPI ramp-down, gumroad-private#933).
// Pix additionally needs the buyer's Brazilian tax id (CPF/CNPJ), but that is a Pix-specific
// field the Payment Element renders and collects inside its own pane, not part of
// billing_details, so checkout has no field to add for it.
const PAYMENT_ELEMENT_TYPES_REQUIRING_FULL_NAME = ["upi", "pix"];
export const paymentElementRequiresFullName = (type: string) =>
  PAYMENT_ELEMENT_TYPES_REQUIRING_FULL_NAME.includes(type);

// Client-side details about the wallet that paid through the Payment Element, read off the
// tokenized PaymentMethod (or ConfirmationToken preview). The billing address feeds the
// tax-location logic in checkout (the wallet sheet is the buyer's source of truth for wallet
// payments), and the wallet type is reported to the server for analytics.
type WalletPaymentMethodPayload = {
  billing_details?: {
    name?: string | null;
    address?: { country: string | null; postal_code: string | null; state: string | null } | null;
  };
  card?: { wallet?: Record<string, unknown> | null } | null;
};
const walletPaymentMethodDetails = (paymentMethod: WalletPaymentMethodPayload): WalletPaymentMethodDetails | null => {
  const walletType = paymentMethod.card?.wallet?.type;
  if (typeof walletType !== "string") return null;
  // Only Apple Pay / Google Pay count as wallet payments here. A card PaymentMethod can also
  // carry other card-wallet markers — notably Link in its card-passthrough mode, which is
  // enabled on the element independently of the payment_element_wallets flag. Link buyers type
  // their address into the Gumroad form like any card buyer (there is no wallet sheet supplying
  // a verified billing address), so treating Link as a wallet would wrongly report it as a
  // wallet payment to the server and feed form values back through the wallet tax-location path.
  if (!isWalletPaymentElementType(walletType)) return null;
  const address = paymentMethod.billing_details?.address;
  return {
    type: walletType,
    billingAddress: address
      ? { country: address.country, postal_code: address.postal_code, state: address.state }
      : null,
  };
};

// The billing address the buyer typed into the element's own pane when the element collected
// the full billing details for a non-wallet selection ("element-full" — UPI on digital carts).
// Adopted as checkout's tax location, mirroring the wallet path: for these selections the
// element's pane, not checkout's (hidden) form fields, is the buyer's source of truth.
const elementCollectedBillingAddress = (
  collection: PaymentElementBillingDetailsCollection,
  paymentMethod: WalletPaymentMethodPayload,
): ElementCollectedBillingAddress | null => {
  if (collection !== "element-full") return null;
  const address = paymentMethod.billing_details?.address;
  return address ? { country: address.country, postal_code: address.postal_code, state: address.state } : null;
};

// The name on the tokenized payment method in element-full mode. The pane's name field is
// pinned to "never" and tokenization passes checkout's own form name, so normally this echoes
// state.fullName back — kept so the purchase record always carries whatever name actually
// landed on the PaymentMethod.
const elementCollectedBillingFullName = (
  collection: PaymentElementBillingDetailsCollection,
  paymentMethod: WalletPaymentMethodPayload,
): string | null => (collection === "element-full" ? (paymentMethod.billing_details?.name ?? null) : null);

type PaymentElementBillingDetailsData = Pick<
  PaymentElementCardData,
  "address" | "city" | "country" | "email" | "fullName" | "state" | "zipCode"
>;

export const paymentElementBillingDetails = (cardData: PaymentElementBillingDetailsData) => ({
  email: cardData.email,
  name: cardData.fullName || null,
  phone: null,
  address: {
    city: cardData.city || null,
    country: cardData.country || null,
    line1: cardData.address || null,
    line2: null,
    postal_code: cardData.zipCode || null,
    state: cardData.state || null,
  },
});

// Builds the billing_details override tokenization passes to Stripe (or null when it must pass
// none), per the collection mode above:
// - "form": the full checkout-form values — required, because every element field is "never".
// - "element": no override at all — the wallet sheet's verified details must survive, and
//   passing any value would clobber them on the resulting PaymentMethod.
// - "element-full": the email and name — the fields checkout's form still owns on this mode
//   (the Full name field stays visible for UPI; only the street-address fields moved into the
//   element's pane — see paymentElementBillingDetailsCollection). Stripe requires
//   billing_details.name to confirm UPI and the pane's name field is pinned to "never", so the
//   override must carry it, exactly like "form" mode. No country or address components are
//   passed: the buyer typed those into the element's pane, and overriding them with the form's
//   — possibly stale — values would corrupt what the buyer actually entered.
const paymentElementBillingDetailsOverride = (cardData: PaymentElementCardData) => {
  switch (cardData.billingDetailsCollection) {
    case "element":
      return null;
    case "element-full":
      return { email: cardData.email, name: cardData.fullName || null, phone: null };
    case "form":
      return paymentElementBillingDetails(cardData);
  }
};

export const preparePaymentElementPaymentMethodData = async (
  cardData: PaymentElementCardData,
): Promise<CardPaymentMethodParams | StripeErrorParams> => {
  // Reuse the click-time submit for wallet payments (see pendingSubmit above); everything else
  // submits here as before.
  const submitResult = await (cardData.pendingSubmit ?? cardData.elements.submit());
  if (submitResult.error) {
    return { status: "error", stripe_error: submitResult.error };
  }

  // For card payments the Payment Element pins every billingDetails field to "never" (checkout
  // collects them itself), which REQUIRES us to supply billing_details here. See
  // paymentElementBillingDetailsOverride for the wallet and UPI exceptions — where the element
  // collects some or all of the billing details itself, the corresponding form values must not
  // be passed or they would clobber what the buyer entered in the element.
  const billingDetailsOverride = paymentElementBillingDetailsOverride(cardData);
  const paymentMethodResult = await cardData.stripe.createPaymentMethod({
    elements: cardData.elements,
    ...(billingDetailsOverride
      ? {
          params: {
            billing_details: billingDetailsOverride,
          },
        }
      : {}),
  });

  if (paymentMethodResult.error) {
    return { status: "error", stripe_error: paymentMethodResult.error };
  }

  const walletDetails = walletPaymentMethodDetails(paymentMethodResult.paymentMethod);
  const elementBillingAddress = elementCollectedBillingAddress(
    cardData.billingDetailsCollection,
    paymentMethodResult.paymentMethod,
  );
  const elementBillingFullName = elementCollectedBillingFullName(
    cardData.billingDetailsCollection,
    paymentMethodResult.paymentMethod,
  );
  return {
    ...cardPaymentMethodParams(paymentMethodResult.paymentMethod),
    // When a wallet paid, surface its type and billing address so checkout can update the tax
    // location from the wallet's verified address and report the wallet type to the server.
    // The key is omitted entirely for card payments so the params object — which callers
    // spread into server requests (see prepareFutureCharges) — is unchanged for them.
    ...(walletDetails ? { wallet: walletDetails } : {}),
    // Same for the address and name the element's own pane collected ("element-full" — UPI on
    // digital carts): surface them so the server-confirm lane can update checkout's tax
    // location, preserve the purchase name, and run the held-payment total check.
    ...(elementBillingAddress ? { elementBillingAddress } : {}),
    ...(elementBillingFullName ? { elementBillingFullName } : {}),
  };
};

export type PaymentElementConfirmationTokenResult =
  | {
      status: "success";
      confirmationTokenId: string;
      cardCountry: string | null;
      wallet: WalletPaymentMethodDetails | null;
      // The address and name the buyer typed into the element's pane when it collected the full
      // billing details itself ("element-full" — UPI on digital carts); null otherwise.
      elementBillingAddress: ElementCollectedBillingAddress | null;
      elementBillingFullName: string | null;
    }
  | StripeErrorParams;

// Use a ConfirmationToken so the server can inspect card country before client confirmation.
export const createPaymentElementConfirmationToken = async (
  cardData: PaymentElementCardData,
): Promise<PaymentElementConfirmationTokenResult> => {
  // Reuse the click-time submit for wallet payments (see pendingSubmit above); everything else
  // submits here as before.
  const submitResult = await (cardData.pendingSubmit ?? cardData.elements.submit());
  if (submitResult.error) {
    return { status: "error", stripe_error: submitResult.error };
  }

  // Same billing-details collection rules as preparePaymentElementPaymentMethodData above (see
  // paymentElementBillingDetailsOverride): full form values for cards, none for wallets, and
  // email only for UPI where the element collected the name and address itself.
  const confirmationBillingDetailsOverride = paymentElementBillingDetailsOverride(cardData);
  const result = await cardData.stripe.createConfirmationToken({
    elements: cardData.elements,
    ...(confirmationBillingDetailsOverride
      ? { params: { payment_method_data: { billing_details: confirmationBillingDetailsOverride } } }
      : {}),
  });

  if (result.error) {
    return { status: "error", stripe_error: result.error };
  }

  return {
    status: "success",
    confirmationTokenId: result.confirmationToken.id,
    cardCountry: result.confirmationToken.payment_method_preview.card?.country ?? null,
    wallet: walletPaymentMethodDetails(result.confirmationToken.payment_method_preview),
    elementBillingAddress: elementCollectedBillingAddress(
      cardData.billingDetailsCollection,
      result.confirmationToken.payment_method_preview,
    ),
    elementBillingFullName: elementCollectedBillingFullName(
      cardData.billingDetailsCollection,
      result.confirmationToken.payment_method_preview,
    ),
  };
};

type CardPaymentMethodPayload = {
  id: string;
  card?: {
    country?: string | null;
  } | null;
};
export const cardPaymentMethodParams = (paymentMethod: CardPaymentMethodPayload): CardPaymentMethodParams => ({
  status: "success",
  type: "card",
  reusable: false,
  stripe_payment_method_id: paymentMethod.id,
  card_country: paymentMethod.card?.country ?? null,
  card_country_source: "stripe",
});

export const preparePaymentRequestPaymentMethodData = (
  paymentRequestEvent: PaymentRequestPaymentMethodEvent,
): PaymentRequestPaymentMethodParams => {
  const paymentMethod = paymentRequestEvent.paymentMethod;
  return {
    status: "success",
    type: "payment-request",
    reusable: false,
    stripe_payment_method_id: paymentMethod.id,
    card_country: paymentMethod.card ? paymentMethod.card.country : null,
    card_country_source: "stripe",
    email: paymentMethod.billing_details.email,
    zip_code: paymentMethod.billing_details.address ? paymentMethod.billing_details.address.postal_code : null,
    wallet_type: cast<string>(paymentMethod.card?.wallet?.type),
  };
};

export const confirmCardIfNeeded = async <
  CardParams extends CardPaymentMethodParams | PaymentRequestPaymentMethodParams,
>(
  data: PrepareFutureChargesResponse<CardParams>,
): Promise<ReusableCCVariation<CardParams> | StripeErrorParams> => {
  const cardParams = data.cardParams;

  if (cardParams.status === "success" && data.requiresCardSetup) {
    const stripe = await getStripeInstance();
    const result = await stripe.confirmCardSetup(data.requiresCardSetup.client_secret);
    if (result.error) {
      return { status: "error", stripe_error: result.error };
    }
    return cardParams;
  }
  return cardParams;
};

type PrepareFutureChargesRequest<CardParams extends CardPaymentMethodParams | PaymentRequestPaymentMethodParams> = {
  products: Product[];
  cardParams: CardParams;
  email?: string | null;
  billingInfo?: FutureChargesBillingInfo | null;
  mandateReliabilitySetup?: boolean;
  recaptcha?: CardSetupRecaptcha | null;
};
export type FutureChargesBillingInfo = {
  country: string | null;
  state: string | null;
  postal_code: string | null;
};
type PrepareFutureChargesResponse<CardParams extends CardPaymentMethodParams | PaymentRequestPaymentMethodParams> =
  | {
      cardParams: ReusableCCVariation<CardParams>;
      requiresCardSetup: false | { client_secret: string };
    }
  | {
      cardParams: StripeErrorParams;
      requiresCardSetup: false;
    };
export const prepareFutureCharges = async <
  CardParams extends CardPaymentMethodParams | PaymentRequestPaymentMethodParams,
>(
  data: PrepareFutureChargesRequest<CardParams>,
): Promise<PrepareFutureChargesResponse<CardParams>> => {
  // Keep payment-method context out of the SetupIntent request. The caller sends the effective
  // billing location through the narrow billing_info contract below.
  const {
    wallet,
    elementBillingAddress: _elementBillingAddress,
    elementBillingFullName: _elementBillingFullName,
    ...setupIntentCardParams
  } = data.cardParams;
  // Apple Pay and Google Pay skip the CAPTCHA: the server confirms the wallet with Stripe instead, and
  // an image challenge could not be answered under the open wallet sheet.
  const isWallet = !!wallet || data.cardParams.type === "payment-request";
  const recaptcha = isWallet ? null : data.recaptcha;
  const send = (recaptchaParams: Record<string, unknown>) =>
    request({
      method: "POST",
      url: Routes.stripe_setup_intents_path(),
      // Stripe can be unavailable after the server has issued a pass.
      onServerError: async (response) => {
        if (recaptcha && response.status === 503) await recaptcha.readPass(response);
      },
      accept: "json",
      data: {
        ...setupIntentCardParams,
        ...(wallet ? { wallet_type: wallet.type } : {}),
        ...recaptchaParams,
        email: data.email ?? null,
        billing_info: data.billingInfo ?? null,
        ...(data.mandateReliabilitySetup === undefined
          ? {}
          : { mandate_reliability_setup: data.mandateReliabilitySetup }),
        products: data.products.map((product) => ({
          price: product.price,
          subscription_id: product.subscription_id,
          manage_session: product.manage_session,
          permalink: product.permalink,
          force_new_subscription: product.forceNewSubscription ?? false,
          ...product.subscriptionPlan,
        })),
      },
    });
  const response = await (recaptcha ? recaptcha.submit(send) : send({}));

  if (response.ok) {
    const responseData = cast<CreateSetupIntentSuccessResponse>(await response.json());
    return {
      cardParams: {
        ...data.cardParams,
        ...("payment_method_id" in responseData ? { stripe_payment_method_id: responseData.payment_method_id } : {}),
        stripe_customer_id: responseData.reusable_token,
        ...("setup_intent_id" in responseData ? { stripe_setup_intent_id: responseData.setup_intent_id } : {}),
        status: "success",
        reusable: true,
      },
      requiresCardSetup: "requires_card_setup" in responseData ? { client_secret: responseData.client_secret } : false,
    };
  }
  const responseData = cast<CreateSetupIntentErrorResponse>(await response.json());
  return {
    cardParams: {
      stripe_error: {
        type: "api_error",
        message: responseData.error_message,
        ...(responseData.error_code ? { code: responseData.error_code } : {}),
      },
      status: "error",
    },
    requiresCardSetup: false,
  };
};
type CreateSetupIntentSuccessResponse =
  | { success: true; reusable_token: string; setup_intent_id: string; requires_card_setup: true; client_secret: string }
  | { success: true; reusable_token: string; setup_intent_id: string }
  | { success: true; reusable_token: string; setup_intent_id: string; payment_method_id: string }
  | { success: true; reusable_token: string; setup_intent_skipped: true };
type CreateSetupIntentErrorResponse = { success: false; error_message: string; error_code?: string };
