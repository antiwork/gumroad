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
  const save = vi.fn();
  vi.stubGlobal("Dropbox", { save });
  const files = [{ url: "https://example.com/notes.txt", filename: "notes.txt" }];
  getDropboxFiles.mockResolvedValue(files);
  renderButton();

  fireEvent.click(screen.getByRole("button", { name: "Download all" }));
  expect(getDropboxFiles).not.toHaveBeenCalled();
  fireEvent.click(await screen.findByRole("button", { name: "Save to Dropbox" }));

  await vi.waitFor(() => expect(save).toHaveBeenCalledWith({ files }));
});

it("shows an error when no Dropbox links are available", async () => {
  getDropboxFiles.mockResolvedValue([]);
  renderButton();
  fireEvent.click(screen.getByRole("button", { name: "Download all" }));
  fireEvent.click(await screen.findByRole("button", { name: "Save to Dropbox" }));

  await vi.waitFor(() =>
    expect(showAlert).toHaveBeenCalledWith("We couldn't get the files for Dropbox. Please try again.", "error"),
  );
});
