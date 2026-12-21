import { FileDetail } from "@boxicons/react";
import * as React from "react";

import { cast } from "$app/utils/cast";
import { request, ResponseError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { Modal } from "$app/components/Modal";
import { useProductEditContext } from "$app/components/ProductEdit/state";

import type { FileActionResult } from "./FileActionResult";

export const StampAllPdfs = ({ onResult }: { onResult: (result: FileActionResult) => void }) => {
  const { updateProduct, uniquePermalink } = useProductEditContext();
  const [confirming, setConfirming] = React.useState(false);
  const [working, setWorking] = React.useState(false);

  const stampAll = async () => {
    setWorking(true);
    try {
      const response = await request({
        method: "POST",
        url: Routes.stamp_all_pdfs_link_path(uniquePermalink),
        accept: "json",
      });
      if (!response.ok) throw new ResponseError();
      const { stamped_count, stamped_file_ids, already_stamped_count, already_stamped_file_ids, unstampable_count } =
        cast<{
          stamped_count: number;
          stamped_file_ids: string[];
          already_stamped_count: number;
          already_stamped_file_ids: string[];
          unstampable_count: number;
        }>(await response.json());

      // The next editor save must not restore the old flag on files already in this tab.
      const stampedIds = new Set([...stamped_file_ids, ...already_stamped_file_ids]);
      updateProduct((product) => {
        product.files = product.files.map((file) =>
          stampedIds.has(file.id) ? { ...file, pdf_stamp_enabled: true } : file,
        );
      });

      const fileCount = (count: number) => `${count} PDF${count === 1 ? "" : "s"}`;
      const summary =
        stamped_count > 0
          ? `Buyer stamping is now on for ${fileCount(stamped_count)}. Past buyers' copies will be prepared in the background.`
          : already_stamped_count > 0
            ? "Buyer stamping is already on for every eligible PDF."
            : "There are no eligible PDFs to stamp.";
      const skipped =
        unstampable_count > 0
          ? ` ${fileCount(unstampable_count)} already known to be unstampable ${unstampable_count === 1 ? "was" : "were"} left alone.`
          : "";
      onResult({ message: `${summary}${skipped}`, status: stamped_count > 0 ? "success" : "info" });
    } catch (error) {
      onResult({
        message: error instanceof Error ? error.message : "Could not turn on PDF stamping.",
        status: "danger",
      });
    } finally {
      setWorking(false);
      setConfirming(false);
    }
  };

  return (
    <>
      <button
        type="button"
        className="flex cursor-pointer items-center gap-2 rounded px-2 py-1 all-unset hover:bg-active-bg"
        onClick={() => setConfirming(true)}
      >
        <FileDetail className="size-5" />
        <span>Stamp all PDFs</span>
      </button>
      {confirming ? (
        <Modal
          open
          onClose={() => setConfirming(false)}
          title="Stamp all PDFs with buyer information?"
          footer={
            <>
              <Button onClick={() => setConfirming(false)}>No, cancel</Button>
              <Button color="primary" disabled={working} onClick={() => void stampAll()}>
                Yes, stamp all PDFs
              </Button>
            </>
          }
        >
          <p>This turns on buyer stamping for every PDF in this product, including files on other content pages.</p>
          <p>
            It also prepares stamped copies for past buyers. PDFs we already know cannot be stamped are left alone; we
            will email you if another PDF cannot be stamped.
          </p>
        </Modal>
      ) : null}
    </>
  );
};
