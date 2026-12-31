import { cast } from "$app/utils/cast";
import { request, ResponseError, readJson } from "$app/utils/request";

import { ProductToAdd } from "$app/components/Checkout/cartState";
import { Product, Upsell, SortKey } from "$app/components/CheckoutDashboard/UpsellsPage";
import { PaginationProps } from "$app/components/Pagination";
import { Sort } from "$app/components/useSortingTableDriver";

export type UpsellPayload = {
  name: string;
  text: string;
  description: string;
  isCrossSell: boolean;
  replaceSelectedProducts: boolean;
  universal: boolean;
  productId: string;
  variantId: string | null;
  offerCode: { amount_cents: number } | { amount_percentage: number } | { code: string } | null;
  productIds: string[];
  upsellVariants: { selectedVariantId: string; offeredVariantId: string }[];
  offerMatchingVersion: boolean;
  paused: boolean;
  affiliateRequest: { productUrl: string; commissionPercentage: number | null } | null;
};

export type InvalidUpsellField = "offer_code" | "product_id" | "commission_percentage";

// One input made the server refuse the upsell, so the form can mark it.
export class InvalidUpsellFieldError extends ResponseError {
  field: InvalidUpsellField;

  constructor(message: string, field: InvalidUpsellField) {
    super(message);
    this.field = field;
  }
}

type SaveUpsellResponse =
  | { success: true; upsells: Upsell[]; pagination: PaginationProps }
  | { success: false; error: string; field: InvalidUpsellField | null };

const parseSaveUpsellResponse = async (response: Response) => {
  const responseData = cast<SaveUpsellResponse>(await response.json());
  if (responseData.success) return responseData;
  if (responseData.field) throw new InvalidUpsellFieldError(responseData.error, responseData.field);
  throw new ResponseError(responseData.error);
};

export const createUpsell = async ({
  name,
  text,
  description,
  isCrossSell,
  replaceSelectedProducts,
  universal,
  productId,
  variantId,
  offerCode,
  productIds,
  upsellVariants,
  offerMatchingVersion,
  paused,
  affiliateRequest,
}: UpsellPayload) => {
  const response = await request({
    method: "POST",
    accept: "json",
    url: Routes.checkout_upsells_path(),
    data: {
      name,
      text,
      description,
      cross_sell: isCrossSell,
      replace_selected_products: replaceSelectedProducts,
      universal,
      product_id: productId,
      variant_id: variantId ?? undefined,
      offer_code: offerCode ?? undefined,
      product_ids: productIds,
      upsell_variants: upsellVariants.map(({ selectedVariantId, offeredVariantId }) => ({
        selected_variant_id: selectedVariantId,
        offered_variant_id: offeredVariantId,
      })),
      offer_matching_version: offerMatchingVersion,
      paused,
      affiliate_request: affiliateRequest
        ? {
            product_url: affiliateRequest.productUrl,
            commission_percentage: affiliateRequest.commissionPercentage,
          }
        : undefined,
    },
  });
  return parseSaveUpsellResponse(response);
};

export const updateUpsell = async (
  id: string,
  {
    name,
    text,
    description,
    isCrossSell,
    replaceSelectedProducts,
    universal,
    productId,
    variantId,
    offerCode,
    productIds,
    upsellVariants,
    offerMatchingVersion,
    paused,
    affiliateRequest,
  }: UpsellPayload,
) => {
  const response = await request({
    method: "PUT",
    accept: "json",
    url: Routes.checkout_upsell_path(id),
    data: {
      name,
      text,
      description,
      cross_sell: isCrossSell,
      replace_selected_products: replaceSelectedProducts,
      universal,
      product_id: productId,
      variant_id: variantId ?? undefined,
      offer_code: offerCode ?? undefined,
      product_ids: productIds,
      upsell_variants: upsellVariants.map(({ selectedVariantId, offeredVariantId }) => ({
        selected_variant_id: selectedVariantId,
        offered_variant_id: offeredVariantId,
      })),
      offer_matching_version: offerMatchingVersion,
      paused,
      affiliate_request: affiliateRequest
        ? {
            product_url: affiliateRequest.productUrl,
            commission_percentage: affiliateRequest.commissionPercentage,
          }
        : undefined,
    },
  });
  return parseSaveUpsellResponse(response);
};

export const deleteUpsell = async (id: string) => {
  const response = await request({
    method: "DELETE",
    accept: "json",
    url: Routes.checkout_upsell_path(id),
  });
  const responseData = cast<
    { success: true; upsells: Upsell[]; pagination: PaginationProps } | { success: false; error: string }
  >(await response.json());
  if (!responseData.success) throw new ResponseError(responseData.error);

  return responseData;
};

export const pauseUpsell = async (id: string) => {
  const response = await request({
    method: "POST",
    accept: "json",
    url: Routes.checkout_upsell_pause_path(id),
  });
  if (!response.ok) throw new ResponseError();
};

export const resumeUpsell = async (id: string) => {
  const response = await request({
    method: "DELETE",
    accept: "json",
    url: Routes.checkout_upsell_pause_path(id),
  });
  if (!response.ok) throw new ResponseError();
};

export const getPagedUpsells = (page: number, query: string | null, sort: Sort<SortKey> | null) => {
  const abort = new AbortController();
  const response = request({
    method: "GET",
    accept: "json",
    url: Routes.paged_checkout_upsells_path({ page, query, sort }),
    abortSignal: abort.signal,
  }).then((res) => readJson<{ upsells: Upsell[]; pagination: PaginationProps }>(res));

  return {
    response,
    cancel: () => abort.abort(),
  };
};

export const getUpsellOrder = async () => {
  const response = await request({
    method: "GET",
    accept: "json",
    url: Routes.checkout_upsells_order_path(),
  });
  return (await readJson<{ upsells: Upsell[] }>(response)).upsells;
};

export const saveUpsellOrder = async (ids: string[]) => {
  const response = await request({
    method: "PUT",
    accept: "json",
    url: Routes.checkout_upsells_order_path(),
    data: { upsell_ids: ids },
  });
  if (!response.ok) throw new ResponseError();
};

export type UpsellStatistics = {
  uses: { total: number; selected_products: Record<string, number>; upsell_variants: Record<string, number> };
  revenue_cents: number;
};
export const getStatistics = (id: string) =>
  request({
    method: "GET",
    accept: "json",
    url: Routes.statistics_checkout_upsell_path(id),
  })
    .then((res) => {
      if (!res.ok) throw new ResponseError();
      return res.json();
    })
    .then((json) => cast<UpsellStatistics>(json));

export const getCartItem = (productId: string) =>
  request({
    method: "GET",
    accept: "json",
    url: Routes.cart_item_checkout_upsells_path({ product_id: productId }),
  })
    .then((res) => {
      if (!res.ok) throw new ResponseError();
      return res.json();
    })
    .then((json) => cast<ProductToAdd>(json));

export type AffiliateProduct = {
  product: Product & { affiliate_offer: { seller_name: string } };
  cart_item: ProductToAdd;
  status: "affiliated" | "pending" | "available";
  commission_percentage: number | null;
};
export const findAffiliateProduct = async (url: string) => {
  const response = await request({
    method: "GET",
    accept: "json",
    url: Routes.affiliate_product_checkout_upsells_path({ url }),
  });
  const responseData = await readJson<({ success: true } & AffiliateProduct) | { success: false; error: string }>(
    response,
  );
  if (!responseData.success) throw new ResponseError(responseData.error);

  return responseData;
};
