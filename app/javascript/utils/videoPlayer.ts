// The one way the app plays a video: `createPlayer` sets up a player in the element with the given
// id and answers with the small interface below, the part of JW Player's API that the six places
// that embed a video use. Behind it is either the browser's own <video> (with hls.js where the
// browser cannot play HLS itself) or JW Player, picked per visitor by the native_video_player flag
// (utils/videoPlayerSettings.ts). JW Player, its adapter and the flag go away once the native
// player is on for everyone.
import type Hls from "hls.js";

import { createJWPlayer } from "$app/utils/jwPlayer";
import { usesNativeVideoPlayer } from "$app/utils/videoPlayerSettings";
import { toWebVtt } from "$app/utils/webVtt";

export type VideoPlayerSource = { file: string; type?: string | undefined };

export type VideoPlayerTrack = { file: string; label: string; kind: "captions" };

export type VideoPlayerItem = {
  // Tried in order until one plays: an HLS playlist, then the file itself.
  sources: VideoPlayerSource[];
  tracks?: VideoPlayerTrack[] | undefined;
  title?: string | undefined;
  // The poster: the still shown until playback starts.
  image?: string | undefined;
};

// The sizes are JW Player's. The native player ignores them and fills the box around its container,
// which every call site shapes to the video (utils/videoFrame.ts), as the `.jwplayer` rule in
// tailwind.css makes JW Player do.
export type VideoPlayerOptions = {
  playlist: VideoPlayerItem[];
  width?: number | string;
  height?: number | string;
  aspectratio?: string;
};

export type VideoPlayerState = "idle" | "buffering" | "playing" | "paused" | "complete" | "error";

export type VideoPlayerEvents = {
  // Set up, before the first item loads, so a handler can pick another item with `playlistItem`.
  ready: undefined;
  // Playback started, or went on after a pause or a stall.
  play: undefined;
  pause: undefined;
  // None of the item's sources could be played.
  error: undefined;
  // An item played to its end. The next one, if any, starts once the handlers have run.
  complete: undefined;
  // The item's duration is known and it can be seeked: the moment to resume it where the buyer was.
  mediaReady: undefined;
  seek: { offset: number };
  time: { position: number; duration: number };
};

type VideoPlayerEvent = keyof VideoPlayerEvents;
type Handler<E extends VideoPlayerEvent> = (event: VideoPlayerEvents[E]) => void;

export type VideoPlayer = {
  on: <E extends VideoPlayerEvent>(event: E, handler: Handler<E>) => VideoPlayer;
  play: () => void;
  seek: (position: number) => void;
  // In seconds; 0 until the duration is known.
  getDuration: () => number;
  getPosition: () => number;
  getState: () => VideoPlayerState;
  getPlaylistIndex: () => number;
  // Loads that item and plays it.
  playlistItem: (index: number) => void;
  remove: () => void;
};

export const createPlayer = async (containerId: string, options: VideoPlayerOptions): Promise<VideoPlayer> => {
  if (!usesNativeVideoPlayer()) return wrapJWPlayer(await createJWPlayer(containerId, options));

  const container = document.getElementById(containerId);
  if (!container) throw new Error(`There is no element with the id ${containerId} to play a video in`);
  return createNativePlayer(container, options);
};

// HTMLMediaElement.readyState values.
const HAVE_METADATA = 1;
const HAVE_FUTURE_DATA = 3;

const HLS_MIME_TYPE = "application/vnd.apple.mpegurl";
const UNPLAYABLE_MESSAGE = "This video could not be played.";

// The caption language the buyer last picked, or "Off", kept across videos and visits. JW Player
// kept it under its own key, read as a fallback so the switch keeps the choice.
const CAPTION_LABEL_KEY = "videoPlayer.captionLabel";
const JW_PLAYER_CAPTION_LABEL_KEY = "jwplayer.captionLabel";
const CAPTIONS_OFF = "Off";

const pathOf = (file: string) => {
  try {
    return new URL(file, window.location.href).pathname.toLowerCase();
  } catch {
    return "";
  }
};

// The server lists a SMIL document first when a video has no HLS rendition yet (UrlRedirect#smil,
// the review video stream). A browser cannot play one, and JW Player 8 skipped it too, falling back
// to the file the SMIL names, which is always the next source.
const isSmil = ({ file, type }: VideoPlayerSource) => type?.toLowerCase() === "smil" || pathOf(file).endsWith(".smil");

const isHls = ({ file, type }: VideoPlayerSource) => {
  const normalizedType = type?.toLowerCase() ?? "";
  return (
    normalizedType === "hls" ||
    normalizedType === "m3u8" ||
    normalizedType.includes("mpegurl") ||
    pathOf(file).endsWith(".m3u8")
  );
};

// Safari, on every Apple device, plays HLS itself, and better than hls.js does there. So does a
// browser with no Media Source Extensions, where hls.js cannot run at all. Everywhere else hls.js
// does it, even where canPlayType says "maybe": Chrome on Android and Edge answer that and then
// play less of HLS than hls.js does.
const playsHlsNatively = (video: HTMLVideoElement) => {
  if (video.canPlayType(HLS_MIME_TYPE) === "") return false;
  const userAgent = navigator.userAgent;
  const isSafari = userAgent.includes("AppleWebKit") && !/Chrome|Android/u.test(userAgent);
  return isSafari || !("MediaSource" in window || "ManagedMediaSource" in window);
};

const readCaptionLabel = () => {
  try {
    return localStorage.getItem(CAPTION_LABEL_KEY) ?? localStorage.getItem(JW_PLAYER_CAPTION_LABEL_KEY);
  } catch {
    return null;
  }
};

const saveCaptionLabel = (label: string) => {
  try {
    localStorage.setItem(CAPTION_LABEL_KEY, label);
  } catch {
    // Storage can be off (some private modes): the choice then lasts as long as the page.
  }
};

// A <track> reads only WebVTT, from a URL the player can fetch. The buyer's captions come as
// WebVTT already, but the seller's editor plays each subtitle file as uploaded, often SRT, so every
// track is fetched, converted and handed over as a Blob.
const fetchCaptions = async (track: VideoPlayerTrack) => {
  const response = await fetch(track.file);
  if (!response.ok) throw new Error(`Captions request failed with status ${response.status}`);
  return URL.createObjectURL(new Blob([toWebVtt(await response.text())], { type: "text/vtt" }));
};

const players = new WeakMap<HTMLElement, VideoPlayer>();

const createNativePlayer = (container: HTMLElement, options: VideoPlayerOptions): VideoPlayer => {
  // A second setup in the same element replaces the first player, as JW Player's does. The content
  // editor sets up again whenever the seller changes a subtitle file.
  players.get(container)?.remove();

  const listeners: { [E in VideoPlayerEvent]: Handler<E>[] } = {
    ready: [],
    play: [],
    pause: [],
    error: [],
    complete: [],
    mediaReady: [],
    seek: [],
    time: [],
  };

  // The element itself is the caller's (often React's), so the player keeps to a frame of its own
  // inside it and leaves its attributes alone.
  const frame = document.createElement("div");
  frame.className = "video-player";
  const video = document.createElement("video");
  video.controls = true;
  video.playsInline = true;
  video.preload = "metadata";
  // Casting and AirPlay hand the stream to a device that fetches it without the buyer's session, so
  // a purchased video would never play there (see the note in utils/jwPlayer.ts).
  video.disableRemotePlayback = true;
  video.setAttribute("x-webkit-airplay", "deny");
  video.setAttribute("controlslist", "nodownload noremoteplayback");
  frame.append(video);
  container.append(frame);

  const { playlist } = options;
  let itemIndex = -1;
  let hls: Hls | null = null;
  let recoveredMediaError = false;
  let hasSource = false;
  let isProgressive = false;
  let onSourceError: (() => void) | null = null;
  // Each source attempt and each caption load gets a number, so work that finishes after the player
  // moved on or was removed (an hls.js download, a captions request) can tell it is stale.
  let sourceAttempt = 0;
  let captionsLoad = 0;
  let captionUrls: string[] = [];
  let message: HTMLElement | null = null;
  // Where to start the item once it can be seeked, for a seek asked before that.
  let pendingSeek: number | null = null;
  // Whether the item should play once a source is attached: `play` and `playlistItem` can come
  // before that, and a fallback to the next source keeps it.
  let wantsToPlay = false;
  let started = false;
  let failed = false;
  let removedAt: { state: VideoPlayerState; position: number } | null = null;

  const emit = <E extends VideoPlayerEvent>(event: E, payload: VideoPlayerEvents[E]) => {
    if (removedAt) return;
    for (const handler of [...listeners[event]]) {
      try {
        handler(payload);
      } catch (error) {
        // One failing handler must not stop the others or the player; report it as uncaught.
        setTimeout(() => {
          throw error;
        }, 0);
      }
    }
  };

  const getDuration = () => (Number.isFinite(video.duration) ? video.duration : 0);

  const getPosition = () => removedAt?.position ?? pendingSeek ?? video.currentTime;

  const getState = (): VideoPlayerState => {
    if (removedAt) return removedAt.state;
    if (failed) return "error";
    if (video.ended) return "complete";
    if (video.paused) return started ? "paused" : "idle";
    return video.readyState < HAVE_FUTURE_DATA ? "buffering" : "playing";
  };

  const playIfWanted = () => {
    // Rejected when the browser blocks playback with sound until the buyer interacts with the page,
    // as JW Player's was. The controls stay there to start it.
    if (wantsToPlay && hasSource) video.play().catch(() => undefined);
  };

  const detachSource = () => {
    sourceAttempt += 1;
    onSourceError = null;
    hasSource = false;
    isProgressive = false;
    hls?.destroy();
    hls = null;
    // An empty `src` is itself an error; removing the attribute and reloading stops the download.
    if (video.hasAttribute("src")) {
      video.removeAttribute("src");
      video.load();
    }
  };

  const showUnplayable = () => {
    failed = true;
    wantsToPlay = false;
    detachSource();
    message = document.createElement("p");
    message.setAttribute("role", "alert");
    message.textContent = UNPLAYABLE_MESSAGE;
    frame.append(message);
    emit("error", undefined);
  };

  const attachSource = (item: VideoPlayerItem, from: number): void => {
    detachSource();
    const index = item.sources.findIndex((source, sourceIndex) => sourceIndex >= from && !isSmil(source));
    const source = item.sources[index];
    if (!source) {
      showUnplayable();
      return;
    }

    const attempt = sourceAttempt;
    // The next source starts where this one was and plays if this one was playing.
    const fallBack = () => {
      if (attempt !== sourceAttempt) return;
      if (pendingSeek === null && video.currentTime > 0) pendingSeek = video.currentTime;
      wantsToPlay ||= !video.paused;
      attachSource(item, index + 1);
    };

    if (isHls(source) && !playsHlsNatively(video)) {
      import("hls.js")
        .then(({ default: HlsPlayer }) => {
          if (attempt !== sourceAttempt) return;
          if (!HlsPlayer.isSupported()) {
            fallBack();
            return;
          }
          const instance = new HlsPlayer({ capLevelToPlayerSize: true });
          hls = instance;
          recoveredMediaError = false;
          instance.on(HlsPlayer.Events.ERROR, (_event, data) => {
            if (!data.fatal || attempt !== sourceAttempt) return;
            // A decode error often clears by re-creating the media buffers once; anything else, or
            // a second one, means this source will not play.
            if (data.type === HlsPlayer.ErrorTypes.MEDIA_ERROR && !recoveredMediaError) {
              recoveredMediaError = true;
              const wasPlaying = wantsToPlay || !video.paused;
              instance.recoverMediaError();
              wantsToPlay = wasPlaying;
              playIfWanted();
              return;
            }
            fallBack();
          });
          instance.loadSource(source.file);
          instance.attachMedia(video);
          hasSource = true;
          playIfWanted();
        })
        // hls.js could not be downloaded (offline, a deploy replaced the chunk) or set up.
        .catch(fallBack);
      return;
    }

    // hls.js watches the element's errors itself and reports the fatal ones above, so this handler
    // is for a source the browser plays on its own.
    onSourceError = fallBack;
    isProgressive = !isHls(source);
    video.src = source.file;
    hasSource = true;
    playIfWanted();
  };

  const clearCaptions = () => {
    captionsLoad += 1;
    video.querySelectorAll("track").forEach((track) => track.remove());
    captionUrls.forEach((url) => URL.revokeObjectURL(url));
    captionUrls = [];
  };

  const loadCaptions = (tracks: VideoPlayerTrack[]) => {
    clearCaptions();
    if (tracks.length === 0) return;
    const thisLoad = captionsLoad;
    void Promise.allSettled(tracks.map(fetchCaptions)).then((results) => {
      const urls = results.flatMap((result) => (result.status === "fulfilled" ? [result.value] : []));
      if (thisLoad !== captionsLoad) {
        urls.forEach((url) => URL.revokeObjectURL(url));
        return;
      }
      captionUrls = urls;
      // Captions are off unless the buyer turned on that language before, as in JW Player.
      let label = readCaptionLabel();
      results.forEach((result, trackIndex) => {
        const track = tracks[trackIndex];
        if (result.status !== "fulfilled" || !track) return;
        const element = document.createElement("track");
        element.kind = track.kind;
        element.label = track.label;
        element.src = result.value;
        video.append(element);
        if (label !== track.label) return;
        element.track.mode = "showing";
        label = null;
      });
    });
  };

  const load = (index: number) => {
    const item = playlist[index];
    if (!item || removedAt) return;
    // A seek asked before the first item loads is for that item; one for an earlier item is not.
    if (itemIndex !== -1) pendingSeek = null;
    itemIndex = index;
    started = false;
    failed = false;
    message?.remove();
    message = null;
    if (item.image) video.poster = item.image;
    else video.removeAttribute("poster");
    if (item.title) video.setAttribute("aria-label", item.title);
    else video.removeAttribute("aria-label");
    loadCaptions(item.tracks ?? []);
    attachSource(item, 0);
  };

  const listen = (event: keyof HTMLVideoElementEventMap, listener: () => void) =>
    video.addEventListener(event, listener);

  listen("play", () => {
    started = true;
    wantsToPlay = true;
  });
  // JW Player's "play" is entering the playing state, which `playing` is, also after a stall.
  listen("playing", () => emit("play", undefined));
  listen("pause", () => {
    wantsToPlay = false;
    // The browser pauses at the end too; that is "complete".
    if (!video.ended) emit("pause", undefined);
  });
  listen("seeking", () => emit("seek", { offset: video.currentTime }));
  listen("timeupdate", () => {
    if (!video.paused) emit("time", { position: video.currentTime, duration: getDuration() });
  });
  listen("loadedmetadata", () => {
    if (pendingSeek !== null) {
      const position = pendingSeek;
      pendingSeek = null;
      if (position > 0) video.currentTime = position;
    }
    emit("mediaReady", undefined);
  });
  listen("ended", () => {
    emit("complete", undefined);
    if (removedAt || itemIndex + 1 >= playlist.length) return;
    wantsToPlay = true;
    load(itemIndex + 1);
  });
  listen("error", () => onSourceError?.());
  // JW Player put its own menu here. Keep the browser's out of a file's way, as its "Save video as"
  // would download it, but not out of a stream's: that one has nothing to save, and Firefox puts
  // the playback speed there.
  video.addEventListener("contextmenu", (event) => {
    if (isProgressive) event.preventDefault();
  });
  video.textTracks.addEventListener("change", () => {
    // Only the item's own tracks are the buyer's choice. Safari gives an HLS stream an empty track
    // of its own, for closed captions the playlist does not rule out, and may turn it on before the
    // item's captions load. Removing an item's tracks is not a choice either.
    const tracks = Array.from(video.querySelectorAll("track"), (element) => element.track);
    if (tracks.length === 0) return;
    saveCaptionLabel(tracks.find((track) => track.mode === "showing")?.label ?? CAPTIONS_OFF);
  });

  const player: VideoPlayer = {
    on: (event, handler) => {
      listeners[event].push(handler);
      return player;
    },
    play: () => {
      wantsToPlay = true;
      playIfWanted();
    },
    seek: (position) => {
      if (video.readyState >= HAVE_METADATA) video.currentTime = position;
      else pendingSeek = position;
    },
    getDuration,
    getPosition,
    getState,
    getPlaylistIndex: () => Math.max(itemIndex, 0),
    playlistItem: (index) => {
      if (playlist.length === 0) return;
      wantsToPlay = true;
      load(Math.min(Math.max(Math.trunc(index), 0), playlist.length - 1));
    },
    remove: () => {
      if (removedAt) return;
      removedAt = { state: getState(), position: getPosition() };
      wantsToPlay = false;
      video.pause();
      detachSource();
      clearCaptions();
      frame.remove();
      for (const handlers of Object.values(listeners)) handlers.length = 0;
      if (players.get(container) === player) players.delete(container);
    },
  };
  players.set(container, player);

  // Ready comes after the caller has had the player to attach handlers to, like JW Player's. The
  // first item loads after it, unless a handler loaded another one.
  setTimeout(() => {
    if (removedAt) return;
    emit("ready", undefined);
    if (itemIndex === -1) load(0);
  }, 0);

  return player;
};

// JW Player's events in the shape of the ones above. Its "visualQuality" comes when the first frame
// of a quality is shown, which is when the call sites resumed a video.
const jwPlayerSubscriptions: {
  [E in VideoPlayerEvent]: (player: jwplayer.JWPlayer, handler: Handler<E>) => void;
} = {
  ready: (player, handler) => player.on("ready", () => handler(undefined)),
  play: (player, handler) => player.on("play", () => handler(undefined)),
  pause: (player, handler) => player.on("pause", () => handler(undefined)),
  error: (player, handler) => player.on("error", () => handler(undefined)),
  complete: (player, handler) => player.on("complete", () => handler(undefined)),
  mediaReady: (player, handler) => player.on("visualQuality", () => handler(undefined)),
  seek: (player, handler) => player.on("seek", ({ offset }) => handler({ offset })),
  time: (player, handler) => player.on("time", ({ position, duration }) => handler({ position, duration })),
};

const wrapJWPlayer = (player: jwplayer.JWPlayer): VideoPlayer => {
  const wrapper: VideoPlayer = {
    on: (event, handler) => {
      jwPlayerSubscriptions[event](player, handler);
      return wrapper;
    },
    play: () => {
      player.play();
    },
    seek: (position) => {
      player.seek(position);
    },
    getDuration: () => player.getDuration(),
    getPosition: () => player.getPosition(),
    getState: () => player.getState(),
    getPlaylistIndex: () => player.getPlaylistIndex(),
    playlistItem: (index) => {
      player.playlistItem(index);
    },
    remove: () => {
      player.remove();
    },
  };
  return wrapper;
};
