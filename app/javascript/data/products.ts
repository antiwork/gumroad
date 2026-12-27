import { cast } from "$app/utils/cast";
import { isOneOf } from "$app/utils/guards";
import { request } from "$app/utils/request";

export type SortKey = "name" | "successful_sales_count" | "revenue" | "display_price_cents" | "status" | "cut";

export type Membership = {
  id: number;
  edit_url: string;
  is_duplicating: boolean;
  has_duration: boolean;
  successful_sales_count: number;
  remaining_for_sale_count: number | null;
  monthly_recurring_revenue: number;
  name: string;
  permalink: string;
  price_formatted: string;
  display_price_cents: number;
  revenue: number;
  revenue_pending: number;
  status: "preorder" | "published" | "unpublished";
  // Absent while the products_dashboard_tags flag is off for the seller.
  tags?: string[];
  thumbnail: { url: string } | null;
  url: string;
  url_without_protocol: string;
  can_edit: boolean;
  can_duplicate: boolean;
  can_destroy: boolean;
  can_archive: boolean;
  can_unarchive: boolean;
  can_report_piracy: boolean;
};

export type Product = {
  id: number;
  edit_url: string;
  is_duplicating: boolean;
  name: string;
  permalink: string;
  price_formatted: string;
  revenue: number;
  display_price_cents: number;
  successful_sales_count: number;
  remaining_for_sale_count: number | null;
  // Present only for a product with a build: how many times its player was opened, and the average
  // length of those plays in seconds.
  play_sessions_count?: number;
  average_play_session_seconds?: number | null;
  status: "preorder" | "published" | "unpublished";
  // Absent while the products_dashboard_tags flag is off for the seller.
  tags?: string[];
  thumbnail: { url: string } | null;
  url: string;
  url_without_protocol: string;
  can_edit: boolean;
  can_duplicate: boolean;
  can_destroy: boolean;
  can_archive: boolean;
  can_unarchive: boolean;
  can_report_piracy: boolean;
};

const recurringProductTypes = ["membership", "newsletter", "podcast"] as const;
export type RecurringProductType = (typeof recurringProductTypes)[number];
export const isRecurringProductType = (type: unknown): type is RecurringProductType =>
  isOneOf(type, recurringProductTypes);

// `url` is set once the ZIP is ready; until then `status` says whether a build is still worth waiting for.
export type FolderArchiveStatus = {
  url: string | null;
  filename?: string | null;
  status?: "ready" | "preparing" | "failed";
  reason?: "too_large";
  progress?: number | null;
  // The build is large enough that the buyer will also get the link by email.
  email?: boolean;
};

export const folderArchiveFailedMessage = (archive: FolderArchiveStatus) =>
  archive.reason === "too_large"
    ? "This folder is too large to download as a ZIP. Please download the files one by one instead."
    : "We couldn't prepare this ZIP. Please download the files one by one instead.";

export const postArchiveFailedMessage = (archive: FolderArchiveStatus) =>
  archive.reason === "too_large"
    ? "These files are too large to download as a ZIP. Please download them one by one instead."
    : folderArchiveFailedMessage(archive);

export const bundleArchiveFailedMessage = (archive: FolderArchiveStatus) =>
  archive.reason === "too_large"
    ? "This bundle is too large to download as one ZIP. Please download its products one by one instead."
    : "We couldn't prepare this ZIP. Please download the bundle's products one by one instead.";

export async function getFolderArchiveDownloadUrl(
  request_url: string,
  abortSignal?: AbortSignal,
): Promise<FolderArchiveStatus> {
  const res = await request({
    method: "GET",
    accept: "json",
    url: request_url,
    abortSignal,
  });
  // A 4xx, which asking again cannot fix. request() throws for a dropped request or a 5xx, which it can.
  if (!res.ok) return { url: null, status: "failed" };
  return cast<FolderArchiveStatus>(await res.json());
}

export async function getProductFileDownloadInfos(request_url: string) {
  const res = await request({
    method: "GET",
    accept: "json",
    url: request_url,
  });
  if (!res.ok) return [];
  return cast<{ files: { url: string; filename: string | null }[] }>(await res.json()).files;
}

export async function saveLastContentPage(token: string, pageId: string) {
  try {
    const res = await request({
      method: "POST",
      accept: "json",
      url: Routes.url_redirect_save_last_content_page_path(token),
      data: { page_id: pageId },
    });
    if (!res.ok) return { success: false };
    return cast<{ success: boolean }>(await res.json());
  } catch {
    return { success: false };
  }
}
