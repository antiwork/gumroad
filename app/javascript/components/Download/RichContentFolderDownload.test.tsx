// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

import { FolderArchiveStatus, folderArchiveFailedMessage } from "$app/data/products";

import { DomainSettingsProvider } from "$app/components/DomainSettings";
import { FileItem } from "$app/components/Download/FileList";
import { FilesAndFoldersDownloadInfoProvider, RichContentView } from "$app/components/Download/RichContent";
import {
  resetZipDownloadsForTests,
  ZIP_POLL_INTERVAL_MS,
  ZipDownloadTray,
} from "$app/components/Download/ZipDownloads";
import {
  ContentFilesProvider,
  IsMobileAppViewProvider,
  MediaUrlsProvider,
  PurchaseInfoProvider,
} from "$app/components/DownloadPage/WithContent";
import { UserAgentProvider } from "$app/components/UserAgent";

vi.mock("$app/data/user_action_event", () => ({ trackUserActionEvent: vi.fn() }));
vi.mock("$app/data/consumption_analytics", () => ({ createConsumptionEvent: vi.fn() }));

// A granted file has a download_url but is left out of the shared folder archive.
const pdf = (id: string, { downloadable = true, archivable = true } = {}): FileItem => ({
  type: "file",
  id,
  file_name: `File ${id}`,
  description: null,
  extension: "PDF",
  file_size: 100,
  pagelength: 1,
  duration: null,
  content_length: null,
  download_url: downloadable ? `/d/token/product_files?product_file_ids[]=${id}` : null,
  archivable,
  latest_media_location: null,
  stream_url: null,
  external_link_url: null,
  kindle_data: null,
  read_url: `/read/${id}`,
  pdf_stamp_enabled: false,
  processing: false,
  thumbnail_url: null,
});
const granted = (id: string) => pdf(id, { archivable: false });
const ungranted = (id: string) => pdf(id, { downloadable: false, archivable: false });

const ZIP_FAILED_MESSAGE = folderArchiveFailedMessage({ url: null });
const getFolderArchive = vi.fn<(folderId: string) => Promise<FolderArchiveStatus>>();

beforeEach(() => {
  vi.stubGlobal("SSR", false);
  // restoreAllMocks only restores spies, so without this the calls of earlier tests are still counted.
  getFolderArchive.mockReset();
  getFolderArchive.mockResolvedValue({ url: null });
});

afterEach(() => {
  cleanup();
  resetZipDownloadsForTests();
  vi.useRealTimers();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

const renderFolder = (files: FileItem[], embedIds: unknown[] = files.map((file) => file.id)) =>
  render(
    <DomainSettingsProvider
      value={{
        scheme: "https",
        appDomain: "gumroad.com",
        rootDomain: "gumroad.com",
        shortDomain: "gum.co",
        discoverDomain: "gumroad.com",
        thirdPartyAnalyticsDomain: "example.com",
        apiDomain: "api.gumroad.com",
      }}
    >
      <UserAgentProvider value={{ isMobile: false, locale: "en-US" }}>
        <PurchaseInfoProvider value={{ purchaseId: "purchase", redirectId: "redirect", token: "token" }}>
          <MediaUrlsProvider value={[{}, vi.fn()]}>
            <IsMobileAppViewProvider value={false}>
              <ContentFilesProvider value={files}>
                <FilesAndFoldersDownloadInfoProvider
                  value={{
                    downloadableFiles: files.flatMap((file) =>
                      file.download_url ? [{ id: file.id, url: file.download_url, size: file.file_size ?? 0 }] : [],
                    ),
                    isMobileAppWebView: false,
                    pdfStampingEnabled: false,
                    getFolderArchive,
                    getDownloadUrlsForFiles: vi.fn(),
                    hasStreamable: () => false,
                  }}
                >
                  <RichContentView
                    richContent={{
                      type: "doc",
                      content: [
                        {
                          type: "fileEmbedGroup",
                          attrs: { uid: "folder", name: "Folder", expandedByDefault: true },
                          content: embedIds.map((id) => ({ type: "fileEmbed", attrs: { id } })),
                        },
                      ],
                    }}
                    saleInfo={null}
                    license={null}
                  />
                  <ZipDownloadTray />
                </FilesAndFoldersDownloadInfoProvider>
              </ContentFilesProvider>
            </IsMobileAppViewProvider>
          </MediaUrlsProvider>
        </PurchaseInfoProvider>
      </UserAgentProvider>
    </DomainSettingsProvider>,
  );

const rowOf = (file: FileItem) => {
  const row = screen.getByText(file.file_name).closest("[role=treeitem]");
  if (!(row instanceof HTMLElement)) throw new Error(`No row for ${file.file_name}`);
  return row;
};

const openDownloadAll = async () => {
  fireEvent.click(await screen.findByRole("button", { name: "Download all" }));
  return screen.findByRole("button", { name: "Save to Dropbox" });
};

it.each([
  ["one normal file and a granted file", [pdf("a"), granted("g")]],
  ["two normal files and a granted file", [pdf("a"), pdf("b"), granted("g")]],
  ["only granted files", [granted("g1"), granted("g2")]],
])("offers no folder ZIP for %s, keeping Dropbox and each file's own Download", async (_, files) => {
  renderFolder(files);
  await openDownloadAll();

  expect(screen.queryByRole("button", { name: "Download as ZIP" })).toBeNull();
  expect(screen.queryByRole("button", { name: "Zipping files..." })).toBeNull();
  expect(getFolderArchive).not.toHaveBeenCalled();
  for (const file of files) {
    expect(within(rowOf(file)).getByRole("link", { name: "Download" }).getAttribute("href")).toBe(file.download_url);
  }
});

it("offers the folder ZIP for two normal files", async () => {
  renderFolder([pdf("a"), pdf("b")]);
  await openDownloadAll();

  fireEvent.click(screen.getByRole("button", { name: "Download as ZIP" }));
  expect(getFolderArchive).toHaveBeenCalledWith("folder", expect.any(AbortSignal));
});

it("offers the folder ZIP to a buyer without the grant, whose disabled file is not downloadable", async () => {
  const disabled = ungranted("g");
  renderFolder([pdf("a"), pdf("b"), disabled]);
  await openDownloadAll();

  expect(screen.getByRole("button", { name: "Download as ZIP" })).toBeDefined();
  expect(within(rowOf(disabled)).queryByRole("link", { name: "Download" })).toBeNull();
});

it("links straight to a lone granted file", async () => {
  renderFolder([granted("g"), ungranted("other")]);
  await openDownloadAll();

  expect(screen.getByRole("link", { name: "Download file" }).getAttribute("href")).toBe(granted("g").download_url);
  expect(screen.queryByRole("button", { name: "Download as ZIP" })).toBeNull();
});

it("shows the ZIP as in progress right away and starts the download once it is ready", async () => {
  vi.useFakeTimers({ shouldAdvanceTime: true });
  const requestedUrls: string[] = [];
  vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(function (this: HTMLAnchorElement) {
    if (this.hasAttribute("download")) requestedUrls.push(this.href);
  });
  getFolderArchive
    .mockResolvedValueOnce({ url: null, status: "preparing", progress: null })
    .mockResolvedValueOnce({ url: null, status: "preparing", progress: 0.42 })
    .mockResolvedValueOnce({ url: "https://example.com/folder.zip", status: "ready", progress: 1 });
  renderFolder([pdf("a"), pdf("b")]);
  await openDownloadAll();

  fireEvent.click(screen.getByRole("button", { name: "Download as ZIP" }));

  const card = await screen.findByRole("group", { name: "Folder.zip" });
  expect(within(card).getByText("Zipping files...")).toBeDefined();

  await vi.advanceTimersByTimeAsync(ZIP_POLL_INTERVAL_MS);
  expect(within(card).getByRole("progressbar").getAttribute("aria-valuenow")).toBe("42");

  await vi.advanceTimersByTimeAsync(ZIP_POLL_INTERVAL_MS);
  expect(requestedUrls).toEqual(["https://example.com/folder.zip"]);
  expect(within(card).getByRole("link", { name: "Download" }).getAttribute("href")).toBe(
    "https://example.com/folder.zip",
  );
});

it("says so and stops polling when the ZIP cannot be built", async () => {
  vi.useFakeTimers({ shouldAdvanceTime: true });
  getFolderArchive.mockResolvedValue({ url: null, status: "failed", progress: null });
  renderFolder([pdf("a"), pdf("b")]);
  await openDownloadAll();

  fireEvent.click(screen.getByRole("button", { name: "Download as ZIP" }));

  const card = await screen.findByRole("group", { name: "Folder.zip" });
  expect(await within(card).findByText(ZIP_FAILED_MESSAGE)).toBeDefined();
  expect(within(card).queryByRole("button", { name: "Try again" })).toBeNull();
  await vi.advanceTimersByTimeAsync(ZIP_POLL_INTERVAL_MS * 3);
  expect(getFolderArchive).toHaveBeenCalledTimes(1);

  fireEvent.click(within(card).getByRole("button", { name: "Dismiss Folder.zip" }));
  expect(screen.queryByRole("group", { name: "Folder.zip" })).toBeNull();
});

it("keeps polling through a dropped request, and stops once the buyer cancels", async () => {
  vi.useFakeTimers({ shouldAdvanceTime: true });
  getFolderArchive
    .mockRejectedValueOnce(new Error("network"))
    .mockResolvedValue({ url: null, status: "preparing", progress: null });
  renderFolder([pdf("a"), pdf("b")]);
  await openDownloadAll();

  fireEvent.click(screen.getByRole("button", { name: "Download as ZIP" }));
  const card = await screen.findByRole("group", { name: "Folder.zip" });
  await vi.advanceTimersByTimeAsync(ZIP_POLL_INTERVAL_MS);
  expect(getFolderArchive).toHaveBeenCalledTimes(2);
  expect(within(card).getByText("Zipping files...")).toBeDefined();

  fireEvent.click(within(card).getByRole("button", { name: "Cancel Folder.zip" }));
  await vi.advanceTimersByTimeAsync(ZIP_POLL_INTERVAL_MS * 3);
  expect(getFolderArchive).toHaveBeenCalledTimes(2);
});

it("shows the folder's other files when one embed has a numeric id", async () => {
  const file = pdf("a");
  renderFolder([file], [6.994154140684721e31, file.id]);

  expect(await screen.findByText(file.file_name)).toBeTruthy();
});
