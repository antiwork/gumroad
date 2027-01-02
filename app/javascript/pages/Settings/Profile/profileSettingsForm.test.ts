import { describe, expect, it } from "vitest";

import {
  ProfileSettingsForm,
  changedProfileSettings,
  rebaseProfileSettings,
} from "$app/pages/Settings/Profile/profileSettingsForm";
import { themeColors } from "$app/utils/themePreview";

const settings = (overrides: Partial<ProfileSettingsForm> = {}): ProfileSettingsForm => ({
  name: "Seller",
  bio: "Original bio",
  profile_picture_blob_id: "avatar-1",
  banner_blob_id: "banner-1",
  font: "ABC Favorit",
  background_color: "#ffffff",
  highlight_color: "#ff90e8",
  border_radius: "small",
  button_hover: "lift",
  profile_layout: "classic",
  product_page_storefront_enabled: false,
  hide_follow_form: false,
  hide_wishlist_button: false,
  follow_redirect_url: "",
  ...overrides,
});

describe("profile settings synchronization", () => {
  it("adopts refreshed server values for fields the dirty form did not edit", () => {
    const baseline = settings();
    const current = settings({ bio: "Local bio edit" });
    const incoming = settings({
      name: "Concurrent name",
      font: "Domine",
      background_color: "#000000",
      highlight_color: "#009a49",
    });

    expect(rebaseProfileSettings(current, baseline, incoming)).toEqual({
      ...incoming,
      bio: "Local bio edit",
    });
  });

  it("preserves local edits while rebasing other fields", () => {
    const baseline = settings();
    const current = settings({ background_color: "#123456" });
    const incoming = settings({ background_color: "#000000", highlight_color: "#009a49" });

    expect(rebaseProfileSettings(current, baseline, incoming)).toEqual({
      ...incoming,
      background_color: "#123456",
    });
  });

  it("includes a removed banner among dirty settings", () => {
    expect(changedProfileSettings(settings({ banner_blob_id: null }), settings())).toEqual({ banner_blob_id: null });
  });

  it("keeps a local banner while adopting a refreshed avatar", () => {
    const current = settings({ banner_blob_id: "banner-2" });
    const incoming = settings({ banner_blob_id: "banner-3", profile_picture_blob_id: "avatar-2" });

    expect(rebaseProfileSettings(current, settings(), incoming)).toEqual({
      ...incoming,
      banner_blob_id: "banner-2",
    });
  });

  it("includes hide_wishlist_button among dirty settings and keeps an unsaved change on a refresh", () => {
    const baseline = settings();
    const current = settings({ hide_wishlist_button: true });

    expect(changedProfileSettings(current, baseline)).toEqual({ hide_wishlist_button: true });
    expect(rebaseProfileSettings(current, baseline, settings()).hide_wishlist_button).toBe(true);
    expect(rebaseProfileSettings(baseline, baseline, current).hide_wishlist_button).toBe(true);
  });

  it("includes follow_redirect_url among dirty settings and keeps an unsaved change on a refresh", () => {
    const baseline = settings();
    const current = settings({ follow_redirect_url: "https://example.com" });

    expect(changedProfileSettings(current, baseline)).toEqual({ follow_redirect_url: "https://example.com" });
    expect(rebaseProfileSettings(current, baseline, settings()).follow_redirect_url).toBe("https://example.com");
    expect(rebaseProfileSettings(baseline, baseline, current).follow_redirect_url).toBe("https://example.com");
  });

  it("includes hide_follow_form among dirty settings", () => {
    const baseline = settings();
    const current = settings({ hide_follow_form: true });

    expect(changedProfileSettings(current, baseline)).toEqual({ hide_follow_form: true });
  });

  it("includes the corner and button hover choices among dirty settings", () => {
    const baseline = settings();
    const current = settings({ border_radius: "none", button_hover: "none" });

    expect(changedProfileSettings(current, baseline)).toEqual({ border_radius: "none", button_hover: "none" });
  });

  it("keeps a local layout choice while adopting a refreshed corner choice", () => {
    const current = settings({ profile_layout: "centered" });
    const incoming = settings({ border_radius: "large" });

    expect(changedProfileSettings(current, settings())).toEqual({ profile_layout: "centered" });
    expect(rebaseProfileSettings(current, settings(), incoming)).toEqual({ ...incoming, profile_layout: "centered" });
  });

  it("keeps a local corner choice while adopting a refreshed button hover", () => {
    const baseline = settings();
    const current = settings({ border_radius: "large" });
    const incoming = settings({ button_hover: "none" });

    expect(rebaseProfileSettings(current, baseline, incoming)).toEqual({
      ...incoming,
      border_radius: "large",
    });
  });

  it("submits only fields that remain changed after a rebase", () => {
    const baseline = settings();
    const current = settings({ bio: "Local bio edit" });
    const incoming = settings({ background_color: "#000000", highlight_color: "#009a49" });
    const rebased = rebaseProfileSettings(current, baseline, incoming);

    expect(changedProfileSettings(rebased, incoming)).toEqual({ bio: "Local bio edit" });
  });

  it("matches the live primary-button foreground for saturated backgrounds", () => {
    expect(themeColors("#ff0000", "#ff90e8")).toMatchObject({
      "--color": "0 0 0",
      "--contrast-primary": "255 255 255",
    });
  });
});
