import * as React from "react";

import { getLibraryDownloadFiles } from "$app/data/library";
import { asyncVoid } from "$app/utils/promise";
import { assertResponseError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { showAlert } from "$app/components/server-components/Alert";
import { Alert } from "$app/components/ui/Alert";

// Browsers drop downloads that start in the same instant.
export const DOWNLOAD_INTERVAL_MS = 1000;
// A frame has to outlive the redirect to the file; removing it earlier cancels the download.
const FRAME_LIFETIME_MS = 60_000;

const startFileDownload = (url: string) => {
  const frame = document.createElement("iframe");
  frame.hidden = true;
  frame.title = "File download";
  frame.src = url;
  document.body.appendChild(frame);
  setTimeout(() => frame.remove(), FRAME_LIFETIME_MS);
};

export const BulkDownloadBar = ({
  selected,
  pageIds,
  maxPurchases,
  onChange,
}: {
  selected: ReadonlySet<string>;
  pageIds: string[];
  maxPurchases: number;
  onChange: (selected: Set<string>) => void;
}) => {
  const [preparing, setPreparing] = React.useState(false);
  const [progress, setProgress] = React.useState<{ started: number; total: number } | null>(null);
  const [skipped, setSkipped] = React.useState<string[]>([]);
  const timer = React.useRef<ReturnType<typeof setTimeout>>();
  const mounted = React.useRef(true);
  React.useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
      clearTimeout(timer.current);
    };
  }, []);

  const startNext = (urls: string[], index: number) => {
    const url = urls[index];
    if (url === undefined) return setProgress(null);
    startFileDownload(url);
    setProgress({ started: index + 1, total: urls.length });
    timer.current = setTimeout(() => startNext(urls, index + 1), DOWNLOAD_INTERVAL_MS);
  };

  const download = asyncVoid(async () => {
    setPreparing(true);
    setSkipped([]);
    try {
      const response = await getLibraryDownloadFiles([...selected]);
      if (!mounted.current) return;
      setSkipped(response.skipped);
      // A purchase that lost access after the page loaded is in neither list.
      if (response.files.length === 0 && response.skipped.length === 0)
        showAlert("There are no files to download. Reload the page and try again.", "error");
      startNext(
        response.files.map((file) => file.url),
        0,
      );
    } catch (e) {
      assertResponseError(e);
      showAlert("Your downloads did not start. Try again.", "error");
    } finally {
      setPreparing(false);
    }
  });

  const stop = () => {
    clearTimeout(timer.current);
    setProgress(null);
  };

  const unselectedOnPage = pageIds.filter((id) => !selected.has(id));
  const overLimit = selected.size > maxPurchases;

  return (
    <div className="sticky top-0 z-20 grid gap-2 bg-body py-2">
      <div className="flex flex-wrap items-center gap-2">
        {pageIds.length > 0 ? (
          <Button
            size="sm"
            disabled={unselectedOnPage.length === 0}
            onClick={() => onChange(new Set([...selected, ...unselectedOnPage]))}
          >
            Select all on this page
          </Button>
        ) : null}
        {selected.size > 0 ? (
          <>
            <span>
              {selected.size} {selected.size === 1 ? "product" : "products"} selected
            </span>
            <Button size="sm" color="primary" disabled={preparing || progress !== null || overLimit} onClick={download}>
              {preparing ? "Preparing..." : "Download files"}
            </Button>
            <Button size="sm" onClick={() => onChange(new Set())}>
              Clear selection
            </Button>
          </>
        ) : null}
      </div>
      {overLimit ? (
        <Alert role="alert" variant="warning">
          You can download up to {maxPurchases} products at a time. Unselect some to continue.
        </Alert>
      ) : null}
      {progress ? (
        <div role="status" className="flex flex-wrap items-center gap-2">
          <span>
            Starting download {progress.started} of {progress.total}. Keep this page open, and allow multiple downloads
            if your browser asks.
          </span>
          <Button size="sm" onClick={stop}>
            Stop
          </Button>
        </div>
      ) : null}
      {skipped.length > 0 ? (
        <Alert variant="warning">
          {/* The bar is sticky, so a long list has to scroll or it covers the library. */}
          <div className="max-h-32 overflow-y-auto">
            We could not download all files from these products. Open each product to check its files:{" "}
            {skipped.join(", ")}
          </div>
        </Alert>
      ) : null}
    </div>
  );
};
