// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

import { FolderArchiveStatus, folderArchiveFailedMessage, getFolderArchiveDownloadUrl } from "$app/data/products";

import {
  resetZipDownloadsForTests,
  startZipDownload,
  ZIP_GIVE_UP_AFTER_MS,
  ZIP_POLL_INTERVAL_MS,
  ZipDownloadTray,
} from "$app/components/Download/ZipDownloads";

const ZIP_FAILED_MESSAGE = folderArchiveFailedMessage({ url: null });
const READY_URL = "https://example.com/folder.zip";
const preparing = (progress: number | null = null): FolderArchiveStatus => ({
  url: null,
  status: "preparing",
  progress,
});
const ready: FolderArchiveStatus = { url: READY_URL, status: "ready", progress: 1 };

let requestedUrls: string[];
const fetchStatus = vi.fn<() => Promise<FolderArchiveStatus>>();
const start = (overrides: Partial<Parameters<typeof startZipDownload>[0]> = {}) =>
  startZipDownload({ id: "token/folder", name: "Folder", fetchStatus, ...overrides });
const flush = () => vi.advanceTimersByTimeAsync(0);
const setHidden = (hidden: boolean) => {
  vi.spyOn(document, "hidden", "get").mockReturnValue(hidden);
  document.dispatchEvent(new Event("visibilitychange"));
};

beforeEach(() => {
  vi.stubGlobal("SSR", false);
  vi.useFakeTimers();
  requestedUrls = [];
  vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(function (this: HTMLAnchorElement) {
    if (this.hasAttribute("download")) requestedUrls.push(this.href);
  });
  fetchStatus.mockReset();
  fetchStatus.mockResolvedValue(preparing());
});

afterEach(() => {
  cleanup();
  resetZipDownloadsForTests();
  vi.useRealTimers();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

it("announces a card through a status region that is there before the first card", async () => {
  render(<ZipDownloadTray />);
  const tray = screen.getByRole("status");
  expect(tray.textContent).toBe("");

  start();
  await flush();

  expect(within(tray).getByRole("group", { name: "Folder.zip" }).textContent).toContain("Zipping files...");
});

it("names the spinner shown before the build reports any progress", async () => {
  render(<ZipDownloadTray />);
  start();
  await flush();

  expect(screen.getByRole("progressbar", { name: "Preparing Folder.zip" })).toBeDefined();
});

it("starts the download when the buyer comes back to a tab that was hidden past the time limit", async () => {
  render(<ZipDownloadTray />);
  start();
  await flush();

  setHidden(true);
  await vi.advanceTimersByTimeAsync(ZIP_GIVE_UP_AFTER_MS + 60_000);
  expect(fetchStatus).toHaveBeenCalledTimes(1);

  fetchStatus.mockResolvedValue(ready);
  setHidden(false);
  await flush();

  expect(requestedUrls).toEqual([READY_URL]);
  expect(screen.queryByText(ZIP_FAILED_MESSAGE)).toBeNull();
});

it("ends a stalled request when the visible time limit expires", async () => {
  render(<ZipDownloadTray />);
  fetchStatus.mockReturnValue(new Promise(() => {}));
  start();
  await vi.advanceTimersByTimeAsync(ZIP_GIVE_UP_AFTER_MS);

  expect(screen.getByText("This ZIP is taking longer than expected.")).toBeDefined();
});

it("waits for the buyer to return before starting a download that finished in a hidden tab", async () => {
  const location = { href: "" };
  vi.stubGlobal("location", location);
  render(<ZipDownloadTray />);
  let resolve!: (value: FolderArchiveStatus) => void;
  fetchStatus.mockReturnValueOnce(new Promise((done) => (resolve = done)));
  start();
  setHidden(true);
  resolve(ready);
  await flush();
  expect(location.href).toBe("");
  expect(requestedUrls).toEqual([]);

  fetchStatus.mockResolvedValue(ready);
  setHidden(false);
  await flush();
  expect(requestedUrls).toEqual([READY_URL]);
});

it("keeps trying through a run of dropped requests, waiting longer between each", async () => {
  render(<ZipDownloadTray />);
  fetchStatus.mockRejectedValue(new Error("offline"));
  start();
  await flush();
  expect(fetchStatus).toHaveBeenCalledTimes(1);

  await vi.advanceTimersByTimeAsync(ZIP_POLL_INTERVAL_MS);
  expect(fetchStatus).toHaveBeenCalledTimes(2);
  await vi.advanceTimersByTimeAsync(ZIP_POLL_INTERVAL_MS * 2);
  expect(fetchStatus).toHaveBeenCalledTimes(3);
  await vi.advanceTimersByTimeAsync(ZIP_POLL_INTERVAL_MS * 4 - 1);
  expect(fetchStatus).toHaveBeenCalledTimes(3);
  await vi.advanceTimersByTimeAsync(1);
  expect(fetchStatus).toHaveBeenCalledTimes(4);
  expect(screen.getByText("Zipping files...")).toBeDefined();
  expect(screen.queryByText(ZIP_FAILED_MESSAGE)).toBeNull();

  fetchStatus.mockResolvedValue(ready);
  await vi.advanceTimersByTimeAsync(ZIP_POLL_INTERVAL_MS * 8);
  expect(requestedUrls).toEqual([READY_URL]);
});

it("says a large ZIP will also be emailed, and hands over to the email instead of failing at the time limit", async () => {
  fetchStatus.mockResolvedValue({ ...preparing(0.2), email: true });
  render(<ZipDownloadTray />);
  start();
  await flush();

  const card = screen.getByRole("group", { name: "Folder.zip" });
  expect(card.textContent).toContain("We'll also email you a link when it's ready.");

  await vi.advanceTimersByTimeAsync(ZIP_GIVE_UP_AFTER_MS + 10_000);

  expect(card.textContent).toContain("Still zipping. We'll email you a link when it's ready.");
  expect(within(card).queryByRole("button", { name: "Try again" })).toBeNull();
  const callsAfterHandover = fetchStatus.mock.calls.length;
  await vi.advanceTimersByTimeAsync(60_000);
  expect(fetchStatus).toHaveBeenCalledTimes(callsAfterHandover);
});

it("shows the failure message the caller passes", async () => {
  fetchStatus.mockResolvedValue({ url: null, status: "failed", reason: "too_large" });
  render(<ZipDownloadTray />);
  start({ failedMessage: (status) => (status.reason === "too_large" ? "Bundle too large" : "Bundle failed") });
  await flush();

  expect(screen.getByRole("group", { name: "Folder.zip" }).textContent).toContain("Bundle too large");
});

it("gives up after the time limit, and starts over when the buyer asks to try again", async () => {
  render(<ZipDownloadTray />);
  start();
  await vi.advanceTimersByTimeAsync(ZIP_GIVE_UP_AFTER_MS + 10_000);

  const card = screen.getByRole("group", { name: "Folder.zip" });
  expect(within(card).getByText("This ZIP is taking longer than expected.")).toBeDefined();
  const callsBeforeRetry = fetchStatus.mock.calls.length;
  await vi.advanceTimersByTimeAsync(60_000);
  expect(fetchStatus).toHaveBeenCalledTimes(callsBeforeRetry);

  fetchStatus.mockResolvedValue(ready);
  fireEvent.click(within(card).getByRole("button", { name: "Try again" }));
  await flush();

  expect(fetchStatus).toHaveBeenCalledTimes(callsBeforeRetry + 1);
  expect(requestedUrls).toEqual([READY_URL]);
  expect(screen.queryByText(ZIP_FAILED_MESSAGE)).toBeNull();
  expect(document.activeElement).toBe(screen.getByRole("button", { name: "Dismiss Folder.zip" }));
});

it("says a folder is too large to zip, and offers no retry because that will not change", async () => {
  render(<ZipDownloadTray />);
  fetchStatus.mockResolvedValue({ url: null, status: "failed", reason: "too_large", progress: null });
  start();
  await flush();

  const card = screen.getByRole("group", { name: "Folder.zip" });
  expect(within(card).getByText(folderArchiveFailedMessage({ url: null, reason: "too_large" }))).toBeDefined();
  expect(within(card).queryByText(ZIP_FAILED_MESSAGE)).toBeNull();
  expect(within(card).queryByRole("button", { name: "Try again" })).toBeNull();
  await vi.advanceTimersByTimeAsync(60_000);
  expect(fetchStatus).toHaveBeenCalledTimes(1);
});

it.each([403, 404])("stops after one request when the archive endpoint answers %i", async (status) => {
  vi.stubGlobal("fetch", vi.fn().mockResolvedValue(new Response("{}", { status })));
  render(<ZipDownloadTray />);
  const fetchFromServer = vi.fn(() => getFolderArchiveDownloadUrl("/d/token/archive"));
  start({ fetchStatus: fetchFromServer });
  await flush();

  expect(screen.getByText(ZIP_FAILED_MESSAGE)).toBeDefined();
  await vi.advanceTimersByTimeAsync(60_000);
  expect(fetchFromServer).toHaveBeenCalledTimes(1);
});

it("keeps trying when the archive endpoint answers 500", async () => {
  vi.stubGlobal("fetch", vi.fn().mockResolvedValue(new Response("", { status: 500 })));
  render(<ZipDownloadTray />);
  const fetchFromServer = vi.fn(() => getFolderArchiveDownloadUrl("/d/token/archive"));
  start({ fetchStatus: fetchFromServer });
  await vi.advanceTimersByTimeAsync(ZIP_POLL_INTERVAL_MS);

  expect(fetchFromServer).toHaveBeenCalledTimes(2);
  expect(screen.queryByText(ZIP_FAILED_MESSAGE)).toBeNull();
});

it("stops polling and never starts the download once the tray is gone", async () => {
  const { unmount } = render(<ZipDownloadTray />);
  start();
  await flush();
  expect(fetchStatus).toHaveBeenCalledTimes(1);

  unmount();
  fetchStatus.mockResolvedValue(ready);
  await vi.advanceTimersByTimeAsync(60_000);

  expect(fetchStatus).toHaveBeenCalledTimes(1);
  expect(requestedUrls).toEqual([]);
});

it("does not start the download when the tray goes away while a poll is in flight", async () => {
  const { unmount } = render(<ZipDownloadTray />);
  let resolve: (status: FolderArchiveStatus) => void = () => {};
  fetchStatus.mockReturnValue(new Promise((r) => (resolve = r)));
  start();
  await flush();

  unmount();
  resolve(ready);
  await flush();

  expect(requestedUrls).toEqual([]);
});

it("returns focus to the button that started the download when the card is cancelled", async () => {
  render(
    <>
      <button type="button">Download all</button>
      <ZipDownloadTray />
    </>,
  );
  const opener = screen.getByRole("button", { name: "Download all" });
  start({ returnFocusTo: opener });
  await flush();

  const cancel = screen.getByRole("button", { name: "Cancel Folder.zip" });
  cancel.focus();
  fireEvent.click(cancel);
  await flush();

  expect(screen.queryByRole("group", { name: "Folder.zip" })).toBeNull();
  expect(document.activeElement).toBe(opener);
});

it("keeps focus on the page when a card the buyer was focused in dismisses itself", async () => {
  render(<ZipDownloadTray />);
  fetchStatus.mockResolvedValue(ready);
  start();
  await flush();

  screen.getByRole("link", { name: "Download" }).focus();
  await vi.advanceTimersByTimeAsync(10_000);

  expect(screen.queryByRole("group", { name: "Folder.zip" })).toBeNull();
  expect(document.activeElement).toBe(screen.getByRole("status"));
});

it("renders outside the page's scroll container when it floats, so it stays pinned to the window", async () => {
  const { container } = render(<ZipDownloadTray floating />);
  start();
  await flush();

  const tray = screen.getByRole("status");
  expect(container.contains(tray)).toBe(false);
  expect(within(tray).getByRole("group", { name: "Folder.zip" })).toBeDefined();
});

it("shows two folders at once and ignores a second click on one already being built", async () => {
  render(<ZipDownloadTray />);
  start({ id: "token/a", name: "A" });
  start({ id: "token/a", name: "A" });
  start({ id: "token/b", name: "B" });
  await flush();

  expect(screen.getAllByRole("group").length).toBe(2);
  expect(fetchStatus).toHaveBeenCalledTimes(2);
});

it("requests a separate download for each folder that becomes ready at the same time", async () => {
  render(<ZipDownloadTray />);
  const urls = ["https://example.com/coast.zip", "https://example.com/hills.zip"];
  for (const url of urls) {
    start({ id: url, fetchStatus: () => Promise.resolve({ url, status: "ready" }) });
  }
  await flush();

  expect(requestedUrls).toEqual(urls);
});
