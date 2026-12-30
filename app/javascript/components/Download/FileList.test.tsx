// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { trackMediaLocationChanged } from "$app/data/media_location";
import { trackUserActionEvent } from "$app/data/user_action_event";
import { videoFrameIsPortrait, videoFrameStyle } from "$app/utils/videoFrame";

import { FileItem, FileList, FileRow, FolderItem } from "$app/components/Download/FileList";
import {
  IsMobileAppViewProvider,
  MediaUrlsProvider,
  HasStoreThemeProvider,
  PurchaseInfoProvider,
} from "$app/components/DownloadPage/WithContent";

// The component chains off createPlayer's promise and wires event handlers onto
// the player it resolves to, so the stub has to look enough like a player for that
// chain to complete. Every handler registration returns the player, as the real one does.
const createPlayer = vi.hoisted(() =>
  vi.fn((_containerId: string, _options: Record<string, unknown>) => {
    const player: Record<string, unknown> = {
      getDuration: () => 0,
      getPlaylistIndex: () => 0,
      play: () => undefined,
      seek: () => undefined,
      remove: () => undefined,
    };
    player.on = () => player;
    return Promise.resolve(player);
  }),
);
vi.mock("$app/utils/videoPlayer", () => ({ createPlayer }));
vi.mock("$app/data/media_location", () => ({ trackMediaLocationChanged: vi.fn() }));
vi.mock("$app/data/consumption_analytics", () => ({ createConsumptionEvent: vi.fn() }));

// Clicking the play button fires a tracking request, which reaches for the Rails
// route helpers the real page defines globally. Stub the one route it needs so the
// click can be exercised without pulling in the routes bundle.
vi.mock("$app/data/user_action_event", () => ({ trackUserActionEvent: vi.fn() }));

afterEach(() => {
  cleanup();
  createPlayer.mockReset();
  delete window.ReactNativeWebView;
});

const mockReactNativeWebView = () => {
  const postMessage = vi.fn();
  window.ReactNativeWebView = { postMessage };
  return postMessage;
};

const folder = (overrides: Partial<FolderItem> = {}): FolderItem => ({
  type: "folder",
  id: "folder-1",
  name: "GOYOW",
  children: [],
  ...overrides,
});

const videoFile = (overrides: Partial<FileItem> = {}): FileItem => ({
  type: "file",
  id: "file-1",
  file_name: "Welcome message",
  description: null,
  extension: "MOV",
  file_size: null,
  pagelength: null,
  duration: null,
  content_length: null,
  download_url: null,
  latest_media_location: null,
  stream_url: "/stream",
  external_link_url: null,
  kindle_data: null,
  read_url: null,
  pdf_stamp_enabled: false,
  processing: false,
  thumbnail_url: null,
  ...overrides,
});

// Renders the embedded-video row the way the content page does, so the tests can
// check the frame the buyer actually gets rather than only the style helper.
const renderFileRow = (
  file: FileItem,
  mediaUrls: Record<string, string[]> = {},
  isEmbed = false,
  isMobileAppView = false,
) =>
  render(
    <PurchaseInfoProvider value={{ purchaseId: "purchase-1", redirectId: "redirect-1", token: "token-1" }}>
      <MediaUrlsProvider value={[mediaUrls, () => undefined]}>
        <IsMobileAppViewProvider value={isMobileAppView}>
          <FileRow file={file} playingAudioForId={null} setPlayingAudioForId={() => undefined} isEmbed={isEmbed} />
        </IsMobileAppViewProvider>
      </MediaUrlsProvider>
    </PurchaseInfoProvider>,
  );

const renderEmbeddedRow = (file: FileItem, mediaUrls: Record<string, string[]> = {}) =>
  renderFileRow(file, mediaUrls, true);

describe("FileList", () => {
  it("renders folders collapsed by default when the page has multiple folders", () => {
    render(<FileList content_items={[folder(), folder({ id: "folder-2", name: "Extras" })]} />);

    expect(screen.getByRole("treeitem", { name: /GOYOW/u }).getAttribute("aria-expanded")).toBe("false");
    expect(screen.getByRole("treeitem", { name: /Extras/u }).getAttribute("aria-expanded")).toBe("false");
  });

  it("renders a folder expanded when the seller enabled expanded_by_default on it", () => {
    render(
      <FileList content_items={[folder({ expanded_by_default: true }), folder({ id: "folder-2", name: "Extras" })]} />,
    );

    expect(screen.getByRole("treeitem", { name: /GOYOW/u }).getAttribute("aria-expanded")).toBe("true");
    expect(screen.getByRole("treeitem", { name: /Extras/u }).getAttribute("aria-expanded")).toBe("false");
  });

  it("renders a single top-level folder expanded even without the per-folder setting", () => {
    render(<FileList content_items={[folder()]} />);

    expect(screen.getByRole("treeitem", { name: /GOYOW/u }).getAttribute("aria-expanded")).toBe("true");
  });

  it("still allows collapsing a folder that started expanded", () => {
    render(<FileList content_items={[folder({ expanded_by_default: true })]} />);

    fireEvent.click(screen.getByRole("heading", { name: "GOYOW" }));
    expect(screen.getByRole("treeitem", { name: /GOYOW/u }).getAttribute("aria-expanded")).toBe("false");
  });

  describe("main button color", () => {
    const audioFile = (overrides: Partial<FileItem> = {}) =>
      videoFile({ extension: "MP3", stream_url: null, ...overrides });
    const row = (file: FileItem, hasStoreTheme: boolean) => (
      <PurchaseInfoProvider value={{ purchaseId: "purchase-1", redirectId: "redirect-1", token: "token-1" }}>
        <MediaUrlsProvider value={[{}, () => undefined]}>
          <IsMobileAppViewProvider value={false}>
            <HasStoreThemeProvider value={hasStoreTheme}>
              <FileRow file={file} playingAudioForId={null} setPlayingAudioForId={() => undefined} />
            </HasStoreThemeProvider>
          </IsMobileAppViewProvider>
        </MediaUrlsProvider>
      </PurchaseInfoProvider>
    );
    const cases = [
      { name: "Play Button", role: "button", file: audioFile() },
      { name: "Watch", role: "link", file: videoFile() },
      { name: "Open", role: "link", file: videoFile({ stream_url: null, external_link_url: "https://example.test" }) },
      { name: "Read", role: "link", file: videoFile({ extension: "PDF", stream_url: null, read_url: "/read" }) },
    ];

    it.each(cases)("uses the store's highlight color for $name on a page with the store theme", (testCase) => {
      render(row(testCase.file, true));

      const { classList } = screen.getByRole(testCase.role, { name: testCase.name });
      expect(classList.contains("bg-accent-with-text")).toBe(true);
      expect(classList.contains("text-accent-foreground")).toBe(true);
      expect(classList.contains("bg-primary")).toBe(false);
    });

    it.each(cases)("keeps the usual color for $name without the store theme", (testCase) => {
      render(row(testCase.file, false));

      const { classList } = screen.getByRole(testCase.role, { name: testCase.name });
      expect(classList.contains("bg-primary")).toBe(true);
      expect(classList.contains("bg-accent-with-text")).toBe(false);
    });
  });

  describe("videoFrameStyle", () => {
    it("shapes the player frame to a portrait video and caps its height so it fits the viewport", () => {
      const style = videoFrameStyle(videoFile({ width: 1080, height: 1920 }));

      expect(style?.aspectRatio).toBe("1080 / 1920");
      expect(style?.width).toBe("min(100%, calc(80svh * 1080 / 1920))");
      expect(style?.marginInline).toBe("auto");
    });

    it("shapes the frame to a landscape video without capping its height", () => {
      const style = videoFrameStyle(videoFile({ width: 1920, height: 1080 }));

      expect(style?.aspectRatio).toBe("1920 / 1080");
      expect(style?.width).toBeUndefined();
      expect(style?.marginInline).toBeUndefined();
    });

    it("leaves the frame alone when the video's dimensions are unknown or unusable", () => {
      expect(videoFrameStyle(videoFile())).toBeUndefined();
      expect(videoFrameStyle(videoFile({ width: 1080, height: null }))).toBeUndefined();
      expect(videoFrameStyle(videoFile({ width: 0, height: 0 }))).toBeUndefined();
    });

    // Only a portrait box is narrower than the 16:9 thumbnails are sized for, so
    // only it should letterbox the still. Landscape rows must keep cropping to
    // fill, or a seller thumbnail that doesn't match the video's ratio would
    // gain bands it doesn't have today.
    it("only letterboxes the still for a portrait video", () => {
      expect(videoFrameIsPortrait(videoFile({ width: 1080, height: 1920 }))).toBe(true);
      expect(videoFrameIsPortrait(videoFile({ width: 1920, height: 1080 }))).toBe(false);
      expect(videoFrameIsPortrait(videoFile({ width: 1080, height: 1080 }))).toBe(false);
      expect(videoFrameIsPortrait(videoFile())).toBe(false);
    });
  });

  it("lets a viewer widen an inline video and restore its normal size", async () => {
    const file = videoFile();
    renderEmbeddedRow(file, { [file.id]: ["https://example.test/index.m3u8"] });
    fireEvent.click(screen.getByRole("button", { name: "Watch" }));
    const expand = await screen.findByRole("button", { name: "Larger player" });
    const row = screen.getByRole("treeitem");

    expect(row.classList.contains("video-wide")).toBe(false);
    fireEvent.click(expand);
    expect(row.classList.contains("video-wide")).toBe(true);
    fireEvent.click(screen.getByRole("button", { name: "Normal size" }));
    expect(row.classList.contains("video-wide")).toBe(false);
  });

  it("does not offer a width toggle for a height-capped portrait video", async () => {
    const file = videoFile({ width: 1080, height: 1920 });
    renderEmbeddedRow(file, { [file.id]: ["https://example.test/index.m3u8"] });
    fireEvent.click(screen.getByRole("button", { name: "Watch" }));

    await waitFor(() => expect(document.querySelector(".video-playing")).not.toBeNull());
    expect(screen.queryByRole("button", { name: "Larger player" })).toBeNull();
  });

  describe("native app video clicks", () => {
    it("passes the saved position to the native stream player", () => {
      const postMessage = mockReactNativeWebView();
      const file = videoFile({
        duration: 1800,
        content_length: 1800,
        latest_media_location: { location: 1209, timestamp: "2026-08-29T18:56:02Z" },
      });

      renderFileRow(file);
      fireEvent.click(screen.getByRole("link", { name: "Watch" }));

      expect(JSON.parse(String(postMessage.mock.calls[0]?.[0]))).toMatchObject({
        type: "click",
        payload: { resourceId: file.id, resumeAt: "1209", contentLength: "1800" },
      });
    });

    it("passes the saved position to embedded-video native watch clicks", () => {
      const postMessage = mockReactNativeWebView();
      const file = videoFile({
        duration: 5400,
        content_length: 5400,
        latest_media_location: { location: 3476, timestamp: "2026-08-29T18:25:20Z" },
      });

      renderEmbeddedRow(file, { [file.id]: ["https://example.test/index.m3u8"] });
      fireEvent.click(screen.getByRole("button", { name: "Watch" }));

      expect(JSON.parse(String(postMessage.mock.calls[0]?.[0]))).toMatchObject({
        type: "click",
        payload: { resourceId: file.id, resumeAt: "3476", contentLength: "5400" },
      });
      expect(createPlayer).not.toHaveBeenCalled();
    });

    it.each([3711, null])("restarts near the end with content_length %s", (contentLength) => {
      const postMessage = mockReactNativeWebView();
      const file = videoFile({
        duration: 3711,
        content_length: contentLength,
        latest_media_location: { location: 3690, timestamp: "2026-09-18T18:22:24Z" },
      });

      renderFileRow(file);
      fireEvent.click(screen.getByRole("link", { name: "Watch again" }));

      expect(JSON.parse(String(postMessage.mock.calls[0]?.[0]))).toMatchObject({
        type: "click",
        payload: { resourceId: file.id, resumeAt: "0", contentLength: "3711" },
      });
    });
  });

  describe("the native app audio row", () => {
    const audioFile = (overrides: Partial<FileItem> = {}): FileItem =>
      videoFile({ extension: "MP3", file_name: "Track", duration: 46, ...overrides });

    const dispatchAudioPlayerInfo = (detail: unknown) =>
      act(() => {
        window.dispatchEvent(new CustomEvent("mobile_app_audio_player_info", { detail }));
      });

    it("applies the playback state the native app reports for this file", () => {
      const file = audioFile();
      renderFileRow(file, {}, false, true);
      expect(screen.getByRole("button", { name: "Play" })).toBeTruthy();

      dispatchAudioPlayerInfo({ fileId: file.id, isPlaying: true, latestMediaLocation: "24" });

      expect(screen.getByRole("button", { name: "Pause" })).toBeTruthy();
      expect(screen.getByText("0m 22s left")).toBeTruthy();
    });

    // The native app's payload is not our server's data, so a field of the wrong type is ignored
    // rather than used: a string isPlaying must not flip the row into its playing state.
    it("ignores a payload whose fields have the wrong types", () => {
      const file = audioFile();
      renderFileRow(file, {}, false, true);

      dispatchAudioPlayerInfo({ fileId: file.id, isPlaying: "true", latestMediaLocation: 24 });

      expect(screen.getByRole("button", { name: "Play" })).toBeTruthy();
      expect(screen.queryByRole("button", { name: "Pause" })).toBeNull();
    });

    it("ignores a payload for another file", () => {
      const file = audioFile();
      renderFileRow(file, {}, false, true);

      dispatchAudioPlayerInfo({ fileId: "another-file", isPlaying: true });

      expect(screen.queryByRole("button", { name: "Pause" })).toBeNull();
    });
  });

  describe("the embedded video frame", () => {
    it("uses player metadata in the initial seek, retained callbacks, and completion", async () => {
      const handlers: Record<string, (event?: { position: number }) => void> = {};
      const seek = vi.fn();
      createPlayer.mockImplementationOnce(() => {
        const player = {
          getDuration: () => 3711,
          seek,
          remove: () => undefined,
          on: (name: string, callback: (event?: { position: number }) => void) => {
            handlers[name] = callback;
            return player;
          },
        };
        return Promise.resolve(player);
      });
      const file = videoFile({ latest_media_location: { location: 3690, timestamp: "2026-09-18T18:22:24Z" } });
      renderEmbeddedRow(file, { [file.id]: ["https://example.com/index.m3u8"] });
      fireEvent.click(screen.getByRole("button", { name: "Watch" }));
      await waitFor(() => expect(handlers.play).toBeDefined());
      act(() => handlers.play?.());
      expect(seek).toHaveBeenCalledWith(0);
      act(() => handlers.time?.({ position: 3690 }));
      expect(trackMediaLocationChanged).toHaveBeenLastCalledWith(expect.objectContaining({ location: 3711 }));
      act(() => handlers.complete?.());
      expect(trackMediaLocationChanged).toHaveBeenLastCalledWith(expect.objectContaining({ location: 3711 }));
    });
    it("shapes the pre-play frame to a portrait video's own ratio", () => {
      const { container } = renderEmbeddedRow(videoFile({ width: 1080, height: 1920 }));
      const frame = container.querySelector<HTMLElement>(".preview");

      expect(frame?.style.aspectRatio).toBe("1080 / 1920");
      expect(frame?.style.marginInline).toBe("auto");
    });

    it("leaves the pre-play frame unstyled for a video with no recorded dimensions", () => {
      const { container } = renderEmbeddedRow(videoFile());
      const frame = container.querySelector<HTMLElement>(".preview");

      expect(frame).not.toBeNull();
      expect(frame?.style.aspectRatio).toBe("");
      expect(frame?.style.width).toBe("");
    });

    it("shapes the playing frame to the video's real ratio", async () => {
      const file = videoFile({ width: 1080, height: 1920 });
      const { container } = renderEmbeddedRow(file, { [file.id]: ["https://example.test/index.m3u8"] });

      fireEvent.click(screen.getByRole("button", { name: "Watch" }));

      await waitFor(() => expect(createPlayer).toHaveBeenCalled());
      expect(container.querySelector<HTMLElement>(".preview")?.style.aspectRatio).toBe("1080 / 1920");
    });
  });

  // A player that cannot be set up used to leave the frame blank with no explanation and no way to
  // try again without reloading the page.
  describe("the embedded video frame when the player cannot be set up", () => {
    const failPlayerSetup = () => createPlayer.mockImplementationOnce(() => Promise.reject(new Error("library")));

    it("hands the frame back to the still and says what went wrong", async () => {
      const file = videoFile({ thumbnail_url: "/thumbnail.png" });
      const { container } = renderEmbeddedRow(file, { [file.id]: ["https://example.test/index.m3u8"] });
      failPlayerSetup();

      fireEvent.click(screen.getByRole("button", { name: "Watch" }));

      await waitFor(() => expect(screen.getByRole("alert")).toBeTruthy());
      expect(screen.getByRole("alert").textContent).toBe("The video player could not load. Please try again.");
      // The buyer gets the still back, not an empty frame where the player would have been.
      expect(container.querySelector(`#video-player-${file.id}`)).toBeNull();
      expect(container.querySelector("figure.preview img")).not.toBeNull();
    });

    it("tries again when the buyer asks", async () => {
      const file = videoFile();
      const { container } = renderEmbeddedRow(file, { [file.id]: ["https://example.test/index.m3u8"] });
      failPlayerSetup();

      fireEvent.click(screen.getByRole("button", { name: "Watch" }));
      await waitFor(() => expect(screen.getByRole("button", { name: "Try again" })).toBeTruthy());

      fireEvent.click(screen.getByRole("button", { name: "Try again" }));

      await waitFor(() => expect(container.querySelector(`#video-player-${file.id}`)).not.toBeNull());
      expect(screen.queryByRole("alert")).toBeNull();
      expect(createPlayer).toHaveBeenCalledTimes(2);
    });
  });

  // A stream_only file never renders Download, so a missing stamped copy used to leave the row
  // with nothing clickable at all. Reading signs the unstamped original, so it stays available.
  describe("a file whose stamped copy is missing", () => {
    const stampedPdfFile = (overrides: Partial<FileItem> = {}): FileItem =>
      videoFile({
        extension: "PDF",
        file_name: "Guide.pdf",
        stream_url: null,
        pagelength: 762,
        read_url: "/read/file-1",
        pdf_stamp_enabled: true,
        processing: true,
        ...overrides,
      });

    it("still renders Read", () => {
      renderFileRow(stampedPdfFile());

      expect(screen.getByRole("link", { name: "Read" })).toBeTruthy();
    });

    it("does not offer Send to Kindle until the stamped copy exists", () => {
      renderFileRow(stampedPdfFile({ kindle_data: { email: null, icon_url: "/kindle.png" } }));

      expect(screen.queryByText("Send to Kindle")).toBeNull();
    });
  });
});

describe("FileRow web build label", () => {
  it("says a promoted build's zip is a web build, before the size", () => {
    renderFileRow({
      ...videoFile({
        extension: "ZIP",
        stream_url: null,
        file_size: 2048,
        web_build: { number: 3, status: "live", playable: false },
      }),
    });

    expect(screen.getByText("Web app, version 3")).toBeTruthy();
  });

  it("leaves a file the seller uploaded by hand unlabelled", () => {
    renderFileRow(videoFile({ extension: "ZIP", stream_url: null, file_size: 2048 }));

    expect(screen.queryByText(/Web build/u)).toBeNull();
  });
});

describe("FileRow web build actions", () => {
  const webBuildFile = (overrides: Partial<FileItem> = {}) =>
    videoFile({
      file_name: "Clicker build 1.zip",
      extension: "ZIP",
      stream_url: null,
      download_url: "/download/build-zip",
      web_build: { number: 1, status: "live", playable: true },
      ...overrides,
    });

  const renderWebBuildRow = (
    file: FileItem,
    { purchaseId = "purchase-1", isEmbed = false }: { purchaseId?: string | null; isEmbed?: boolean } = {},
  ) =>
    render(
      <PurchaseInfoProvider value={{ purchaseId, redirectId: "redirect-1", token: "token-1" }}>
        <MediaUrlsProvider value={[{}, () => undefined]}>
          <IsMobileAppViewProvider value={false}>
            <FileRow file={file} playingAudioForId={null} setPlayingAudioForId={() => undefined} isEmbed={isEmbed} />
          </IsMobileAppViewProvider>
        </MediaUrlsProvider>
      </PurchaseInfoProvider>,
    );

  const actionLabels = () => screen.getAllByRole("link").map((link) => link.textContent);
  const actionsClasses = () =>
    Array.from(screen.getByRole("link", { name: "Download" }).parentElement?.classList ?? []);

  // happy-dom follows clicked links by fetching them; these tests only need the click handlers.
  const stopNavigation = (event: Event) => event.preventDefault();

  beforeEach(() => {
    vi.stubGlobal("Routes", { url_redirect_play_path: (token: string) => `/d/${token}/play` });
    vi.mocked(trackUserActionEvent).mockClear();
    document.addEventListener("click", stopNavigation, true);
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    document.removeEventListener("click", stopNavigation, true);
  });

  it.each([
    ["file list", false],
    ["rich content file embed", true],
  ])("puts Play before Download in a %s row and stacks them on phones", (_, isEmbed) => {
    renderWebBuildRow(webBuildFile(), { isEmbed });

    expect(actionLabels()).toEqual(["Play", "Download"]);
    const play = screen.getByRole("link", { name: "Play" });
    expect(play.getAttribute("href")).toBe("/d/token-1/play");
    expect(play.getAttribute("target")).toBe("_blank");
    expect(actionsClasses()).toEqual(expect.arrayContaining(["max-sm:flex-col", "max-sm:items-stretch"]));
  });

  it("offers Play alone when the build cannot be downloaded", () => {
    renderWebBuildRow(webBuildFile({ download_url: null }));

    expect(actionLabels()).toEqual(["Play"]);
  });

  it.each([
    [
      "a build that cannot be played",
      webBuildFile({ web_build: { number: 1, status: "live", playable: false } }),
      "purchase-1",
    ],
    ["a link without a purchase", webBuildFile(), null],
    ["a zip the seller uploaded by hand", webBuildFile({ web_build: null }), "purchase-1"],
  ])("leaves %s with only its inline Download", (_, file, purchaseId) => {
    renderWebBuildRow(file, { purchaseId });

    expect(actionLabels()).toEqual(["Download"]);
    expect(actionsClasses()).not.toContain("max-sm:flex-col");
  });

  it("tracks each action once", () => {
    renderWebBuildRow(webBuildFile());

    fireEvent.click(screen.getByRole("link", { name: "Play" }));
    fireEvent.click(screen.getByRole("link", { name: "Download" }));

    expect(vi.mocked(trackUserActionEvent).mock.calls).toEqual([["play_click"], ["download_click"]]);
  });

  it("keeps Play out of the native app's file handling while Download still goes to it", () => {
    const postMessage = mockReactNativeWebView();
    renderWebBuildRow(webBuildFile());

    fireEvent.click(screen.getByRole("link", { name: "Play" }));
    expect(postMessage).not.toHaveBeenCalled();

    fireEvent.click(screen.getByRole("link", { name: "Download" }));
    expect(JSON.parse(String(postMessage.mock.calls[0]?.[0]))).toMatchObject({
      type: "click",
      payload: { resourceId: "file-1", isDownload: true },
    });
  });
});

describe("the Read button in the mobile app", () => {
  const readInApp = (extension: string) => {
    const postMessage = mockReactNativeWebView();
    renderFileRow(videoFile({ extension, stream_url: null, read_url: "#reader" }));
    fireEvent.click(screen.getByText("Read"));
    return postMessage;
  };

  it("opens an EPUB in the web reader instead of handing it to the app", () => {
    expect(readInApp("EPUB")).not.toHaveBeenCalled();
  });

  it("still hands a PDF to the app's own viewer", () => {
    expect(readInApp("PDF")).toHaveBeenCalledTimes(1);
  });
});
