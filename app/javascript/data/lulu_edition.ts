import type { CurrencyCode } from "$app/utils/currency";
import { readJson, request, ResponseError } from "$app/utils/request";

export type LuluChoice = { id: string; label: string };
export type LuluFormat = { size: string; ink: string; binding: string };
export type LuluFile = {
  name: string;
  // "waiting" is only for a cover: Lulu checks it after the pages passed.
  status: "waiting" | "checking" | "passed" | "failed";
  error: string | null;
};
export type LuluEdition = LuluFormat & {
  page_count: number | null;
  interior: LuluFile | null;
  cover: LuluFile | null;
  // In inches.
  cover_size: { width: number; height: number } | null;
  currency_type: CurrencyCode;
  // What a buyer pays to ship one copy, in USD cents. US_REMOTE is Alaska, Hawaii and the military addresses.
  shipping_cents: Partial<Record<"US" | "US_REMOTE" | "CA" | "GB", number>> | null;
  lowest_price_cents: number | null;
};
export type LuluEditionResponse = {
  is_printed_edition: boolean;
  edition: LuluEdition | null;
  options: { sizes: LuluChoice[]; inks: LuluChoice[]; bindings: LuluChoice[] };
  // The seller's own account. It gets the money of each sale, so Gumroad can't pay Lulu.
  stripe_account_connected: boolean;
};

const send = async (
  method: "GET" | "PUT" | "DELETE",
  productPermalink: string,
  versionId: string,
  data?: LuluFormat & { interior_url?: string; cover_url?: string },
) => {
  const url = Routes.link_variant_lulu_edition_path(productPermalink, versionId, { format: "json" });
  const response = await request(
    method === "PUT" ? { method, url, accept: "json", data: { ...data } } : { method, url, accept: "json" },
  );
  if (!response.ok) {
    const error = response.status === 422 ? (await readJson<{ error?: string }>(response)).error : undefined;
    throw new ResponseError(error);
  }
  return readJson<LuluEditionResponse>(response);
};

export const getLuluEdition = (productPermalink: string, versionId: string) => send("GET", productPermalink, versionId);

// The server checks a file again only when its URL is in here, or when the format changed.
export const saveLuluEdition = (
  productPermalink: string,
  versionId: string,
  data: LuluFormat & { interior_url?: string; cover_url?: string },
) => send("PUT", productPermalink, versionId, data);

export const deleteLuluEdition = (productPermalink: string, versionId: string) =>
  send("DELETE", productPermalink, versionId);
