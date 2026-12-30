import { DarkTheme, DefaultTheme, type Theme } from "expo-router";
import { useCSSVariable, useUniwind } from "uniwind";

export const useNavigationTheme = (): Theme => {
  const { theme } = useUniwind();
  const [background, foreground, separator, accent] = useCSSVariable([
    "--color-background",
    "--color-foreground",
    "--color-separator",
    "--color-accent",
  ]) as [string, string, string, string];

  return {
    ...(theme === "dark" ? DarkTheme : DefaultTheme),
    colors: {
      primary: foreground,
      background,
      card: background,
      text: foreground,
      border: separator,
      notification: accent,
    },
  };
};
