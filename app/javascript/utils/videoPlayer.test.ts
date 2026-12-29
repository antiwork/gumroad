// @vitest-environment happy-dom
import { afterEach, describe, expect, it, vi } from "vitest";

import { cast as castTo } from "$app/utils/cast";
import { resetCastFramework } from "$app/utils/castSender";
import { createPlayer, type VideoPlayer, type VideoPlayerItem, type VideoPlayerTrack } from "$app/utils/videoPlayer";

const mocks = vi.hoisted(() => {
  type ErrorData = { fatal: boolean; type: string };

  // Stands in for hls.js, which needs the Media Source Extensions happy-dom does not have. Each
  // instance is one stream hls.js would have played.
  class FakeHls {
    static supported = true;
    static failToStart = false;
    // hls.js could not be downloaded: reading the module fails.
    static unavailable = false;
    static readonly instances: FakeHls[] = [];
    static readonly Events = { ERROR: "hlsError", MANIFEST_PARSED: "manifestParsed" };
    static readonly ErrorTypes = { MEDIA_ERROR: "mediaError", NETWORK_ERROR: "networkError" };

    static isSupported() {
      return FakeHls.supported;
    }

    readonly config: unknown;
    readonly loadSource = vi.fn();
    readonly attachMedia = vi.fn();
    readonly destroy = vi.fn();
    readonly recoverMediaError = vi.fn();
    readonly levels = [
      { height: 360, bitrate: 500_000 },
      { height: 720, bitrate: 1_500_000 },
      { height: 1080, bitrate: 3_000_000 },
    ];
    capLevelToPlayerSize = true;
    currentLevel = -1;
    private readonly errorHandlers: ((event: string, data: ErrorData) => void)[] = [];
    private readonly manifestHandlers: (() => void)[] = [];

    constructor(config: unknown) {
      if (FakeHls.failToStart) throw new Error("hls.js could not start");
      this.config = config;
      FakeHls.instances.push(this);
    }

    on(event: string, handler: (event: string, data: ErrorData) => void) {
      if (event === FakeHls.Events.ERROR) this.errorHandlers.push(handler);
      if (event === FakeHls.Events.MANIFEST_PARSED)
        this.manifestHandlers.push(() => handler(event, { fatal: false, type: "" }));
    }

    fail(data: ErrorData) {
      for (const handler of this.errorHandlers) handler(FakeHls.Events.ERROR, data);
    }

    parseManifest() {
      for (const handler of this.manifestHandlers) handler();
    }
  }

  return { FakeHls };
});

vi.mock("hls.js", () => ({
  get default() {
    if (mocks.FakeHls.unavailable) throw new Error("hls.js could not be loaded");
    return mocks.FakeHls;
  },
}));

const MP4 = "https://example.com/files/lesson-1.mp4";
const SECOND_MP4 = "https://example.com/files/lesson-2.mp4";
const HLS = "https://example.com/hls/lesson-1/index.m3u8";
const SMIL = "/r/purchase123/file456/stream.smil";

const SAFARI =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15";
const ANDROID_CHROME =
  "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36";

const tick = () =>
  new Promise<void>((resolve) => {
    setTimeout(resolve, 0);
  });

// Lets the player load hls.js, which it imports when a stream needs it, and set it up.
const settle = async () => {
  await tick();
  await vi.dynamicImportSettled();
  await tick();
};

const fire = (target: EventTarget, type: string) => {
  target.dispatchEvent(new Event(type));
};

const created: VideoPlayer[] = [];

// Sets up a native player in #player. It loads its first item on the next tick, as it is ready
// then, so a test can attach handlers first.
const setUp = async (playlist: VideoPlayerItem[]) => {
  const container =
    document.getElementById("player") ??
    document.body.appendChild(Object.assign(document.createElement("div"), { id: "player" }));
  const player = await createPlayer("player", { playlist, showQualityControl: true });
  created.push(player);
  const video = container.querySelector("video");
  if (!video) throw new Error("The player added no video element");

  // What a browser knows of the media it loaded, which happy-dom keeps to itself.
  const media = { readyState: 0, duration: Number.NaN, ended: false };
  Object.defineProperty(video, "readyState", { configurable: true, get: () => media.readyState });
  Object.defineProperty(video, "duration", { configurable: true, get: () => media.duration });
  Object.defineProperty(video, "ended", { configurable: true, get: () => media.ended });
  return { container, player, video, media };
};

// A browser keeps one live TextTrackList per element. happy-dom builds a new one on each read, so
// the player's "change" listener would be on a list nothing changes.
class LiveTextTrackList extends EventTarget implements TextTrackList {
  [index: number]: TextTrack;
  readonly tracks: TextTrack[] = [];
  onaddtrack = null;
  onchange = null;
  onremovetrack = null;

  get length() {
    return this.tracks.length;
  }

  getTrackById(id: string) {
    return this.tracks.find((track) => track.id === id) ?? null;
  }

  [Symbol.iterator]() {
    return this.tracks[Symbol.iterator]();
  }
}

// happy-dom also gives a <track> a new TextTrack on each read, so the mode the player sets on one
// would be lost.
const keepTrackModes = () => {
  const textTracks = new WeakMap<HTMLTrackElement, TextTrack>();
  const owner = document.createElement("video");
  vi.spyOn(HTMLTrackElement.prototype, "track", "get").mockImplementation(function (this: HTMLTrackElement) {
    const textTrack = textTracks.get(this) ?? owner.addTextTrack("captions", this.label);
    textTracks.set(this, textTrack);
    return textTrack;
  });
};

const serveCaptions = (captions: Record<string, string>) => {
  vi.stubGlobal(
    "fetch",
    vi.fn((url: string) => {
      const body = captions[url];
      return Promise.resolve(body === undefined ? new Response(null, { status: 404 }) : new Response(body));
    }),
  );
};

// Each caption file becomes a Blob URL; this keeps the Blobs to read back.
const captureCaptionBlobs = () => {
  const blobs = new Map<string, Blob>();
  vi.spyOn(URL, "createObjectURL").mockImplementation((blob) => {
    const url = `blob:captions-${blobs.size + 1}`;
    if (blob instanceof Blob) blobs.set(url, blob);
    return url;
  });
  const revokeObjectURL = vi.spyOn(URL, "revokeObjectURL").mockImplementation(() => undefined);
  return { blobs, revokeObjectURL };
};

const addedTracks = (video: HTMLVideoElement) =>
  Array.from(video.querySelectorAll("track"), (track) => ({
    kind: track.kind,
    label: track.label,
    src: track.getAttribute("src"),
    mode: track.track.mode,
  }));

describe("createPlayer", () => {
  afterEach(() => {
    created.splice(0).forEach((player) => player.remove());
    document.body.innerHTML = "";
    sessionStorage.clear();
    localStorage.clear();
    mocks.FakeHls.instances.length = 0;
    mocks.FakeHls.supported = true;
    mocks.FakeHls.failToStart = false;
    mocks.FakeHls.unavailable = false;
    resetCastFramework();
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
  });

  it("plays in the browser's own video element, in a frame of its own", async () => {
    const { container, video } = await setUp([
      { sources: [{ file: MP4 }], image: "https://example.com/poster.jpg", title: "Lesson 1" },
    ]);
    await tick();

    expect(container.getAttributeNames()).toEqual(["id"]);
    expect(video.parentElement?.className).toBe("video-player");
    expect(video.controls).toBe(true);
    expect(video.playsInline).toBe(true);
    expect(video.preload).toBe("metadata");
    // A cast device would fetch the video without the buyer's session.
    expect(video.disableRemotePlayback).toBe(true);
    expect(video.getAttribute("x-webkit-airplay")).toBe("deny");
    expect(video.getAttribute("controlslist")).toBe("nodownload noremoteplayback");
    expect(video.poster).toBe("https://example.com/poster.jpg");
    expect(video.getAttribute("aria-label")).toBe("Lesson 1");
    expect(video.getAttribute("src")).toBe(MP4);
    expect(video.paused).toBe(true);
  });

  it("fails when there is no element to play the video in", async () => {
    await expect(createPlayer("nowhere", { playlist: [] })).rejects.toThrow(
      "There is no element with the id nowhere to play a video in",
    );
  });

  describe("sources", () => {
    it("skips a SMIL document, which no browser plays, for the file it names", async () => {
      const { video } = await setUp([{ sources: [{ file: `${SMIL}?token=abc` }, { file: MP4 }] }]);
      await tick();

      expect(video.getAttribute("src")).toBe(MP4);
    });

    it("plays a stream with hls.js, capped to the player's size, where the browser cannot play HLS", async () => {
      const { video } = await setUp([{ sources: [{ file: HLS }, { file: MP4 }] }]);
      await settle();

      expect(mocks.FakeHls.instances).toHaveLength(1);
      const [hls] = mocks.FakeHls.instances;
      expect(hls?.config).toEqual({ capLevelToPlayerSize: true });
      expect(hls?.loadSource).toHaveBeenCalledWith(HLS);
      expect(hls?.attachMedia).toHaveBeenCalledWith(video);
      expect(video.hasAttribute("src")).toBe(false);
    });

    it("lets the viewer pick an HLS quality and return to automatic selection", async () => {
      const { container } = await setUp([{ sources: [{ file: HLS }] }]);
      await settle();
      const [hls] = mocks.FakeHls.instances;
      const select = container.querySelector<HTMLSelectElement>('select[aria-label="Video quality"]');
      expect(select?.parentElement?.hidden).toBe(true);
      hls?.parseManifest();

      expect(select?.parentElement?.hidden).toBe(false);
      expect(Array.from(select?.options ?? [], (option) => option.textContent)).toEqual([
        "Auto",
        "360p",
        "720p",
        "1080p",
      ]);
      if (!select || !hls) throw new Error("HLS quality control was not set up");
      select.value = "2";
      fire(select, "change");
      expect(hls.currentLevel).toBe(2);
      expect(hls.capLevelToPlayerSize).toBe(false);

      select.value = "-1";
      fire(select, "change");
      expect(hls.currentLevel).toBe(-1);
      expect(hls.capLevelToPlayerSize).toBe(true);
    });

    it("removes the inline size cap while picture-in-picture is open", async () => {
      const { video } = await setUp([{ sources: [{ file: HLS }] }]);
      await settle();
      const [hls] = mocks.FakeHls.instances;
      expect(hls?.capLevelToPlayerSize).toBe(true);

      fire(video, "enterpictureinpicture");
      expect(hls?.capLevelToPlayerSize).toBe(false);
      fire(video, "leavepictureinpicture");
      expect(hls?.capLevelToPlayerSize).toBe(true);
    });

    it("lets Safari play a stream itself", async () => {
      vi.spyOn(HTMLMediaElement.prototype, "canPlayType").mockReturnValue("maybe");
      vi.spyOn(navigator, "userAgent", "get").mockReturnValue(SAFARI);
      vi.stubGlobal("MediaSource", vi.fn());
      const { video } = await setUp([{ sources: [{ file: HLS }, { file: MP4 }] }]);
      await settle();

      expect(video.getAttribute("src")).toBe(HLS);
      expect(mocks.FakeHls.instances).toHaveLength(0);
    });

    it("plays a stream with hls.js in Chrome, which says it may play HLS and then plays less of it", async () => {
      vi.spyOn(HTMLMediaElement.prototype, "canPlayType").mockReturnValue("maybe");
      vi.spyOn(navigator, "userAgent", "get").mockReturnValue(ANDROID_CHROME);
      vi.stubGlobal("MediaSource", vi.fn());
      const { video } = await setUp([{ sources: [{ file: HLS }, { file: MP4 }] }]);
      await settle();

      expect(mocks.FakeHls.instances).toHaveLength(1);
      expect(video.hasAttribute("src")).toBe(false);
    });

    it("lets a browser with no Media Source Extensions, where hls.js cannot run, play a stream itself", async () => {
      vi.spyOn(HTMLMediaElement.prototype, "canPlayType").mockReturnValue("maybe");
      vi.spyOn(navigator, "userAgent", "get").mockReturnValue(ANDROID_CHROME);
      const { video } = await setUp([{ sources: [{ file: HLS }, { file: MP4 }] }]);
      await settle();

      expect(video.getAttribute("src")).toBe(HLS);
      expect(mocks.FakeHls.instances).toHaveLength(0);
    });

    it("plays a stream once hls.js has loaded, when asked to play before", async () => {
      const { player, video } = await setUp([{ sources: [{ file: HLS }, { file: MP4 }] }]);
      const play = vi.spyOn(video, "play");
      player.play();
      expect(play).not.toHaveBeenCalled();
      await settle();

      expect(mocks.FakeHls.instances[0]?.attachMedia).toHaveBeenCalledWith(video);
      expect(play).toHaveBeenCalledOnce();
    });

    it("leaves hls.js out when it loads after the buyer moved on", async () => {
      const { player, video } = await setUp([{ sources: [{ file: HLS }] }, { sources: [{ file: SECOND_MP4 }] }]);
      // hls.js is fetched on first use, so the buyer can pick another item while it loads. Here it
      // loads at once, so the pick comes right after the stream starts.
      player.on("ready", () => {
        player.playlistItem(0);
        player.playlistItem(1);
      });
      await settle();

      expect(mocks.FakeHls.instances).toHaveLength(0);
      expect(video.getAttribute("src")).toBe(SECOND_MP4);
    });

    it("stays on the item the buyer moved on to when hls.js fails to load", async () => {
      mocks.FakeHls.unavailable = true;
      const { player, video } = await setUp([
        { sources: [{ file: HLS }, { file: MP4 }] },
        { sources: [{ file: SECOND_MP4 }] },
      ]);
      player.on("ready", () => {
        player.playlistItem(0);
        player.playlistItem(1);
      });
      await settle();

      expect(video.getAttribute("src")).toBe(SECOND_MP4);
    });

    it("plays the file where hls.js cannot play the stream", async () => {
      mocks.FakeHls.supported = false;
      const { video } = await setUp([{ sources: [{ file: HLS }, { file: MP4 }] }]);
      await settle();

      expect(video.getAttribute("src")).toBe(MP4);
      expect(mocks.FakeHls.instances).toHaveLength(0);
    });

    it("plays the file when hls.js fails to start", async () => {
      mocks.FakeHls.failToStart = true;
      const { video } = await setUp([{ sources: [{ file: HLS }, { file: MP4 }] }]);
      await settle();

      expect(video.getAttribute("src")).toBe(MP4);
    });

    it("goes on with the file, from where the stream was, after the stream fails", async () => {
      const { player, video, media } = await setUp([{ sources: [{ file: HLS }, { file: MP4 }] }]);
      const positionsWhenReady: number[] = [];
      player.on("mediaReady", () => positionsWhenReady.push(video.currentTime));
      await settle();
      const [hls] = mocks.FakeHls.instances;
      void video.play();
      video.currentTime = 42;
      const play = vi.spyOn(video, "play");

      hls?.fail({ fatal: false, type: "networkError" });
      expect(video.hasAttribute("src")).toBe(false);

      hls?.fail({ fatal: true, type: "networkError" });
      expect(hls?.destroy).toHaveBeenCalledOnce();
      expect(video.getAttribute("src")).toBe(MP4);
      expect(play).toHaveBeenCalled();

      // A new source starts at the beginning, until it can be seeked.
      video.currentTime = 0;
      expect(player.getPosition()).toBe(42);
      media.readyState = 1;
      fire(video, "loadedmetadata");
      expect(positionsWhenReady).toEqual([42]);
    });

    it("recovers from one decode error in a stream, and plays the file after a second", async () => {
      const { video } = await setUp([{ sources: [{ file: HLS }, { file: MP4 }] }]);
      await settle();
      const [hls] = mocks.FakeHls.instances;

      hls?.fail({ fatal: true, type: "mediaError" });
      expect(hls?.recoverMediaError).toHaveBeenCalledOnce();
      expect(video.hasAttribute("src")).toBe(false);

      hls?.fail({ fatal: true, type: "mediaError" });
      expect(hls?.recoverMediaError).toHaveBeenCalledOnce();
      expect(video.getAttribute("src")).toBe(MP4);
    });

    it("goes on playing a stream after recovering from a decode error", async () => {
      const { video } = await setUp([{ sources: [{ file: HLS }, { file: MP4 }] }]);
      await settle();
      const [hls] = mocks.FakeHls.instances;
      void video.play();
      // hls.js re-attaches the video to recover, which stops it.
      hls?.recoverMediaError.mockImplementation(() => video.pause());
      const play = vi.spyOn(video, "play");

      hls?.fail({ fatal: true, type: "mediaError" });

      expect(play).toHaveBeenCalledOnce();
      expect(video.paused).toBe(false);
    });

    it("tries the next source when the browser cannot play one", async () => {
      vi.spyOn(HTMLMediaElement.prototype, "canPlayType").mockReturnValue("maybe");
      const { video } = await setUp([{ sources: [{ file: HLS }, { file: MP4 }] }]);
      await tick();
      expect(video.getAttribute("src")).toBe(HLS);

      fire(video, "error");

      expect(video.getAttribute("src")).toBe(MP4);
    });

    it("says the video cannot be played, and reports an error, when no source plays", async () => {
      const { container, player, video } = await setUp([{ sources: [{ file: SMIL }, { file: MP4 }] }]);
      const onError = vi.fn();
      player.on("error", onError);
      await tick();

      fire(video, "error");

      expect(container.querySelector('[role="alert"]')?.textContent).toBe("This video could not be played.");
      expect(onError).toHaveBeenCalledOnce();
      expect(player.getState()).toBe("error");
      expect(video.hasAttribute("src")).toBe(false);
    });
  });

  describe("events", () => {
    it("reports play when playback starts or goes on after a stall, and pause unless the video ended", async () => {
      const { player, video, media } = await setUp([{ sources: [{ file: MP4 }] }]);
      const events: string[] = [];
      player
        .on("play", () => events.push("play"))
        .on("pause", () => events.push("pause"))
        .on("complete", () => events.push("complete"));
      await tick();

      void video.play();
      fire(video, "waiting");
      fire(video, "playing");
      video.pause();
      void video.play();
      // A browser pauses a video that played to its end.
      media.ended = true;
      video.pause();
      fire(video, "ended");

      expect(events).toEqual(["play", "play", "pause", "play", "complete"]);
    });

    it("tells its state", async () => {
      const { player, video, media } = await setUp([{ sources: [{ file: MP4 }] }]);
      await tick();
      expect(player.getState()).toBe("idle");

      void video.play();
      expect(player.getState()).toBe("buffering");
      media.readyState = 4;
      expect(player.getState()).toBe("playing");
      video.pause();
      expect(player.getState()).toBe("paused");
      media.ended = true;
      expect(player.getState()).toBe("complete");
    });

    it("reports the time while the video plays", async () => {
      const { player, video, media } = await setUp([{ sources: [{ file: MP4 }] }]);
      const onTime = vi.fn();
      player.on("time", onTime);
      await tick();
      expect(player.getDuration()).toBe(0);
      media.duration = 60;
      video.currentTime = 5;

      // Seeking a paused video updates the time too: no one watched it.
      fire(video, "timeupdate");
      expect(onTime).not.toHaveBeenCalled();

      void video.play();
      fire(video, "timeupdate");
      expect(onTime).toHaveBeenCalledWith({ position: 5, duration: 60 });
      expect(player.getDuration()).toBe(60);
    });

    it("reports a seek with where it went", async () => {
      const { player, video } = await setUp([{ sources: [{ file: MP4 }] }]);
      const onSeek = vi.fn();
      player.on("seek", onSeek);
      await tick();

      video.currentTime = 30;
      fire(video, "seeking");

      expect(onSeek).toHaveBeenCalledWith({ offset: 30 });
    });

    it("plays the next item when one ends", async () => {
      const { player, video, media } = await setUp([{ sources: [{ file: MP4 }] }, { sources: [{ file: SECOND_MP4 }] }]);
      const completedItems: number[] = [];
      player.on("complete", () => completedItems.push(player.getPlaylistIndex()));
      await tick();
      void video.play();

      media.ended = true;
      video.pause();
      fire(video, "ended");
      media.ended = false;

      expect(completedItems).toEqual([0]);
      expect(player.getPlaylistIndex()).toBe(1);
      expect(video.getAttribute("src")).toBe(SECOND_MP4);
      expect(video.paused).toBe(false);

      fire(video, "ended");
      expect(completedItems).toEqual([0, 1]);
      expect(video.getAttribute("src")).toBe(SECOND_MP4);
    });

    it("applies a seek asked before the video can be seeked, before it is ready to resume", async () => {
      const { player, video, media } = await setUp([{ sources: [{ file: MP4 }] }]);
      const positionsWhenReady: number[] = [];
      player.on("mediaReady", () => positionsWhenReady.push(video.currentTime));
      player.seek(100);
      await tick();
      expect(player.getPosition()).toBe(100);
      expect(video.currentTime).toBe(0);

      media.readyState = 1;
      fire(video, "loadedmetadata");
      expect(positionsWhenReady).toEqual([100]);

      player.seek(20);
      expect(video.currentTime).toBe(20);
    });

    it("drops a seek asked for an item the buyer moved on from", async () => {
      const { player, video, media } = await setUp([{ sources: [{ file: MP4 }] }, { sources: [{ file: SECOND_MP4 }] }]);
      await tick();
      player.seek(100);

      player.playlistItem(1);
      media.readyState = 1;
      fire(video, "loadedmetadata");

      expect(video.currentTime).toBe(0);
    });

    it("is ready before it loads an item, so a handler can play another one", async () => {
      const { player, video } = await setUp([{ sources: [{ file: MP4 }] }, { sources: [{ file: SECOND_MP4 }] }]);
      player.on("ready", () => player.playlistItem(1));
      await tick();

      expect(player.getPlaylistIndex()).toBe(1);
      expect(video.getAttribute("src")).toBe(SECOND_MP4);
      expect(video.paused).toBe(false);
    });
  });

  describe("remove", () => {
    it("takes the player out and goes quiet, keeping the state and position it had", async () => {
      const { container, player, video, media } = await setUp([{ sources: [{ file: MP4 }] }]);
      const onPlay = vi.fn();
      const onPause = vi.fn();
      player.on("play", onPlay).on("pause", onPause);
      await tick();
      media.readyState = 4;
      void video.play();
      video.currentTime = 12;
      onPlay.mockClear();

      player.remove();
      // A browser starts over once the source is gone.
      video.currentTime = 0;
      fire(video, "playing");

      expect(container.querySelector(".video-player")).toBeNull();
      expect(container.getAttributeNames()).toEqual(["id"]);
      expect(video.paused).toBe(true);
      expect(video.hasAttribute("src")).toBe(false);
      expect(onPlay).not.toHaveBeenCalled();
      expect(onPause).not.toHaveBeenCalled();
      // The content editor sets up a new player and resumes from these.
      expect(player.getState()).toBe("playing");
      expect(player.getPosition()).toBe(12);
    });

    it("replaces the player set up before it in the same element", async () => {
      const first = await setUp([{ sources: [{ file: MP4 }] }]);
      const onFirstPlay = vi.fn();
      first.player.on("play", onFirstPlay);
      await tick();
      first.media.readyState = 4;
      void first.video.play();
      first.video.currentTime = 30;
      onFirstPlay.mockClear();

      const second = await setUp([{ sources: [{ file: SECOND_MP4 }] }]);
      await tick();
      fire(first.video, "playing");

      expect(document.querySelectorAll("#player video")).toHaveLength(1);
      expect(second.video.getAttribute("src")).toBe(SECOND_MP4);
      expect(first.player.getState()).toBe("playing");
      expect(first.player.getPosition()).toBe(30);
      expect(onFirstPlay).not.toHaveBeenCalled();
    });
  });

  describe("captions", () => {
    const tracks: VideoPlayerTrack[] = [
      { file: "/captions/en.srt", label: "English", kind: "captions" },
      { file: "/captions/es.vtt", label: "Español", kind: "captions" },
    ];
    const captions = {
      "/captions/en.srt": "1\n00:00:01,000 --> 00:00:02,000\nHello\n",
      "/captions/es.vtt": "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHola\n",
    };

    it("adds each language as WebVTT, showing the one the buyer turned on before", async () => {
      keepTrackModes();
      serveCaptions(captions);
      const { blobs } = captureCaptionBlobs();
      localStorage.setItem("videoPlayer.captionLabel", "Español");
      const { video } = await setUp([{ sources: [{ file: MP4 }], tracks }]);
      await tick();

      await vi.waitFor(() => expect(addedTracks(video)).toHaveLength(2));
      const [english, spanish] = addedTracks(video);
      expect(english).toMatchObject({ kind: "captions", label: "English", mode: "disabled" });
      expect(spanish).toMatchObject({ kind: "captions", label: "Español", mode: "showing" });
      // The content editor plays a subtitle file as the seller uploaded it, often SRT.
      const englishCaptions = blobs.get(english?.src ?? "");
      expect(englishCaptions?.type).toBe("text/vtt");
      expect(await englishCaptions?.text()).toBe(
        "WEBVTT\n\n00:00:01.000 --> 00:00:02.000 align:center position:50%\nHello\n",
      );
    });

    it("keeps the languages that load when another one fails", async () => {
      serveCaptions({ "/captions/es.vtt": captions["/captions/es.vtt"] });
      captureCaptionBlobs();
      const { video } = await setUp([{ sources: [{ file: MP4 }], tracks }]);
      await tick();

      await vi.waitFor(() => expect(addedTracks(video)).toHaveLength(1));
      expect(addedTracks(video)[0]?.label).toBe("Español");
    });

    it("drops captions that arrive after the buyer moved on to another item", async () => {
      let respond: (response: Response) => void = () => undefined;
      vi.stubGlobal(
        "fetch",
        vi.fn(
          () =>
            new Promise<Response>((resolve) => {
              respond = resolve;
            }),
        ),
      );
      const { revokeObjectURL } = captureCaptionBlobs();
      const { player, video } = await setUp([
        { sources: [{ file: MP4 }], tracks: [{ file: "/captions/en.vtt", label: "English", kind: "captions" }] },
        { sources: [{ file: SECOND_MP4 }] },
      ]);
      await tick();

      player.playlistItem(1);
      respond(new Response(captions["/captions/es.vtt"]));

      await vi.waitFor(() => expect(revokeObjectURL).toHaveBeenCalledWith("blob:captions-1"));
      expect(addedTracks(video)).toEqual([]);
    });

    it("lets go of its captions when it is removed", async () => {
      serveCaptions(captions);
      const { revokeObjectURL } = captureCaptionBlobs();
      const { player, video } = await setUp([{ sources: [{ file: MP4 }], tracks }]);
      await tick();
      await vi.waitFor(() => expect(addedTracks(video)).toHaveLength(2));

      player.remove();

      expect(addedTracks(video)).toEqual([]);
      expect(revokeObjectURL.mock.calls.map(([url]) => url).sort()).toEqual(["blob:captions-1", "blob:captions-2"]);
    });

    it("remembers the language the buyer turns on, or that they turned captions off", async () => {
      const textTracks = new LiveTextTrackList();
      vi.spyOn(HTMLMediaElement.prototype, "textTracks", "get").mockReturnValue(textTracks);
      keepTrackModes();
      serveCaptions(captions);
      captureCaptionBlobs();
      const { player, video } = await setUp([
        { sources: [{ file: MP4 }], tracks },
        { sources: [{ file: SECOND_MP4 }] },
      ]);
      await tick();
      await vi.waitFor(() => expect(addedTracks(video)).toHaveLength(2));

      fire(textTracks, "change");
      expect(localStorage.getItem("videoPlayer.captionLabel")).toBe("Off");

      const english = video.querySelector("track")?.track;
      if (english) english.mode = "showing";
      fire(textTracks, "change");
      expect(localStorage.getItem("videoPlayer.captionLabel")).toBe("English");

      // The tracks going with their item is not the buyer's choice.
      player.playlistItem(1);
      fire(textTracks, "change");
      expect(localStorage.getItem("videoPlayer.captionLabel")).toBe("English");
    });

    it("keeps the buyer's language when a caption track of the stream's own turns on", async () => {
      // Safari gives an HLS stream an empty closed-caption track when the playlist does not rule
      // them out, as Gumroad's do not, and can turn it on before the item's captions arrive.
      const textTracks = new LiveTextTrackList();
      vi.spyOn(HTMLMediaElement.prototype, "textTracks", "get").mockReturnValue(textTracks);
      keepTrackModes();
      const responses: (() => void)[] = [];
      vi.stubGlobal(
        "fetch",
        vi.fn(
          (url: keyof typeof captions) =>
            new Promise<Response>((resolve) => {
              responses.push(() => resolve(new Response(captions[url])));
            }),
        ),
      );
      captureCaptionBlobs();
      localStorage.setItem("videoPlayer.captionLabel", "English");
      const { player, video } = await setUp([
        { sources: [{ file: MP4 }], tracks },
        { sources: [{ file: SECOND_MP4 }] },
      ]);
      await tick();
      const streamTrack = document.createElement("video").addTextTrack("captions", "");
      textTracks.tracks.push(streamTrack);

      streamTrack.mode = "showing";
      fire(textTracks, "change");
      responses.forEach((respond) => respond());

      await vi.waitFor(() => expect(addedTracks(video)).toHaveLength(2));
      expect(addedTracks(video).map(({ label, mode }) => [label, mode])).toEqual([
        ["English", "showing"],
        ["Español", "disabled"],
      ]);

      player.playlistItem(1);
      fire(textTracks, "change");
      expect(localStorage.getItem("videoPlayer.captionLabel")).toBe("English");
    });
  });

  it("keeps the browser's menu, with its Save video as, off a file but not off a stream", async () => {
    const { player, video } = await setUp([{ sources: [{ file: MP4 }] }, { sources: [{ file: HLS }] }]);
    await tick();
    const onFile = new Event("contextmenu", { cancelable: true });
    video.dispatchEvent(onFile);

    // Firefox puts a stream's playback speed there.
    player.playlistItem(1);
    await settle();
    const onStream = new Event("contextmenu", { cancelable: true });
    video.dispatchEvent(onStream);

    expect(onFile.defaultPrevented).toBe(true);
    expect(onStream.defaultPrevented).toBe(false);
  });

  describe("casting", () => {
    const CAST_SOURCE_URL = "/r/purchase123/file456/cast_source";
    const CAST_PLAYLIST = "https://gumroad.example/cast/token123/file456/index.m3u8";

    const serveCastSource = (source: { url: string; content_type: string } | null) => {
      const fetchMock = vi.fn(() =>
        Promise.resolve(
          source === null
            ? new Response(null, { status: 404 })
            : new Response(JSON.stringify(source), { headers: { "Content-Type": "application/json" } }),
        ),
      );
      vi.stubGlobal("fetch", fetchMock);
      return fetchMock;
    };

    // Google's sender framework as the gstatic script would leave it, with one device to cast to.
    const installCastFramework = ({ remoteIsPaused = true } = {}) => {
      const remoteSeek = vi.fn();
      const sessionHandlers: ((event: { sessionState: string }) => void)[] = [];
      const remoteHandlers: (() => void)[] = [];
      class MediaInfo {
        contentUrl = "";
        metadata: unknown = null;
        hlsSegmentFormat?: string;
        constructor(
          readonly contentId: string,
          readonly contentType: string,
        ) {}
      }
      class LoadRequest {
        currentTime = 0;
        autoplay = false;
        constructor(readonly media: MediaInfo) {}
      }
      const remotePlayers: FakeRemotePlayer[] = [];
      class FakeRemotePlayer {
        isConnected = true;
        isMediaLoaded = true;
        isPaused = remoteIsPaused;
        currentTime = 0;
        duration = 600;
        constructor() {
          remotePlayers.push(this);
        }
      }
      const session = {
        loadMedia: vi.fn((_request: LoadRequest) => Promise.resolve(undefined)),
        getCastDevice: () => ({ friendlyName: "Living Room TV" }),
      };
      let currentSession: typeof session | null = null;
      const context = {
        setOptions: vi.fn(),
        addEventListener: (_type: string, handler: (event: { sessionState: string }) => void) => {
          sessionHandlers.push(handler);
        },
        removeEventListener: vi.fn(),
        getCurrentSession: () => currentSession,
        endCurrentSession: vi.fn(),
      };
      vi.stubGlobal("chrome", {
        cast: {
          AutoJoinPolicy: { ORIGIN_SCOPED: "origin_scoped" },
          Image: class {
            constructor(readonly url: string) {}
          },
          media: {
            DEFAULT_MEDIA_RECEIVER_APP_ID: "CC1AD845",
            MediaInfo,
            GenericMediaMetadata: class {
              title?: string;
            },
            LoadRequest,
            HlsSegmentFormat: { TS: "ts" },
            HlsVideoSegmentFormat: { MPEG2_TS: "mpeg2_ts" },
          },
        },
      });
      vi.stubGlobal("cast", {
        framework: {
          CastContext: { getInstance: () => context },
          CastContextEventType: { SESSION_STATE_CHANGED: "sessionstatechanged" },
          SessionState: {
            SESSION_STARTED: "SESSION_STARTED",
            SESSION_RESUMED: "SESSION_RESUMED",
            SESSION_ENDED: "SESSION_ENDED",
          },
          RemotePlayer: FakeRemotePlayer,
          RemotePlayerController: class {
            addEventListener(_type: string, handler: () => void) {
              remoteHandlers.push(handler);
            }
            removeEventListener() {}
            seek = remoteSeek;
          },
          RemotePlayerEventType: { ANY_CHANGE: "anyChanged" },
        },
      });
      // The page asks for Google's script, which happy-dom will not run; it "loads" here instead.
      const append = document.head.append.bind(document.head);
      const loadedScripts: string[] = [];
      vi.spyOn(document.head, "append").mockImplementation((...nodes) => {
        const script = nodes.find((node) => node instanceof HTMLScriptElement && node.src.includes("cast_sender.js"));
        if (!(script instanceof HTMLScriptElement)) return append(...nodes);
        loadedScripts.push(script.src);
        setTimeout(
          () =>
            castTo<{ __onGCastApiAvailable?: (isAvailable: boolean) => void }>(window).__onGCastApiAvailable?.(true),
          0,
        );
      });
      return {
        context,
        session,
        loadedScripts,
        remoteSeek,
        remotePlayers,
        startSession: () => {
          currentSession = session;
          sessionHandlers.forEach((handler) => handler({ sessionState: "SESSION_STARTED" }));
        },
        endSession: () => {
          currentSession = null;
          sessionHandlers.forEach((handler) => handler({ sessionState: "SESSION_ENDED" }));
        },
        changeRemote: (change: Partial<FakeRemotePlayer>) => {
          Object.assign(remotePlayers[remotePlayers.length - 1] ?? {}, change);
          remoteHandlers.forEach((handler) => handler());
        },
      };
    };

    it("keeps AirPlay off for an item that has no cast source", async () => {
      vi.stubGlobal("WebKitPlaybackTargetAvailabilityEvent", vi.fn());
      const { video } = await setUp([{ sources: [{ file: MP4 }] }]);
      await tick();

      expect(video.disableRemotePlayback).toBe(true);
      expect(video.getAttribute("x-webkit-airplay")).toBe("deny");
    });

    it("turns AirPlay on in Safari for an item that has a cast source", async () => {
      vi.stubGlobal("WebKitPlaybackTargetAvailabilityEvent", vi.fn());
      const { video } = await setUp([{ sources: [{ file: MP4 }], castSourceUrl: CAST_SOURCE_URL }]);
      await tick();

      expect(video.disableRemotePlayback).toBe(false);
      expect(video.getAttribute("x-webkit-airplay")).toBe("allow");
      expect(video.getAttribute("controlslist")).toBe("nodownload");
    });

    it("moves a Safari stream to its cast source, from the same place, once AirPlay picks a device", async () => {
      vi.spyOn(HTMLMediaElement.prototype, "canPlayType").mockReturnValue("maybe");
      vi.spyOn(navigator, "userAgent", "get").mockReturnValue(SAFARI);
      vi.stubGlobal("MediaSource", vi.fn());
      vi.stubGlobal("WebKitPlaybackTargetAvailabilityEvent", vi.fn());
      const fetchMock = serveCastSource({ url: CAST_PLAYLIST, content_type: "application/x-mpegurl" });
      const { video } = await setUp([{ sources: [{ file: HLS }, { file: MP4 }], castSourceUrl: CAST_SOURCE_URL }]);
      await settle();
      expect(video.getAttribute("src")).toBe(HLS);
      video.currentTime = 42;

      Object.defineProperty(video, "webkitCurrentPlaybackTargetIsWireless", { configurable: true, value: true });
      fire(video, "webkitcurrentplaybacktargetiswirelesschanged");
      await settle();

      expect(fetchMock).toHaveBeenCalledWith(CAST_SOURCE_URL, expect.anything());
      expect(video.getAttribute("src")).toBe(CAST_PLAYLIST);
    });

    it("asks for the cast source once when Safari reports the AirPlay device again after the move", async () => {
      vi.spyOn(HTMLMediaElement.prototype, "canPlayType").mockReturnValue("maybe");
      vi.spyOn(navigator, "userAgent", "get").mockReturnValue(SAFARI);
      vi.stubGlobal("MediaSource", vi.fn());
      vi.stubGlobal("WebKitPlaybackTargetAvailabilityEvent", vi.fn());
      const fetchMock = serveCastSource({ url: CAST_PLAYLIST, content_type: "application/x-mpegurl" });
      const { video } = await setUp([{ sources: [{ file: HLS }, { file: MP4 }], castSourceUrl: CAST_SOURCE_URL }]);
      await settle();

      Object.defineProperty(video, "webkitCurrentPlaybackTargetIsWireless", { configurable: true, value: true });
      fire(video, "webkitcurrentplaybacktargetiswirelesschanged");
      await settle();
      expect(video.getAttribute("src")).toBe(CAST_PLAYLIST);
      fire(video, "webkitcurrentplaybacktargetiswirelesschanged");
      await settle();

      expect(fetchMock).toHaveBeenCalledTimes(1);
      expect(video.getAttribute("src")).toBe(CAST_PLAYLIST);
    });

    it.each(["webkitcurrentplaybacktargetiswirelesschanged", "play"])(
      "gets a new AirPlay link on %s once the one it has is an hour old",
      async (event) => {
        vi.spyOn(HTMLMediaElement.prototype, "canPlayType").mockReturnValue("maybe");
        vi.spyOn(navigator, "userAgent", "get").mockReturnValue(SAFARI);
        vi.stubGlobal("MediaSource", vi.fn());
        vi.stubGlobal("WebKitPlaybackTargetAvailabilityEvent", vi.fn());
        const fetchMock = serveCastSource({ url: CAST_PLAYLIST, content_type: "application/x-mpegurl" });
        const now = vi.spyOn(Date, "now").mockReturnValue(0);
        const { video } = await setUp([{ sources: [{ file: HLS }], castSourceUrl: CAST_SOURCE_URL }]);
        await settle();
        Object.defineProperty(video, "webkitCurrentPlaybackTargetIsWireless", { configurable: true, value: true });
        fire(video, "webkitcurrentplaybacktargetiswirelesschanged");
        await settle();

        now.mockReturnValue(59 * 60 * 1000);
        fire(video, event);
        await settle();
        expect(fetchMock).toHaveBeenCalledTimes(1);

        now.mockReturnValue(60 * 60 * 1000);
        fire(video, event);
        await settle();
        expect(fetchMock).toHaveBeenCalledTimes(2);
        expect(video.getAttribute("src")).toBe(CAST_PLAYLIST);
      },
    );

    it("stays on its own stream when the cast source cannot be had", async () => {
      vi.spyOn(HTMLMediaElement.prototype, "canPlayType").mockReturnValue("maybe");
      vi.spyOn(navigator, "userAgent", "get").mockReturnValue(SAFARI);
      vi.stubGlobal("MediaSource", vi.fn());
      vi.stubGlobal("WebKitPlaybackTargetAvailabilityEvent", vi.fn());
      serveCastSource(null);
      const { video } = await setUp([{ sources: [{ file: HLS }], castSourceUrl: CAST_SOURCE_URL }]);
      await settle();

      Object.defineProperty(video, "webkitCurrentPlaybackTargetIsWireless", { configurable: true, value: true });
      fire(video, "webkitcurrentplaybacktargetiswirelesschanged");
      await settle();

      expect(video.getAttribute("src")).toBe(HLS);
    });

    it("loads no cast framework for an item that has no cast source", async () => {
      const cast = installCastFramework();
      const { container } = await setUp([{ sources: [{ file: MP4 }] }]);
      await settle();

      expect(cast.loadedScripts).toEqual([]);
      expect(container.querySelector("google-cast-launcher")).toBeNull();
    });

    it("plays the item on a Chromecast from where it is, and follows the device", async () => {
      const cast = installCastFramework();
      const fetchMock = serveCastSource({ url: CAST_PLAYLIST, content_type: "application/x-mpegurl" });
      const { container, player, video, media } = await setUp([
        { sources: [{ file: MP4 }], title: "Lesson 1", castSourceUrl: CAST_SOURCE_URL },
      ]);
      await settle();
      media.readyState = 4;
      video.currentTime = 30;
      const plays = vi.fn();
      const times = vi.fn();
      player.on("play", plays);
      player.on("time", times);

      expect(cast.loadedScripts).toHaveLength(1);
      const button = container.querySelector("google-cast-launcher");
      expect(button).not.toBeNull();
      expect(button?.hasAttribute("hidden")).toBe(false);
      button?.dispatchEvent(new MouseEvent("click"));
      cast.startSession();
      await settle();

      expect(fetchMock).toHaveBeenCalledWith(CAST_SOURCE_URL, expect.anything());
      expect(cast.session.loadMedia).toHaveBeenCalledTimes(1);
      const request = cast.session.loadMedia.mock.calls[0]?.[0];
      if (!request) throw new Error("Nothing was loaded on the device");
      expect(request.currentTime).toBe(30);
      expect(request.autoplay).toBe(true);
      expect(request.media.contentUrl).toBe(CAST_PLAYLIST);
      expect(request.media.contentType).toBe("application/x-mpegurl");
      expect(request.media.hlsSegmentFormat).toBe("ts");
      expect(container.querySelector("[role='status']")?.textContent).toBe("Playing on Living Room TV");
      expect(video.paused).toBe(true);

      cast.changeRemote({ isPaused: false, currentTime: 31 });
      expect(plays).toHaveBeenCalledTimes(1);
      expect(times).toHaveBeenLastCalledWith({ position: 31, duration: 600 });
      expect(player.getState()).toBe("playing");
      expect(player.getPosition()).toBe(31);

      cast.changeRemote({ currentTime: 95 });
      cast.endSession();

      expect(container.querySelector("[role='status']")).toBeNull();
      expect(video.currentTime).toBe(95);
    });

    it("reports play once when the device is already playing as the player starts to follow it", async () => {
      const cast = installCastFramework({ remoteIsPaused: false });
      serveCastSource({ url: CAST_PLAYLIST, content_type: "application/x-mpegurl" });
      const { container, player } = await setUp([{ sources: [{ file: MP4 }], castSourceUrl: CAST_SOURCE_URL }]);
      await settle();
      const plays = vi.fn();
      player.on("play", plays);

      container.querySelector("google-cast-launcher")?.dispatchEvent(new MouseEvent("click"));
      cast.startSession();
      await settle();
      cast.changeRemote({ currentTime: 1 });
      cast.changeRemote({ currentTime: 2 });

      expect(plays).toHaveBeenCalledTimes(1);
    });

    it("seeks on the device, not in the video here, while casting", async () => {
      const cast = installCastFramework();
      serveCastSource({ url: CAST_PLAYLIST, content_type: "application/x-mpegurl" });
      const { container, player, video, media } = await setUp([
        { sources: [{ file: MP4 }], castSourceUrl: CAST_SOURCE_URL },
      ]);
      await settle();
      media.readyState = 4;
      const seeks = vi.fn();
      player.on("seek", seeks);

      container.querySelector("google-cast-launcher")?.dispatchEvent(new MouseEvent("click"));
      cast.startSession();
      await settle();
      player.seek(120);

      expect(cast.remotePlayers[0]?.currentTime).toBe(120);
      expect(cast.remoteSeek).toHaveBeenCalledTimes(1);
      expect(video.currentTime).toBe(0);
      expect(seeks).toHaveBeenCalledWith({ offset: 120 });
    });

    it("ends the session and plays on here when the cast source cannot be had", async () => {
      const cast = installCastFramework();
      serveCastSource(null);
      const { container } = await setUp([{ sources: [{ file: MP4 }], castSourceUrl: CAST_SOURCE_URL }]);
      await settle();

      container.querySelector("google-cast-launcher")?.dispatchEvent(new MouseEvent("click"));
      cast.startSession();
      await settle();

      expect(cast.session.loadMedia).not.toHaveBeenCalled();
      expect(cast.context.endCurrentSession).toHaveBeenCalledWith(true);
      expect(container.querySelector("[role='status']")).toBeNull();
    });

    it("casts only from the player whose button was pressed", async () => {
      const cast = installCastFramework();
      serveCastSource({ url: CAST_PLAYLIST, content_type: "application/x-mpegurl" });
      const first = await setUp([{ sources: [{ file: MP4 }], castSourceUrl: CAST_SOURCE_URL }]);
      const secondContainer = document.body.appendChild(Object.assign(document.createElement("div"), { id: "second" }));
      const second = await createPlayer("second", {
        playlist: [{ sources: [{ file: SECOND_MP4 }], castSourceUrl: "/r/purchase123/file789/cast_source" }],
      });
      created.push(second);
      await settle();

      secondContainer.querySelector("google-cast-launcher")?.dispatchEvent(new MouseEvent("click"));
      cast.startSession();
      await settle();

      expect(cast.session.loadMedia).toHaveBeenCalledTimes(1);
      expect(first.container.querySelector("[role='status']")).toBeNull();
      expect(secondContainer.querySelector("[role='status']")).not.toBeNull();
    });
  });
});
