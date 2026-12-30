import { useEffect, useState } from "react";
import { Keyboard, Platform } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

/**
 * How far the Android keyboard covers a screen that reaches the bottom edge of the display.
 *
 * Android draws the app edge to edge and no longer shrinks the window for the keyboard, so a web page keeps its full
 * height and the focused field stays behind the keys. iOS web views move their content themselves, so this is 0 there.
 * React Native reports the keyboard height without the system bar, which the keyboard also covers.
 */
export const useKeyboardOverlap = (enabled: boolean) => {
  const insets = useSafeAreaInsets();
  const [height, setHeight] = useState(0);

  useEffect(() => {
    if (!enabled || Platform.OS !== "android") return;
    const showSub = Keyboard.addListener("keyboardDidShow", (event) => setHeight(event.endCoordinates.height));
    const hideSub = Keyboard.addListener("keyboardDidHide", () => setHeight(0));
    return () => {
      showSub.remove();
      hideSub.remove();
    };
  }, [enabled]);

  return height > 0 ? height + insets.bottom : 0;
};
