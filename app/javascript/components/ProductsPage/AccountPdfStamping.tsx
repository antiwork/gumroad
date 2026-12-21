import * as React from "react";

import { cast } from "$app/utils/cast";
import { request, ResponseError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { Modal } from "$app/components/Modal";
import { showAlert } from "$app/components/server-components/Alert";

type Page = {
  stamped_count: number;
  already_stamped_count: number;
  unstampable_count: number;
  products_changed: number;
  products_scanned: number;
  next_cursor: number | null;
};

export const AccountPdfStamping = () => {
  const [confirming, setConfirming] = React.useState(false);
  const [working, setWorking] = React.useState(false);

  const stampAll = async () => {
    setWorking(true);
    const totals = { stamped_count: 0, already_stamped_count: 0, unstampable_count: 0, products_changed: 0 };
    let cursor: number | null = null;

    try {
      do {
        const response = await request({
          method: "POST",
          url: Routes.products_pdf_stamping_path(),
          accept: "json",
          data: cursor === null ? {} : { cursor },
        });
        if (!response.ok) throw new ResponseError();
        const page = cast<Page>(await response.json());
        if (page.next_cursor !== null && page.next_cursor <= (cursor ?? 0)) throw new ResponseError();
        totals.stamped_count += page.stamped_count;
        totals.already_stamped_count += page.already_stamped_count;
        totals.unstampable_count += page.unstampable_count;
        totals.products_changed += page.products_changed;
        cursor = page.next_cursor;
      } while (cursor !== null);

      showAlert(
        `Buyer stamping turned on for ${totals.stamped_count} PDFs across ${totals.products_changed} products. ` +
          `${totals.already_stamped_count} PDFs were already on; ${totals.unstampable_count} known unstampable PDFs were left alone.`,
        "success",
      );
    } catch (error) {
      showAlert(
        `${error instanceof Error ? error.message : "Could not finish PDF stamping."} You can safely run it again to finish any remaining products.`,
        "error",
      );
    } finally {
      setWorking(false);
      setConfirming(false);
    }
  };

  return (
    <>
      <Button onClick={() => setConfirming(true)}>Stamp PDFs in all products</Button>
      {confirming ? (
        <Modal
          open
          onClose={() => !working && setConfirming(false)}
          title="Stamp PDFs in all products?"
          footer={
            <>
              <Button disabled={working} onClick={() => setConfirming(false)}>
                No, cancel
              </Button>
              <Button color="primary" disabled={working} onClick={() => void stampAll()}>
                {working ? "Stamping PDFs…" : "Yes, stamp all PDFs"}
              </Button>
            </>
          }
        >
          <p>
            This turns on buyer stamping for eligible PDFs in your live products. It does not change future uploads.
          </p>
          <p>
            Stamped copies for past buyers will be prepared in the background, one backfill per changed product. PDFs
            already known to be unstampable are skipped. This may take a while for a large catalog; please keep this
            page open until the result appears.
          </p>
        </Modal>
      ) : null}
    </>
  );
};
