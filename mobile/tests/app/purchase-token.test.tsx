import { act, fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import { WEBVIEW_STALL_TIMEOUT_MS } from "@/lib/webview-stall";
import * as Sentry from "@sentry/react-native";
import { Alert as NativeAlert } from "react-native";

const mockUseAuth = jest.fn();
const mockSafeOpenURL = jest.fn();

jest.mock("@/lib/auth-context", () => ({
  useAuth: () => mockUseAuth(),
}));

jest.mock("@/lib/open-url", () => ({
  safeOpenURL: (url: string) => mockSafeOpenURL(url),
}));

const mockRouterPush = jest.fn();
const mockInjectJavaScript = jest.fn();

jest.mock("expo-router", () => ({
  Stack: {
    Screen: () => null,
  },
  useLocalSearchParams: () => ({ token: "test-token", urlRedirectExternalId: "redirect-id" }),
  useRouter: () => ({ push: mockRouterPush }),
}));

jest.mock("@/components/library/purchase-menu", () => ({ PurchaseMenu: () => null }));

jest.mock("expo-file-system", () => ({
  File: { downloadFileAsync: jest.fn() },
  Paths: { cache: "/cache" },
}));

jest.mock("expo-sharing", () => ({
  isAvailableAsync: jest.fn(),
  shareAsync: jest.fn(),
}));

jest.mock("@/components/library/use-purchases", () => ({
  usePurchase: () => mockUsePurchase(),
  fetchPurchaseDetail: jest.fn(),
}));

jest.mock("@/components/library/use-recent-products", () => ({
  useAddRecentPurchase: () => jest.fn(),
}));

const mockPauseAudio = jest.fn();
const mockPlayAudio = jest.fn();
const mockUsePurchase = jest.fn();
let mockPlayerState: { activeResourceId: string | null; isPlaying: boolean } = {
  activeResourceId: null,
  isPlaying: false,
};

jest.mock("@/components/use-audio-player-sync", () => ({
  useAudioPlayerSync: () => ({
    pauseAudio: mockPauseAudio,
    playAudio: mockPlayAudio,
    activeResourceId: mockPlayerState.activeResourceId,
    isPlaying: mockPlayerState.isPlaying,
  }),
}));

jest.mock("@/components/mini-audio-player", () => ({
  MiniAudioPlayer: () => null,
}));

jest.mock("@/modules/pdf-text", () => ({
  startSpeechAudio: jest.fn(async () => {}),
  endSpeechAudio: jest.fn(async () => {}),
  addSpeechAudioLostListener: jest.fn(() => ({ remove: jest.fn() })),
}));

jest.mock("expo-speech", () => ({ speak: jest.fn(), stop: jest.fn(async () => {}) }));

jest.mock("react-native-track-player", () => ({
  __esModule: true,
  default: { pause: jest.fn(async () => {}), addEventListener: jest.fn(() => ({ remove: jest.fn() })) },
  Event: { PlaybackPlayWhenReadyChanged: "playback-play-when-ready-changed" },
}));

jest.mock("@/components/content-page-nav", () => ({
  ContentPageNav: () => null,
}));

jest.mock("@/components/styled", () => {
  const React = require("react");
  const { View } = require("react-native");
  return {
    StyledWebView: React.forwardRef(function MockWebView(props: Record<string, unknown>, ref: unknown) {
      React.useImperativeHandle(ref, () => ({ postMessage: jest.fn(), injectJavaScript: mockInjectJavaScript }));
      return React.createElement(View, { testID: "purchase-webview", ...props });
    }),
  };
});

import DownloadScreen from "@/app/purchase/[token]";

const expectedUrl =
  "https://example.com/d/test-token?display=mobile_app&access_token=test-access-token&mobile_token=test-mobile-token";

const getShouldStart = () =>
  screen.getByTestId("purchase-webview").props.onShouldStartLoadWithRequest as (request: {
    url: string;
    navigationType: string;
    mainDocumentURL?: string;
  }) => boolean;

describe("DownloadScreen", () => {
  beforeEach(() => {
    jest.clearAllMocks();
    mockUseAuth.mockReturnValue({ isLoading: false, accessToken: "test-access-token" });
    mockUsePurchase.mockReturnValue(undefined);
    mockPlayerState = { activeResourceId: null, isPlaying: false };
  });

  it("keeps Gumroad navigation and WebView-internal schemes in the WebView", () => {
    render(<DownloadScreen />);
    const shouldStart = getShouldStart();

    expect(shouldStart({ url: expectedUrl, navigationType: "other" })).toBe(true);
    expect(shouldStart({ url: "https://example.com/library", navigationType: "click" })).toBe(true);
    expect(shouldStart({ url: "about:blank", navigationType: "other" })).toBe(true);
    expect(shouldStart({ url: "https://challenges.cloudflare.com/turnstile", navigationType: "other" })).toBe(true);
    expect(
      shouldStart({ url: "https://cdn.example.test/embed", navigationType: "other", mainDocumentURL: expectedUrl }),
    ).toBe(true);
    expect(mockSafeOpenURL).not.toHaveBeenCalled();
  });

  it("opens a membership page in the browser, where the buyer can pay for another plan", () => {
    render(<DownloadScreen />);
    const membershipUrl = "https://example.com/subscriptions/abc/manage";

    expect(getShouldStart()({ url: membershipUrl, navigationType: "click" })).toBe(false);
    expect(mockSafeOpenURL).toHaveBeenCalledTimes(1);
    expect(mockSafeOpenURL).toHaveBeenCalledWith(membershipUrl);
  });

  it("opens a build's player page in the app's own player screen", () => {
    render(<DownloadScreen />);
    const shouldStart = getShouldStart();

    expect(shouldStart({ url: "https://example.com/d/test-token/play", navigationType: "click" })).toBe(false);
    expect(mockRouterPush).toHaveBeenCalledWith({
      pathname: "/web-build-player",
      params: { token: "test-token", title: "" },
    });
    expect(mockSafeOpenURL).not.toHaveBeenCalled();
  });

  it("takes a build's player page from a new-window link too", () => {
    render(<DownloadScreen />);
    const onOpenWindow = screen.getByTestId("purchase-webview").props.onOpenWindow as (event: {
      nativeEvent: { targetUrl: string };
    }) => void;

    onOpenWindow({ nativeEvent: { targetUrl: "https://example.com/d/test-token/play" } });

    expect(mockRouterPush).toHaveBeenCalledWith({
      pathname: "/web-build-player",
      params: { token: "test-token", title: "" },
    });
    expect(mockSafeOpenURL).not.toHaveBeenCalled();
  });

  it.each([
    ["another Gumroad page", "https://example.com/l/other"],
    ["an external site", "https://example.org/store"],
  ])("opens a new-window link to %s outside the WebView exactly once", (_, targetUrl) => {
    render(<DownloadScreen />);

    fireEvent(screen.getByTestId("purchase-webview"), "openWindow", { nativeEvent: { targetUrl } });

    expect(mockSafeOpenURL).toHaveBeenCalledTimes(1);
    expect(mockSafeOpenURL).toHaveBeenCalledWith(targetUrl);
    expect(mockRouterPush).not.toHaveBeenCalled();
  });

  it.each(["about:blank", "blob:https://example.com/build", "data:text/html,build", "javascript:void(0)"])(
    "ignores a new-window request for the WebView-internal URL %s",
    (targetUrl) => {
      render(<DownloadScreen />);

      fireEvent(screen.getByTestId("purchase-webview"), "openWindow", { nativeEvent: { targetUrl } });

      expect(mockSafeOpenURL).not.toHaveBeenCalled();
      expect(mockRouterPush).not.toHaveBeenCalled();
    },
  );

  it("opens a product of a bundle on a purchase screen of its own", () => {
    render(<DownloadScreen />);

    expect(
      getShouldStart()({
        url: "https://example.com/d/loops?display=mobile_app&url_redirect_external_id=loops-id%3D%3D",
        navigationType: "click",
      }),
    ).toBe(false);
    expect(mockRouterPush).toHaveBeenCalledWith({
      pathname: "/purchase/[token]",
      params: { token: "loops", urlRedirectExternalId: "loops-id==" },
    });
    expect(mockSafeOpenURL).not.toHaveBeenCalled();
  });

  it.each([
    "https://example.com/d/loops",
    "https://example.com/d/test-token?display=mobile_app&url_redirect_external_id=redirect-id",
  ])("keeps %s in the WebView", (url) => {
    render(<DownloadScreen />);

    expect(getShouldStart()({ url, navigationType: "click" })).toBe(true);
    expect(mockRouterPush).not.toHaveBeenCalled();
  });

  it("opens external web links outside the WebView", () => {
    render(<DownloadScreen />);
    const shouldStart = getShouldStart();

    expect(shouldStart({ url: "https://external.example/test", navigationType: "click" })).toBe(false);
    expect(mockSafeOpenURL).toHaveBeenCalledWith("https://external.example/test");
  });

  it("hands non-web scheme navigations to the OS instead of loading them in the WebView", () => {
    render(<DownloadScreen />);
    const shouldStart = getShouldStart();

    expect(shouldStart({ url: "mailto:support@example.com", navigationType: "click" })).toBe(false);
    expect(mockSafeOpenURL).toHaveBeenCalledWith("mailto:support@example.com");

    mockSafeOpenURL.mockClear();
    expect(shouldStart({ url: "intent://pay#Intent;scheme=upi;end", navigationType: "click" })).toBe(false);
    expect(mockSafeOpenURL).toHaveBeenCalledWith("intent://pay#Intent;scheme=upi;end");
  });

  it("lets video in the purchase content play inline and go fullscreen", () => {
    render(<DownloadScreen />);

    expect(screen.getByTestId("purchase-webview").props.incognito).toBe(true);
    expect(screen.getByTestId("purchase-webview").props.sharedCookiesEnabled).toBeUndefined();
    expect(screen.getByTestId("purchase-webview").props.allowsInlineMediaPlayback).toBe(true);
    expect(screen.getByTestId("purchase-webview").props.allowsFullscreenVideo).toBe(true);
  });

  const purchaseWithAudio = {
    purchase_id: "purchase-1",
    url_redirect_external_id: "redirect-1",
    file_data: [
      { id: "ep1", filegroup: "audio", name: "Episode 1", content_length: 223 },
      { id: "ep2", filegroup: "audio", name: "Episode 2", content_length: 223 },
    ],
  };

  const sendAudioTap = async (resourceId: string, claimedIsPlaying: string) => {
    const onMessage = screen.getByTestId("purchase-webview").props.onMessage as (event: {
      nativeEvent: { data: string };
    }) => Promise<void>;
    await onMessage({
      nativeEvent: {
        data: JSON.stringify({
          type: "click",
          payload: { type: "audio", resourceId, isPlaying: claimedIsPlaying, isDownload: false },
        }),
      },
    });
  };

  it("pauses when the tapped audio row is the actively playing track", async () => {
    mockUsePurchase.mockReturnValue(purchaseWithAudio);
    mockPlayerState = { activeResourceId: "ep1", isPlaying: true };
    render(<DownloadScreen />);

    await sendAudioTap("ep1", "true");

    expect(mockPauseAudio).toHaveBeenCalled();
    expect(mockPlayAudio).not.toHaveBeenCalled();
  });

  it("plays the tapped audio row when its stale isPlaying claim does not match the native player", async () => {
    mockUsePurchase.mockReturnValue(purchaseWithAudio);
    mockPlayerState = { activeResourceId: "ep2", isPlaying: true };
    render(<DownloadScreen />);

    await sendAudioTap("ep1", "true");

    expect(mockPauseAudio).not.toHaveBeenCalled();
    expect(mockPlayAudio).toHaveBeenCalledWith(expect.objectContaining({ resourceId: "ep1" }));
  });

  it("plays the tapped audio row when nothing is playing even if the row claims to be playing", async () => {
    mockUsePurchase.mockReturnValue(purchaseWithAudio);
    mockPlayerState = { activeResourceId: "ep1", isPlaying: false };
    render(<DownloadScreen />);

    await sendAudioTap("ep1", "true");

    expect(mockPauseAudio).not.toHaveBeenCalled();
    expect(mockPlayAudio).toHaveBeenCalledWith(expect.objectContaining({ resourceId: "ep1" }));
  });

  describe("reading a PDF", () => {
    const sendPdfReadTap = async (resourceId: string) => {
      const onMessage = screen.getByTestId("purchase-webview").props.onMessage as (event: {
        nativeEvent: { data: string };
      }) => Promise<void>;
      await onMessage({
        nativeEvent: {
          data: JSON.stringify({ type: "click", payload: { resourceId, extension: "PDF", isDownload: false } }),
        },
      });
    };

    const purchaseWithPdf = (file: Record<string, unknown>) => ({
      name: "Book",
      purchase_id: "purchase-1",
      url_redirect_external_id: "redirect-1",
      file_data: [{ id: "pdf1", name: "Book.pdf", filegroup: "document", ...file }],
    });

    it("opens a downloadable PDF in the native viewer", async () => {
      mockUsePurchase.mockReturnValue(
        purchaseWithPdf({ download_url: "https://api.example.com/mobile/url_redirects/download/test-token/pdf1" }),
      );
      render(<DownloadScreen />);

      await sendPdfReadTap("pdf1");

      expect(mockRouterPush).toHaveBeenCalledWith(
        expect.objectContaining({
          pathname: "/pdf-viewer",
          params: expect.objectContaining({ productFileId: "pdf1" }),
        }),
      );
      expect(mockInjectJavaScript).not.toHaveBeenCalled();
    });

    it("opens a stream-only PDF in the web reader inside the purchase WebView", async () => {
      mockUsePurchase.mockReturnValue(purchaseWithPdf({}));
      render(<DownloadScreen />);

      await sendPdfReadTap("pdf1");

      expect(mockRouterPush).not.toHaveBeenCalled();
      expect(mockInjectJavaScript).toHaveBeenCalledWith(
        'window.location.assign("https://example.com/read/test-token/pdf1"); true;',
      );
      expect(getShouldStart()({ url: "https://example.com/read/test-token/pdf1", navigationType: "other" })).toBe(true);
    });
  });

  describe("opening a video", () => {
    const sendVideoTap = async (resourceId: string, resumeAt?: string) => {
      const onMessage = screen.getByTestId("purchase-webview").props.onMessage as (event: {
        nativeEvent: { data: string };
      }) => Promise<void>;
      await onMessage({
        nativeEvent: {
          data: JSON.stringify({ type: "click", payload: { resourceId, resumeAt, isDownload: false } }),
        },
      });
    };

    const purchaseWithVideo = {
      purchase_id: "purchase-1",
      url_redirect_external_id: "redirect-1",
      file_data: [
        {
          id: "vid1",
          filegroup: "video",
          name: "Lesson 1",
          content_length: 1800,
          streaming_url: "mobile/url_redirects/stream/token/vid1",
          latest_media_location: { location: 1209 },
        },
      ],
    };

    it("passes the saved position from the API when the WebView payload omits it", async () => {
      mockUsePurchase.mockReturnValue(purchaseWithVideo);
      render(<DownloadScreen />);

      await sendVideoTap("vid1");

      expect(mockRouterPush).toHaveBeenCalledWith(
        expect.objectContaining({
          pathname: "/video-player",
          params: expect.objectContaining({ initialPosition: 1209, contentLength: 1800 }),
        }),
      );
    });

    it("prefers the saved position over a stale WebView payload", async () => {
      mockUsePurchase.mockReturnValue(purchaseWithVideo);
      render(<DownloadScreen />);

      await sendVideoTap("vid1", "0");

      expect(mockRouterPush).toHaveBeenCalledWith(
        expect.objectContaining({ params: expect.objectContaining({ initialPosition: 1209 }) }),
      );
    });

    it("falls back to the WebView payload when the API has no saved position", async () => {
      mockUsePurchase.mockReturnValue({
        ...purchaseWithVideo,
        file_data: [{ ...purchaseWithVideo.file_data[0], latest_media_location: undefined }],
      });
      render(<DownloadScreen />);

      await sendVideoTap("vid1", "45");

      expect(mockRouterPush).toHaveBeenCalledWith(
        expect.objectContaining({ params: expect.objectContaining({ initialPosition: "45" }) }),
      );
    });
  });

  it("shows the native audio list for every API audio file", async () => {
    mockUsePurchase.mockReturnValue(purchaseWithAudio);
    render(<DownloadScreen />);

    expect(screen.getByTestId("purchase-audio-files")).toBeTruthy();
  });

  it("hides the native audio list when the purchase has no audio files", async () => {
    mockUsePurchase.mockReturnValue({ ...purchaseWithAudio, file_data: [] });
    render(<DownloadScreen />);

    expect(screen.queryByTestId("purchase-audio-files")).toBeNull();
  });

  it("plays an audio file from the native list", async () => {
    mockUsePurchase.mockReturnValue(purchaseWithAudio);
    render(<DownloadScreen />);

    fireEvent.press(screen.getByTestId("purchase-audio-files"));
    fireEvent.press(screen.getByTestId("purchase-audio-file-ep2"));

    expect(mockPlayAudio).toHaveBeenCalledWith(expect.objectContaining({ resourceId: "ep2" }));
  });

  it("reports native audio list playback failures", async () => {
    const error = new Error("Could not start audio");
    const alertSpy = jest.spyOn(NativeAlert, "alert").mockImplementation(() => {});
    mockPlayAudio.mockRejectedValueOnce(error);
    mockUsePurchase.mockReturnValue(purchaseWithAudio);
    render(<DownloadScreen />);

    fireEvent.press(screen.getByTestId("purchase-audio-files"));
    fireEvent.press(screen.getByTestId("purchase-audio-file-ep2"));

    await waitFor(() => expect(Sentry.captureException).toHaveBeenCalledWith(error));
    expect(alertSpy).toHaveBeenCalledWith("Audio Playback Failed", "Could not start audio");
  });

  const purchaseWithMixedFiles = {
    purchase_id: "purchase-1",
    url_redirect_external_id: "redirect-1",
    file_data: [
      { id: "pdf1", filegroup: "pdf", name: "Guide.pdf", content_length: 12 },
      { id: "a1", filegroup: "audio", name: "Intro.mp3", content_length: 223 },
      { id: "a2", filegroup: "audio", name: "Outro.mp3", content_length: 223 },
    ],
  };

  const titlesFor = (call: { tracks: { title?: string }[] }) => call.tracks.map((track) => track.title);

  it("drops the extension in the native audio list and in the player title", async () => {
    mockUsePurchase.mockReturnValue(purchaseWithMixedFiles);
    render(<DownloadScreen />);

    fireEvent.press(screen.getByTestId("purchase-audio-files"));
    expect(screen.getByText("Intro")).toBeTruthy();
    expect(screen.getByText("Outro")).toBeTruthy();

    fireEvent.press(screen.getByTestId("purchase-audio-file-a1"));

    expect(titlesFor(mockPlayAudio.mock.calls[0][0])).toEqual(["Intro", "Outro"]);
  });

  it("keeps the extensions in both places when the shortened names would collide", async () => {
    mockUsePurchase.mockReturnValue({
      ...purchaseWithMixedFiles,
      file_data: [
        { id: "a1", filegroup: "audio", name: "Track.mp3", content_length: 223 },
        { id: "a2", filegroup: "audio", name: "Track.wav", content_length: 223 },
      ],
    });
    render(<DownloadScreen />);

    fireEvent.press(screen.getByTestId("purchase-audio-files"));
    expect(screen.getByText("Track.mp3")).toBeTruthy();
    expect(screen.getByText("Track.wav")).toBeTruthy();

    fireEvent.press(screen.getByTestId("purchase-audio-file-a2"));

    expect(titlesFor(mockPlayAudio.mock.calls[0][0])).toEqual(["Track.mp3", "Track.wav"]);
  });

  it("keeps each title paired with its own file when the purchase also holds non-audio files", async () => {
    mockUsePurchase.mockReturnValue(purchaseWithMixedFiles);
    render(<DownloadScreen />);

    fireEvent.press(screen.getByTestId("purchase-audio-files"));
    fireEvent.press(screen.getByTestId("purchase-audio-file-a2"));

    expect(mockPlayAudio).toHaveBeenCalledWith(
      expect.objectContaining({
        tracks: expect.arrayContaining([
          expect.objectContaining({ resourceId: "a1", title: "Intro" }),
          expect.objectContaining({ resourceId: "a2", title: "Outro" }),
        ]),
      }),
    );
  });

  it("queues a newest-first catalog oldest first while the list keeps the seller's page order", async () => {
    mockUsePurchase.mockReturnValue({
      ...purchaseWithMixedFiles,
      file_data: [
        { id: "a3", filegroup: "audio", name: "Episode 3.mp3", created_at: "2026-03-01T00:00:00.000Z" },
        { id: "a2", filegroup: "audio", name: "Episode 2.mp3", created_at: "2026-02-01T00:00:00.000Z" },
        { id: "a1", filegroup: "audio", name: "Episode 1.mp3", created_at: "2026-01-01T00:00:00.000Z" },
      ],
    });
    render(<DownloadScreen />);

    fireEvent.press(screen.getByTestId("purchase-audio-files"));

    expect(screen.getAllByTestId(/^purchase-audio-file-/).map((node) => node.props.testID)).toEqual([
      "purchase-audio-file-a3",
      "purchase-audio-file-a2",
      "purchase-audio-file-a1",
    ]);

    fireEvent.press(screen.getByTestId("purchase-audio-file-a2"));

    expect(mockPlayAudio).toHaveBeenCalledWith(
      expect.objectContaining({
        resourceId: "a2",
        tracks: [
          expect.objectContaining({ resourceId: "a1", title: "Episode 1" }),
          expect.objectContaining({ resourceId: "a2", title: "Episode 2" }),
          expect.objectContaining({ resourceId: "a3", title: "Episode 3" }),
        ],
      }),
    );
  });

  it("keeps the seller's track order when the purchase lists its audio oldest first", async () => {
    mockUsePurchase.mockReturnValue({
      ...purchaseWithMixedFiles,
      file_data: [
        { id: "a1", filegroup: "audio", name: "Track 1.mp3", created_at: "2026-01-01T00:00:00.000Z" },
        { id: "a2", filegroup: "audio", name: "Track 2.mp3", created_at: "2026-02-01T00:00:00.000Z" },
        { id: "a3", filegroup: "audio", name: "Track 3.mp3", created_at: "2026-03-01T00:00:00.000Z" },
      ],
    });
    render(<DownloadScreen />);

    fireEvent.press(screen.getByTestId("purchase-audio-files"));
    fireEvent.press(screen.getByTestId("purchase-audio-file-a1"));

    expect(titlesFor(mockPlayAudio.mock.calls[0][0])).toEqual(["Track 1", "Track 2", "Track 3"]);
  });
});

describe("DownloadScreen stall recovery", () => {
  beforeEach(() => {
    jest.useFakeTimers();
    jest.clearAllMocks();
    mockUseAuth.mockReturnValue({ isLoading: false, accessToken: "test-access-token" });
    mockUsePurchase.mockReturnValue(undefined);
    mockPlayerState = { activeResourceId: null, isPlaying: false };
  });

  afterEach(() => {
    jest.useRealTimers();
  });

  it("reloads once and then offers a retry when the WebView never finishes loading", () => {
    render(<DownloadScreen />);

    act(() => {
      jest.advanceTimersByTime(WEBVIEW_STALL_TIMEOUT_MS);
    });

    expect(Sentry.captureMessage).toHaveBeenCalledWith(
      "Purchase WebView stalled, reloading once",
      expect.objectContaining({ tags: { screen: "purchase" } }),
    );
    expect(screen.queryByText("This product didn't load")).toBeNull();

    act(() => {
      jest.advanceTimersByTime(WEBVIEW_STALL_TIMEOUT_MS);
    });

    expect(screen.getByText("This product didn't load")).toBeTruthy();
    expect(Sentry.captureMessage).toHaveBeenCalledWith(
      "Purchase WebView stalled after the automatic retry",
      expect.objectContaining({ level: "error" }),
    );
  });

  it("stays quiet when the WebView finishes loading", () => {
    render(<DownloadScreen />);

    fireEvent(screen.getByTestId("purchase-webview"), "load", {
      nativeEvent: { url: expectedUrl },
    });

    act(() => {
      jest.advanceTimersByTime(WEBVIEW_STALL_TIMEOUT_MS * 3);
    });

    expect(screen.queryByText("This product didn't load")).toBeNull();
    expect(Sentry.captureMessage).not.toHaveBeenCalled();
  });

  it("clears the retry panel when the buyer taps Try again", () => {
    render(<DownloadScreen />);

    act(() => {
      jest.advanceTimersByTime(WEBVIEW_STALL_TIMEOUT_MS);
    });
    act(() => {
      jest.advanceTimersByTime(WEBVIEW_STALL_TIMEOUT_MS);
    });
    expect(screen.getByText("This product didn't load")).toBeTruthy();

    fireEvent.press(screen.getByText("Try again"));

    expect(screen.queryByText("This product didn't load")).toBeNull();
  });

  it("treats a load followed by an error as a failed load", () => {
    render(<DownloadScreen />);
    const webView = screen.getByTestId("purchase-webview");
    fireEvent(webView, "load", { nativeEvent: { url: expectedUrl } });
    fireEvent(webView, "error", { nativeEvent: {} });

    act(() => {
      jest.advanceTimersByTime(WEBVIEW_STALL_TIMEOUT_MS);
    });

    expect(Sentry.captureMessage).toHaveBeenCalledWith("Purchase WebView stalled, reloading once", expect.anything());
  });

  it("does not start the watchdog while auth is still loading", () => {
    mockUseAuth.mockReturnValue({ isLoading: true, accessToken: "test-access-token" });
    render(<DownloadScreen />);

    act(() => {
      jest.advanceTimersByTime(WEBVIEW_STALL_TIMEOUT_MS * 3);
    });

    expect(Sentry.captureMessage).not.toHaveBeenCalled();
    expect(screen.queryByText("This product didn't load")).toBeNull();
  });

  it("remounts the WebView on each retry and re-arms the watchdog after Try again", () => {
    render(<DownloadScreen />);
    const first = screen.getByTestId("purchase-webview");

    act(() => {
      jest.advanceTimersByTime(WEBVIEW_STALL_TIMEOUT_MS);
    });
    const second = screen.getByTestId("purchase-webview");
    expect(second).not.toBe(first);

    act(() => {
      jest.advanceTimersByTime(WEBVIEW_STALL_TIMEOUT_MS);
    });
    fireEvent.press(screen.getByText("Try again"));
    const third = screen.getByTestId("purchase-webview");
    expect(third).not.toBe(second);

    act(() => {
      jest.advanceTimersByTime(WEBVIEW_STALL_TIMEOUT_MS);
    });
    expect(Sentry.captureMessage).toHaveBeenLastCalledWith(
      "Purchase WebView stalled, reloading once",
      expect.anything(),
    );
  });

  describe("reading a book aloud", () => {
    const send = (message: object) =>
      act(async () => {
        await screen
          .getByTestId("purchase-webview")
          .props.onMessage({ nativeEvent: { data: JSON.stringify(message) } });
      });
    const openReader = () => send({ type: "epubReaderState", payload: { section: 2, sectionCount: 9 } });

    beforeEach(() => {
      mockUsePurchase.mockReturnValue({
        purchase_id: "purchase-1",
        url_redirect_external_id: "redirect-1",
        file_data: [{ id: "aud1", filegroup: "audio", name: "Chapter one" }],
      });
    });

    it("offers the controls only while the book reader is open", async () => {
      render(<DownloadScreen />);
      expect(screen.queryByLabelText("Read aloud")).toBeNull();
      expect(screen.getByLabelText("1 audio files")).toBeTruthy();

      await openReader();
      expect(screen.getByLabelText("Read aloud")).toBeTruthy();
      expect(screen.queryByLabelText("1 audio files")).toBeNull();

      await send({ type: "epubReaderState", payload: null });
      expect(screen.queryByLabelText("Read aloud")).toBeNull();
      expect(screen.getByLabelText("1 audio files")).toBeTruthy();
    });

    it("removes the controls when the web view loads another page", async () => {
      render(<DownloadScreen />);
      await openReader();
      act(() => screen.getByTestId("purchase-webview").props.onLoadStart());
      expect(screen.queryByLabelText("Read aloud")).toBeNull();
    });

    it("keeps the text of the book out of the logs", async () => {
      const info = jest.spyOn(console, "info").mockImplementation(() => undefined);
      render(<DownloadScreen />);
      await send({
        type: "epubText",
        payload: {
          requestId: "1",
          section: 1,
          blocks: [{ index: 0, offset: 0, text: "Private words" }],
          language: null,
        },
      });
      expect(info).not.toHaveBeenCalled();
      info.mockRestore();
    });
  });
});
