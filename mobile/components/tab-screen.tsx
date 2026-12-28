import { MiniAudioPlayer } from "@/components/mini-audio-player";
import { NewProductButton } from "@/components/new-product-button";
import { Screen } from "@/components/ui/screen";
import { hasTabBarAccessory } from "@/lib/liquid-glass";
import { ReactNode } from "react";
import { Platform, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { useActiveTrack } from "react-native-track-player";

export const TabScreen = ({ children }: { children: ReactNode }) => {
  const insets = useSafeAreaInsets();
  const activeTrack = useActiveTrack();
  const tabBarInset = Platform.OS === "ios" ? insets.bottom : 0;
  const isPlayerDocked = !hasTabBarAccessory && !!activeTrack;

  return (
    <Screen className="bg-background">
      <View className="flex-1">
        {children}
        <NewProductButton bottomInset={isPlayerDocked ? 0 : tabBarInset} />
      </View>
      {hasTabBarAccessory ? null : <MiniAudioPlayer bottomInset={tabBarInset} />}
    </Screen>
  );
};
