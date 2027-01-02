import { ProfileSettings, Tab } from "$app/parsers/profile";
import { cast } from "$app/utils/cast";
import { request, ResponseError } from "$app/utils/request";

import { Props as ProductProps } from "$app/components/Product";

export type Section = {
  id: string;
  header: string;
  hide_header: boolean;
};

export type ProfileSortKey = "page_layout" | "newest" | "highest_rated" | "most_reviewed" | "price_asc" | "price_desc";

export type SectionPagination = "button" | "scroll";

export type ProductsSection = Section & {
  type: "SellerProfileProductsSection";
  shown_products: string[];
  default_product_sort: ProfileSortKey;
  show_filters: boolean;
  add_new_products: boolean;
  // How the section pages its grid. Both modes exist on CardGrid; the button is the default so a
  // section saved before this setting existed keeps today's behaviour.
  pagination?: SectionPagination;
  // Fingerprint of shown_products as loaded. Echoed back on save so the server can tell a product
  // list another tab changed from one a partner import appended to. Absent on a new section.
  shown_products_version?: string;
};

export type PostsSection = Section & {
  type: "SellerProfilePostsSection";
  shown_posts: string[];
  add_new_posts: boolean;
  // Absent on sections saved before the grid existed; they render as the list.
  layout?: "list" | "grid";
};

export type RichTextSection = Section & {
  type: "SellerProfileRichTextSection";
  text: Record<string, unknown>;
};

export type SubscribeSection = Section & {
  type: "SellerProfileSubscribeSection";
  button_label: string;
};

export type FeaturedProductSection = Section & {
  type: "SellerProfileFeaturedProductSection";
  // Explicit `undefined` is how the editor clears the selection (serialized as absent).
  featured_product_id?: string | undefined;
};

export type WishlistsSection = Section & {
  type: "SellerProfileWishlistsSection";
  shown_wishlists: string[];
};

export type ProfileSection =
  | ProductsSection
  | PostsSection
  | RichTextSection
  | SubscribeSection
  | FeaturedProductSection
  | WishlistsSection;

// `field` names the one setting the server refused, so the page can mark it.
export class ProfileSettingsError extends ResponseError {
  constructor(
    message: string,
    readonly field?: string,
  ) {
    super(message);
  }
}

export const updateProfileSettings = async (
  profileSettings: Partial<ProfileSettings> & {
    // custom_html is write-only and clear-only from this surface (sent as "" to reset). It is not
    // part of the server's profile_settings read payload, so it lives here rather than in the
    // ProfileSettings parser type. It rides along in the `user` payload below.
    custom_html?: string | null;
    tabs?: Tab[];
    sections?: ProfileSection[];
    // Ids of the posts the editor listed, so the server leaves other posts in a posts section alone.
    displayedPostIds?: string[];
    profileVersion?: string | null;
    knownProductIdLimit?: number;
  },
) => {
  const {
    profile_picture_blob_id,
    banner_blob_id,
    tabs,
    sections,
    displayedPostIds,
    profileVersion,
    knownProductIdLimit,
    font,
    background_color,
    highlight_color,
    border_radius,
    button_hover,
    profile_layout,
    ...user
  } = profileSettings;
  // The theme fields live on seller_profile, not user, and must be pulled out of the rest-spread
  // above — anything left in `user` is sent as a User attribute and the profile policy would
  // reject them there.
  const sellerProfile = { font, background_color, highlight_color, border_radius, button_hover, profile_layout };
  const hasSellerProfileChanges = Object.values(sellerProfile).some((value) => value !== undefined);
  const response = await request({
    method: "PUT",
    url: Routes.profile_path(),
    accept: "json",
    data: {
      user,
      profile_picture_blob_id,
      banner_blob_id,
      ...(hasSellerProfileChanges ? { seller_profile: sellerProfile } : {}),
      // Omit pages/sections entirely when the caller didn't pass them, so a settings-only save
      // doesn't replace (and prune) the server's section list. When they are sent, profile_version
      // lets the server reject the write if the layout changed elsewhere since this editor loaded.
      ...(tabs !== undefined ? { tabs } : {}),
      ...(sections !== undefined
        ? {
            sections: sections.map((section) =>
              section.type === "SellerProfilePostsSection"
                ? { ...section, displayed_posts: displayedPostIds }
                : section,
            ),
          }
        : {}),
      ...(profileVersion !== undefined ? { profile_version: profileVersion } : {}),
      ...(knownProductIdLimit !== undefined ? { known_product_id_limit: knownProductIdLimit } : {}),
    },
  });
  const json = cast<{ success: false; error_message: string; error_field?: string } | { success: true }>(
    await response.json(),
  );
  if (!json.success) throw new ProfileSettingsError(json.error_message, json.error_field);
};

export const getProduct = async (id: string) => {
  const response = await request({
    method: "GET",
    url: Routes.profile_product_path(id),
    accept: "json",
  });
  if (!response.ok) throw new ResponseError();
  return cast<ProductProps>(await response.json());
};

export const unlinkTwitter = async () => {
  const response = await request({
    method: "POST",
    url: Routes.unlink_twitter_settings_connections_path(),
    accept: "json",
  });
  const json = cast<{ success: false; error_message: string } | { success: true }>(await response.json());
  if (!json.success) throw new ResponseError(json.error_message);
};

export const unlinkYoutube = async () => {
  const response = await request({
    method: "POST",
    url: "/settings/connections/unlink_youtube",
    accept: "json",
  });
  const json = cast<{ success: false; error_message: string } | { success: true }>(await response.json());
  if (!json.success) throw new ResponseError(json.error_message);
};

export const unlinkInstagram = async () => {
  const response = await request({
    method: "POST",
    url: "/settings/connections/unlink_instagram",
    accept: "json",
  });
  const json = cast<{ success: false; error_message: string } | { success: true }>(await response.json());
  if (!json.success) throw new ResponseError(json.error_message);
};

export const unlinkTiktok = async () => {
  const response = await request({
    method: "POST",
    url: "/settings/connections/unlink_tiktok",
    accept: "json",
  });
  const json = cast<{ success: false; error_message: string } | { success: true }>(await response.json());
  if (!json.success) throw new ResponseError(json.error_message);
};
