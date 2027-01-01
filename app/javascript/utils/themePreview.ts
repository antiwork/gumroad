import * as React from "react";

import { getAccessibleAccent, getContrastColor, hexToRgb } from "$app/utils/color";

// Mirrors the defaults in app/models/seller_profile.rb.
export const DEFAULT_THEME_FONT = "ABC Favorit";

export const themeColors = (backgroundColor: string, highlightColor: string) => {
  const accentColors = getAccessibleAccent(highlightColor);
  const textColor = getContrastColor(backgroundColor);

  return {
    "--accent": hexToRgb(highlightColor),
    "--accent-with-text": hexToRgb(accentColors.accent),
    "--contrast-accent": hexToRgb(accentColors.text),
    "--filled": hexToRgb(backgroundColor),
    "--color": hexToRgb(textColor),
    "--contrast-primary": hexToRgb(getContrastColor(textColor)),
  };
};

// The CSS variables of app/views/layouts/custom_styles/styles.scss.erb, for a preview inside the dashboard.
export const themePreviewStyle = ({
  font,
  background_color,
  highlight_color,
  radius,
  hoverOffset,
}: {
  font: string;
  background_color: string;
  highlight_color: string;
  radius?: string | undefined;
  hoverOffset?: string | undefined;
}): React.CSSProperties => ({
  fontFamily: font === DEFAULT_THEME_FONT ? undefined : font,
  ...themeColors(background_color, highlight_color),
  ...(radius !== undefined ? { "--radius": radius, "--radius-sm": radius } : {}),
  ...(hoverOffset !== undefined ? { "--button-hover-offset": hoverOffset } : {}),
  "--primary": "var(--color)",
  "--body-bg": "rgb(var(--filled))",
  "--contrast-filled": "var(--color)",
  "--color-body": "var(--body-bg)",
  "--color-background": "rgb(var(--filled))",
  "--color-foreground": "rgb(var(--color))",
  "--border-alpha": "1",
  "--color-border": "rgb(var(--color) / var(--border-alpha))",
  "--color-accent": "rgb(var(--accent))",
  "--color-accent-foreground": "rgb(var(--contrast-accent))",
  "--color-accent-with-text": "rgb(var(--accent-with-text))",
  "--color-primary": "rgb(var(--primary))",
  "--color-primary-foreground": "rgb(var(--contrast-primary))",
  "--color-active-bg": "rgb(var(--color) / var(--gray-1))",
  "--color-muted": "rgb(var(--color) / var(--gray-3))",
  backgroundColor: "rgb(var(--filled))",
  color: "rgb(var(--color))",
});
