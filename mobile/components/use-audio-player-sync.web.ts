import type * as Phone from "@/components/use-audio-player-sync";

// The browser has no audio player yet, so nothing plays.
const player: ReturnType<typeof Phone.useAudioPlayerSync> = {
  playAudio: async () => undefined,
  pauseAudio: async () => undefined,
  activeResourceId: null,
  isPlaying: false,
};

export const useAudioPlayerSync: typeof Phone.useAudioPlayerSync = () => player;

export const setupPlayer: typeof Phone.setupPlayer = async () => undefined;
