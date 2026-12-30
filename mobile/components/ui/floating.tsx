import { ICON_BUTTON_SIZE } from "@/components/ui/icon-button";
import { hasLiquidGlass } from "@/lib/liquid-glass";
import { cn } from "@/lib/utils";
import { GlassView } from "expo-glass-effect";
import { type ReactNode } from "react";
import { Pressable, StyleSheet, View, type PressableProps, type ViewProps } from "react-native";
import { useCSSVariable, withUniwind } from "uniwind";

const StyledGlassView = withUniwind(GlassView);

// Glass takes its shape from numbers, so the capsule is one height with half of it as the radius on both paths.
const styles = StyleSheet.create({
  capsule: { minHeight: ICON_BUTTON_SIZE, borderRadius: ICON_BUTTON_SIZE / 2 },
});

type FloatingProps = ViewProps & { shape?: "capsule" | "surface"; isInteractive?: boolean };

export const Floating = ({ shape = "capsule", isInteractive = false, className, style, ...props }: FloatingProps) => {
  const card = useCSSVariable("--color-card") as string;
  const shapeClassName = shape === "surface" ? "rounded-surface" : undefined;
  const shapeStyle = shape === "capsule" ? styles.capsule : undefined;

  return hasLiquidGlass ? (
    <StyledGlassView
      isInteractive={isInteractive}
      // Glass with no tint takes the colour of the page under it, and a white page then hides light text.
      tintColor={card}
      className={cn(shapeClassName, className)}
      style={[shapeStyle, style]}
      {...props}
    />
  ) : (
    <View className={cn("bg-card shadow-md", shapeClassName, className)} style={[shapeStyle, style]} {...props} />
  );
};

export const FloatingButton = ({
  className,
  children,
  ...props
}: Omit<PressableProps, "children" | "style"> & { children: ReactNode }) => (
  <Pressable
    accessibilityRole="button"
    // Glass answers a touch by itself and breaks when a parent fades, so only the plain surface dims.
    className={hasLiquidGlass ? undefined : "active:opacity-60"}
    {...props}
  >
    <Floating isInteractive className={cn("flex-row items-center justify-center", className)}>
      {children}
    </Floating>
  </Pressable>
);
