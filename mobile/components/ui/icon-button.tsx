import { cn } from "@/lib/utils";
import { Platform, Pressable, type PressableProps } from "react-native";

export const ICON_BUTTON_SIZE = Platform.select({ ios: 44, default: 48 });

export const IconButton = ({
  size = ICON_BUTTON_SIZE,
  filled = false,
  className,
  ...props
}: Omit<PressableProps, "style"> & { size?: number; filled?: boolean }) => (
  <Pressable
    accessibilityRole="button"
    // No colour: Android then draws the ripple of the system theme, as round as the button.
    android_ripple={{ borderless: true, radius: size / 2 }}
    className={cn(
      "items-center justify-center rounded-full disabled:opacity-50",
      Platform.select({ ios: "active:opacity-60" }),
      filled && "bg-secondary",
      className,
    )}
    style={{ width: size, height: size }}
    {...props}
  />
);
