import { LineIcon } from "@/components/icon";
import { StyledImage } from "@/components/styled";
import { cn } from "@/lib/utils";
import { View } from "react-native";

export const Thumbnail = ({ url, className }: { url?: string | null; className?: string }) =>
  url ? (
    <StyledImage
      source={{ uri: url }}
      className={cn("size-14 rounded-xl bg-body-bg", className)}
      contentFit="cover"
      autoplay={false}
    />
  ) : (
    <View className={cn("size-14 items-center justify-center rounded-xl bg-body-bg", className)}>
      <LineIcon name="package" size={24} className="text-muted" />
    </View>
  );
