import { Envelope, X, XCircle } from "@boxicons/react";
import * as React from "react";
import { createPortal } from "react-dom";

import { FolderArchiveStatus, folderArchiveFailedMessage } from "$app/data/products";
import { classNames } from "$app/utils/classNames";

import { Button } from "$app/components/Button";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { ProgressPie } from "$app/components/ProgressPie";
import { Card, CardContent } from "$app/components/ui/Card";

export const ZIP_POLL_INTERVAL_MS = 2000;
// Progress moves fastest early on; after this the poll eases off to spare the servers during a launch.
const FAST_POLL_DURATION_MS = 20_000;
const SLOW_POLL_INTERVAL_MS = 5000;
// A ZIP that will be emailed takes minutes, and the buyer doesn't need to stay for it.
const EMAILED_POLL_INTERVAL_MS = 15_000;
const MAX_RETRY_INTERVAL_MS = 30_000;
// Counts queue time and Sidekiq retries as well as the build. Folder ZIPs are capped at 500 MB; a bigger bundle ZIP is
// also emailed, so at this limit its card hands over to the email instead of failing.
export const ZIP_GIVE_UP_AFTER_MS = 15 * 60 * 1000;
const DISMISS_AFTER_DOWNLOAD_MS = 8000;

type ZipDownloadRequest = {
  id: string;
  name: string;
  fetchStatus: (signal: AbortSignal) => Promise<FolderArchiveStatus>;
  // Where focus goes when the card it was in is removed.
  returnFocusTo?: HTMLElement | null;
  failedMessage?: (status: FolderArchiveStatus) => string;
};

type ZipDownload = ZipDownloadRequest & {
  // Distinguishes a restarted download from the one its timers were started for.
  run: number;
  // "emailing": the card stopped waiting, and the link is on its way by email instead.
  state: "preparing" | "downloading" | "failed" | "emailing";
  progress: number | null;
  url: string | null;
  archiveFilename?: string | null;
  failureReason: "timeout" | "too_large" | "unavailable" | null;
  email: boolean;
};

// Module-level so a download keeps going after the popover that started it closes.
let downloads: ZipDownload[] = [];
let runs = 0;
let mountedTrays = 0;
const stopByRun = new Map<number, () => void>();
const listeners = new Set<() => void>();
const setDownloads = (next: ZipDownload[]) => {
  downloads = next;
  listeners.forEach((listener) => listener());
};
const findDownload = (id: string, run: number) =>
  downloads.find((download) => download.id === id && download.run === run);
const isCurrent = (id: string, run: number) => findDownload(id, run) !== undefined;
const update = (id: string, run: number, changes: Partial<ZipDownload>) =>
  setDownloads(
    downloads.map((download) => (download.id === id && download.run === run ? { ...download, ...changes } : download)),
  );
const cardDomId = (id: string) => `zip-download-${id}`;
const dismiss = (id: string, run: number) => {
  if (!isCurrent(id, run)) return;
  stopByRun.get(run)?.();
  const card = document.getElementById(cardDomId(id));
  if (card?.contains(document.activeElement)) {
    const opener = downloads.find((download) => download.run === run)?.returnFocusTo;
    (opener?.isConnected ? opener : card.parentElement)?.focus();
  }
  setDownloads(downloads.filter((download) => download.run !== run));
};
const clear = () => {
  stopByRun.forEach((stop) => stop());
  setDownloads([]);
};

export const startZipDownload = (request: ZipDownloadRequest) => {
  const { id, fetchStatus } = request;
  if (downloads.some((download) => download.id === id && download.state === "preparing")) return;
  downloads.filter((download) => download.id === id).forEach((download) => stopByRun.get(download.run)?.());
  const run = ++runs;
  setDownloads([
    ...downloads.filter((download) => download.id !== id),
    { ...request, run, state: "preparing", progress: null, url: null, failureReason: null, email: false },
  ]);

  let remainingMs = ZIP_GIVE_UP_AFTER_MS;
  let visibleSince = 0;
  let consecutiveErrors = 0;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let deadline: ReturnType<typeof setTimeout> | undefined;
  let requestController: AbortController | undefined;
  const stopPolling = () => {
    clearTimeout(timer);
    clearTimeout(deadline);
    requestController?.abort();
    document.removeEventListener("visibilitychange", onVisibilityChange);
  };
  const stop = () => {
    stopPolling();
    stopByRun.delete(run);
  };
  const fail = (failureReason: NonNullable<ZipDownload["failureReason"]>) => {
    stop();
    update(id, run, { state: "failed", failureReason });
  };
  const pollIn = (interval: number) => {
    timer = setTimeout(() => void poll(), interval);
  };
  // A build the buyer will get by email is not a failure just because this card stopped waiting for it.
  const giveUp = () => {
    if (findDownload(id, run)?.email) {
      stop();
      update(id, run, { state: "emailing" });
    } else fail("timeout");
  };
  const poll = async () => {
    const controller = new AbortController();
    requestController = controller;
    let result: FolderArchiveStatus;
    try {
      result = await fetchStatus(controller.signal);
    } catch {
      if (!controller.signal.aborted)
        pollIn(Math.min(ZIP_POLL_INTERVAL_MS * 2 ** consecutiveErrors++, MAX_RETRY_INTERVAL_MS));
      return;
    }
    if (controller.signal.aborted) return;
    consecutiveErrors = 0;

    if (result.url) {
      stopPolling();
      update(id, run, { state: "downloading", progress: 1, url: result.url, archiveFilename: result.filename ?? null });
      // Each folder needs its own download request when several polls finish together.
      const link = document.createElement("a");
      link.href = result.url;
      link.download = result.filename ?? "";
      link.click();
      timer = setTimeout(() => dismiss(id, run), DISMISS_AFTER_DOWNLOAD_MS);
    } else if (result.status === "failed") {
      fail(result.reason ?? "unavailable");
    } else {
      const progress = result.progress ?? null;
      const email = result.email ?? false;
      const current = findDownload(id, run);
      if (current?.progress !== progress || current.email !== email) update(id, run, { progress, email });
      const elapsedMs = ZIP_GIVE_UP_AFTER_MS - remainingMs + performance.now() - visibleSince;
      const interval = elapsedMs < FAST_POLL_DURATION_MS ? ZIP_POLL_INTERVAL_MS : SLOW_POLL_INTERVAL_MS;
      pollIn(email ? EMAILED_POLL_INTERVAL_MS : interval);
    }
  };
  function onVisibilityChange() {
    if (document.hidden) {
      if (deadline !== undefined) remainingMs -= performance.now() - visibleSince;
      clearTimeout(deadline);
      deadline = undefined;
      clearTimeout(timer);
      requestController?.abort();
    } else if (deadline === undefined) {
      visibleSince = performance.now();
      deadline = setTimeout(giveUp, Math.max(0, remainingMs));
      void poll();
    }
  }
  stopByRun.set(run, stop);
  document.addEventListener("visibilitychange", onVisibilityChange);
  onVisibilityChange();
};

export const resetZipDownloadsForTests = clear;

const subscribe = (listener: () => void) => {
  listeners.add(listener);
  return () => listeners.delete(listener);
};

// `floating` pins the tray to the corner of the window; otherwise it sits in the flow, so that at the end of the
// page it rests above the Previous/Next buttons instead of over them.
export const ZipDownloadTray = ({ floating = false }: { floating?: boolean }) => {
  const items = React.useSyncExternalStore(
    subscribe,
    () => downloads,
    () => downloads,
  );
  const [mounted, setMounted] = React.useState(false);
  // The page is going away, so nothing is left to show progress or to own the navigation to the ZIP.
  React.useEffect(() => {
    setMounted(true);
    mountedTrays += 1;
    return () => {
      mountedTrays -= 1;
      if (mountedTrays === 0) clear();
    };
  }, []);
  // The page's scroll container is the containing block for position:fixed, so a fixed tray has to live outside it.
  const portaled = floating && mounted;

  // Always mounted, so screen readers hear the first card's status too. The negative margin cancels the parent's
  // gap while the tray is empty, and the padding keeps the cards' shadow inside the scroll area.
  const tray = (
    <div
      role="status"
      aria-atomic="false"
      tabIndex={-1}
      className={classNames(
        "bottom-[calc(1rem+env(safe-area-inset-bottom))] z-30 grid max-h-[50dvh] gap-2 overflow-y-auto pr-1 pb-1 outline-none",
        portaled ? "fixed right-4 w-88" : "sticky",
        { "-mt-4": !portaled && items.length === 0 },
      )}
    >
      {items.map((item) => (
        <ZipDownloadCard key={item.id} item={item} />
      ))}
    </div>
  );
  return portaled ? createPortal(tray, document.body) : tray;
};

const ZipDownloadCard = ({ item }: { item: ZipDownload }) => {
  const fileName = item.archiveFilename ?? `${item.name}.zip`;
  // The ZIP is still uploading once every byte is read, so the ring stops short of complete until it's ready.
  const progress = item.state === "preparing" && item.progress !== null ? Math.min(item.progress, 0.99) : item.progress;
  const closeButtonRef = React.useRef<HTMLButtonElement>(null);

  return (
    <Card id={cardDomId(item.id)} className="shadow" role="group" aria-label={fileName}>
      <CardContent className="flex-nowrap gap-3 p-3">
        {item.state === "failed" ? (
          <XCircle pack="filled" className="size-8 shrink-0 text-danger" />
        ) : item.state === "emailing" ? (
          <Envelope className="size-8 shrink-0" />
        ) : progress === null ? (
          <LoadingSpinner className="size-8 shrink-0" aria-label={`Preparing ${fileName}`} />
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
                {item.email ? <span className="block">We'll also email you a link when it's ready.</span> : null}
              </>
            ) : item.state === "emailing" ? (
              "Still zipping. We'll email you a link when it's ready."
            ) : item.state === "downloading" && item.url ? (
              <>
                Downloading. Not started? <a href={item.url}>Download</a>
              </>
            ) : (
              <span className="text-danger-text">
                {item.failureReason === "timeout"
                  ? "This ZIP is taking longer than expected."
                  : (item.failedMessage ?? folderArchiveFailedMessage)(
                      item.failureReason === "too_large" ? { url: null, reason: "too_large" } : { url: null },
                    )}
              </span>
            )}
          </div>
          {item.failureReason === "timeout" ? (
            <Button
              size="sm"
              className="mt-2"
              onClick={() => {
                // This button goes away with the failed state; keep focus in the card.
                closeButtonRef.current?.focus();
                startZipDownload(item);
              }}
            >
              Try again
            </Button>
          ) : null}
        </div>
        <button
          ref={closeButtonRef}
          type="button"
          className="relative flex size-[1lh] shrink-0 cursor-pointer items-center justify-center text-muted all-unset before:absolute before:-inset-3 before:content-[''] hover:text-primary"
          aria-label={item.state === "preparing" ? `Cancel ${fileName}` : `Dismiss ${fileName}`}
          onClick={() => dismiss(item.id, item.run)}
        >
          <X className="size-4" />
        </button>
      </CardContent>
    </Card>
  );
};
