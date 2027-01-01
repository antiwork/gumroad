import rainbowSvg from "@/assets/images/loading-rainbow.svg";
import { StyledImage } from "@/components/styled";
import { cn } from "@/lib/utils";
import { View, type ViewProps } from "react-native";

export const LoadingSpinner = ({ size = "large", ...props }: ViewProps & { size?: "small" | "large" }) => (
  <View {...props}>
    <StyledImage
      source={rainbowSvg}
      className={cn("animate-spin", size === "large" ? "size-12" : "size-6")}
      contentFit="contain"
    />
  </View>
);
