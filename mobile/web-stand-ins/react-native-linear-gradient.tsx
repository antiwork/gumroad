import { View } from "react-native";
import type { LinearGradientProps } from "react-native-linear-gradient";

export const LinearGradient = ({ colors, style, children }: LinearGradientProps) => (
  <View style={[style, { backgroundImage: `linear-gradient(${colors.join(", ")})` }]}>{children}</View>
);

export default LinearGradient;
