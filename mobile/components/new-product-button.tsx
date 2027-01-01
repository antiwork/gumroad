import { LineIcon } from "@/components/icon";
import { useKeyboardVisible } from "@/components/use-keyboard-visible";
import { hasLiquidGlass } from "@/lib/liquid-glass";
import { GlassView } from "expo-glass-effect";
import * as Haptics from "expo-haptics";
import { useRouter } from "expo-router";
import { Platform, Pressable, StyleSheet, View } from "react-native";
import { useCSSVariable } from "uniwind";

// On iOS the button ends where the floating tab bar ends.
const { size, iconSize, right, bottom } = Platform.select({
  ios: { size: 48, iconSize: 24, right: 21, bottom: 12 },
  default: { size: 56, iconSize: 32, right: 16, bottom: 16 },
});

export const NEW_PRODUCT_BUTTON_CLEARANCE = size + 2 * bottom;

export const NewProductButton = ({ bottomInset }: { bottomInset: number }) => {
  const router = useRouter();
  const accent = useCSSVariable("--color-accent") as string;
  const isKeyboardVisible = useKeyboardVisible();

  const openCreateProduct = () => {
    void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light);
    router.navigate("/create-product");
  };

  if (isKeyboardVisible) return null;

  const icon = <LineIcon name="plus" size={iconSize} className="text-accent-foreground" />;

  return (
    <Pressable
      testID="new-product-button"
      accessibilityRole="button"
      accessibilityLabel="New product"
      onPress={openCreateProduct}
      // Glass answers a touch by itself; the plain circle dims like every other button.
      className={hasLiquidGlass ? "absolute" : "absolute active:opacity-60"}
      style={{ right, bottom: bottomInset + bottom }}
    >
      {hasLiquidGlass ? (
        <GlassView isInteractive tintColor={accent} style={styles.circle}>
          {icon}
        </GlassView>
      ) : (
        <View className="bg-accent shadow-lg" style={[styles.circle, { elevation: 6 }]}>
          {icon}
        </View>
      )}
    </Pressable>
  );
};

const styles = StyleSheet.create({
  circle: { width: size, height: size, borderRadius: size / 2, alignItems: "center", justifyContent: "center" },
});
