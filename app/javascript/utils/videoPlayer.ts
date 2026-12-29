// The one way the app plays a video: `createPlayer` sets up the browser's own <video> (with hls.js
// where the browser cannot play HLS itself) in the element with the given id, and answers with the
// small interface below, which the six places that embed a video use.
import type Hls from "hls.js";

import { canUseCastFramework, loadCastFramework, type CastFramework, type RemotePlayer } from "$app/utils/castSender";
import { readJson, request } from "$app/utils/request";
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
  // Where to ask for the URL a cast device (Chromecast, AirPlay) plays the item from
  // (UrlRedirectsController#cast_source). The device fetches it without the buyer's session, which
  // the item's own sources need, so an item without this cannot be cast.
  castSourceUrl?: string | undefined;
};

// The player fills the box around its container, which every call site shapes to the video
// (utils/videoFrame.ts).
export type VideoPlayerOptions = {
  playlist: VideoPlayerItem[];
  showQualityControl?: boolean;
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

export const createPlayer = (containerId: string, options: VideoPlayerOptions): Promise<VideoPlayer> =>
  new Promise((resolve) => {
    const container = document.getElementById(containerId);
    if (!container) throw new Error(`There is no element with the id ${containerId} to play a video in`);
    resolve(createNativePlayer(container, options));
  });

// HTMLMediaElement.readyState values.
const HAVE_METADATA = 1;
const HAVE_FUTURE_DATA = 3;

const HLS_MIME_TYPE = "application/vnd.apple.mpegurl";
const UNPLAYABLE_MESSAGE = "This video could not be played.";

// The caption language the buyer last picked, or "Off", kept across videos and visits.
const CAPTION_LABEL_KEY = "videoPlayer.captionLabel";
const CAPTIONS_OFF = "Off";

const pathOf = (file: string) => {
  try {
    return new URL(file, window.location.href).pathname.toLowerCase();
  } catch {
    return "";
  }
};

// The server lists a SMIL document first when a video has no HLS rendition yet (UrlRedirect#smil,
// the review video stream). A browser cannot play one, so the player skips it for the file the SMIL
// names, which is always the next source.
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
    return localStorage.getItem(CAPTION_LABEL_KEY);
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

type CastSource = { url: string; content_type: string };

const fetchCastSource = async (url: string) =>
  readJson<CastSource>(await request({ method: "GET", url, accept: "json" }));

// Safari's AirPlay. Elsewhere the browser's own remote playback (Chrome's cast button) cannot play
// an hls.js stream, so casting there goes through Google's framework instead (utils/castSender.ts).
const hasAirPlay = () => "WebKitPlaybackTargetAvailabilityEvent" in window;

// A page can show many players but cast from one: the one whose cast button was pressed last.
let castingPlayer: VideoPlayer | null = null;

const CASTING_MESSAGE = "Playing on";
// A cast link works for 12 hours (UrlRedirect::CAST_TOKEN_VALID_FOR). AirPlay keeps the one it was
// given, so one this old is fetched again while there is still time for a long film.
const AIRPLAY_LINK_RENEW_AFTER_MS = 60 * 60 * 1000;

const players = new WeakMap<HTMLElement, VideoPlayer>();

const createNativePlayer = (container: HTMLElement, options: VideoPlayerOptions): VideoPlayer => {
  // A second setup in the same element replaces the first player. The content editor sets up again
  // whenever the seller changes a subtitle file.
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
  frame.append(video);
  const qualityControl = document.createElement("label");
  qualityControl.className = "video-quality";
  qualityControl.hidden = true;
  qualityControl.textContent = "Quality ";
  const qualitySelect = document.createElement("select");
  qualitySelect.setAttribute("aria-label", "Video quality");
  qualityControl.append(qualitySelect);
  frame.append(qualityControl);
  container.append(frame);

  // AirPlay hands the stream to a device that fetches it without the buyer's session cookies, which
  // the item's own sources need (UrlRedirectsController#hls_playlist), so it is on only for an item
  // that has a source for such a device.
  const setAirPlayAllowed = (allowed: boolean) => {
    video.disableRemotePlayback = !allowed;
    video.setAttribute("x-webkit-airplay", allowed ? "allow" : "deny");
    video.setAttribute("controlslist", allowed ? "nodownload" : "nodownload noremoteplayback");
  };
  setAirPlayAllowed(false);

  const { playlist } = options;
  let itemIndex = -1;
  let hls: Hls | null = null;
  let inPictureInPicture = false;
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
  // Set while the item plays on a Chromecast; the local video stays paused meanwhile.
  let remote: { player: RemotePlayer; seek: (position: number) => void; stop: () => void } | null = null;
  let castFramework: CastFramework | null = null;
  let castButton: HTMLElement | null = null;
  // When the item moved to its cast source for AirPlay (or set out to); null while it has not.
  let airPlayLinkAt: number | null = null;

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

  const getPosition = () => removedAt?.position ?? remote?.player.currentTime ?? pendingSeek ?? video.currentTime;

  const getState = (): VideoPlayerState => {
    if (removedAt) return removedAt.state;
    if (remote) return remote.player.isPaused ? "paused" : "playing";
    if (failed) return "error";
    if (video.ended) return "complete";
    if (video.paused) return started ? "paused" : "idle";
    return video.readyState < HAVE_FUTURE_DATA ? "buffering" : "playing";
  };

  const playIfWanted = () => {
    // Rejected when the browser blocks playback with sound until the buyer interacts with the page.
    // The controls stay there to start it.
    if (wantsToPlay && hasSource && !remote) video.play().catch(() => undefined);
  };

  const detachSource = () => {
    sourceAttempt += 1;
    onSourceError = null;
    hasSource = false;
    isProgressive = false;
    hls?.destroy();
    hls = null;
    qualityControl.hidden = true;
    qualitySelect.replaceChildren();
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
          // Picture-in-picture has its own larger display area. Keep automatic bandwidth
          // selection, but stop limiting it to the size of the small inline element.
          instance.capLevelToPlayerSize = !inPictureInPicture;
          recoveredMediaError = false;
          instance.on(HlsPlayer.Events.MANIFEST_PARSED, () => {
            if (
              !options.showQualityControl ||
              attempt !== sourceAttempt ||
              hls !== instance ||
              instance.levels.length < 2
            )
              return;
            const option = (label: string, value: string) => {
              const element = document.createElement("option");
              element.textContent = label;
              element.value = value;
              return element;
            };
            qualitySelect.replaceChildren(
              option("Auto", "-1"),
              ...instance.levels.map((level, levelIndex) =>
                option(
                  level.height > 0 ? `${level.height}p` : `${Math.round(level.bitrate / 1000)} kbps`,
                  String(levelIndex),
                ),
              ),
            );
            qualityControl.hidden = false;
          });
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
      // Captions are off unless the buyer turned on that language before.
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

  let castMessage: HTMLElement | null = null;

  const stopRemote = () => {
    if (!remote) return;
    const position = remote.player.currentTime;
    remote.stop();
    remote = null;
    castMessage?.remove();
    castMessage = null;
    if (removedAt) return;
    // The buyer goes on here from where the device was.
    if (video.readyState >= HAVE_METADATA) video.currentTime = position;
    else pendingSeek = position;
  };

  const followRemote = (framework: CastFramework, deviceName: string) => {
    wantsToPlay = false;
    video.pause();
    const { player: remotePlayer, controller } = framework.newRemotePlayer();
    // The local video was just paused, so a device that is already playing still reports "play",
    // which is what records the watch.
    let wasPaused = true;
    const onChange = () => {
      if (remotePlayer.isPaused !== wasPaused) {
        wasPaused = remotePlayer.isPaused;
        emit(wasPaused ? "pause" : "play", undefined);
      }
      if (!remotePlayer.isPaused && remotePlayer.isMediaLoaded) {
        emit("time", { position: remotePlayer.currentTime, duration: remotePlayer.duration });
      }
    };
    controller.addEventListener(framework.ANY_CHANGE, onChange);
    remote = {
      player: remotePlayer,
      seek: (position) => {
        remotePlayer.currentTime = position;
        controller.seek();
        emit("seek", { offset: position });
      },
      stop: () => controller.removeEventListener(framework.ANY_CHANGE, onChange),
    };
    castMessage = document.createElement("p");
    castMessage.setAttribute("role", "status");
    castMessage.textContent = `${CASTING_MESSAGE} ${deviceName}`;
    frame.append(castMessage);
  };

  // Plays the current item on the Chromecast the buyer picked, from where it is here.
  const castItem = async (framework: CastFramework) => {
    const item = playlist[itemIndex];
    const session = framework.context.getCurrentSession();
    if (!item?.castSourceUrl || !session) return;
    const index = itemIndex;
    // The buyer may move on, or the player go, while the source is fetched and the device loads it.
    const isStale = () => removedAt !== null || index !== itemIndex;
    // A new item while casting starts at its beginning; otherwise the device takes over from here.
    const startAt = remote ? 0 : (pendingSeek ?? video.currentTime);
    try {
      const source = await fetchCastSource(item.castSourceUrl);
      if (isStale()) return;
      await session.loadMedia(
        framework.newLoadRequest({
          url: source.url,
          contentType: source.content_type,
          title: item.title,
          image: item.image,
          currentTime: startAt,
        }),
      );
    } catch {
      // The source could not be had (access ended, the network) or the device refused it: stop the
      // session rather than leave the TV on a blank screen, and play here again.
      stopRemote();
      framework.context.endCurrentSession(true);
      return;
    }
    if (isStale() || remote) return;
    followRemote(framework, session.getCastDevice().friendlyName);
  };

  const onSessionState = ({ sessionState }: { sessionState: string }) => {
    if (!castFramework) return;
    if (sessionState === castFramework.SESSION_ENDED) stopRemote();
    else if (sessionState === castFramework.SESSION_STARTED && castingPlayer === player) void castItem(castFramework);
  };

  let castButtonSetUp = false;
  const setUpCastButton = async () => {
    if (castButtonSetUp) return;
    castButtonSetUp = true;
    const framework = await loadCastFramework();
    if (!framework || removedAt) return;
    castFramework = framework;
    // The framework's own button: it shows only while a cast device is on the network, and opens
    // the browser's device picker.
    castButton = document.createElement("google-cast-launcher");
    castButton.title = "Cast";
    castButton.hidden = !playlist[itemIndex]?.castSourceUrl;
    castButton.addEventListener("click", () => {
      castingPlayer = player;
    });
    frame.append(castButton);
    framework.context.addEventListener(framework.SESSION_STATE_CHANGED, onSessionState);
  };

  // AirPlay plays the element's current source on the device, so once the buyer picks one the item
  // moves to its cast source, from the same place, falling back to its own sources if that fails.
  const switchToAirPlaySource = (item: VideoPlayerItem) => {
    const castSourceUrl = item.castSourceUrl;
    // Safari may report the device again once the source changes; switching again would loop. The
    // cast link expires, though, so a tab left open gets a new one.
    const previousLinkAt = airPlayLinkAt;
    const linkIsRecent = previousLinkAt !== null && Date.now() - previousLinkAt < AIRPLAY_LINK_RENEW_AFTER_MS;
    if (!castSourceUrl || isProgressive || linkIsRecent) return;
    airPlayLinkAt = Date.now();
    const index = itemIndex;
    fetchCastSource(castSourceUrl).then(
      (source) => {
        if (removedAt || index !== itemIndex) return;
        if (pendingSeek === null && video.currentTime > 0) pendingSeek = video.currentTime;
        wantsToPlay ||= !video.paused;
        attachSource({ ...item, sources: [{ file: source.url, type: source.content_type }, ...item.sources] }, 0);
      },
      () => {
        if (index === itemIndex) airPlayLinkAt = previousLinkAt;
      },
    );
  };

  const followAirPlay = () => {
    const item = playlist[itemIndex];
    if (item && Reflect.get(video, "webkitCurrentPlaybackTargetIsWireless") === true) switchToAirPlaySource(item);
  };

  const load = (index: number) => {
    const item = playlist[index];
    if (!item || removedAt) return;
    // A seek asked before the first item loads is for that item; one for an earlier item is not.
    if (itemIndex !== -1) pendingSeek = null;
    itemIndex = index;
    started = false;
    failed = false;
    airPlayLinkAt = null;
    message?.remove();
    message = null;
    if (item.image) video.poster = item.image;
    else video.removeAttribute("poster");
    if (item.title) video.setAttribute("aria-label", item.title);
    else video.removeAttribute("aria-label");
    loadCaptions(item.tracks ?? []);
    attachSource(item, 0);

    const castable = Boolean(item.castSourceUrl);
    setAirPlayAllowed(castable && hasAirPlay());
    if (castable && !hasAirPlay() && canUseCastFramework()) void setUpCastButton();
    if (castButton) castButton.hidden = !castable;
    if (remote && castFramework) {
      if (castable) void castItem(castFramework);
      else castFramework.context.endCurrentSession(true);
    }
  };

  const listen = (event: keyof HTMLVideoElementEventMap, listener: () => void) =>
    video.addEventListener(event, listener);

  listen("play", () => {
    started = true;
    wantsToPlay = true;
    // Resuming on AirPlay after a long pause: the device may be left with a link that has expired.
    if (airPlayLinkAt !== null) followAirPlay();
  });
  // The interface's "play" is entering the playing state, which `playing` is, also after a stall.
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
  qualitySelect.addEventListener("change", () => {
    if (!hls) return;
    const level = Number(qualitySelect.value);
    hls.capLevelToPlayerSize = level === -1 && !inPictureInPicture;
    hls.currentLevel = level;
  });
  video.addEventListener("enterpictureinpicture", () => {
    inPictureInPicture = true;
    if (hls) hls.capLevelToPlayerSize = false;
  });
  video.addEventListener("leavepictureinpicture", () => {
    inPictureInPicture = false;
    if (hls && (qualityControl.hidden || qualitySelect.value === "-1")) hls.capLevelToPlayerSize = true;
  });
  video.addEventListener("webkitcurrentplaybacktargetiswirelesschanged", followAirPlay);
  // Keep the browser's menu out of a file's way, as its "Save video as" would download it, but not
  // out of a stream's: that one has nothing to save, and Firefox puts the playback speed there.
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
      if (remote) remote.seek(position);
      else if (video.readyState >= HAVE_METADATA) video.currentTime = position;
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
      // A video already on the TV keeps playing there; this player just stops following it.
      remote?.stop();
      remote = null;
      castFramework?.context.removeEventListener(castFramework.SESSION_STATE_CHANGED, onSessionState);
      if (castingPlayer === player) castingPlayer = null;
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

  // Ready comes after the caller has had the player to attach handlers to. The first item loads
  // after it, unless a handler loaded another one.
  setTimeout(() => {
    if (removedAt) return;
    emit("ready", undefined);
    if (itemIndex === -1) load(0);
  }, 0);

  return player;
};
