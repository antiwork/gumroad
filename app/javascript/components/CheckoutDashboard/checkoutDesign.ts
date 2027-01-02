import { getContrastColor } from "$app/utils/color";
import { themePreviewStyle } from "$app/utils/themePreview";

import { type CheckoutTheme } from "$app/components/Checkout/checkoutTheme";

type StoreTheme = {
  font: string;
  background_color: string;
  highlight_color: string;
  border_radius: string;
};

// A null font, color or corner style follows the store.
type OwnTheme = { [key in keyof StoreTheme]: string | null };

export type CheckoutDesign = OwnTheme & { enabled: boolean; spacing: string };

export type CheckoutDesignOptions = {
  fonts: string[];
  fonts_css_source: string;
  // The saved value and the CSS length it stands for.
  border_radii: Record<string, string>;
  spacings: Record<string, string>;
  store_theme: StoreTheme;
};

// The font, colors and corners that checkout shows.
export const resolveTheme = (design: OwnTheme, storeTheme: StoreTheme): StoreTheme => ({
  font: design.font ?? storeTheme.font,
  background_color: design.background_color ?? storeTheme.background_color,
  highlight_color: design.highlight_color ?? storeTheme.highlight_color,
  border_radius: design.border_radius ?? storeTheme.border_radius,
});

// Keeps only what differs from the store, so that a later change to the store reaches the rest.
export const ownTheme = (theme: StoreTheme, storeTheme: StoreTheme): OwnTheme => {
  const differs = (key: keyof StoreTheme) => theme[key].toLowerCase() !== storeTheme[key].toLowerCase();
  // The two colors stay a pair: one picked for this background may not show on the store's next one.
  const hasOwnColors = differs("background_color") || differs("highlight_color");
  return {
    font: differs("font") ? theme.font : null,
    background_color: hasOwnColors ? theme.background_color : null,
    highlight_color: hasOwnColors ? theme.highlight_color : null,
    border_radius: differs("border_radius") ? theme.border_radius : null,
  };
};

// What the checkout preview looks like: the design of its own, or the store theme while that is off.
export const checkoutDesignPreview = (design: CheckoutDesign, options: CheckoutDesignOptions) => {
  const look = design.enabled ? resolveTheme(design, options.store_theme) : options.store_theme;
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
