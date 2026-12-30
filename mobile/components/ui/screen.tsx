import { cn } from "@/lib/utils";
import { View, ViewProps } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

/**
 * Screen shell.
 *
 * `railSafe` (default) keeps content clear of the horizontal insets iOS 27 reserves on iPhone Duo:
 * the edge carrying the vertical bar (rail) when the device is folded or open in landscape, and the
 * outer edge in Split View. The background stays edge to edge while only the content is inset, which
 * is what Apple asks for: nothing interactive under the rail, artwork may run beneath it.
 *
 * Screens that paint edge-to-edge video or a full-bleed canvas opt out and handle insets themselves.
 *
 * `collapsable={false}` keeps the scroll view inside this view in the native tree. Without it React
 * Native mounts the background as an empty sibling in front of the content, UIKit no longer finds the
 * scroll view, and large titles and the tab bar stop reacting to scrolling.
 */
export const Screen = ({
  children,
  railSafe = true,
  className,
  style,
  ...props
}: ViewProps & { railSafe?: boolean }) => {
  const insets = useSafeAreaInsets();

  return (
    <View {...props} collapsable={false} style={style} className={cn("flex-1 bg-body-bg", className)}>
      {railSafe ? (
        <View style={{ flex: 1, paddingLeft: insets.left, paddingRight: insets.right }}>{children}</View>
      ) : (
        children
      )}
    </View>
  );
};
