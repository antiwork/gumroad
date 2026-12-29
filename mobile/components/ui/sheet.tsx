import { LineIcon } from "@/components/icon";
import { ICON_BUTTON_SIZE, IconButton } from "@/components/ui/icon-button";
import { Text } from "@/components/ui/text";
import { hasLiquidGlass } from "@/lib/liquid-glass";
import { BAR_MAX_FONT_SCALE } from "@/lib/text-size";
import { cn } from "@/lib/utils";
import { GlassView } from "expo-glass-effect";
import * as React from "react";
import { Modal, Platform, Pressable, StyleSheet, View, type ModalProps } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

type SheetProps = Omit<ModalProps, "animationType" | "presentationStyle"> & {
  open: boolean;
  onOpenChange: (open: boolean) => void;
};

const Sheet = ({ open, onOpenChange, onRequestClose, className, children, ...props }: SheetProps) => {
  const insets = useSafeAreaInsets();

  return (
    <Modal
      visible={open}
      animationType="slide"
      presentationStyle="pageSheet"
      onRequestClose={(e) => {
        onOpenChange(false);
        onRequestClose?.(e);
      }}
      {...props}
    >
      <View
        className={cn("flex-1 bg-background", className)}
        style={Platform.OS === "android" ? { paddingTop: insets.top } : undefined}
      >
        {children}
      </View>
    </Modal>
  );
};

type SheetHeaderProps = {
  children?: React.ReactNode;
  className?: string;
  onClose: () => void;
};

const closeIcon = <LineIcon name="x" size={24} className="text-foreground" />;

// Android closes a full-screen page from the leading edge, iOS from the trailing one.
const SheetHeader = ({ children, className, onClose }: SheetHeaderProps) => (
  <View
    className={cn(
      "items-center gap-2 px-4 py-3",
      Platform.OS === "android" ? "flex-row-reverse pl-1" : "flex-row",
      className,
    )}
  >
    <View className="flex-1">{children}</View>
    {hasLiquidGlass ? (
      <Pressable accessibilityRole="button" accessibilityLabel="Close" onPress={onClose}>
        <GlassView isInteractive style={styles.closeButton}>
          {closeIcon}
        </GlassView>
      </Pressable>
    ) : (
      <IconButton accessibilityLabel="Close" onPress={onClose}>
        {closeIcon}
      </IconButton>
    )}
  </View>
);

type SheetTitleProps = React.ComponentProps<typeof Text>;

const SheetTitle = ({ className, ...props }: SheetTitleProps) => (
  <Text
    accessibilityRole="header"
    maxFontSizeMultiplier={BAR_MAX_FONT_SCALE}
    className={cn("text-lg font-bold", className)}
    {...props}
  />
);

type SheetContentProps = {
  children?: React.ReactNode;
  className?: string;
};

const SheetContent = ({ children, className }: SheetContentProps) => (
  <View className={cn("flex-1", className)}>{children}</View>
);

const styles = StyleSheet.create({
  closeButton: {
    width: ICON_BUTTON_SIZE,
    height: ICON_BUTTON_SIZE,
    borderRadius: ICON_BUTTON_SIZE / 2,
    alignItems: "center",
    justifyContent: "center",
  },
});

export { Sheet, SheetContent, SheetHeader, SheetTitle };
