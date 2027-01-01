import { getContrastColor } from "$app/utils/color";
import { themePreviewStyle } from "$app/utils/themePreview";

import { type CheckoutTheme } from "$app/components/Checkout/checkoutTheme";

type StoreTheme = {
  font: string;
  background_color: string;
  highlight_color: string;
  border_radius: string;
};

export type CheckoutDesign = StoreTheme & { enabled: boolean; spacing: string };

export type CheckoutDesignOptions = {
  fonts: string[];
  fonts_css_source: string;
  // The saved value and the CSS length it stands for.
  border_radii: Record<string, string>;
  spacings: Record<string, string>;
  store_theme: StoreTheme;
};

// What the checkout preview looks like: the design of its own, or the store theme while that is off.
export const checkoutDesignPreview = (design: CheckoutDesign, options: CheckoutDesignOptions) => {
  const look = design.enabled ? design : options.store_theme;
  const radius = options.border_radii[look.border_radius] ?? "0.25rem";
  const spacing = design.enabled ? options.spacings[design.spacing] : undefined;
  const theme: CheckoutTheme = {
    accent_color: look.highlight_color,
    indicator_color: look.highlight_color,
    background_color: look.background_color,
    text_color: getContrastColor(look.background_color),
    danger_color: "#dc341e",
    font_family: `"${look.font}", "ABC Favorit", sans-serif`,
    border_radius: radius,
  };

  return {
    style: {
      ...themePreviewStyle({ ...look, radius }),
      // Set on :root from the dashboard's own accent, so selected options would stay pink without this.
      "--color-indicator": "rgb(var(--accent))",
      ...(spacing ? { "--spacing": spacing } : {}),
    },
    theme: { theme, stripe_fonts_css_source: options.fonts_css_source },
  };
};
