import { SolidIcon } from "@/components/icon";
import { StyledImage } from "@/components/styled";
import { Text } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import { View } from "react-native";

export const Avatar = ({ name, url, className }: { name?: string; url?: string | null; className?: string }) =>
  url ? (
    <StyledImage
      source={{ uri: url }}
      className={cn("size-9 rounded-full bg-body-bg", className)}
      accessibilityIgnoresInvertColors
    />
  ) : (
    <View
      className={cn(
        "size-9 items-center justify-center rounded-full",
        name ? "bg-accent" : "border border-separator bg-body-bg",
        className,
      )}
    >
      {name ? (
        <Text className="font-bold text-accent-foreground">{Array.from(name)[0]?.toUpperCase()}</Text>
      ) : (
        <SolidIcon name="user" size={20} className="text-muted" />
      )}
    </View>
  );
