import { ProductNativeType } from "$app/parsers/product";
import { cast } from "$app/utils/cast";
import { CurrencyCode } from "$app/utils/currency";
import { RecurrenceId } from "$app/utils/recurringPricing";
import { ResponseError, request, readJson } from "$app/utils/request";

import { PaginationProps } from "$app/components/Pagination";
import { Sort } from "$app/components/useSortingTableDriver";

export type SortKey = "created_at" | "price_cents" | "product_name";

export type Discount = ({ type: "fixed"; cents: number } | { type: "percent"; percents: number }) & {
  code: string | null;
};

export type LicenseDevice = { id: string; name: string; last_seen_at: string; removed: boolean };
export type LicenseDevices = { limit: number; count: number; next_page: number | null; items: LicenseDevice[] };
export type License = {
  id: string;
  key: string;
  enabled: boolean;
  uses: number;
  // null when the product has no device limit, and in lists of sales.
  devices: LicenseDevices | null;
};
export type Address = {
  full_name: string;
  street_address: string;
  city: string;
  state: string;
  zip_code: string;
  country: string;
};
export type Tracking = { shipped: false } | { shipped: true; url: string | null };
// A copy that Lulu prints and ships.
export type LuluCopy = {
  id: string;
  name: string | null;
  quantity: number;
  status: "waiting" | "printing" | "shipped" | "delayed" | "not_printed";
  prints_at: string | null;
  tracking_url: string | null;
  cost: string;
};
export type Option = { id: string; name: string };
export type ReviewResponse = { message: string };
export type Review = {
  rating: number;
  message: string | null;
  response: ReviewResponse | null;
  videos: ReviewVideo[];
};
export type ReviewVideo = {
  id: string;
  approval_status: "pending_review" | "approved" | "rejected";
  thumbnail_url: string | null;
  can_approve: boolean;
  can_reject: boolean;
};
export type Call = { id: string; call_url: string | null; start_time: string; end_time: string };
export type File = {
  id: string;
  name: string;
  size: number;
  extension: string;
  key: string;
};
export type Commission = {
  id: string;
  files: File[];
  status: "in_progress" | "completed" | "cancelled";
  files_are_editable: boolean;
};

export type Customer = {
  id: string;
  email: string;
  giftee_email: string | null;
  is_gift_sender_purchase: boolean;
  is_gift_receiver_purchase: boolean;
  is_existing_user: boolean;
  can_contact: boolean;
  name: string;
  is_bundle_purchase: boolean;
  product: {
    name: string;
    permalink: string;
    native_type: ProductNativeType;
  };
  physical: { sku: string; order_number: string } | null;
  shipping: { address: Address; tracking: Tracking | null; lulu_copies: LuluCopy[]; price: string } | null;
  created_at: string;
  price: {
    cents: number;
    cents_before_offer_code: number;
    cents_refundable: number;
    currency_type: CurrencyCode;
    recurrence: RecurrenceId | null;
    is_single_charge: boolean;
    tip_cents: number | null;
  };
  quantity: number;
  discount: Discount | null;
  subscription: {
    id: string;
    status:
      | "alive"
      | "payment_method_update_required"
      | "pending_failure"
      | "pending_cancellation"
      | "failed_payment"
      | "fixed_subscription_period_ended"
      | "cancelled"
      | null;
    is_installment_plan: boolean;
    remaining_charges: number | null;
  } | null;
  is_multiseat_license: boolean;
  upsell: string | null;
  referrer: string | null;
  is_additional_contribution: boolean;
  ppp: { country: string; discount: string } | null;
  is_preorder: boolean;
  affiliate: {
    email: string;
    amount: string;
    type: "GlobalAffiliate" | "DirectAffiliate" | "Collaborator";
  } | null;
  call: Call | null;
  commission: Commission | null;
  license: License | null;
  review: Review | null;
  custom_fields: ({ attribute: string } & ({ type: "text"; value: string } | { type: "file"; files: File[] }))[];
  transaction_url_for_seller: string | null;
  is_access_revoked: boolean | null;
  refunded: boolean;
  partially_refunded: boolean;
  chargedback: boolean;
  dispute_lost: boolean;
  paypal_refund_expired: boolean;
  has_options: boolean;
  option: Option | null;
  can_edit_option: boolean;
  utm_link: {
    title: string;
    utm_url: string;
    source: string;
    medium: string;
    campaign: string;
    term: string | null;
    content: string | null;
  } | null;
  download_count?: number | null;
};

export type PurchaseHistoryItem = Pick<
  Customer,
  "id" | "created_at" | "is_bundle_purchase" | "refunded" | "partially_refunded" | "chargedback" | "dispute_lost"
> & {
  product: Pick<Customer["product"], "name">;
  price: Pick<Customer["price"], "cents" | "currency_type" | "recurrence" | "is_single_charge">;
  subscription: Pick<NonNullable<Customer["subscription"]>, "status" | "is_installment_plan"> | null;
};

export type PurchaseHistory = { count: number; purchases: PurchaseHistoryItem[] };

export type Query = {
  page: number;
  query: string | null;
  sort: Sort<SortKey> | null;
  products: string[];
  variants: string[];
  excludedProducts: string[];
  excludedVariants: string[];
  minimumAmount: number | null;
  maximumAmount: number | null;
  createdAfter: Date | null;
  createdBefore: Date | null;
  country: string | null;
  activeCustomersOnly: boolean;
  failurePendingOnly: boolean;
  minimumLicenseUses: number | null;
};

export const getPagedCustomers = ({
  page,
  query,
  sort,
  products,
  variants,
  excludedProducts,
  excludedVariants,
  minimumAmount,
  maximumAmount,
  createdAfter,
  createdBefore,
  country,
  activeCustomersOnly,
  failurePendingOnly,
  minimumLicenseUses,
}: Query) => {
  const abort = new AbortController();
  const response = request({
    method: "GET",
    accept: "json",
    url: Routes.customers_paged_path({
      page,
      query,
      sort,
      products,
      variants,
      excluded_products: excludedProducts,
      excluded_variants: excludedVariants,
      minimum_amount_cents: minimumAmount,
      maximum_amount_cents: maximumAmount,
      created_after: createdAfter,
      created_before: createdBefore,
      country,
      active_customers_only: activeCustomersOnly,
      failure_pending_only: failurePendingOnly,
      minimum_license_uses: minimumLicenseUses,
    }),
    abortSignal: abort.signal,
  }).then((res) => readJson<{ customers: Customer[]; pagination: PaginationProps | null; count: number }>(res));

  return {
    response,
    cancel: () => abort.abort(),
  };
};

export type MissedPost = {
  id: string;
  name: string;
  url: string;
  published_at: string;
};
export const getMissedPosts = (purchaseId: string, purchaseEmail: string) =>
  request({
    method: "GET",
    accept: "json",
    url: Routes.missed_posts_path(purchaseId, { purchase_email: purchaseEmail }),
  })
    .then((res) => {
      if (!res.ok) throw new ResponseError();
      return res.json();
    })
    .then((json) => cast<MissedPost[]>(json));

export type CustomerEmail = { id: string; name: string; state: string; state_at: string } & (
  | { type: "receipt"; url: string }
  | { type: "post" }
);
export const getCustomerEmails = (purchaseId: string) =>
  request({
    method: "GET",
    accept: "json",
    url: Routes.customer_emails_path(purchaseId),
  })
    .then((res) => {
      if (!res.ok) throw new ResponseError();
      return res.json();
    })
    .then((json) => cast<CustomerEmail[]>(json));

export const resendReceipt = (purchaseId: string) =>
  request({
    method: "POST",
    accept: "json",
    url: Routes.resend_receipt_purchase_path(purchaseId),
  }).then((response) => {
    if (!response.ok) throw new ResponseError();
  });

type ErrorResponse = { message?: string; error?: string; error_message?: string };

const getErrorMessage = async (response: Response) => {
  try {
    const { message, error, error_message } = cast<ErrorResponse>(await response.json());
    return [message, error, error_message].find(
      (value): value is string => typeof value === "string" && value.length > 0,
    );
  } catch {}

  return undefined;
};

export const resendPost = async (purchaseId: string, postId: string) => {
  const response = await request({
    method: "POST",
    accept: "json",
    url: Routes.send_for_purchase_path(postId, purchaseId),
  });
  if (!response.ok) throw new ResponseError(await getErrorMessage(response));
};

type SingleCustomerEmailFile = {
  external_id: string;
  position: number;
  url: string;
  stream_only: boolean;
  subtitle_files: { url: string; language: string }[];
};

export const sendSingleCustomerEmail = async (
  purchaseId: string,
  data: { name: string; message: string; files: SingleCustomerEmailFile[] },
) => {
  const response = await request({
    method: "POST",
    accept: "json",
    url: Routes.internal_single_customer_email_path(purchaseId),
    data,
  });
  if (!response.ok) throw new ResponseError(await getErrorMessage(response));
};

export const updatePurchase = (
  purchaseId: string,
  update: Partial<{ email: string; giftee_email: string; quantity: number } & Address>,
) =>
  request({
    method: "PUT",
    accept: "json",
    url: Routes.purchase_path(purchaseId, update),
  }).then((response) => {
    if (!response.ok) throw new ResponseError();
  });

export const changeCanContact = (purchaseId: string, canContact: boolean) =>
  request({
    method: "POST",
    accept: "json",
    url: Routes.change_can_contact_purchase_path(purchaseId, { can_contact: canContact }),
  }).then((response) => {
    if (!response.ok) throw new ResponseError();
  });

export const getProductPurchases = (purchaseId: string) =>
  request({
    method: "GET",
    accept: "json",
    url: Routes.product_purchases_path(purchaseId),
  })
    .then((res) => {
      if (!res.ok) throw new ResponseError();
      return res.json();
    })
    .then((json) => cast<Customer[]>(json));

export const updateLicense = (licenseId: string, enabled: boolean) =>
  request({ method: "PUT", accept: "json", url: Routes.license_path(licenseId, { enabled }) }).then((response) => {
    if (!response.ok) throw new ResponseError();
  });

export const setLicenseUses = async (licenseId: string, uses: number) => {
  const response = await request({ method: "PUT", accept: "json", url: Routes.license_path(licenseId, { uses }) });
  // The server owns the accepted range, so pass its wording through instead of a generic failure
  // the seller can't act on.
  if (!response.ok) throw new ResponseError(await getErrorMessage(response));
  return cast<{ uses: number }>(await response.json()).uses;
};

// Relative change, so the server reads the current count under a row lock — sending an absolute
// number here would overwrite any activation that landed since the page was rendered.
export const adjustLicenseUses = async (licenseId: string, delta: number) => {
  const response = await request({
    method: "PUT",
    accept: "json",
    url: Routes.license_path(licenseId, { adjust_uses: delta }),
  });
  if (!response.ok) throw new ResponseError(await getErrorMessage(response));
  return cast<{ uses: number }>(await response.json()).uses;
};

export const getLicenseDevices = async (licenseId: string, page: number) => {
  const response = await request({
    method: "GET",
    accept: "json",
    url: Routes.license_devices_path(licenseId, { page }),
  });
  if (!response.ok) throw new ResponseError(await getErrorMessage(response));
  return cast<{ devices: LicenseDevices }>(await response.json()).devices;
};

const updateLicenseDevice = async (method: "PUT" | "DELETE", licenseId: string, deviceId: string) => {
  const response = await request({ method, accept: "json", url: Routes.license_device_path(licenseId, deviceId) });
  if (!response.ok) throw new ResponseError(await getErrorMessage(response));
  return cast<{ count: number; device: LicenseDevice }>(await response.json());
};

export const removeLicenseDevice = (licenseId: string, deviceId: string) =>
  updateLicenseDevice("DELETE", licenseId, deviceId);

export const allowLicenseDeviceAgain = (licenseId: string, deviceId: string) =>
  updateLicenseDevice("PUT", licenseId, deviceId);

export const markShipped = (purchaseId: string, trackingUrl: string) =>
  request({
    method: "POST",
    accept: "json",
    url: Routes.mark_as_shipped_path(purchaseId, { tracking_url: trackingUrl }),
  }).then((response) => {
    if (!response.ok) throw new ResponseError();
  });

export const cancelSubscription = (subscriptionId: string) =>
  request({
    method: "POST",
    accept: "json",
    url: Routes.unsubscribe_by_seller_subscription_path(subscriptionId),
  }).then((response) => {
    if (!response.ok) throw new ResponseError();
  });

export const resendPing = (purchaseId: string) =>
  request({
    method: "POST",
    accept: "json",
    url: Routes.purchase_pings_path(purchaseId),
  }).then((response) => {
    if (!response.ok) throw new ResponseError();
  });

export type Charge = {
  id: string;
  created_at: string;
  partially_refunded: boolean;
  refunded: boolean;
  amount_refundable: number;
  currency_type: CurrencyCode;
  transaction_url_for_seller: string | null;
  is_upgrade_purchase: boolean;
  chargedback: boolean;
  dispute_lost: boolean;
  paypal_refund_expired: boolean;
};

export const getCharges = (purchaseId: string, purchaseEmail: string) =>
  request({
    method: "GET",
    accept: "json",
    url: Routes.customer_charges_path(purchaseId, { purchase_email: purchaseEmail }),
  })
    .then((response) => {
      if (!response.ok) throw new ResponseError();
      return response.json();
    })
    .then((json) => cast<Charge[]>(json));

export const refund = (purchaseId: string, amount: number) =>
  request({
    method: "PUT",
    accept: "json",
    url: Routes.refund_purchase_path(purchaseId, { amount }),
  })
    .then((response) => {
      if (!response.ok) throw new ResponseError();
      return response.json();
    })
    .then((json) => cast<{ success: true } | { success: false; message: string }>(json))
    .then((response) => {
      if (!response.success) throw new ResponseError(response.message);
    });

export const revokeAccess = (purchaseId: string) =>
  request({
    method: "PUT",
    accept: "json",
    url: Routes.revoke_access_purchase_path(purchaseId),
  }).then((response) => {
    if (!response.ok) throw new ResponseError();
  });

export const undoRevokeAccess = (purchaseId: string) =>
  request({
    method: "PUT",
    accept: "json",
    url: Routes.undo_revoke_access_purchase_path(purchaseId),
  }).then((response) => {
    if (!response.ok) throw new ResponseError();
  });

export const getOptions = (productPermalink: string) =>
  request({
    method: "GET",
    accept: "json",
    url: Routes.link_variants_path(productPermalink),
  })
    .then((response) => {
      if (!response.ok) throw new ResponseError();
      return response.json();
    })
    .then((json) => cast<Option[]>(json));

export const updateOption = (purchaseId: string, optionId: string, quantity: number) =>
  request({
    method: "PUT",
    accept: "json",
    url: Routes.purchase_variant_path(purchaseId, optionId, { quantity }),
  }).then((response) => {
    if (!response.ok) throw new ResponseError();
  });

export const updateReviewResponse = (purchaseId: string, message: string) =>
  request({
    method: "PUT",
    accept: "json",
    url: Routes.product_review_response_path(purchaseId),
    data: { message },
  }).then((response) => {
    if (!response.ok) throw new ResponseError();
  });

export const deleteReviewResponse = (purchaseId: string) =>
  request({
    method: "DELETE",
    accept: "json",
    url: Routes.product_review_response_path(purchaseId),
  }).then((response) => {
    if (!response.ok) throw new ResponseError();
  });

export const updateCallUrl = (callId: string, callUrl: string) =>
  request({
    method: "PUT",
    accept: "json",
    url: Routes.call_path(callId),
    data: { call_url: callUrl },
  }).then((response) => {
    if (!response.ok) throw new ResponseError();
  });

export const updateCommission = (commissionId: string, fileSignedIds: string[]) =>
  request({
    method: "PUT",
    accept: "json",
    url: Routes.commission_path(commissionId),
    data: { file_signed_ids: fileSignedIds },
  }).then(async (response) => {
    if (!response.ok) {
      throw new ResponseError(cast<{ errors: string[] }>(await response.json()).errors[0]);
    }
  });

export const completeCommission = async (commissionId: string) => {
  const response = await request({
    method: "POST",
    accept: "json",
    url: Routes.complete_commission_path(commissionId),
  });

  if (!response.ok) {
    throw new ResponseError(cast<{ errors: string[] }>(await response.json()).errors[0]);
  }
};

export const approveReviewVideo = async (videoId: string) => {
  const response = await request({
    method: "POST",
    accept: "json",
    url: Routes.internal_product_review_video_approvals_url(videoId),
  });

  if (!response.ok) {
    throw new ResponseError();
  }
};

export const rejectReviewVideo = async (videoId: string) => {
  const response = await request({
    method: "POST",
    accept: "json",
    url: Routes.internal_product_review_video_rejections_url(videoId),
  });

  if (!response.ok) {
    throw new ResponseError();
  }
};
