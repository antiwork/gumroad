import { LineIcon, type LineIconName } from "@/components/icon";
import { StyledImage } from "@/components/styled";
import { cn } from "@/lib/utils";
import { View } from "react-native";

// expo-image ignores borderCurve, so a view clips the picture to the continuous corner.
export const Thumbnail = ({
  url,
  icon,
  className,
}: {
  url?: string | null;
  icon?: LineIconName;
  className?: string;
}) => (
  <View className={cn("size-14 items-center justify-center overflow-hidden rounded-media bg-secondary", className)}>
    {url ? (
      <StyledImage source={{ uri: url }} className="size-full" contentFit="cover" autoplay={false} />
    ) : icon ? (
      <LineIcon name={icon} size={24} className="text-foreground" />
    ) : (
      <LineIcon name="package" size={24} className="text-muted" />
    )}
  </View>
);
