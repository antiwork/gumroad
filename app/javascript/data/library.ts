import { cast } from "$app/utils/cast";
import { request, ResponseError } from "$app/utils/request";

export async function setPurchaseArchived(data: { purchase_id: string; is_archived: boolean }) {
  const url = data.is_archived
    ? Routes.library_archive_path(data.purchase_id)
    : Routes.library_unarchive_path(data.purchase_id);
  const response = await request({ url, method: "PATCH", accept: "json" });
  if (!response.ok) throw new ResponseError();
}

export async function deletePurchasedProduct(data: { purchase_id: string }) {
  const url = Routes.library_delete_path(data.purchase_id);
  const response = await request({ url, method: "PATCH", accept: "json" });
  if (!response.ok) throw new ResponseError();
}

export async function getLibraryDownloadFiles(purchaseIds: string[]) {
  const response = await request({
    url: Routes.library_download_files_path({ purchase_ids: purchaseIds.join(",") }),
    method: "GET",
    accept: "json",
  });
  if (!response.ok) throw new ResponseError();
  return cast<{ files: { url: string }[]; skipped: string[] }>(await response.json());
}
