import { cn } from "@/lib/utils";
import { Platform, TouchableOpacity, type TouchableOpacityProps } from "react-native";

const HIT_SLOP = 8;

// The Android toolbar cuts a hit slop off, so there the box is 48dp high and grows towards the title while the glyph stays on the edge keyline.
export const HeaderButton = ({ edge, className, ...props }: TouchableOpacityProps & { edge: "start" | "end" }) => (
  <TouchableOpacity
    accessibilityRole="button"
    hitSlop={HIT_SLOP}
    className={cn(
      Platform.OS === "android" && "h-12 justify-center",
      Platform.OS === "android" && (edge === "start" ? "items-start" : "min-w-12 items-end"),
      className,
    )}
    {...props}
  />
);
