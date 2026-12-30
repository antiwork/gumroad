import { cn } from "@/lib/utils";
import { Platform, Pressable, type PressableProps } from "react-native";

// As in a system list, a row lights up when a finger rests on it, not when a scroll starts on it.
const PRESS_DELAY_MS = 100;
// No colour: Android then draws the ripple of the system theme.
const SYSTEM_RIPPLE = { borderless: false };

export const PressableRow = ({ className, ...props }: PressableProps) => (
  <Pressable
    accessibilityRole="button"
    unstable_pressDelay={PRESS_DELAY_MS}
    android_ripple={SYSTEM_RIPPLE}
    className={cn(
      "min-h-12 flex-row items-center disabled:opacity-50",
      Platform.select({ ios: "active:bg-secondary" }),
      className,
    )}
    {...props}
  />
);
