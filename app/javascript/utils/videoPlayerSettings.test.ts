// @vitest-environment happy-dom
import { afterEach, describe, expect, it, vi } from "vitest";

// The flag lives in the module, so each test starts from a fresh copy of it.
const loadSettings = async () => {
  vi.resetModules();
  return import("$app/utils/videoPlayerSettings");
};

const visit = (search: string) => window.history.replaceState(null, "", `/library${search}`);

describe("usesNativeVideoPlayer", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
    sessionStorage.clear();
    visit("");
  });

  it("follows the native_video_player flag the server shares", async () => {
    const { syncVideoPlayerFlag, usesNativeVideoPlayer } = await loadSettings();
    expect(usesNativeVideoPlayer()).toBe(false);

    syncVideoPlayerFlag({ native_video_player: true });
    expect(usesNativeVideoPlayer()).toBe(true);

    syncVideoPlayerFlag({ native_video_player: false });
    expect(usesNativeVideoPlayer()).toBe(false);
  });

  it("keeps the flag it has when a response shares none", async () => {
    const { syncVideoPlayerFlag, usesNativeVideoPlayer } = await loadSettings();
    syncVideoPlayerFlag({ native_video_player: true });

    syncVideoPlayerFlag(null);
    syncVideoPlayerFlag(undefined);
    syncVideoPlayerFlag({});

    expect(usesNativeVideoPlayer()).toBe(true);
  });

  it("picks the native player for the rest of the visit with ?video_player=native", async () => {
    const { usesNativeVideoPlayer } = await loadSettings();
    visit("?video_player=native");

    expect(usesNativeVideoPlayer()).toBe(true);
    expect(sessionStorage.getItem("video_player")).toBe("native");

    visit("?page=2");
    expect(usesNativeVideoPlayer()).toBe(true);
  });

  it("picks JW Player with ?video_player=jwplayer even when the flag is on", async () => {
    const { syncVideoPlayerFlag, usesNativeVideoPlayer } = await loadSettings();
    syncVideoPlayerFlag({ native_video_player: true });
    visit("?video_player=jwplayer");

    expect(usesNativeVideoPlayer()).toBe(false);

    visit("");
    expect(usesNativeVideoPlayer()).toBe(false);
  });

  it("ignores an override it does not know", async () => {
    const { syncVideoPlayerFlag, usesNativeVideoPlayer } = await loadSettings();
    syncVideoPlayerFlag({ native_video_player: true });
    sessionStorage.setItem("video_player", "flash");
    visit("?video_player=quicktime");

    expect(usesNativeVideoPlayer()).toBe(true);
    expect(sessionStorage.getItem("video_player")).toBe("flash");
  });

  it("still takes the override from the address when storage is off", async () => {
    const { syncVideoPlayerFlag, usesNativeVideoPlayer } = await loadSettings();
    syncVideoPlayerFlag({ native_video_player: true });
    const refuse = () => {
      throw new DOMException("The operation is insecure.", "SecurityError");
    };
    vi.stubGlobal("sessionStorage", { getItem: refuse, setItem: refuse });

    visit("?video_player=jwplayer");
    expect(usesNativeVideoPlayer()).toBe(false);

    visit("");
    expect(usesNativeVideoPlayer()).toBe(true);
  });
});
