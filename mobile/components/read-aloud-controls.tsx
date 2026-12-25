import { LineIcon, SolidIcon } from "@/components/icon";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Text } from "@/components/ui/text";
import type { ReadAloudProblem, ReadAloudStatus } from "@/components/use-read-aloud";
import { useEffect, useState } from "react";
import { Keyboard, Platform, TouchableOpacity, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

const READING_PAGE_DELAY_MS = 600;

const PROBLEM_MESSAGES: Record<ReadAloudProblem, string> = {
  "no-text": "These pages can't be read aloud. They look like scanned images, with no text to read.",
  failed: "Couldn't read this aloud. Try again in a moment.",
};

const ReadingPageButton = ({ label, onPress }: { label: string; onPress: () => void }) => {
  const [isVisible, setIsVisible] = useState(false);

  useEffect(() => {
    const timer = setTimeout(() => setIsVisible(true), READING_PAGE_DELAY_MS);
    return () => clearTimeout(timer);
  }, []);

  if (!isVisible) return null;

  return (
    <TouchableOpacity
      accessibilityRole="button"
      accessibilityLabel={label}
      accessibilityHint="Goes to that page"
      onPress={onPress}
      className="h-11 flex-row items-center gap-1 rounded-full border border-border bg-background pr-4 pl-3"
    >
      <LineIcon name="headphone" size={16} className="text-foreground" />
      <Text className="text-sm font-bold text-foreground">{label}</Text>
    </TouchableOpacity>
  );
};

export const ReadAloudControls = ({
  variant = "floating",
  status,
  problem,
  readingPage = null,
  currentPage = null,
  speed,
  onPlay,
  onPause,
  onStop,
  onChangeSpeed,
  onDismissProblem,
  onShowPage,
}: {
  variant?: "floating" | "bar";
  status: ReadAloudStatus;
  problem: ReadAloudProblem | null;
  readingPage?: number | null;
  currentPage?: number | null;
  speed: number;
  onPlay: () => void;
  onPause: () => void;
  onStop: () => void;
  onChangeSpeed: () => void;
  onDismissProblem: () => void;
  onShowPage?: (page: number) => void;
}) => {
  const { bottom, left, right } = useSafeAreaInsets();
  const [isKeyboardVisible, setIsKeyboardVisible] = useState(false);
  const pageReadElsewhere = status !== "idle" && readingPage !== currentPage ? readingPage : null;

  useEffect(() => {
    const showEvent = Platform.OS === "ios" ? "keyboardWillShow" : "keyboardDidShow";
    const hideEvent = Platform.OS === "ios" ? "keyboardWillHide" : "keyboardDidHide";
    const showSub = Keyboard.addListener(showEvent, () => setIsKeyboardVisible(true));
    const hideSub = Keyboard.addListener(hideEvent, () => setIsKeyboardVisible(false));
    return () => {
      showSub.remove();
      hideSub.remove();
    };
  }, []);

  if (isKeyboardVisible) return null;

  const problemMessage = problem ? (
    <View
      accessibilityRole="alert"
      accessibilityLiveRegion="polite"
      className="flex-row items-center self-stretch rounded border border-border bg-background pl-4"
    >
      <Text className="flex-1 py-3 text-sm text-foreground">{PROBLEM_MESSAGES[problem]}</Text>
      <TouchableOpacity
        accessibilityRole="button"
        accessibilityLabel="Dismiss message"
        onPress={onDismissProblem}
        className="size-11 items-center justify-center"
      >
        <LineIcon name="x" size={24} className="text-foreground" />
      </TouchableOpacity>
    </View>
  ) : null;

  const buttons = (
    <View className="flex-row items-center rounded-full border border-border bg-background">
      {status === "idle" ? (
        <TouchableOpacity
          accessibilityRole="button"
          accessibilityLabel="Read aloud"
          onPress={onPlay}
          className="size-11 items-center justify-center"
        >
          <LineIcon name="headphone" size={24} className="text-foreground" />
        </TouchableOpacity>
      ) : (
        <>
          <TouchableOpacity
            accessibilityRole="button"
            accessibilityLabel={status === "paused" ? "Resume reading" : "Pause reading"}
            accessibilityState={{ busy: status === "loading", disabled: status === "loading" }}
            disabled={status === "loading"}
            onPress={status === "paused" ? onPlay : onPause}
            className="size-11 items-center justify-center"
          >
            {status === "loading" ? (
              <LoadingSpinner size="small" />
            ) : (
              <View className="size-9 items-center justify-center rounded-full bg-primary">
                <SolidIcon
                  name={status === "paused" ? "play" : "pause"}
                  size={24}
                  className="text-primary-foreground"
                />
              </View>
            )}
          </TouchableOpacity>
          <TouchableOpacity
            accessibilityRole="button"
            accessibilityLabel="Reading speed"
            accessibilityValue={{ text: `${speed}x` }}
            onPress={onChangeSpeed}
            className="h-11 min-w-14 items-center justify-center"
          >
            <Text className="text-sm font-bold text-foreground">{speed}x</Text>
          </TouchableOpacity>
          <TouchableOpacity
            accessibilityRole="button"
            accessibilityLabel="Stop reading"
            onPress={onStop}
            className="size-11 items-center justify-center"
          >
            <SolidIcon name="stop" size={24} className="text-foreground" />
          </TouchableOpacity>
        </>
      )}
    </View>
  );

  if (variant === "bar") {
    return (
      <View>
        <View
          className="h-14 flex-row items-center justify-end border-t border-border bg-body-bg"
          style={{ paddingLeft: left + 12, paddingRight: right + 12 }}
        >
          {buttons}
        </View>
        {problemMessage ? (
          <View className="absolute bottom-full mb-2" style={{ left: left + 12, right: right + 12 }}>
            {problemMessage}
          </View>
        ) : null}
      </View>
    );
  }

  return (
    <View
      pointerEvents="box-none"
      className="absolute items-end gap-2"
      style={{ left: left + 12, right: right + 12, bottom: bottom + 8 }}
    >
      {problemMessage}

      {pageReadElsewhere !== null ? (
        <ReadingPageButton
          label={`${status === "paused" ? "Paused on" : "Reading"} page ${pageReadElsewhere}`}
          onPress={() => onShowPage?.(pageReadElsewhere)}
        />
      ) : null}

      {buttons}
    </View>
  );
};
