import { LineIcon, SolidIcon } from "@/components/icon";
import { Button } from "@/components/ui/button";
import { Floating, FloatingButton } from "@/components/ui/floating";
import { IconButton } from "@/components/ui/icon-button";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Text } from "@/components/ui/text";
import { useKeyboardVisible } from "@/components/use-keyboard-visible";
import type { ReadAloudProblem, ReadAloudStatus } from "@/components/use-read-aloud";
import { useEffect, useState } from "react";
import { View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

const READING_PAGE_DELAY_MS = 600;
const EDGE_MARGIN = 16;
const BOTTOM_MARGIN = 8;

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
    <FloatingButton
      accessibilityLabel={label}
      accessibilityHint="Goes to that page"
      onPress={onPress}
      className="gap-1 pr-4 pl-3"
    >
      <LineIcon name="headphone" size={16} className="text-foreground" />
      <Text className="text-sm font-bold">{label}</Text>
    </FloatingButton>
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
  const isKeyboardVisible = useKeyboardVisible();
  const pageReadElsewhere = status !== "idle" && readingPage !== currentPage ? readingPage : null;

  if (isKeyboardVisible) return null;

  const problemMessage = problem ? (
    <Floating
      shape="surface"
      accessibilityRole="alert"
      accessibilityLiveRegion="polite"
      className="flex-row items-center self-stretch pl-4"
    >
      <Text className="flex-1 py-4 text-sm">{PROBLEM_MESSAGES[problem]}</Text>
      <IconButton accessibilityLabel="Dismiss message" onPress={onDismissProblem}>
        <LineIcon name="x" size={24} className="text-foreground" />
      </IconButton>
    </Floating>
  ) : null;

  const buttons =
    status === "idle" ? (
      <IconButton accessibilityLabel="Read aloud" onPress={onPlay}>
        <LineIcon name="headphone" size={24} className="text-foreground" />
      </IconButton>
    ) : (
      <>
        <IconButton
          accessibilityLabel={status === "paused" ? "Resume reading" : "Pause reading"}
          accessibilityState={{ busy: status === "loading", disabled: status === "loading" }}
          disabled={status === "loading"}
          onPress={status === "paused" ? onPlay : onPause}
          className="disabled:opacity-100"
        >
          {status === "loading" ? (
            <LoadingSpinner size="small" />
          ) : (
            <SolidIcon name={status === "paused" ? "play" : "pause"} size={24} className="text-foreground" />
          )}
        </IconButton>
        <Button
          variant="plain"
          size="sm"
          hitSlop={0}
          accessibilityLabel="Reading speed"
          accessibilityValue={{ text: `${speed}x` }}
          onPress={onChangeSpeed}
          className="min-h-11 min-w-14 px-2"
        >
          <Text>{speed}x</Text>
        </Button>
        <IconButton accessibilityLabel="Stop reading" onPress={onStop}>
          <SolidIcon name="stop" size={24} className="text-foreground" />
        </IconButton>
      </>
    );

  if (variant === "bar") {
    return (
      <View>
        <View
          className="min-h-14 flex-row items-center justify-end border-t border-separator bg-body-bg"
          style={{ paddingLeft: left + EDGE_MARGIN, paddingRight: right + EDGE_MARGIN }}
        >
          <View className="flex-row items-center rounded-full bg-secondary">{buttons}</View>
        </View>
        {problemMessage ? (
          <View className="absolute bottom-full mb-4" style={{ left: left + EDGE_MARGIN, right: right + EDGE_MARGIN }}>
            {problemMessage}
          </View>
        ) : null}
      </View>
    );
  }

  return (
    <View
      pointerEvents="box-none"
      className="absolute items-end gap-4"
      style={{ left: left + EDGE_MARGIN, right: right + EDGE_MARGIN, bottom: bottom + BOTTOM_MARGIN }}
    >
      {problemMessage}

      {pageReadElsewhere !== null ? (
        <ReadingPageButton
          label={`${status === "paused" ? "Paused on" : "Reading"} page ${pageReadElsewhere}`}
          onPress={() => onShowPage?.(pageReadElsewhere)}
        />
      ) : null}

      <Floating className="flex-row items-center">{buttons}</Floating>
    </View>
  );
};
