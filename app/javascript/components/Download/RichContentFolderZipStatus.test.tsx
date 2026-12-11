// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

import { FolderArchiveStatus } from "$app/data/products";

import { DomainSettingsProvider } from "$app/components/DomainSettings";
import { FileItem } from "$app/components/Download/FileList";
import { FilesAndFoldersDownloadInfoProvider, RichContentView } from "$app/components/Download/RichContent";
import {
  ContentFilesProvider,
  IsMobileAppViewProvider,
  MediaUrlsProvider,
  PurchaseInfoProvider,
} from "$app/components/DownloadPage/WithContent";
import { showAlert } from "$app/components/server-components/Alert";
import { UserAgentProvider } from "$app/components/UserAgent";

vi.mock("$app/data/user_action_event", () => ({ trackUserActionEvent: vi.fn() }));
vi.mock("$app/data/consumption_analytics", () => ({ createConsumptionEvent: vi.fn() }));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));

const POLL_INTERVAL_MS = 5000;
const FAILED_MESSAGE = "We couldn't prepare this ZIP. Please download the files one by one instead.";
const TOO_LARGE_MESSAGE =
  "This folder is too large to download as a ZIP. Please download the files one by one instead.";

const pdf = (id: string): FileItem => ({
  type: "file",
  id,
  file_name: `File ${id}`,
  description: null,
  extension: "PDF",
  file_size: 100,
  pagelength: 1,
  duration: null,
  content_length: null,
  download_url: `/d/token/product_files?product_file_ids[]=${id}`,
  archivable: true,
  latest_media_location: null,
  stream_url: null,
  external_link_url: null,
  kindle_data: null,
  read_url: `/read/${id}`,
  pdf_stamp_enabled: false,
  processing: false,
  thumbnail_url: null,
});
const files = [pdf("a"), pdf("b")];

const getFolderArchive = vi.fn<(folderId: string) => Promise<FolderArchiveStatus>>();

beforeEach(() => {
  vi.stubGlobal("SSR", false);
  vi.useFakeTimers({ shouldAdvanceTime: true });
});

afterEach(() => {
  cleanup();
  vi.useRealTimers();
  vi.clearAllMocks();
  vi.unstubAllGlobals();
});

const askForZip = async () => {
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
                    downloadableFiles: files.map((file) => ({ id: file.id, url: file.download_url ?? "", size: 100 })),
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
                          content: files.map((file) => ({ type: "fileEmbed", attrs: { id: file.id } })),
                        },
                      ],
                    }}
                    saleInfo={null}
                    license={null}
                  />
                </FilesAndFoldersDownloadInfoProvider>
              </ContentFilesProvider>
            </IsMobileAppViewProvider>
          </MediaUrlsProvider>
        </PurchaseInfoProvider>
      </UserAgentProvider>
    </DomainSettingsProvider>,
  );
  fireEvent.click(await screen.findByRole("button", { name: "Download all" }));
  fireEvent.click(await screen.findByRole("button", { name: "Download as ZIP" }));
};

const nextPoll = () => act(() => vi.advanceTimersByTimeAsync(POLL_INTERVAL_MS));

it("keeps waiting while the ZIP is being built", async () => {
  getFolderArchive.mockResolvedValue({ url: null, status: "preparing" });
  await askForZip();

  expect(await screen.findByRole("button", { name: "Zipping files..." })).toBeDefined();
  await nextPoll();

  expect(screen.getByRole("button", { name: "Zipping files..." })).toBeDefined();
  expect(showAlert).not.toHaveBeenCalled();
});

it.each([
  ["the build failed", { url: null, status: "failed" } as const, FAILED_MESSAGE],
  ["the folder is too large to zip", { url: null, status: "failed", reason: "too_large" } as const, TOO_LARGE_MESSAGE],
])("stops waiting and says so when a poll reports that %s", async (_, failure, message) => {
  getFolderArchive.mockResolvedValueOnce({ url: null, status: "preparing" }).mockResolvedValue(failure);
  await askForZip();
  expect(await screen.findByRole("button", { name: "Zipping files..." })).toBeDefined();

  await nextPoll();

  expect(await screen.findByRole("button", { name: "Download as ZIP" })).toBeDefined();
  expect(screen.queryByRole("button", { name: "Zipping files..." })).toBeNull();
  expect(showAlert).toHaveBeenCalledWith(message, "error");

  const polls = getFolderArchive.mock.calls.length;
  await nextPoll();
  expect(getFolderArchive.mock.calls.length).toBe(polls);
});

it("never starts waiting when the first answer is a failure", async () => {
  getFolderArchive.mockResolvedValue({ url: null, status: "failed", reason: "too_large" });
  await askForZip();

  await vi.waitFor(() => expect(showAlert).toHaveBeenCalledWith(TOO_LARGE_MESSAGE, "error"));
  expect(screen.queryByRole("button", { name: "Zipping files..." })).toBeNull();
});
