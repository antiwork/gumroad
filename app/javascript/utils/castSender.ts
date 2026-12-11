// Google's Cast sender framework, which lets a page play a video on a Chromecast or a TV with
// Chromecast built in. Chrome and Edge give pages the framework; other browsers cannot cast this way
// (Safari has AirPlay, which the player handles itself). The script is Google's own and loads only
// when a video that can be cast is on the page.
//
// The types below are the small part of the framework the player uses
// (https://developers.google.com/cast/docs/reference/web_sender).

import { cast as typed } from "$app/utils/cast";

const SENDER_SCRIPT_URL = "https://www.gstatic.com/cv/js/sender/v1/cast_sender.js?loadCastFramework=1";

type CastImage = { url: string };

type GenericMediaMetadata = { title?: string; images?: CastImage[] };

type MediaInfo = {
  contentUrl: string;
  metadata: GenericMediaMetadata | null;
  hlsSegmentFormat?: string;
  hlsVideoSegmentFormat?: string;
};

type LoadRequest = { currentTime: number; autoplay: boolean };

export type CastSession = {
  loadMedia: (request: LoadRequest) => Promise<string | undefined>;
  getCastDevice: () => { friendlyName: string };
};

type SessionStateEvent = { sessionState: string };

type CastContext = {
  setOptions: (options: { receiverApplicationId: string; autoJoinPolicy: string }) => void;
  addEventListener: (type: string, handler: (event: SessionStateEvent) => void) => void;
  removeEventListener: (type: string, handler: (event: SessionStateEvent) => void) => void;
  getCurrentSession: () => CastSession | null;
  endCurrentSession: (stopCasting: boolean) => void;
};

export type RemotePlayer = {
  isConnected: boolean;
  isMediaLoaded: boolean;
  isPaused: boolean;
  currentTime: number;
  duration: number;
};

type RemotePlayerController = {
  // Moves the device to the `currentTime` set on the remote player.
  seek: () => void;
  addEventListener: (type: string, handler: () => void) => void;
  removeEventListener: (type: string, handler: () => void) => void;
};

export type CastFramework = {
  context: CastContext;
  newRemotePlayer: () => { player: RemotePlayer; controller: RemotePlayerController };
  newLoadRequest: (options: {
    url: string;
    contentType: string;
    title?: string | undefined;
    image?: string | undefined;
    currentTime: number;
  }) => LoadRequest;
  SESSION_STATE_CHANGED: string;
  SESSION_STARTED: string;
  SESSION_RESUMED: string;
  SESSION_ENDED: string;
  ANY_CHANGE: string;
};

type CastGlobals = {
  cast?: {
    framework: {
      CastContext: { getInstance: () => CastContext };
      CastContextEventType: { SESSION_STATE_CHANGED: string };
      SessionState: { SESSION_STARTED: string; SESSION_RESUMED: string; SESSION_ENDED: string };
      RemotePlayer: new () => RemotePlayer;
      RemotePlayerController: new (player: RemotePlayer) => RemotePlayerController;
      RemotePlayerEventType: { ANY_CHANGE: string };
    };
  };
  chrome?: {
    cast?: {
      AutoJoinPolicy: { ORIGIN_SCOPED: string };
      Image: new (url: string) => CastImage;
      media: {
        DEFAULT_MEDIA_RECEIVER_APP_ID: string;
        MediaInfo: new (contentId: string, contentType: string) => MediaInfo;
        GenericMediaMetadata: new () => GenericMediaMetadata;
        LoadRequest: new (mediaInfo: MediaInfo) => LoadRequest;
        HlsSegmentFormat: { TS: string };
        HlsVideoSegmentFormat: { MPEG2_TS: string };
      };
    };
  };
  __onGCastApiAvailable?: (isAvailable: boolean) => void;
};

const globals = () => typed<CastGlobals>(window);

// Chromium browsers are the ones the sender framework works in. On iOS every browser is Safari
// underneath and casts with AirPlay instead.
export const canUseCastFramework = () => "chrome" in window && !/iPad|iPhone|iPod/u.test(navigator.userAgent);

let framework: Promise<CastFramework | null> | null = null;

const createFramework = (): CastFramework | null => {
  const { cast, chrome } = globals();
  const media = chrome?.cast?.media;
  if (!cast || !chrome?.cast || !media) return null;
  const context = cast.framework.CastContext.getInstance();
  context.setOptions({
    receiverApplicationId: media.DEFAULT_MEDIA_RECEIVER_APP_ID,
    autoJoinPolicy: chrome.cast.AutoJoinPolicy.ORIGIN_SCOPED,
  });
  const castApi = chrome.cast;
  return {
    context,
    newRemotePlayer: () => {
      const player = new cast.framework.RemotePlayer();
      return { player, controller: new cast.framework.RemotePlayerController(player) };
    },
    newLoadRequest: ({ url, contentType, title, image, currentTime }) => {
      const mediaInfo = new media.MediaInfo(url, contentType);
      mediaInfo.contentUrl = url;
      const metadata = new media.GenericMediaMetadata();
      if (title) metadata.title = title;
      if (image) metadata.images = [new castApi.Image(image)];
      mediaInfo.metadata = metadata;
      if (contentType === "application/x-mpegurl") {
        // Our HLS renditions are MPEG-TS segments (TranscodeVideoForStreamingWorker); the default
        // receiver otherwise guesses another format and plays nothing.
        mediaInfo.hlsSegmentFormat = media.HlsSegmentFormat.TS;
        mediaInfo.hlsVideoSegmentFormat = media.HlsVideoSegmentFormat.MPEG2_TS;
      }
      const request = new media.LoadRequest(mediaInfo);
      request.currentTime = currentTime;
      request.autoplay = true;
      return request;
    },
    SESSION_STATE_CHANGED: cast.framework.CastContextEventType.SESSION_STATE_CHANGED,
    SESSION_STARTED: cast.framework.SessionState.SESSION_STARTED,
    SESSION_RESUMED: cast.framework.SessionState.SESSION_RESUMED,
    SESSION_ENDED: cast.framework.SessionState.SESSION_ENDED,
    ANY_CHANGE: cast.framework.RemotePlayerEventType.ANY_CHANGE,
  };
};

// Loads the framework once per page. Null where it cannot run, or when its script fails to load.
export const loadCastFramework = (): Promise<CastFramework | null> => {
  framework ??= new Promise((resolve) => {
    const window = globals();
    window.__onGCastApiAvailable = (isAvailable) => resolve(isAvailable ? createFramework() : null);
    const script = document.createElement("script");
    script.src = SENDER_SCRIPT_URL;
    script.async = true;
    script.addEventListener("error", () => resolve(null));
    document.head.append(script);
  });
  return framework;
};

// For tests: forget the framework loaded before.
export const resetCastFramework = () => {
  framework = null;
};
