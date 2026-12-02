import { cast } from "$app/utils/cast";
import { request, readJson } from "$app/utils/request";

type BillingAgreement = {
  id: string;
  payer: {
    payer_info: {
      email: string;
      payer_id: string;
      billing_address: { country_code: string; postal_code?: string; state?: string };
      first_name?: string;
      last_name?: string;
    };
  };
  shipping_address?: {
    city?: string;
    country_code: string;
    line1: string;
    line2?: string;
    postal_code?: string;
    recipient_name?: string;
    state?: string;
  };
};

export const createBillingAgreement = async (billingAgreementTokenId: string): Promise<BillingAgreement> => {
  try {
    const response = await request({
      method: "POST",
      url: Routes.billing_agreement_paypal_path(),
      accept: "json",
      data: { billing_agreement_token_id: billingAgreementTokenId },
    });

    if (response.ok) {
      return cast<BillingAgreement>(await response.json());
    }
    throw new Error("Server returned error response.");
  } catch (e) {
    // eslint-disable-next-line no-console
    console.error("Error creating a PayPal billing agreement", e);
    throw e;
  }
};

export const createBillingAgreementToken = async (data: { shipping: boolean }): Promise<string> => {
  try {
    const response = await request({
      url: Routes.billing_agreement_token_paypal_path(data),
      method: "POST",
      accept: "json",
    });
    const responseData = await readJson<{ billing_agreement_token_id: string }>(response);
    return responseData.billing_agreement_token_id;
  } catch (e) {
    // eslint-disable-next-line no-console
    console.error("Error creating a PayPal billing agreement token", e);
    throw e;
  }
};

export type OneTimeOrder = { id: string; totalCents: number };

// Creates the PayPal order a one-time purchase approves, so PayPal does not ask the buyer for a
// card to back a saved payment agreement. The server owns every amount on that order; this call
// sends only the price the buyer was shown, which the server refuses if it is not the product's.
export const createOneTimeOrder = async (data: {
  permalink: string;
  priceCents: number;
  quantity: number;
  country: string;
  state: string | null;
  postalCode: string | null;
  vatId?: string | null;
  affiliateId?: string | null | undefined;
  recommendedBy?: string | null | undefined;
}): Promise<OneTimeOrder> => {
  const response = await request({
    method: "POST",
    url: Routes.one_time_order_paypal_path(),
    accept: "json",
    data: {
      permalink: data.permalink,
      price_cents: data.priceCents,
      quantity: data.quantity,
      country: data.country,
      state: data.state,
      postal_code: data.postalCode,
      vat_id: data.vatId ?? null,
      // The server refuses an order for either of these: their fee is not the plain direct-sale
      // rate the order charges.
      affiliate_id: data.affiliateId ?? null,
      recommended_by: data.recommendedBy ?? null,
    },
  });

  if (!response.ok) {
    let message = "PayPal could not start this payment.";
    try {
      const body = cast<{ error?: unknown }>(await response.json());
      if (typeof body.error === "string" && body.error !== "") message = body.error;
    } catch {
      // Keep the generic message: the failure is still the buyer's to see.
    }
    throw new Error(message);
  }

  const json = await readJson<{ id: string; total_cents: number }>(response);
  return { id: json.id, totalCents: json.total_cents };
};
