// Which player `createPlayer` (utils/videoPlayer.ts) builds: the browser's own <video> or JW Player.
// The server decides per visitor with the native_video_player flag, shared with every Inertia page
// as `feature_flags`, and inertia.js copies it here on each visit, so the six places that embed a
// video need no React context to read it. This lives apart from the players so the bundle that
// every page loads carries only this flag, not the player code.
let nativeVideoPlayerFlag = false;

export const syncVideoPlayerFlag = (featureFlags: { native_video_player?: boolean } | null | undefined) => {
  if (typeof featureFlags?.native_video_player === "boolean") nativeVideoPlayerFlag = featureFlags.native_video_player;
};

// `?video_player=native` (or `=jwplayer`) picks the player for the rest of the tab's visit, so the
// native player can be checked on any page, signed out included, before the flag is on for
// everyone. Goes away with JW Player.
const OVERRIDE_PARAM = "video_player";
type Override = "native" | "jwplayer";
const isOverride = (value: string | null): value is Override => value === "native" || value === "jwplayer";

const playerOverride = (): Override | null => {
  const requested = new URLSearchParams(window.location.search).get(OVERRIDE_PARAM);
  if (isOverride(requested)) {
    try {
      sessionStorage.setItem(OVERRIDE_PARAM, requested);
    } catch {
      // Storage can be off (a sandboxed frame, some private modes): the choice then holds for this
      // page only.
    }
    return requested;
  }
  try {
    const remembered = sessionStorage.getItem(OVERRIDE_PARAM);
    return isOverride(remembered) ? remembered : null;
  } catch {
    return null;
  }
};

export const usesNativeVideoPlayer = () => {
  const override = playerOverride();
  return override === null ? nativeVideoPlayerFlag : override === "native";
};
