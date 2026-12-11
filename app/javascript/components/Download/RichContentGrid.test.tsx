// @vitest-environment happy-dom
import { cleanup, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { RichContentLayout } from "$app/parsers/richContent";

import { DomainSettingsProvider } from "$app/components/DomainSettings";
import { FileItem } from "$app/components/Download/FileList";
import {
  FilesAndFoldersDownloadInfoProvider,
  RichContentView,
  withFileEmbedGrids,
} from "$app/components/Download/RichContent";
import {
  ContentFilesProvider,
  IsMobileAppViewProvider,
  MediaUrlsProvider,
  PurchaseInfoProvider,
} from "$app/components/DownloadPage/WithContent";
import { UserAgentProvider } from "$app/components/UserAgent";

vi.mock("$app/data/user_action_event", () => ({ trackUserActionEvent: vi.fn() }));
vi.mock("$app/data/consumption_analytics", () => ({ createConsumptionEvent: vi.fn() }));
vi.mock("$app/data/media_location", () => ({ trackMediaLocationChanged: vi.fn() }));

const file = (id: string, overrides: Partial<FileItem> = {}): FileItem => ({
  type: "file",
  id,
  file_name: id,
  description: null,
  extension: "PDF",
  file_size: 100,
  pagelength: null,
  duration: null,
  content_length: null,
  download_url: `https://example.com/download/${id}`,
  latest_media_location: null,
  stream_url: null,
  external_link_url: null,
  kindle_data: null,
  read_url: null,
  pdf_stamp_enabled: false,
  processing: false,
  thumbnail_url: null,
  ...overrides,
});

const files = [
  file("texture", {
    extension: "PNG",
    view_url: "https://example.com/view/texture",
    thumbnail_url: "https://example.com/thumbnails/texture.png",
  }),
  file("manual"),
  file("lesson", {
    extension: "MP4",
    stream_url: "https://example.com/stream/lesson",
    thumbnail_url: "https://example.com/thumbnails/lesson.png",
  }),
  file("in-folder"),
];

const fileEmbed = (id: string) => ({ type: "fileEmbed", attrs: { id } });
const richContent = {
  type: "doc",
  content: [
    fileEmbed("texture"),
    fileEmbed("manual"),
    { type: "paragraph", content: [{ type: "text", text: "Lessons" }] },
    fileEmbed("lesson"),
    {
      type: "fileEmbedGroup",
      attrs: { uid: "folder", name: "Extras", expandedByDefault: true },
      content: [fileEmbed("in-folder")],
    },
  ],
};

beforeEach(() => vi.stubGlobal("SSR", false));

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

const renderPage = (layout?: RichContentLayout) =>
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
                    downloadableFiles: [],
                    isMobileAppWebView: false,
                    pdfStampingEnabled: false,
                    getFolderArchive: vi.fn(),
                    getDownloadUrlsForFiles: vi.fn(),
                    hasStreamable: () => false,
                  }}
                >
                  <RichContentView richContent={richContent} layout={layout} saleInfo={null} license={null} />
                </FilesAndFoldersDownloadInfoProvider>
              </ContentFilesProvider>
            </IsMobileAppViewProvider>
          </MediaUrlsProvider>
        </PurchaseInfoProvider>
      </UserAgentProvider>
    </DomainSettingsProvider>,
  );

describe("withFileEmbedGrids", () => {
  it("groups each run of top-level file embeds and leaves folders and other nodes alone", () => {
    expect(withFileEmbedGrids(richContent).content).toEqual([
      { type: "fileEmbedGrid", attrs: { fileIds: ["texture", "manual"] } },
      richContent.content[2],
      { type: "fileEmbedGrid", attrs: { fileIds: ["lesson"] } },
      richContent.content[4],
    ]);
  });
});

describe("RichContentView file layout", () => {
  it("keeps the rows when the page has no layout", async () => {
    renderPage();

    expect(await screen.findByText("manual")).toBeDefined();
    expect(screen.queryByRole("list", { name: "Files" })).toBeNull();
    expect(document.querySelector("article")).toBeNull();
  });

  it("shows each top-level file of a grid page as a card with its thumbnail, name and controls", async () => {
    renderPage("grid");

    const grids = await screen.findAllByRole("list", { name: "Files" });
    expect(grids).toHaveLength(2);
    const [first, second] = grids.map((grid) => [...grid.querySelectorAll<HTMLElement>(":scope > [role=listitem]")]);
    expect(first).toHaveLength(2);
    expect(second).toHaveLength(1);
    const [texture, manual] = first ?? [];
    const [lesson] = second ?? [];
    if (!texture || !manual || !lesson) throw new Error("A card is missing");

    expect(within(texture).getByText("texture")).toBeDefined();
    expect(texture.querySelector("img")?.getAttribute("src")).toBe("https://example.com/thumbnails/texture.png");
    expect(within(texture).getByRole("link", { name: "Download" }).getAttribute("href")).toBe(
      "https://example.com/download/texture",
    );
    expect(within(texture).getByRole("button", { name: "View" })).toBeDefined();

    expect(manual.querySelector("img")).toBeNull();
    expect(manual.querySelector("figure svg")).not.toBeNull();
    expect(within(manual).getByRole("link", { name: "Download" })).toBeDefined();

    expect(lesson.querySelector("img")?.getAttribute("src")).toBe("https://example.com/thumbnails/lesson.png");
    expect(within(lesson).getByRole("link", { name: "Watch" }).getAttribute("href")).toBe(
      "https://example.com/stream/lesson",
    );
  });

  it("keeps the files inside a folder as rows on a grid page", async () => {
    renderPage("grid");

    const inFolder = await screen.findByText("in-folder");
    expect(inFolder.closest("article")).toBeNull();
    expect(inFolder.closest("[role=treeitem]")).not.toBeNull();
  });
});
