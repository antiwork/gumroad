// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

import { getFolderArchiveDownloadUrl, postArchiveFailedMessage } from "$app/data/products";

import { DownloadAllButton } from "$app/components/Download/DownloadAllButton";
import {
  resetZipDownloadsForTests,
  ZIP_POLL_INTERVAL_MS,
  ZipDownloadTray,
} from "$app/components/Download/ZipDownloads";
import { showAlert } from "$app/components/server-components/Alert";

vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));

vi.mock("$app/data/products", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/data/products")>()),
  getFolderArchiveDownloadUrl: vi.fn(),
}));

const ZIP_PATH = "/d/token/zip";
const getDropboxFiles = vi.fn<() => Promise<{ url: string; filename: string | null }[]>>();

beforeEach(() => {
  vi.stubGlobal("SSR", false);
  vi.stubGlobal("navigator", { userActivation: { isActive: true } });
  vi.useFakeTimers({ shouldAdvanceTime: true });
  vi.mocked(getFolderArchiveDownloadUrl).mockReset();
  getDropboxFiles.mockReset();
});

afterEach(() => {
  cleanup();
  resetZipDownloadsForTests();
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

const renderButton = () =>
  render(
    <>
      <DownloadAllButton name="Launch files" zip_path={ZIP_PATH} getDropboxFiles={getDropboxFiles} />
      <ZipDownloadTray />
    </>,
  );

it("shows the post's ZIP as in progress until it is ready, polling the post's ZIP route", async () => {
  vi.mocked(getFolderArchiveDownloadUrl)
    .mockResolvedValueOnce({ url: null, status: "preparing", progress: null })
    .mockResolvedValueOnce({ url: null, status: "preparing", progress: 0.5 });
  renderButton();

  fireEvent.click(screen.getByRole("button", { name: "Download all" }));
  fireEvent.click(await screen.findByRole("button", { name: "Download as ZIP" }));

  const card = await screen.findByRole("group", { name: "Launch files.zip" });
  expect(within(card).getByText("Zipping files...")).toBeDefined();
  expect(getFolderArchiveDownloadUrl).toHaveBeenCalledWith(ZIP_PATH, expect.any(AbortSignal));

  await vi.advanceTimersByTimeAsync(ZIP_POLL_INTERVAL_MS);
  expect(within(card).getByRole("progressbar").getAttribute("aria-valuenow")).toBe("50");
});

it("says the post's files are too large when the build refuses them", async () => {
  vi.mocked(getFolderArchiveDownloadUrl).mockResolvedValue({ url: null, status: "failed", reason: "too_large" });
  renderButton();

  fireEvent.click(screen.getByRole("button", { name: "Download all" }));
  fireEvent.click(await screen.findByRole("button", { name: "Download as ZIP" }));

  expect(await screen.findByText(postArchiveFailedMessage({ url: null, reason: "too_large" }))).toBeDefined();
});

it("signs the post's files for Dropbox only when the buyer saves them", async () => {
  const save = vi.fn<typeof Dropbox.save>();
  vi.stubGlobal("Dropbox", { save });
  const files = [{ url: "https://example.com/notes.txt", filename: "notes.txt" }];
  getDropboxFiles.mockResolvedValue(files);
  renderButton();

  fireEvent.click(screen.getByRole("button", { name: "Download all" }));
  expect(getDropboxFiles).not.toHaveBeenCalled();
  fireEvent.click(await screen.findByRole("button", { name: "Save to Dropbox" }));

  await vi.waitFor(() => expect(save).toHaveBeenCalledOnce());
  expect(save.mock.calls[0]?.[0].files).toEqual(files);
  expect(save.mock.calls[0]?.[0].success).toBeTypeOf("function");
  expect(save.mock.calls[0]?.[0].cancel).toBeTypeOf("function");
  expect(save.mock.calls[0]?.[0].error).toBeTypeOf("function");
});

it("shows an error when no Dropbox links are available", async () => {
  vi.stubGlobal("Dropbox", { save: vi.fn() });
  getDropboxFiles.mockResolvedValue([]);
  renderButton();
  fireEvent.click(screen.getByRole("button", { name: "Download all" }));
  fireEvent.click(await screen.findByRole("button", { name: "Save to Dropbox" }));

  await vi.waitFor(() =>
    expect(showAlert).toHaveBeenCalledWith("We couldn't get the files for Dropbox. Please try again.", "error"),
  );
});

it("waits for another click if the request outlasts the click that started it", async () => {
  const save = vi.fn<typeof Dropbox.save>();
  vi.stubGlobal("Dropbox", { save });
  vi.stubGlobal("navigator", { userActivation: { isActive: false } });
  const files = [{ url: "https://example.com/notes.txt", filename: "notes.txt" }];
  getDropboxFiles.mockResolvedValue(files);
  renderButton();

  fireEvent.click(screen.getByRole("button", { name: "Download all" }));
  fireEvent.click(await screen.findByRole("button", { name: "Save to Dropbox" }));
  const button = await screen.findByRole("button", { name: "Continue to Dropbox" });

  expect(save).not.toHaveBeenCalled();
  fireEvent.click(button);
  expect(save).toHaveBeenCalledWith(expect.objectContaining({ files }));
  expect(getDropboxFiles).toHaveBeenCalledTimes(1);
});

it("saves large posts in groups of at most 100 files and retries a cancelled group", async () => {
  const save = vi.fn<typeof Dropbox.save>();
  vi.stubGlobal("Dropbox", { save });
  const files = Array.from({ length: 101 }, (_, i) => ({ url: `https://example.com/${i}.txt`, filename: `${i}.txt` }));
  getDropboxFiles.mockResolvedValue(files);
  renderButton();

  fireEvent.click(screen.getByRole("button", { name: "Download all" }));
  fireEvent.click(await screen.findByRole("button", { name: "Save to Dropbox" }));
  const first = await screen.findByRole("button", { name: "Save to Dropbox (1 of 2)" });
  expect(save).not.toHaveBeenCalled();
  fireEvent.click(first);
  expect(save.mock.calls[0]?.[0].files).toEqual(files.slice(0, 100));
  save.mock.calls[0]?.[0].cancel?.();
  await vi.waitFor(() => expect(first.hasAttribute("disabled")).toBe(false));
  fireEvent.click(first);
  expect(save.mock.calls[1]?.[0].files).toEqual(files.slice(0, 100));
  fireEvent.click(screen.getByRole("button", { name: "Download all" }));
  await vi.waitFor(() => expect(screen.queryByRole("button", { name: "Save to Dropbox (1 of 2)" })).toBeNull());
  save.mock.calls[1]?.[0].success?.();
  fireEvent.click(screen.getByRole("button", { name: "Download all" }));
  fireEvent.click(await screen.findByRole("button", { name: "Save to Dropbox (2 of 2)" }));
  expect(save.mock.calls[2]?.[0].files).toEqual(files.slice(100));
  expect(getDropboxFiles).toHaveBeenCalledTimes(1);
});

it("refreshes signed links for the next group after a long save", async () => {
  const save = vi.fn<typeof Dropbox.save>();
  vi.stubGlobal("Dropbox", { save });
  const files = Array.from({ length: 101 }, (_, i) => ({
    url: `https://example.com/${i}.txt?old`,
    filename: `${i}.txt`,
  }));
  const fresh = files.map((file) => ({ ...file, url: file.url.replace("?old", "?fresh") }));
  getDropboxFiles.mockResolvedValueOnce(files).mockResolvedValueOnce(fresh);
  renderButton();

  fireEvent.click(screen.getByRole("button", { name: "Download all" }));
  fireEvent.click(await screen.findByRole("button", { name: "Save to Dropbox" }));
  fireEvent.click(await screen.findByRole("button", { name: "Save to Dropbox (1 of 2)" }));
  vi.setSystemTime(Date.now() + 11 * 60 * 1000);
  save.mock.calls[0]?.[0].success?.();
  fireEvent.click(await screen.findByRole("button", { name: "Save to Dropbox (2 of 2)" }));

  await vi.waitFor(() => expect(save.mock.calls[1]?.[0].files).toEqual(fresh.slice(100)));
  expect(getDropboxFiles).toHaveBeenCalledTimes(2);
});

it("does not resume at the wrong file if the post changed while the buyer waited", async () => {
  const save = vi.fn<typeof Dropbox.save>();
  vi.stubGlobal("Dropbox", { save });
  vi.stubGlobal("navigator", { userActivation: { isActive: false } });
  getDropboxFiles
    .mockResolvedValueOnce([{ url: "https://example.com/a/notes.txt", filename: "notes.txt" }])
    .mockResolvedValueOnce([{ url: "https://example.com/b/notes.txt", filename: "notes.txt" }]);
  renderButton();

  fireEvent.click(screen.getByRole("button", { name: "Download all" }));
  fireEvent.click(await screen.findByRole("button", { name: "Save to Dropbox" }));
  const button = await screen.findByRole("button", { name: "Continue to Dropbox" });
  vi.setSystemTime(Date.now() + 11 * 60 * 1000);
  fireEvent.click(button);

  await vi.waitFor(() =>
    expect(showAlert).toHaveBeenCalledWith("The post's files changed. Please start the Dropbox save again.", "error"),
  );
  expect(save).not.toHaveBeenCalled();
  expect(screen.getByRole("button", { name: "Save to Dropbox" })).toBeDefined();
});
