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
  products_failed: number;
  products_scanned: number;
  products_queued: number;
  run_id: string;
  next_cursor: number | null;
};

const count = (number: number, noun: string) => `${number} ${noun}${number === 1 ? "" : "s"}`;

export const AccountPdfStamping = () => {
  const [confirming, setConfirming] = React.useState(false);
  const [working, setWorking] = React.useState(false);

  const stampAll = async () => {
    setWorking(true);
    const totals = {
      stamped_count: 0,
      already_stamped_count: 0,
      unstampable_count: 0,
      products_changed: 0,
      products_failed: 0,
      products_queued: 0,
    };
    let runId: string | undefined;
    let cursor: number | null = null;

    try {
      do {
        const response = await request({
          method: "POST",
          url: Routes.products_pdf_stamping_path(),
          accept: "json",
          data: cursor === null ? {} : { cursor, run_id: runId },
        });
        if (!response.ok) throw new ResponseError();
        const page = cast<Page>(await response.json());
        if (page.next_cursor !== null && page.next_cursor <= (cursor ?? 0)) throw new ResponseError();
        totals.stamped_count += page.stamped_count;
        totals.already_stamped_count += page.already_stamped_count;
        totals.unstampable_count += page.unstampable_count;
        totals.products_changed += page.products_changed;
        totals.products_failed += page.products_failed ?? 0;
        totals.products_queued += page.products_queued ?? 0;
        runId = page.run_id;
        cursor = page.next_cursor;
      } while (cursor !== null);

      const { stamped_count, products_changed, already_stamped_count, unstampable_count, products_failed } = totals;
      const result = [
        stamped_count
          ? `You turned on stamping for ${count(stamped_count, "PDF")} in ${count(products_changed, "product")}.`
          : totals.products_queued
            ? ""
            : "No PDFs changed.",
        totals.products_queued ? `We'll update ${count(totals.products_queued, "product")} in the background.` : "",
        already_stamped_count ? `Stamping was already on for ${count(already_stamped_count, "PDF")}.` : "",
        unstampable_count ? `We skipped ${count(unstampable_count, "PDF")} that we can't stamp.` : "",
        products_failed ? `${count(products_failed, "product")} failed to update. Try again to finish.` : "",
      ];
      showAlert(result.filter(Boolean).join(" "), products_failed ? "warning" : "success");
    } catch {
      showAlert(
        "We couldn't finish turning on PDF stamping. Try again. We'll skip the PDFs you already updated.",
        "error",
      );
    } finally {
      setWorking(false);
      setConfirming(false);
    }
  };

  return (
    <>
      <Button className="max-sm:grow" onClick={() => setConfirming(true)}>
        Stamp PDFs
      </Button>
      {confirming ? (
        <Modal
          open
          onClose={() => !working && setConfirming(false)}
          title="Turn on PDF stamping for all products?"
          footer={
            <>
              <Button disabled={working} onClick={() => setConfirming(false)}>
                Cancel
              </Button>
              <Button color="primary" disabled={working} onClick={() => void stampAll()}>
                {working ? "Stamping PDFs…" : "Turn on stamping"}
              </Button>
            </>
          }
        >
          <p>
            We'll add each buyer's email address to their copies of your existing PDFs. This includes past purchases.
          </p>
          <p>We'll skip archived products and PDFs we can't stamp. This won't change future uploads.</p>
          <p>Keep this page open until you see the result.</p>
        </Modal>
      ) : null}
    </>
  );
};
