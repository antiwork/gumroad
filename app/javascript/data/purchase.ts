import { StripeError } from "@stripe/stripe-js";

import { AnyPaymentMethodResult } from "$app/data/payment_method_result";
import { Discount } from "$app/parsers/checkout";
import { ProductNativeType } from "$app/parsers/product";
import { cast } from "$app/utils/cast";
import { assertResponseError, request, ResponseError } from "$app/utils/request";
import { getConnectedAccountStripeInstance, getStripeInstance } from "$app/utils/stripe_loader";

import { ProductToAdd } from "$app/components/Checkout/cartState";

export type PurchasePaymentMethod =
  | AnyPaymentMethodResult
  | { type: "not-applicable" }
  // Client-confirm cards live in the ConfirmationToken sent to #prepare. walletType is set when
  // a wallet (Apple Pay / Google Pay) paid through the Payment Element, for server analytics.
  //
  // selectedMethodType is the Payment Element row the buyer had selected. Stripe's confirm error
  // only carries `payment_method` when it attached one, so a plain decline reports no type at all
  // — this is the one signal that survives (gumroad-private#1514).
  | {
      type: "payment-element-client-confirm";
      confirmationTokenId: string;
      cardCountry: string | null;
      walletType: string | null;
      mountCurrency: string;
      // Opaque signed token naming the methods this Element mounted with; null on a page that
      // predates it, where the server re-resolves as before.
      methodListToken: string | null;
      selectedMethodType: string;
      // The buyer saw the save-card box and left it ticked.
      keepOnFile: boolean;
    };

export type SuccessfulLineItemResult = {
  success: true;
} & ConfirmedPurchaseResponse;

type LineItemPaymentErrorShort = { success: false; error_message?: string; updated_product?: ProductToAdd };
type LineItemPaymentErrorFull = {
  success: false;
  error_message: string;
  name: string | null;
  formatted_price: string | null;
  error_code: string | null;
  is_tax_mismatch: boolean;
  card_country: string | null;
  ip_country: string | null;
  updated_product: ProductToAdd | null;
  // Present only when a guest was refused by the free-download block that the seller's own
  // sign-in lifts.
  owner_sign_in_remedy?: boolean;
  // Present only when a new-customers-only code was refused for this order's account or email.
  new_customer_offer_code_refused?: boolean;
  // Sent with that refusal only when the server kept the buyer's cart, so checkout can remove the code.
  cart_retained?: boolean;
};
export type ErrorLineItemResult = LineItemPaymentErrorFull | LineItemPaymentErrorShort;

export type LineItemResult = SuccessfulLineItemResult | ErrorLineItemResult;

export type LineItemUid = string;
type VariantOptionId = string;
export type CustomFields = { id: string; value: string | boolean }[];

export type PurchaseLineItemPayload = {
  permalink: string;
  uid: LineItemUid;
  isMultiBuy: boolean;
  isPreorder: boolean;
  isRental: boolean;
  perceivedPriceCents: number;
  priceCents: number;
  tipCents: number | null;
  quantity: number;
  priceRangeUnit: number | null;
  priceId: string | null;
  payInInstallments: boolean;
  renewsAfterDuration?: boolean | undefined;
  perceivedFreeTrialDuration: {
    unit: "hour" | "week" | "month";
    amount: number;
  } | null;
  variants: VariantOptionId[];
  callStartTime: string | null;
  discountCode: string | null;
  recommendedBy: string | null;
  recommenderModelName: string | null;
  affiliateId: string | null;
  customFields: CustomFields;
  withdrawalConsent?: { version: string; immediateSupply: boolean; lossOfRight: boolean } | null;
  urlParameters: Record<string, string>;
  referrer: string;
  isPppDiscounted: boolean;
  acceptsPppDiscount?: boolean;
  // Whether the total that the buyer saw had this line's tax inside its price.
  taxIncludedInPrice?: boolean;
  forceNewSubscription: boolean;
  restartIntent?: string | null;
  // Set once the buyer has explicitly confirmed a same-product repeat charge that
  // Purchase#not_double_charged flagged — see confirmedDuplicatePurchaseUidsRef in Checkout/Show.tsx.
  confirmedDuplicatePurchase: boolean;
  acceptedOffer: { id: string; original_product_id?: string | null; original_variant_id?: string | null } | null;
  bundleProducts: { productId: string; quantity: number; variantId: string | null; customFields: CustomFields }[];
};
export type StartCartPurchaseRequestPayload = {
  paymentMethod: PurchasePaymentMethod;
  savedCardId?: string | undefined;
  email: string;
  fullName: string;
  zipCode: string | null;
  state: string | null;
  shippingInfo: {
    save?: boolean;
    fullName: string;
    streetAddress: string;
    city: string;
    state: string;
    zipCode: string;
    country: string;
  } | null;
  taxCountryElection: string | null;
  vatId: string | null;
  giftInfo:
    | {
        gifteeEmail: string;
        giftNote: string;
        hideGifter?: boolean;
      }
    | {
        gifteeId: string;
        giftNote: string;
        hideGifter?: boolean;
      }
    | null;
  eventAttributes: {
    plugins: string | null;
    friend: string | null;
    locale: string | null;
  };
  lineItems: PurchaseLineItemPayload[];
  recaptchaResponse: string | null;
  // The server's offer to check this order again after the score key refused it. Sent back when
  // recaptchaResponse came from the challenge key, so the server verifies it against that key
  // instead (gumroad-private#1590).
  recaptchaChallengeOffer?: string | null;
  // Set instead of recaptchaResponse when the CAPTCHA already ran while saving the card.
  recaptchaPass?: string | null;
  usedStripePaymentElement: boolean;
  buyerCurrencyQuote: string | null;
  directListedAmountToken: string | null;
  // Server-confirm same-currency membership: the listed currency the Payment Element mounted in
  // and the signed rate token it was issued with. Null on every other order.
  serverConfirmDirectListed?: { mountCurrency: string; methodListToken: string } | null;
  // Paid in a frame on the seller's site, so the server leaves the buyer's saved cart alone.
  embed?: boolean;
};

export type PaymentDetailsSource = "card_element" | "payment_element" | "payment_request" | "saved_payment_method";

export const getPaymentDetailsSource = (
  paymentMethod: PurchasePaymentMethod,
  usedStripePaymentElement: boolean,
): PaymentDetailsSource | null => {
  if (paymentMethod.type === "saved") return "saved_payment_method";
  if (paymentMethod.type === "not-applicable") return null;
  // Client-confirm always collects card details through the Payment Element.
  if (paymentMethod.type === "payment-element-client-confirm") return "payment_element";
  switch (paymentMethod.cardParamsResult.type) {
    case "cc":
    case "error":
      return usedStripePaymentElement ? "payment_element" : "card_element";
    case "cc-payment-request":
      return "payment_request";
    case "paypal":
      return null;
  }
};

export type OfferCodes = { code: string; products: Record<string, Discount> }[];

export type CartPurchaseResult = {
  lineItems: Record<LineItemUid, LineItemResult>;
  canBuyerSignUp: boolean;
  offerCodes: OfferCodes;
  // The order was refused by the CAPTCHA check on risk score alone, and with this offer the buyer
  // can re-prove themselves against the challenge key. Set on the whole result rather than per line
  // item because the refusal happens before any line item is looked at.
  recaptchaChallengeOffer?: string | null;
  // The pass from the card setup expired before the order, so the page has to run a CAPTCHA after all.
  recaptchaRequired?: boolean;
};

export type PurchaseErrorResponse = {
  success: false;
  id?: string;
  permalink?: string | null;
  error_message: string;
  name: string | null;
  formatted_price: string;
  // NOTE: could be enumerated, but maybe not. purchase_error_code.rb is heavy and not sure if we need that level of granularity on the frontend
  error_code: string | null;
  is_tax_mismatch: boolean;
  card_country: string | null;
  ip_country: string | null;
  updated_product: ProductToAdd | null;
};
type PurchaseRequiresCardSetupResponse = {
  success: true;
  requires_card_setup: true;
  client_secret: string;
  purchase: { id: string; stripe_connect_account_id: string | null };
};
type PurchaseRequiresCardActionResponse = {
  success: true;
  requires_card_action: true;
  client_secret: string;
  purchase: { id: string; stripe_connect_account_id: string | null };
};
export type ConfirmedPurchaseResponse = {
  success: true;
  domain: string;
  protocol: string;
  name: string;
  remaining: number | null;
  should_show_receipt: boolean;
  show_view_content_button_on_product_page: boolean;
  is_recurring_billing: boolean;
  is_physical: boolean;
  has_files: boolean;
  product_id: string;
  // this one contains the -full- URL, not just the permalink/custom permalink portion
  product_permalink: string;
  // while this contains only that
  permalink: string;
  is_gift_receiver_purchase: boolean;
  gift_receiver_text: string;
  is_gift_sender_purchase: boolean;
  gift_sender_text: string;
  content_url: string | null;
  redirect_token: string | null;
  url_redirect_external_id: string | null;
  price: string;
  id: string;
  seller_id: string;
  email: string | null;
  full_name: string | null;
  view_content_button_text: string;
  is_following: boolean | null;
  has_third_party_analytics: boolean;
  currency_type: string;
  non_formatted_price: number;
  is_free_purchase: boolean;
  seller_name: string;
  subscription_has_lapsed: boolean;
  extra_purchase_notice: string | null;
  account_by_this_email_exists: boolean;
  display_product_reviews: boolean;
  test_purchase_notice?: string;
  product_rating?: number;
  has_shipping_to_show: boolean;
  shipping_amount: string;
  has_sales_tax_to_show: boolean;
  sales_tax_amount: string;
  non_formatted_seller_tax_amount: string;
  was_tax_excluded_from_price: boolean;
  sales_tax_label: string | null;
  has_sales_tax_or_shipping_to_show: boolean;
  total_price_including_tax_and_shipping: string;
  // Present only when the sale was charged in the buyer's own currency.
  buyer_presentment_currency?: string;
  buyer_presentment_total_cents?: number;
  buyer_presentment_value?: number | null;
  quantity: number;
  show_quantity: boolean;
  shipped?: boolean;
  tracking_url?: string | null;
  variants_displayable: string;
  twitter_share_url: string;
  twitter_share_text: string;
  license_key?: string;
  membership?: { tier_name: string; tier_description: string | null; manage_url: string };
  enabled_integrations: { circle: boolean; discord: boolean };
  bundle_products?: { id: string; content_url: string | null }[];
  // Whether `content_url` opens a page with the bundle's own files, next to the products in it.
  has_bundle_page?: boolean;
  native_type: ProductNativeType;
};

export const createPurchasesRequestData = (
  payload: StartCartPurchaseRequestPayload,
  purchase: Record<string, unknown>,
) => {
  const data: Record<string, unknown> = {
    plugins: payload.eventAttributes.plugins,
    friend: payload.eventAttributes.friend,
    locale: payload.eventAttributes.locale,
    email: payload.email,
    tax_country_election: payload.taxCountryElection || "",
    is_gift: payload.giftInfo != null,
    vat_id: payload.vatId || "",
    "g-recaptcha-response": payload.recaptchaResponse || "",
    recaptcha_challenge_offer: payload.recaptchaChallengeOffer ?? null,
    ...(payload.recaptchaPass ? { checkout_recaptcha_pass: payload.recaptchaPass } : {}),
    buyer_currency_quote: payload.buyerCurrencyQuote || "",
    direct_listed_amount_token: payload.directListedAmountToken,
    embed: payload.embed ?? false,
    purchase,
    line_items: payload.lineItems.map((lineItem) => ({
      uid: lineItem.uid,
      permalink: lineItem.permalink,
      is_multi_buy: lineItem.isMultiBuy,
      is_preorder: lineItem.isPreorder,
      is_rental: lineItem.isRental,
      perceived_price_cents: lineItem.perceivedPriceCents,
      price_cents: lineItem.priceCents,
      tip_cents: lineItem.tipCents,
      quantity: lineItem.quantity,
      price_range: lineItem.priceRangeUnit,
      price_id: lineItem.priceId,
      pay_in_installments: lineItem.payInInstallments,
      renews_after_duration: lineItem.renewsAfterDuration,
      perceived_free_trial_duration: lineItem.perceivedFreeTrialDuration,
      accepted_offer: lineItem.acceptedOffer,
      bundle_products: lineItem.bundleProducts.map((bundleProduct) => ({
        product_id: bundleProduct.productId,
        quantity: bundleProduct.quantity,
        variant_id: bundleProduct.variantId,
        custom_fields: bundleProduct.customFields,
      })),
      variants: lineItem.variants,
      call_start_time: lineItem.callStartTime || "",
      discount_code: lineItem.discountCode || "",
      was_product_recommended: lineItem.recommendedBy != null,
      recommended_by: lineItem.recommendedBy || "",
      recommender_model_name: lineItem.recommenderModelName || "",
      affiliate_id: lineItem.affiliateId || "",
      url_parameters: lineItem.urlParameters,
      referrer: lineItem.referrer,
      is_purchasing_power_parity_discounted: lineItem.isPppDiscounted,
      accepts_purchasing_power_parity_discount: lineItem.acceptsPppDiscount,
      tax_included_in_price: lineItem.taxIncludedInPrice,
      force_new_subscription: lineItem.forceNewSubscription || false,
      restart_intent: lineItem.restartIntent ?? undefined,
      confirmed_duplicate_purchase: lineItem.confirmedDuplicatePurchase,
      custom_fields: lineItem.customFields,
      withdrawal_consent_version: lineItem.withdrawalConsent?.version,
      immediate_supply_consent: lineItem.withdrawalConsent?.immediateSupply,
      loss_of_right_acknowledged: lineItem.withdrawalConsent?.lossOfRight,
    })),
  };
  if (payload.fullName) {
    purchase.full_name = payload.fullName;
  }
  if (payload.shippingInfo) {
    data.save_shipping_address = payload.shippingInfo.save;
    purchase.full_name = payload.shippingInfo.fullName;
    purchase.street_address = payload.shippingInfo.streetAddress;
    purchase.city = payload.shippingInfo.city;
    purchase.state = payload.shippingInfo.state;
    purchase.zip_code = payload.shippingInfo.zipCode;
    purchase.country = payload.shippingInfo.country;
  } else if (payload.taxCountryElection === "US") {
    purchase.zip_code = payload.zipCode || "";
  } else if (payload.taxCountryElection === "ES" && payload.zipCode) {
    // A Spanish postal code is what exempts a Canary Islands / Ceuta / Melilla buyer from VAT, and
    // the surcharge quote was already priced with it. Only set it when the buyer supplied one: an
    // empty string would beat the geoip fallback in Purchase#zip_code_from_geoip (`zip_code ||= …`).
    purchase.zip_code = payload.zipCode;
  } else if (payload.taxCountryElection === "CA") {
    purchase.state = payload.state || "";
  }
  if (payload.giftInfo != null) {
    if ("gifteeId" in payload.giftInfo) {
      data.giftee_id = payload.giftInfo.gifteeId;
    } else {
      data.giftee_email = payload.giftInfo.gifteeEmail;
    }
    data.gift_note = payload.giftInfo.giftNote;
    data.hide_gifter = payload.giftInfo.hideGifter === true;
  }

  const paymentDetailsSource = getPaymentDetailsSource(payload.paymentMethod, payload.usedStripePaymentElement);
  if (paymentDetailsSource) data.payment_details_source = paymentDetailsSource;
  if (payload.paymentMethod.type === "saved" && payload.savedCardId) data.saved_card_id = payload.savedCardId;
  if (payload.paymentMethod.type === "payment-element-client-confirm") {
    data.payment_element_mount_currency = payload.paymentMethod.mountCurrency;
    if (payload.paymentMethod.methodListToken !== null)
      data.payment_method_list_token = payload.paymentMethod.methodListToken;
    data.save_card = payload.paymentMethod.keepOnFile;
  }

  if (payload.serverConfirmDirectListed) {
    data.payment_element_mount_currency = payload.serverConfirmDirectListed.mountCurrency;
    data.payment_method_list_token = payload.serverConfirmDirectListed.methodListToken;
  }

  // Client-confirm wallet payments: the payment details live in the ConfirmationToken, so the
  // wallet type is the only card-related param this lane reports (for server analytics).
  if (payload.paymentMethod.type === "payment-element-client-confirm" && payload.paymentMethod.walletType) {
    data.wallet_type = payload.paymentMethod.walletType;
  }

  if (
    payload.paymentMethod.type !== "saved" &&
    payload.paymentMethod.type !== "not-applicable" &&
    payload.paymentMethod.type !== "payment-element-client-confirm"
  ) {
    const { cardParamsResult } = payload.paymentMethod;

    const paymentParams = cardParamsResult.cardParams;
    if (paymentParams.status === "success") {
      if (paymentParams.type === "card" || paymentParams.type === "payment-request") {
        data.stripe_payment_method_id = paymentParams.stripe_payment_method_id;
        data.card_country_source = paymentParams.card_country_source;
        data.card_country = paymentParams.card_country || "";

        if (paymentParams.type === "payment-request") {
          data.wallet_type = paymentParams.wallet_type;
        }
        // A wallet that paid through the Payment Element (server-confirm lane) reports its type
        // the same way the Payment Request Button does, so analytics can tell wallet purchases
        // apart from plain cards. Absent for card payments — the param shape is unchanged.
        if (paymentParams.type === "card" && paymentParams.wallet) {
          data.wallet_type = paymentParams.wallet.type;
        }

        if (paymentParams.reusable) {
          data.stripe_customer_id = paymentParams.stripe_customer_id;
          data.stripe_setup_intent_id = paymentParams.stripe_setup_intent_id;
        }
      }

      if (paymentParams.type === "paypal-native") {
        if (paymentParams.reusable) {
          data.billing_agreement_id = paymentParams.billing_agreement_id;
        } else {
          // One-time PayPal: the buyer approved an order instead of a saved agreement, and the
          // server captures that order when it creates the purchase.
          data.paypal_order_id = paymentParams.paypal_order_id;
        }
        data.visual = paymentParams.visual;
        data.card_country = paymentParams.card_country;
      }

      if (paymentParams.type === "paypal-braintree") {
        data.braintree_transient_customer_store_key = paymentParams.braintree_transient_customer_store_key || "";
        data.braintree_device_data = paymentParams.braintree_device_data ?? "";
      }
    } else {
      data.stripe_error = {
        type: paymentParams.stripe_error.type,
        message: paymentParams.stripe_error.message || "",
        code: paymentParams.stripe_error.code || "",
        charge: paymentParams.stripe_error.charge || "",
        decline_code: paymentParams.stripe_error.decline_code || "",
      };
    }
    if (cardParamsResult.type === "cc" || cardParamsResult.type === "paypal") {
      if (cardParamsResult.keepOnFile != null) {
        data.save_card = cardParamsResult.keepOnFile;
      }
    }
    if (cardParamsResult.type === "cc" && cardParamsResult.zipCode != null) {
      data.cc_zipcode_required = true;
      data.cc_zipcode = cardParamsResult.zipCode;
    }
  }
  return data;
};

// If we get a response that further user action is required for a line item payment (i.e. SCA)
// We need to trigger that action and confirm the payment
export const confirmLineItem = async (
  lineItemResult: PurchaseRequiresCardSetupResponse | PurchaseRequiresCardActionResponse,
): Promise<LineItemResult & { card_refused?: boolean }> => {
  try {
    const stripeConnectAccountId = lineItemResult.purchase.stripe_connect_account_id;
    const stripe = stripeConnectAccountId
      ? await getConnectedAccountStripeInstance(stripeConnectAccountId)
      : await getStripeInstance();
    let stripeResult;
    if ("requires_card_setup" in lineItemResult) {
      stripeResult = await stripe.confirmCardSetup(lineItemResult.client_secret);
    } else if ("requires_card_action" in lineItemResult) {
      stripeResult = await stripe.confirmCardPayment(lineItemResult.client_secret);
    } else {
      // TS can't figure out that the above condition is exhaustive
      throw new Error("Unreachable");
    }
    const result = await confirmPaymentAfterAction({
      purchaseId: lineItemResult.purchase.id,
      clientSecret: lineItemResult.client_secret,
      stripeError: stripeResult.error,
    });
    return !result.success && isCardRefusal(stripeResult.error) ? { ...result, card_refused: true } : result;
  } catch (error) {
    assertResponseError(error);
    return { success: false };
  }
};

// The bank declined the card, or the buyer did not pass the check of the bank.
const isCardRefusal = (error: StripeError | undefined) =>
  error?.type === "card_error" ||
  error?.code === "payment_intent_authentication_failure" ||
  error?.code === "setup_intent_authentication_failure";

// SCA for single-product purchases may require further user action
// This endpoint is used to confirm the purchase after the action had been performed
const confirmPaymentAfterAction = async ({
  purchaseId,
  clientSecret,
  stripeError,
}: {
  purchaseId: string;
  clientSecret: string;
  stripeError: StripeError | undefined;
}): Promise<LineItemResult> => {
  const response = await request({
    method: "POST",
    url: Routes.confirm_purchase_path(purchaseId),
    accept: "json",
    data: {
      client_secret: clientSecret,
      stripe_error: stripeError,
    },
  });
  if (!response.ok) throw new ResponseError();
  return cast<LineItemResult>(await response.json());
};
