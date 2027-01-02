// The browser has no audio player yet, so there is never a track, nothing to pause and nothing to listen to.
export const Event = {};

export const useActiveTrack = () => undefined;

export default {
  addEventListener: () => ({ remove: () => undefined }),
  pause: async () => undefined,
};
