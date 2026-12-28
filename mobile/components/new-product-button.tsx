import { LineIcon } from "@/components/icon";
import { hasLiquidGlass } from "@/lib/liquid-glass";
import { GlassView } from "expo-glass-effect";
import * as Haptics from "expo-haptics";
import { useRouter } from "expo-router";
import { Pressable, StyleSheet, View } from "react-native";
import { useCSSVariable } from "uniwind";

const SIZE = 56;
const MARGIN = 12;

export const NEW_PRODUCT_BUTTON_CLEARANCE = SIZE + 2 * MARGIN;

export const NewProductButton = ({ bottomInset }: { bottomInset: number }) => {
  const router = useRouter();
  const accent = useCSSVariable("--color-accent") as string;

  const openCreateProduct = () => {
    void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light);
    router.push("/create-product");
  };

  const icon = <LineIcon name="plus" size={32} className="text-accent-foreground" />;

  return (
    <Pressable
      testID="new-product-button"
      accessibilityRole="button"
      accessibilityLabel="New product"
      onPress={openCreateProduct}
      className="absolute right-6"
      style={{ bottom: bottomInset + MARGIN }}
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
  circle: { width: SIZE, height: SIZE, borderRadius: SIZE / 2, alignItems: "center", justifyContent: "center" },
});
