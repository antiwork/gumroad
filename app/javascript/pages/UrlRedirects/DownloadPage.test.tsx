// @vitest-environment happy-dom
import { act, cleanup, render } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// The page is imported statically rather than with `await import(...)` inside beforeEach. It
// pulls in React and the whole Download component tree, and transforming that graph took
// longer than vitest's 10s default hookTimeout on a loaded CI runner, so every test in the file
// failed with "Hook timed out in 10000ms" even though nothing was actually wrong. A static
// import is charged to the file's own import phase, which has no such deadline. The vi.mock
// calls below still apply, because vitest hoists them above every import. Re-importing per test
// was never needed anyway: the module registry caches it, and the component reads usePage() at
// render time, so swapping the mocked props between tests is enough.
import DownloadPage from "$app/pages/UrlRedirects/DownloadPage";
import { dispatchMediaPlaybackState } from "$app/utils/media_playback";

const mocks = vi.hoisted(() => ({
  usePage: vi.fn(),
  usePoll: vi.fn(),
  WithContent: vi.fn((_props: { has_store_theme?: boolean }) => null),
}));

vi.mock("@inertiajs/react", () => ({
  Head: ({ children }: { children: React.ReactNode }) => <div data-testid="head">{children}</div>,
  usePage: mocks.usePage,
  usePoll: mocks.usePoll,
}));
vi.mock("$app/hooks/useDropbox", () => ({ useDropbox: () => undefined }));
vi.mock("$app/components/DownloadPage/WithContent", () => ({ WithContent: mocks.WithContent }));

// A fixture with the page's prop shape, kept small: one video file inside a rich-content page.
const pageProps = () => ({
  content_unavailability_reason_code: null,
  is_mobile_app_web_view: false,
  terms_page_url: "https://gumroad.com/terms",
  token: "token",
  redirect_id: "redirect-1",
  add_to_library_option: "none",
  purchase: null,
  content: {
    rich_content_pages: [],
    last_content_page_id: null,
    license: null,
    bundle_products: [],
    is_bundle_page: false,
    content_items: [
      {
        type: "file",
        id: "file-1",
        file_name: "Lecture 1",
        description: null,
        extension: "MP4",
        file_size: 1024,
        pagelength: null,
        duration: 5400,
        content_length: 5400,
        download_url: null,
        latest_media_location: null,
        stream_url: null,
        external_link_url: null,
        kindle_data: null,
        read_url: null,
        pdf_stamp_enabled: false,
        processing: false,
        thumbnail_url: null,
      },
    ],
    posts: [],
    video_transcoding_info: null,
    custom_receipt: null,
    discord: null,
    hide_gumroad_app_links: false,
    ios_app_url: "",
    android_app_url: "",
    download_all_button: null,
    community_chat_url: null,
  },
  product_has_third_party_analytics: null,
  seller_analytics: null,
  dropbox_api_key: null,
});

// The page's polls, identified by their interval rather than by call order: keying on
// position would silently start asserting against the wrong poll if a third one were ever added.
const MEDIA_LOCATIONS_POLL_INTERVAL = 10_000;
// The slower poll that takes over during playback. It exists to keep the server's access check
// running (refund, chargeback, rental expiry, revoked access, lapsed membership) while the
// 10-second read is stopped.
const MEDIA_LOCATIONS_HEARTBEAT_INTERVAL = 60_000;

type PollFake = { start: ReturnType<typeof vi.fn>; stop: ReturnType<typeof vi.fn> };

describe("DownloadPage media position polling", () => {
  // One persistent fake per interval. The same object has to come back on every render, or
  // calls made during earlier renders would be lost.
  const pollsByInterval = new Map<number, PollFake>();

  beforeEach(() => {
    pollsByInterval.clear();
    mocks.usePoll.mockImplementation((interval: number) => {
      const existing = pollsByInterval.get(interval);
      if (existing) return existing;
      const poll: PollFake = { start: vi.fn(), stop: vi.fn() };
      pollsByInterval.set(interval, poll);
      return poll;
    });
    mocks.usePage.mockReturnValue({ props: pageProps() });
  });

  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });

  const mediaLocationsPoll = () => pollsByInterval.get(MEDIA_LOCATIONS_POLL_INTERVAL);
  const heartbeatPoll = () => pollsByInterval.get(MEDIA_LOCATIONS_HEARTBEAT_INTERVAL);

  // Guards the lookup above: if the page's poll interval changes, every assertion below would
  // silently be reading an absent poll and passing on optional chaining.
  it("registers a media-positions poll on the expected interval", () => {
    render(<DownloadPage />);

    expect(mediaLocationsPoll()).toBeDefined();
    expect(heartbeatPoll()).toBeDefined();
  });

  it("polls for media positions while nothing is playing", () => {
    render(<DownloadPage />);

    expect(mediaLocationsPoll()?.start).toHaveBeenCalled();
    expect(heartbeatPoll()?.start).not.toHaveBeenCalled();
  });

  it("stops polling for media positions while a video is playing, and resumes when it stops", () => {
    render(<DownloadPage />);
    mediaLocationsPoll()?.start.mockClear();
    mediaLocationsPoll()?.stop.mockClear();

    act(() => {
      dispatchMediaPlaybackState("video-player-file-1", true);
    });
    expect(mediaLocationsPoll()?.stop).toHaveBeenCalled();
    expect(mediaLocationsPoll()?.start).not.toHaveBeenCalled();

    act(() => {
      dispatchMediaPlaybackState("video-player-file-1", false);
    });
    expect(mediaLocationsPoll()?.start).toHaveBeenCalled();
  });

  // The same request re-runs the server's access check, so it can't simply stop for the whole
  // of a long playback session: a refund, chargeback, rental expiry, revoked access, or a
  // membership that lapses mid-session would otherwise go unnoticed until the buyer navigated,
  // while the player's position POSTs check nothing and its video URLs stay valid for hours.
  it("keeps an access-check heartbeat running while a video is playing", () => {
    render(<DownloadPage />);
    heartbeatPoll()?.start.mockClear();
    heartbeatPoll()?.stop.mockClear();

    act(() => {
      dispatchMediaPlaybackState("video-player-file-1", true);
    });
    expect(heartbeatPoll()?.start).toHaveBeenCalled();

    heartbeatPoll()?.start.mockClear();

    act(() => {
      dispatchMediaPlaybackState("video-player-file-1", false);
    });
    // Once the full-rate poll is back it does the access check itself, so the heartbeat stops
    // rather than doubling up.
    expect(heartbeatPoll()?.stop).toHaveBeenCalled();
    expect(heartbeatPoll()?.start).not.toHaveBeenCalled();
  });

  // The heartbeat is only there to cover the paused full-rate poll. With no media files there
  // is no poll to pause, so neither should run.
  it("runs neither poll when the page has no media files", () => {
    const propsWithoutFiles = pageProps();
    propsWithoutFiles.content.content_items = [];
    mocks.usePage.mockReturnValue({ props: propsWithoutFiles });
    pollsByInterval.clear();

    render(<DownloadPage />);

    expect(mediaLocationsPoll()?.start).not.toHaveBeenCalled();
    expect(heartbeatPoll()?.start).not.toHaveBeenCalled();
  });

  // A content page can embed several videos. One of them stopping must not resume the poll
  // while another is still playing.
  it("keeps the poll paused while a second player is still playing", () => {
    render(<DownloadPage />);

    act(() => {
      dispatchMediaPlaybackState("video-player-file-1", true);
      dispatchMediaPlaybackState("video-player-file-2", true);
    });
    mediaLocationsPoll()?.start.mockClear();

    act(() => {
      dispatchMediaPlaybackState("video-player-file-1", false);
    });
    expect(mediaLocationsPoll()?.start).not.toHaveBeenCalled();

    act(() => {
      dispatchMediaPlaybackState("video-player-file-2", false);
    });
    expect(mediaLocationsPoll()?.start).toHaveBeenCalled();
  });

  it("ignores a repeated playing event from the same player", () => {
    render(<DownloadPage />);

    act(() => {
      dispatchMediaPlaybackState("video-player-file-1", true);
    });
    mediaLocationsPoll()?.start.mockClear();

    // The player fires "play" again after a seek or a stall; a duplicate must not double-count the
    // player, or the matching single "pause" would leave the poll paused forever.
    act(() => {
      dispatchMediaPlaybackState("video-player-file-1", true);
      dispatchMediaPlaybackState("video-player-file-1", false);
    });
    expect(mediaLocationsPoll()?.start).toHaveBeenCalled();
  });
});

describe("DownloadPage store theme", () => {
  beforeEach(() => {
    mocks.usePoll.mockReturnValue({ start: vi.fn(), stop: vi.fn() });
  });

  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });

  const hasStoreTheme = () => mocks.WithContent.mock.lastCall?.[0].has_store_theme;

  it("adds the store's styles to the page and tells the content it is themed", () => {
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), custom_styles: ":root{--accent:0 154 73}" } });
    render(<DownloadPage />);

    expect(document.querySelector("style")?.textContent).toBe(":root{--accent:0 154 73}");
    expect(hasStoreTheme()).toBe(true);
  });

  it("adds no styles when the server sends none", () => {
    mocks.usePage.mockReturnValue({ props: { ...pageProps(), custom_styles: null } });
    render(<DownloadPage />);

    expect(document.querySelector("style")).toBeNull();
    expect(hasStoreTheme()).toBe(false);
  });
});
