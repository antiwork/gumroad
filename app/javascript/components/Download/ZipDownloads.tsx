import { X, XCircle } from "@boxicons/react";
import * as React from "react";

import { FolderArchiveStatus } from "$app/data/products";

import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { ProgressPie } from "$app/components/ProgressPie";
import { Card, CardContent } from "$app/components/ui/Card";

export const ZIP_POLL_INTERVAL_MS = 2000;
// Progress moves fastest early on; after this the poll eases off to spare the servers during a launch.
const FAST_POLL_DURATION_MS = 20_000;
const SLOW_POLL_INTERVAL_MS = 5000;
// Counts queue time and Sidekiq retries as well as the build, which is capped at 500 MB.
export const ZIP_GIVE_UP_AFTER_MS = 15 * 60 * 1000;
const MAX_CONSECUTIVE_POLL_ERRORS = 3;
const DISMISS_AFTER_DOWNLOAD_MS = 8000;
export const ZIP_FAILED_MESSAGE = "We couldn't prepare this ZIP. Please download the files one by one instead.";

type ZipDownload = {
  id: string;
  // Distinguishes a restarted download from the one its timers were started for.
  run: number;
  name: string;
  state: "preparing" | "downloading" | "failed";
  progress: number | null;
  url: string | null;
};

// Module-level so a download keeps going after the popover that started it closes.
let downloads: ZipDownload[] = [];
let runs = 0;
const listeners = new Set<() => void>();
const setDownloads = (next: ZipDownload[]) => {
  downloads = next;
  listeners.forEach((listener) => listener());
};
const isCurrent = (id: string, run: number) => downloads.some((download) => download.id === id && download.run === run);
const update = (id: string, run: number, changes: Partial<ZipDownload>) =>
  setDownloads(
    downloads.map((download) => (download.id === id && download.run === run ? { ...download, ...changes } : download)),
  );
const dismiss = (id: string, run: number) =>
  setDownloads(downloads.filter((download) => !(download.id === id && download.run === run)));

export const startZipDownload = ({
  id,
  name,
  fetchStatus,
}: {
  id: string;
  name: string;
  fetchStatus: () => Promise<FolderArchiveStatus>;
}) => {
  if (downloads.some((download) => download.id === id && download.state === "preparing")) return;
  const run = ++runs;
  setDownloads([
    ...downloads.filter((download) => download.id !== id),
    { id, run, name, state: "preparing", progress: null, url: null },
  ]);

  const startedAt = Date.now();
  let consecutiveErrors = 0;
  const scheduleNext = () => {
    const interval = Date.now() - startedAt < FAST_POLL_DURATION_MS ? ZIP_POLL_INTERVAL_MS : SLOW_POLL_INTERVAL_MS;
    setTimeout(() => void poll(), interval);
  };
  const fail = () => update(id, run, { state: "failed" });
  const poll = async () => {
    if (!isCurrent(id, run)) return;
    if (Date.now() - startedAt > ZIP_GIVE_UP_AFTER_MS) {
      fail();
      return;
    }
    if (document.hidden) {
      scheduleNext();
      return;
    }

    let result: FolderArchiveStatus;
    try {
      result = await fetchStatus();
      consecutiveErrors = 0;
    } catch {
      consecutiveErrors += 1;
      if (consecutiveErrors >= MAX_CONSECUTIVE_POLL_ERRORS) fail();
      else scheduleNext();
      return;
    }
    if (!isCurrent(id, run)) return;

    if (result.url) {
      update(id, run, { state: "downloading", progress: 1, url: result.url });
      window.location.href = result.url;
      setTimeout(() => dismiss(id, run), DISMISS_AFTER_DOWNLOAD_MS);
    } else if (result.status === "failed") {
      fail();
    } else {
      const progress = result.progress ?? null;
      if (downloads.find((download) => download.id === id)?.progress !== progress) update(id, run, { progress });
      scheduleNext();
    }
  };
  void poll();
};

export const resetZipDownloadsForTests = () => setDownloads([]);

const subscribe = (listener: () => void) => {
  listeners.add(listener);
  return () => listeners.delete(listener);
};

export const ZipDownloadTray = () => {
  const items = React.useSyncExternalStore(
    subscribe,
    () => downloads,
    () => downloads,
  );

  // Always mounted, so screen readers hear the first card's status too.
  return (
    <div
      aria-live="polite"
      className="fixed right-4 bottom-[calc(1rem+env(safe-area-inset-bottom))] left-4 z-100 grid gap-2 sm:left-auto sm:w-88"
    >
      {items.map((item) => (
        <ZipDownloadCard key={`${item.id}-${item.run}`} item={item} />
      ))}
    </div>
  );
};

const ZipDownloadCard = ({ item }: { item: ZipDownload }) => {
  const fileName = `${item.name}.zip`;
  // The ZIP is still uploading once every byte is read, so the ring stops short of complete until it's ready.
  const progress = item.state === "preparing" && item.progress !== null ? Math.min(item.progress, 0.99) : item.progress;

  return (
    <Card className="shadow" role="group" aria-label={fileName}>
      <CardContent className="flex-nowrap gap-3 p-3">
        {item.state === "failed" ? (
          <XCircle pack="filled" className="size-8 shrink-0 text-danger" />
        ) : progress === null ? (
          <LoadingSpinner className="size-8 shrink-0" />
        ) : (
          <ProgressPie progress={progress} className="shrink-0" aria-label={`${fileName} progress`} />
        )}
        <div className="min-w-0 flex-1">
          <div className="truncate font-bold">{fileName}</div>
          <div className="text-sm text-muted">
            {item.state === "preparing" ? (
              <>
                Zipping files...
                {progress !== null ? <span aria-hidden="true"> {Math.round(progress * 100)}%</span> : null}
              </>
            ) : item.state === "downloading" && item.url ? (
              <>
                Downloading. Not started? <a href={item.url}>Download</a>
              </>
            ) : (
              <span className="text-danger">{ZIP_FAILED_MESSAGE}</span>
            )}
          </div>
        </div>
        <button
          type="button"
          className="relative flex size-[1lh] shrink-0 cursor-pointer items-center justify-center text-muted all-unset before:absolute before:-inset-2 before:content-[''] hover:text-primary"
          aria-label={item.state === "preparing" ? `Cancel ${fileName}` : `Dismiss ${fileName}`}
          onClick={() => dismiss(item.id, item.run)}
        >
          <X className="size-4" />
        </button>
      </CardContent>
    </Card>
  );
};
