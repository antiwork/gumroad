import { LineIcon } from "@/components/icon";
import { Text } from "@/components/ui/text";
import { hasLiquidGlass } from "@/lib/liquid-glass";
import { cn } from "@/lib/utils";
import { GlassView } from "expo-glass-effect";
import * as React from "react";
import { Modal, Platform, Pressable, StyleSheet, View, type ModalProps } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

type SheetProps = Omit<ModalProps, "animationType" | "presentationStyle"> & {
  open: boolean;
  onOpenChange: (open: boolean) => void;
};

const Sheet = ({ open, onOpenChange, onRequestClose, children, ...props }: SheetProps) => {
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
      <View className="flex-1 bg-background" style={Platform.OS === "android" ? { paddingTop: insets.top } : undefined}>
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

const SheetHeader = ({ children, className, onClose }: SheetHeaderProps) => (
  <View className={cn("flex-row items-center justify-between border-b border-border px-4 py-3", className)}>
    <View className="flex-1">{children}</View>
    <Pressable
      accessibilityRole="button"
      accessibilityLabel="Close"
      onPress={onClose}
      className={hasLiquidGlass ? undefined : "p-2"}
    >
      {hasLiquidGlass ? (
        <GlassView isInteractive style={styles.closeButton}>
          <LineIcon name="x" size={24} className="text-foreground" />
        </GlassView>
      ) : (
        <LineIcon name="x" size={24} className="text-foreground" />
      )}
    </Pressable>
  </View>
);

type SheetTitleProps = React.ComponentProps<typeof Text>;

const SheetTitle = ({ className, ...props }: SheetTitleProps) => (
  <Text className={cn("font-bold text-foreground", className)} {...props} />
);

type SheetContentProps = {
  children?: React.ReactNode;
  className?: string;
};

const SheetContent = ({ children, className }: SheetContentProps) => (
  <View className={cn("flex-1", className)}>{children}</View>
);

const CLOSE_BUTTON_SIZE = 44;

const styles = StyleSheet.create({
  closeButton: {
    width: CLOSE_BUTTON_SIZE,
    height: CLOSE_BUTTON_SIZE,
    borderRadius: CLOSE_BUTTON_SIZE / 2,
    alignItems: "center",
    justifyContent: "center",
  },
});

export { Sheet, SheetContent, SheetHeader, SheetTitle };
