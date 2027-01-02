export type CreatorProfile = {
  external_id: string;
  avatar_url: string;
  name: string;
  twitter_handle: string | null;
  youtube_channel_id?: string | null;
  subdomain: string | null;
  is_verified: boolean;
  can_edit: boolean;
  // Set only when this seller's subscribe form must pass a CAPTCHA — sellers we
  // have reviewed and marked compliant get no challenge. Optional because
  // several previews build a CreatorProfile client-side without one; a missing
  // key and a null key both mean "no challenge".
  follow_recaptcha_site_key?: string | null;
  // Seller setting: hides the header subscribe box. Missing means shown.
  hide_follow_form?: boolean;
  // Present only while seller_reputation_summary is enabled for the seller;
  // null when they miss the display thresholds (10+ reviews across 2+ products).
  reputation?: SellerReputation | null;
};

export type SellerReputation = { average: number; count: number; products_count: number };

export type Tab = { name: string; sections: string[] };
// Mirrors SellerProfile::PROFILE_LAYOUT_CHOICES.
export type ProfileLayoutName = "classic" | "centered" | "sidebar";
export type ProfileSettings = {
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
  hide_wishlist_button: boolean | null;
  follow_redirect_url: string | null;
};
