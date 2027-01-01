import {
  AnyPaymentMethodParams,
  StripeErrorParams,
  serializeCardParamsIntoQueryParamsObject,
} from "$app/data/payment_method_params";
import { cast } from "$app/utils/cast";
import { request } from "$app/utils/request";

export type UpdateSubscriptionPayload = {
  cardParams: AnyPaymentMethodParams | StripeErrorParams | null;
  recaptchaResponse: string | null;
  recaptchaPass?: string | null;
  subscription_id: string;
  manage_session: string | null;
  price_id?: string | undefined;
  variants: string[];
  quantity: number;
  contact_info: {
    email: string;
    full_name: string;
    street_address: string;
    state: string;
    zip_code: string;
    country: string;
    city: string;
  };
  declined: boolean;
  perceived_price_cents?: number;
  perceived_upgrade_price_cents: number;
  // for PWYW tier
  price_range?: number | undefined;
  // Takes back a change that waits for the next renewal.
  keep_current_plan?: boolean;
};

export const updateSubscription = async (
  data: UpdateSubscriptionPayload,
): Promise<
  | { type: "done"; message: string; next: string | null }
  | { type: "recaptcha-required" }
  | { type: "error"; message: string; restartAtCheckoutUrl?: string; expired?: boolean; cardRefused?: boolean }
  | {
      type: "requires_card_action";
      client_secret: string;
      purchase: { id: string; stripe_connect_account_id: string | null };
    }
  // The member has to agree to a higher price in the email that Gumroad sent. Nothing changed yet.
  | { type: "confirmation_sent"; message: string }
> => {
  const { subscription_id, cardParams, recaptchaResponse, recaptchaPass, ...rest } = data;

  const jsonData = {
    ...rest,
    ...(cardParams ? serializeCardParamsIntoQueryParamsObject(cardParams) : { use_existing_card: true }),
    "g-recaptcha-response": recaptchaResponse,
    ...(recaptchaPass ? { checkout_recaptcha_pass: recaptchaPass } : {}),
  };

  const response = await request({
    url: Routes.subscription_path(subscription_id),
    method: "PUT",
    accept: "json",
    data: jsonData,
  });

  if (response.ok) {
    const responseData = cast<UpdateSubscriptionResponse>(await response.json());
    if (responseData.success && !("requires_card_action" in responseData)) {
      return { type: "done", message: responseData.success_message, next: responseData.next ?? null };
    } else if (responseData.success && "requires_card_action" in responseData) {
      return {
        type: "requires_card_action",
        client_secret: responseData.client_secret,
        purchase: responseData.purchase,
      };
    }
    if ("recaptcha_required" in responseData && responseData.recaptcha_required) return { type: "recaptcha-required" };
    if ("requires_member_confirmation" in responseData && responseData.requires_member_confirmation)
      return { type: "confirmation_sent", message: responseData.error_message };
    return {
      type: "error",
      message: responseData.error_message,
      ...("restart_at_checkout_url" in responseData && responseData.restart_at_checkout_url
        ? { restartAtCheckoutUrl: responseData.restart_at_checkout_url }
        : {}),
      cardRefused: responseData.card_refused ?? false,
    };
  }
  if (response.status === 404 && data.manage_session)
    return { type: "error", message: "This page has expired. Open it again to make changes.", expired: true };
  return { type: "error", message: "Sorry, something went wrong." };
};
type UpdateSubscriptionResponse =
  | {
      success: false;
      error_message: string;
      restart_at_checkout_url?: string;
      recaptcha_required?: boolean;
      card_refused?: boolean;
      requires_member_confirmation?: boolean;
    }
  | { success: true; success_message: string; next?: string | null }
  | {
      success: true;
      requires_card_action: true;
      client_secret: string;
      purchase: { id: string; stripe_connect_account_id: string | null };
    };
