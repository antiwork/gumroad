import { resumeAudioPlayback, setAudioPlaybackIntent, seekAudioBy } from "@/lib/audio-seek";
import { FullAudioPlayer } from "@/components/full-audio-player";
import { LineIcon, SolidIcon } from "@/components/icon";
import { StyledImage } from "@/components/styled";
import { Text } from "@/components/ui/text";
import { withPlayerReady } from "@/components/use-audio-player-sync";
import { cn } from "@/lib/utils";
import { useEffect, useState } from "react";
import { Pressable, TouchableOpacity, View } from "react-native";
import TrackPlayer, { State, useActiveTrack, usePlaybackState, useProgress } from "react-native-track-player";

type MiniAudioPlayerPlacement = "docked" | "regular" | "inline";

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
        className={isDocked ? "bg-background" : "flex-1"}
        style={{ paddingBottom: bottomInset }}
      >
        {isDocked ? (
          <View className="h-0.5 bg-separator">
            <View className="h-0.5 bg-primary" style={{ width: `${progress}%` }} />
          </View>
        ) : null}
        <View className={cn("flex-row items-center gap-3 pr-4", !isDocked && "flex-1")}>
          <Pressable
            testID="open-audio-player"
            className={cn("flex-1 flex-row items-center gap-3 self-stretch pl-4", isDocked && "py-2")}
            accessibilityRole="button"
            onPress={() => setFullPlayerVisible(true)}
          >
            {activeTrack.artwork ? (
              <StyledImage source={{ uri: activeTrack.artwork }} className="size-8 rounded-lg bg-body-bg" />
            ) : (
              <View className="size-8 items-center justify-center rounded-lg bg-body-bg">
                <LineIcon name="music" size={16} className="text-muted" />
              </View>
            )}

            <Text className="flex-1 text-sm font-bold text-foreground" numberOfLines={1}>
              {activeTrack.title || "Unknown Track"}
            </Text>
          </Pressable>

          <TouchableOpacity
            testID="mini-audio-play-pause"
            onPress={handlePlayPause}
            disabled={isBuffering}
            accessibilityRole="button"
            accessibilityLabel={isPlaying ? "Pause" : "Play"}
            hitSlop={8}
          >
            <SolidIcon name={isPlaying ? "pause" : "play"} size={30} className="text-foreground" />
          </TouchableOpacity>

          {placement === "inline" ? null : (
            <TouchableOpacity
              onPress={handleSkipForward}
              accessibilityRole="button"
              accessibilityLabel="Skip forward 30 seconds"
              hitSlop={8}
              className="size-7 items-center justify-center rounded-full border-2 border-foreground"
            >
              <Text className="text-xs font-bold">+30</Text>
            </TouchableOpacity>
          )}
        </View>
      </View>
      <FullAudioPlayer visible={isFullPlayerVisible} onClose={() => setFullPlayerVisible(false)} />
    </>
  );
};

export const MiniAudioPlayer = withPlayerReady(MiniAudioPlayerBase);
