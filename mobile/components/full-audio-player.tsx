import { resumeAudioPlayback, setAudioPlaybackIntent, seekAudioBy, seekAudioTo } from "@/lib/audio-seek";
import { LineIcon, SolidIcon } from "@/components/icon";
import { StyledImage } from "@/components/styled";
import { Button } from "@/components/ui/button";
import { IconButton } from "@/components/ui/icon-button";
import { Text } from "@/components/ui/text";
import { safeOpenURL } from "@/lib/open-url";
import { formatTime } from "@/lib/format-time";
import { useCallback, useEffect, useRef, useState } from "react";
import { AccessibilityInfo, Modal, TouchableOpacity, View } from "react-native";
import { Gesture, GestureDetector } from "react-native-gesture-handler";
import { runOnJS } from "react-native-reanimated";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import TrackPlayer, {
  RepeatMode,
  State,
  useActiveTrack,
  usePlaybackState,
  useProgress,
} from "react-native-track-player";
import * as SecureStore from "expo-secure-store";

const PLAYBACK_SPEEDS = [1, 1.25, 1.5, 2, 0.5];
const PLAYBACK_SPEED_KEY = "audio_playback_speed";
const LOOP_ENABLED_KEY = "audio_loop_enabled";
const PLAY_BUTTON_SIZE = 64;
const SKIP_BUTTON_SIZE = 56;

export const getStoredPlaybackSpeed = async () => {
  const stored = await SecureStore.getItemAsync(PLAYBACK_SPEED_KEY);
  if (stored) {
    const speed = parseFloat(stored);
    if (PLAYBACK_SPEEDS.includes(speed)) return speed;
  }
};

const setStoredPlaybackSpeed = (speed: number) => SecureStore.setItemAsync(PLAYBACK_SPEED_KEY, speed.toString());

export const getStoredLoopEnabled = async () => {
  const stored = await SecureStore.getItemAsync(LOOP_ENABLED_KEY);
  return stored !== "false";
};

const setStoredLoopEnabled = (enabled: boolean) => SecureStore.setItemAsync(LOOP_ENABLED_KEY, enabled.toString());

export const FullAudioPlayer = ({ visible, onClose }: { visible: boolean; onClose: () => void }) => {
  const playbackState = usePlaybackState();
  const activeTrack = useActiveTrack();
  const { position, duration } = useProgress();
  const { top, bottom } = useSafeAreaInsets();
  const [playbackSpeed, setPlaybackSpeed] = useState(1);
  const [loopEnabled, setLoopEnabled] = useState(true);
  const [queueLength, setQueueLength] = useState(0);
  const [currentIndex, setCurrentIndex] = useState(0);
  const [screenReaderEnabled, setScreenReaderEnabled] = useState(false);

  useEffect(() => {
    let useInitialState = true;
    const subscription = AccessibilityInfo.addEventListener("screenReaderChanged", (enabled) => {
      useInitialState = false;
      setScreenReaderEnabled(enabled);
    });
    AccessibilityInfo.isScreenReaderEnabled().then(
      (enabled) => {
        if (useInitialState) setScreenReaderEnabled(enabled);
      },
      () => {
        if (useInitialState) setScreenReaderEnabled(true);
      },
    );
    return () => {
      useInitialState = false;
      subscription.remove();
    };
  }, []);

  const updateQueueState = useCallback(async () => {
    const queue = await TrackPlayer.getQueue();
    setQueueLength(queue.length);
    const index = await TrackPlayer.getActiveTrackIndex();
    setCurrentIndex(index ?? 0);
  }, []);

  useEffect(() => {
    if (visible) updateQueueState();
  }, [visible, activeTrack?.url, updateQueueState]);

  useEffect(() => {
    const loadSettings = async () => {
      const speed = await TrackPlayer.getRate();
      if (PLAYBACK_SPEEDS.includes(speed)) setPlaybackSpeed(speed);
      const loop = await getStoredLoopEnabled();
      setLoopEnabled(loop);
    };
    if (visible) loadSettings();
  }, [visible]);

  const isPlaying = playbackState.state === State.Playing;
  const isBuffering = playbackState.state === State.Buffering || playbackState.state === State.Loading;
  const progress = duration > 0 ? (position / duration) * 100 : 0;

  const handlePlayPause = async () => {
    setAudioPlaybackIntent(!isPlaying);
    if (isPlaying) {
      await TrackPlayer.pause();
    } else {
      await resumeAudioPlayback();
    }
  };

  const handleSkipBack = async () => {
    await seekAudioBy(-15);
  };

  const handleSkipForward = async () => {
    await seekAudioBy(30);
  };

  const handleClose = async () => {
    await TrackPlayer.reset();
    onClose();
  };

  const handleCycleSpeed = async () => {
    const currentIndex = PLAYBACK_SPEEDS.indexOf(playbackSpeed);
    const nextIndex = (currentIndex + 1) % PLAYBACK_SPEEDS.length;
    const newSpeed = PLAYBACK_SPEEDS[nextIndex];
    setPlaybackSpeed(newSpeed);
    await TrackPlayer.setRate(newSpeed);
    await setStoredPlaybackSpeed(newSpeed);
  };

  const handleToggleLoop = async () => {
    const newValue = !loopEnabled;
    setLoopEnabled(newValue);
    await TrackPlayer.setRepeatMode(newValue ? RepeatMode.Queue : RepeatMode.Off);
    await setStoredLoopEnabled(newValue);
  };

  const hasPrevious = queueLength > 1 && currentIndex > 0;
  const hasNext = queueLength > 1 && currentIndex < queueLength - 1;

  const handlePreviousTrack = async () => {
    if (hasPrevious) await TrackPlayer.skipToPrevious();
    await updateQueueState();
  };

  const handleNextTrack = async () => {
    if (hasNext) await TrackPlayer.skipToNext();
    await updateQueueState();
  };

  const [seekProgress, setSeekProgress] = useState<number | null>(null);
  const barWidthRef = useRef(0);

  const positionToSeekProgress = (x: number) => Math.max(0, Math.min(100, (x / barWidthRef.current) * 100));

  const updateSeeking = useCallback((x: number) => {
    if (barWidthRef.current > 0) {
      setSeekProgress(positionToSeekProgress(x));
    }
  }, []);

  const finishSeeking = useCallback(
    (x: number) => {
      if (barWidthRef.current > 0 && duration > 0) {
        const pct = positionToSeekProgress(x);
        setSeekProgress(pct);
        seekAudioTo((pct / 100) * duration);
      }
    },
    [duration],
  );

  useEffect(() => {
    // The player takes a second to catch up after seeking, so keeping seekProgress until the
    // track position has caught up avoids an awkward UI flicker back to the old position
    if (seekProgress != null && duration > 0) {
      const target = (seekProgress / 100) * duration;
      if (Math.abs(position - target) < 1) {
        setSeekProgress(null);
      }
    }
  }, [position, seekProgress, duration]);

  const seekGesture = Gesture.Pan()
    .hitSlop({ vertical: 16 })
    .onBegin((e) => {
      runOnJS(updateSeeking)(e.x);
    })
    .onUpdate((e) => {
      runOnJS(updateSeeking)(e.x);
    })
    .onFinalize((e) => {
      runOnJS(finishSeeking)(e.x);
    });

  const tapGesture = Gesture.Tap().onEnd((e) => {
    runOnJS(finishSeeking)(e.x);
  });

  const seekBarGesture = Gesture.Exclusive(seekGesture, tapGesture);
  const displayProgress = seekProgress ?? progress;

  if (!activeTrack) {
    return null;
  }

  return (
    <Modal visible={visible} animationType="slide" presentationStyle="fullScreen" onRequestClose={onClose}>
      <View className="flex-1 bg-background" style={{ paddingTop: top, paddingBottom: bottom }}>
        <View className="flex-row items-center justify-between px-4 py-2">
          <IconButton onPress={onClose} accessibilityLabel="Minimize player">
            <LineIcon name="chevron-down" size={28} className="text-foreground" />
          </IconButton>
          <IconButton onPress={handleClose} accessibilityLabel="Close player">
            <LineIcon name="x" size={28} className="text-foreground" />
          </IconButton>
        </View>

        <View className="flex-1 items-center justify-center px-8">
          <View className="size-72 items-center justify-center overflow-hidden rounded-media bg-secondary md:size-96">
            {activeTrack.artwork ? (
              <StyledImage source={{ uri: activeTrack.artwork }} className="size-full" />
            ) : (
              <LineIcon name="music" size={80} className="text-muted" />
            )}
          </View>

          <View className="mt-8 w-72 md:w-96">
            <Text className="text-center text-xl font-bold" numberOfLines={2}>
              {activeTrack.title || "Unknown Track"}
            </Text>
            {activeTrack.artist && (
              <TouchableOpacity
                disabled={!activeTrack.artistUrl}
                onPress={() => activeTrack.artistUrl && safeOpenURL(activeTrack.artistUrl)}
              >
                <Text className="mt-1 text-center text-muted" numberOfLines={1}>
                  {activeTrack.artist}
                </Text>
              </TouchableOpacity>
            )}
          </View>
        </View>

        <View className="px-8 pb-8">
          <GestureDetector gesture={seekBarGesture}>
            <View
              accessibilityLabel="Playback position"
              accessibilityRole="progressbar"
              accessibilityValue={
                screenReaderEnabled
                  ? {
                      text: `${formatTime(seekProgress != null ? (seekProgress / 100) * duration : position)} of ${formatTime(duration)}`,
                    }
                  : undefined
              }
              className="mb-2 justify-center py-2"
              onLayout={(e) => {
                barWidthRef.current = e.nativeEvent.layout.width;
              }}
            >
              <View className="h-1 w-full rounded-full bg-secondary">
                <View className="h-1 rounded-full bg-foreground" style={{ width: `${displayProgress}%` }} />
              </View>
              <View
                className="absolute size-4 rounded-full bg-foreground"
                style={{ left: `${displayProgress}%`, marginLeft: -8 }}
              />
            </View>
          </GestureDetector>

          <View className="mb-8 flex-row justify-between">
            <Text className="text-xs text-muted">
              {formatTime(seekProgress != null ? (seekProgress / 100) * duration : position)}
            </Text>
            <Text className="text-xs text-muted">{formatTime(duration)}</Text>
          </View>

          <View className="mb-8 flex-row items-center justify-center gap-4">
            <IconButton onPress={handlePreviousTrack} disabled={!hasPrevious} accessibilityLabel="Previous track">
              <SolidIcon name="skip-previous" size={24} className="text-foreground" />
            </IconButton>

            <IconButton
              filled
              size={SKIP_BUTTON_SIZE}
              onPress={handleSkipBack}
              accessibilityLabel="Skip back 15 seconds"
            >
              <Text className="text-sm font-bold">-15</Text>
            </IconButton>

            <IconButton
              testID="full-audio-play-pause"
              size={PLAY_BUTTON_SIZE}
              className="bg-accent disabled:opacity-100"
              onPress={handlePlayPause}
              disabled={isBuffering}
              accessibilityLabel={isPlaying ? "Pause" : "Play"}
            >
              <SolidIcon name={isPlaying ? "pause" : "play"} size={40} className="text-accent-foreground" />
            </IconButton>

            <IconButton
              filled
              size={SKIP_BUTTON_SIZE}
              onPress={handleSkipForward}
              accessibilityLabel="Skip forward 30 seconds"
            >
              <Text className="text-sm font-bold">+30</Text>
            </IconButton>

            <IconButton onPress={handleNextTrack} disabled={!hasNext} accessibilityLabel="Next track">
              <SolidIcon name="skip-next" size={24} className="text-foreground" />
            </IconButton>
          </View>

          <View className="flex-row items-center justify-center gap-4">
            <Button size="sm" className="min-w-16" onPress={handleCycleSpeed} accessibilityLabel="Playback speed">
              <Text>{playbackSpeed}x</Text>
            </Button>
            <Button
              variant={loopEnabled ? "primary" : "secondary"}
              size="sm"
              className="min-w-16"
              onPress={handleToggleLoop}
              accessibilityLabel="Toggle loop"
              accessibilityValue={{ text: loopEnabled ? "On" : "Off" }}
            >
              <LineIcon
                name="repeat-alt-2"
                size={20}
                className={loopEnabled ? "text-accent-foreground" : "text-foreground"}
              />
              {!loopEnabled && <Text>Off</Text>}
            </Button>
          </View>
        </View>
      </View>
    </Modal>
  );
};
