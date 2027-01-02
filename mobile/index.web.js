import { Asset } from "expo-asset";
import "expo-router/entry";
import { Alert } from "react-native";
import { showAlert } from "./components/ui/alert.web";

// React Native has no alert in the browser: there this method does nothing.
Alert.alert = showAlert;

const FONTS = [
  { file: require("./assets/fonts/ABCFavorit-Regular-custom.ttf"), weight: "400", style: "normal" },
  { file: require("./assets/fonts/ABCFavorit-Bold-custom.ttf"), weight: "700", style: "normal" },
  { file: require("./assets/fonts/ABCFavorit-RegularItalic-custom.ttf"), weight: "400", style: "italic" },
  { file: require("./assets/fonts/ABCFavorit-BoldItalic-custom.ttf"), weight: "700", style: "italic" },
];

// The browser downloads one of these only when a text on the page needs it.
for (const { file, weight, style } of FONTS) {
  const { uri } = Asset.fromModule(file);
  document.fonts.add(new FontFace("ABC Favorit", `url(${uri})`, { weight, style, display: "swap" }));
}
