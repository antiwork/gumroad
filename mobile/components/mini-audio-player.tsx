import { resumeAudioPlayback, setAudioPlaybackIntent, seekAudioBy } from "@/lib/audio-seek";
import { FullAudioPlayer } from "@/components/full-audio-player";
import { LineIcon, SolidIcon } from "@/components/icon";
import { StyledImage } from "@/components/styled";
import { IconButton } from "@/components/ui/icon-button";
import { Text } from "@/components/ui/text";
import { withPlayerReady } from "@/components/use-audio-player-sync";
import { cn } from "@/lib/utils";
import { useEffect, useState } from "react";
import { Pressable, View } from "react-native";
import TrackPlayer, { State, useActiveTrack, usePlaybackState, useProgress } from "react-native-track-player";

type MiniAudioPlayerPlacement = "docked" | "tab-bar";

const SKIP_BUTTON_SIZE = 32;
const SKIP_BUTTON_HIT_SLOP = 8;

const MiniAudioPlayerBase = ({
  placement = "docked",
  bottomInset = 0,
}: {
  placement?: MiniAudioPlayerPlacement;
  bottomInset?: number;
}) => {
  const playbackState = usePlaybackState();
  const activeTrack = useActiveTrack();
  const { position, duration } = useProgress();
  const [isVisible, setIsVisible] = useState(false);

  const [isFullPlayerVisible, setFullPlayerVisible] = useState(false);

  const isPlaying = playbackState.state === State.Playing;
  const isBuffering = playbackState.state === State.Buffering || playbackState.state === State.Loading;
  const progress = duration > 0 ? (position / duration) * 100 : 0;
  const isDocked = placement === "docked";

  useEffect(() => {
    const checkTrack = async () => {
      const track = await TrackPlayer.getActiveTrack();
      setIsVisible(track !== undefined);
    };
    checkTrack();
  }, [activeTrack]);

  const handlePlayPause = async () => {
    setAudioPlaybackIntent(!isPlaying);
    if (isPlaying) {
      await TrackPlayer.pause();
    } else {
      await resumeAudioPlayback();
    }
  };

  const handleSkipForward = async () => {
    await seekAudioBy(30);
  };

  if (!isVisible || !activeTrack) {
    return null;
  }

  return (
    <>
      <View
        testID="mini-audio-player"
        className={isDocked ? undefined : "flex-1"}
        style={{ paddingBottom: bottomInset }}
      >
        {isDocked ? (
          <View className="h-0.5 bg-separator">
            <View className="h-0.5 bg-foreground" style={{ width: `${progress}%` }} />
          </View>
        ) : null}
        <View className={cn("flex-row items-center gap-1 pr-4", !isDocked && "flex-1")}>
          <Pressable
            testID="open-audio-player"
            className={cn("flex-1 flex-row items-center gap-3 self-stretch pl-4", isDocked && "py-4")}
            accessibilityRole="button"
            onPress={() => setFullPlayerVisible(true)}
          >
            <View className="size-8 items-center justify-center overflow-hidden rounded-media bg-secondary">
              {activeTrack.artwork ? (
                <StyledImage source={{ uri: activeTrack.artwork }} className="size-full" />
              ) : (
                <LineIcon name="music" size={16} className="text-muted" />
              )}
            </View>

            <Text className="flex-1 text-sm font-bold" numberOfLines={1}>
              {activeTrack.title || "Unknown Track"}
            </Text>
          </Pressable>

          <IconButton
            testID="mini-audio-play-pause"
            onPress={handlePlayPause}
            disabled={isBuffering}
            accessibilityLabel={isPlaying ? "Pause" : "Play"}
            className="disabled:opacity-100"
          >
            <SolidIcon name={isPlaying ? "pause" : "play"} size={30} className="text-foreground" />
          </IconButton>

          <IconButton
            filled
            size={SKIP_BUTTON_SIZE}
            hitSlop={SKIP_BUTTON_HIT_SLOP}
            onPress={handleSkipForward}
            accessibilityLabel="Skip forward 30 seconds"
          >
            <Text allowFontScaling={false} className="text-xs font-bold">
              +30
            </Text>
          </IconButton>
        </View>
      </View>
      <FullAudioPlayer visible={isFullPlayerVisible} onClose={() => setFullPlayerVisible(false)} />
    </>
  );
};

export const MiniAudioPlayer = withPlayerReady(MiniAudioPlayerBase);
