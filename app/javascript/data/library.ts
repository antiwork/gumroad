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

const assertTransferSucceeded = async (response: Response) => {
  const responseData = cast<{ success: true } | { success: false; error_message: string }>(await response.json());
  if (!responseData.success) throw new ResponseError(responseData.error_message);
};

export async function createLibraryTransfer(
  data: { to_email: string; purchase_id: string } | { to_email: string; everything: true },
) {
  const response = await request({ url: Routes.library_transfers_path(), method: "POST", accept: "json", data });
  await assertTransferSucceeded(response);
}

export async function cancelLibraryTransfer() {
  const response = await request({ url: Routes.library_transfers_path(), method: "DELETE", accept: "json" });
  await assertTransferSucceeded(response);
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
