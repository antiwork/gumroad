import { HeaderButton } from "@/components/header-button";
import { LineIcon, SolidIcon } from "@/components/icon";
import { MenuView, type MenuComponentRef } from "@expo/ui/community/menu";
import { Stack } from "expo-router";
import { useRef } from "react";
import { Platform, View } from "react-native";
import { useUniwind } from "uniwind";

export type PdfViewMode = "single" | "continuous";

const SHARE_LABEL = "Share PDF";
const NAVIGATION_LABEL = "Page navigation";
const VIEW_MODE_LABEL = "View mode";

const VIEW_MODES: { id: PdfViewMode; label: string }[] = [
  { id: "single", label: "Single page" },
  { id: "continuous", label: "Continuous" },
];

export const PdfToolbar = ({
  viewMode,
  isSharing,
  onShare,
  onOpenNavigation,
  onChangeViewMode,
}: {
  viewMode: PdfViewMode;
  isSharing: boolean;
  onShare: () => void;
  onOpenNavigation: () => void;
  onChangeViewMode: (mode: PdfViewMode) => void;
}) => {
  const { theme } = useUniwind();
  const androidMenuRef = useRef<MenuComponentRef>(null);

  if (Platform.OS === "android") {
    return (
      <Stack.Toolbar placement="right" asChild>
        <View className="flex-row items-center">
          <HeaderButton
            edge="end"
            accessibilityLabel={SHARE_LABEL}
            accessibilityState={{ disabled: isSharing }}
            disabled={isSharing}
            onPress={onShare}
            className="disabled:opacity-50"
          >
            <LineIcon name="share" size={24} className="text-foreground" />
          </HeaderButton>
          <HeaderButton edge="end" accessibilityLabel={NAVIGATION_LABEL} onPress={onOpenNavigation}>
            <SolidIcon name="book-content" size={24} className="text-foreground" />
          </HeaderButton>
          <MenuView
            ref={androidMenuRef}
            colorScheme={theme}
            actions={VIEW_MODES.map(({ id, label }) => ({
              id,
              title: label,
              state: id === viewMode ? ("on" as const) : ("off" as const),
            }))}
            onPressAction={({ nativeEvent }) => {
              const mode = VIEW_MODES.find(({ id }) => id === nativeEvent.event);
              if (mode) onChangeViewMode(mode.id);
            }}
          >
            <HeaderButton
              edge="end"
              accessibilityLabel={VIEW_MODE_LABEL}
              onPress={() => androidMenuRef.current?.show()}
            >
              <LineIcon name="dots-vertical-rounded" size={24} className="text-foreground" />
            </HeaderButton>
          </MenuView>
        </View>
      </Stack.Toolbar>
    );
  }

  return (
    <Stack.Toolbar placement="right">
      <Stack.Toolbar.Button
        icon="square.and.arrow.up"
        accessibilityLabel={SHARE_LABEL}
        disabled={isSharing}
        onPress={onShare}
      />
      <Stack.Toolbar.Button icon="list.bullet" accessibilityLabel={NAVIGATION_LABEL} onPress={onOpenNavigation} />
      <Stack.Toolbar.Menu icon="ellipsis" accessibilityLabel={VIEW_MODE_LABEL}>
        {VIEW_MODES.map(({ id, label }) => (
          <Stack.Toolbar.MenuAction key={id} isOn={id === viewMode} onPress={() => onChangeViewMode(id)}>
            {label}
          </Stack.Toolbar.MenuAction>
        ))}
      </Stack.Toolbar.Menu>
    </Stack.Toolbar>
  );
};
