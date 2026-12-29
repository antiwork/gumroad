import { useWindowDimensions } from "react-native";

// From about this scale up, iOS calls the text size an accessibility size and its own lists stack what was side by side.
const LARGE_TEXT_FONT_SCALE = 1.5;

// A system bar keeps its text size whatever the text size setting is, so text in a bar of ours grows only a little.
export const BAR_MAX_FONT_SCALE = 1.2;

export const useLargeText = () => useWindowDimensions().fontScale >= LARGE_TEXT_FONT_SCALE;
