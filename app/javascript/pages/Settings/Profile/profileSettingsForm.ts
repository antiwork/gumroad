import { ProfileLayoutName } from "$app/parsers/profile";
import { getAccessibleAccent, getContrastColor, hexToRgb } from "$app/utils/color";

export type ProfileSettingsForm = {
  name: string | null;
  bio: string | null;
  font: string;
  background_color: string;
  highlight_color: string;
  border_radius: string;
  button_hover: string;
  profile_layout: ProfileLayoutName;
  profile_picture_blob_id: string | null;
  banner_blob_id: string | null;
  product_page_storefront_enabled: boolean;
  hide_follow_form: boolean;
  // null while the feature is off for this seller.
  hide_wishlist_button: boolean | null;
};

export const profileThemeColors = (backgroundColor: string, highlightColor: string) => {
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

export const changedProfileSettings = (
  current: ProfileSettingsForm,
  baseline: ProfileSettingsForm,
): Partial<ProfileSettingsForm> => {
  const changes: Partial<ProfileSettingsForm> = {};
  if (current.name !== baseline.name) changes.name = current.name;
  if (current.bio !== baseline.bio) changes.bio = current.bio;
  if (current.profile_picture_blob_id !== baseline.profile_picture_blob_id) {
    changes.profile_picture_blob_id = current.profile_picture_blob_id;
  }
  if (current.banner_blob_id !== baseline.banner_blob_id) changes.banner_blob_id = current.banner_blob_id;
  if (current.font !== baseline.font) changes.font = current.font;
  if (current.background_color !== baseline.background_color) changes.background_color = current.background_color;
  if (current.highlight_color !== baseline.highlight_color) changes.highlight_color = current.highlight_color;
  if (current.border_radius !== baseline.border_radius) changes.border_radius = current.border_radius;
  if (current.button_hover !== baseline.button_hover) changes.button_hover = current.button_hover;
  if (current.profile_layout !== baseline.profile_layout) changes.profile_layout = current.profile_layout;
  if (current.product_page_storefront_enabled !== baseline.product_page_storefront_enabled) {
    changes.product_page_storefront_enabled = current.product_page_storefront_enabled;
  }
  if (current.hide_follow_form !== baseline.hide_follow_form) {
    changes.hide_follow_form = current.hide_follow_form;
  }
  if (current.hide_wishlist_button !== baseline.hide_wishlist_button) {
    changes.hide_wishlist_button = current.hide_wishlist_button;
  }
  return changes;
};

export const rebaseProfileSettings = (
  current: ProfileSettingsForm,
  previousBaseline: ProfileSettingsForm,
  incoming: ProfileSettingsForm,
): ProfileSettingsForm => ({
  name: current.name === previousBaseline.name ? incoming.name : current.name,
  bio: current.bio === previousBaseline.bio ? incoming.bio : current.bio,
  profile_picture_blob_id:
    current.profile_picture_blob_id === previousBaseline.profile_picture_blob_id
      ? incoming.profile_picture_blob_id
      : current.profile_picture_blob_id,
  banner_blob_id:
    current.banner_blob_id === previousBaseline.banner_blob_id ? incoming.banner_blob_id : current.banner_blob_id,
  font: current.font === previousBaseline.font ? incoming.font : current.font,
  background_color:
    current.background_color === previousBaseline.background_color
      ? incoming.background_color
      : current.background_color,
  highlight_color:
    current.highlight_color === previousBaseline.highlight_color ? incoming.highlight_color : current.highlight_color,
  border_radius:
    current.border_radius === previousBaseline.border_radius ? incoming.border_radius : current.border_radius,
  button_hover: current.button_hover === previousBaseline.button_hover ? incoming.button_hover : current.button_hover,
  profile_layout:
    current.profile_layout === previousBaseline.profile_layout ? incoming.profile_layout : current.profile_layout,
  product_page_storefront_enabled:
    current.product_page_storefront_enabled === previousBaseline.product_page_storefront_enabled
      ? incoming.product_page_storefront_enabled
      : current.product_page_storefront_enabled,
  hide_follow_form:
    current.hide_follow_form === previousBaseline.hide_follow_form
      ? incoming.hide_follow_form
      : current.hide_follow_form,
  hide_wishlist_button:
    current.hide_wishlist_button === previousBaseline.hide_wishlist_button
      ? incoming.hide_wishlist_button
      : current.hide_wishlist_button,
});
