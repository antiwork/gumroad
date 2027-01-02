import { Link, router, usePage } from "@inertiajs/react";
import { isEqual } from "lodash-es";
import * as React from "react";

import { ProfileSettingsError, updateProfileSettings as saveProfileSettings } from "$app/data/profile_settings";
import {
  ProfileSettingsForm,
  changedProfileSettings,
  rebaseProfileSettings,
} from "$app/pages/Settings/Profile/profileSettingsForm";
import { CreatorProfile } from "$app/parsers/profile";
import { cast } from "$app/utils/cast";
import { assertResponseError } from "$app/utils/request";
import { themePreviewStyle } from "$app/utils/themePreview";

import { Button, NavigationButton } from "$app/components/Button";
import { type EmailConfirmation, EmailConfirmationBanner } from "$app/components/EmailConfirmationBanner";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { Preview } from "$app/components/Preview";
import { PreviewChrome, PreviewSidebar, WithPreviewSidebar } from "$app/components/PreviewSidebar";
import { Props as ProfileProps } from "$app/components/Profile";
import { EditProfile, ProfileEditorProps, ProfileEditorState } from "$app/components/Profile/EditPage";
import { ProfileLandingPagePreview } from "$app/components/Profile/LandingPagePreview";
import { Layout as ProfileLayout } from "$app/components/Profile/Layout";
import { Section as PublicSection } from "$app/components/Profile/Sections";
import { ProfileSectionsForm } from "$app/components/Profile/SectionsForm";
import { BannerInput } from "$app/components/Profile/Settings/BannerInput";
import { LayoutInput } from "$app/components/Profile/Settings/LayoutInput";
import { LogoInput } from "$app/components/Profile/Settings/LogoInput";
import { showAlert } from "$app/components/server-components/Alert";
import { ToggleSettingRow } from "$app/components/SettingRow";
import { postToMobileApp } from "$app/components/Settings/Layout";
import { ShareButtons } from "$app/components/ShareButtons";
import { AgentSupportFallbackNote } from "$app/components/Support/AgentSupportFallbackNote";
import { ThemeFields } from "$app/components/ThemeFields";
import { Alert } from "$app/components/ui/Alert";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { PageHeader } from "$app/components/ui/PageHeader";
import { Tab, Tabs } from "$app/components/ui/Tabs";
import { Textarea } from "$app/components/ui/Textarea";
import { usePageHeaderOffset } from "$app/components/ui/usePageHeaderOffset";
import { useReactNativeMessage } from "$app/components/useReactNativeMessage";

type ProfileSettingsTab = "about" | "design" | "pages" | "share";

// How long the user's most recent answer to the unsaved-changes prompt stays reusable for a
// retry of the same navigation. Long enough to absorb a burst of repeated attempts (the bug
// this guards against), short enough that a deliberate second click a few seconds later asks again.
const LEAVE_ANSWER_REUSE_WINDOW_MS = 2000;

type ProfilePageProps = {
  profile_settings: ProfileSettingsForm;
  editable_profile: ProfileEditorProps;
  default_products_section: PublicSection | null;
  profile_version: string;
  known_product_id_limit: number;
  custom_html_pages_enabled: boolean;
  has_custom_landing_page: boolean;
  seller_fonts_css_source: string;
  theme_options: { border_radii: Record<string, string>; button_hover_offsets: Record<string, string> };
  username: string;
  email_confirmation?: EmailConfirmation | null;
  profile_banner_enabled: boolean;
  profile_layouts_enabled: boolean;
} & ProfileProps;

export default function SettingsPage() {
  const {
    creator_profile,
    profile_settings,
    editable_profile,
    default_products_section,
    profile_version,
    known_product_id_limit,
    custom_html_pages_enabled,
    has_custom_landing_page,
    seller_fonts_css_source,
    theme_options,
    username,
    email_confirmation,
    profile_banner_enabled,
    profile_layouts_enabled,
    banner_url,
  } = cast<ProfilePageProps>(usePage().props);
  const loggedInUser = useLoggedInUser();
  const [creatorProfile, setCreatorProfile] = React.useState(creator_profile);
  React.useEffect(() => setCreatorProfile(creator_profile), [creator_profile]);
  const updateCreatorProfile = (newProfile: Partial<CreatorProfile>) =>
    setCreatorProfile((prevProfile) => ({ ...prevProfile, ...newProfile }));
  const [bannerUrl, setBannerUrl] = React.useState(banner_url ?? null);
  React.useEffect(() => setBannerUrl(banner_url ?? null), [banner_url]);
  const [editableProfile, setEditableProfile] = React.useState(editable_profile);
  const lastSavedProfile = React.useRef<ProfileEditorState>({
    sections: editable_profile.sections,
    tabs: editable_profile.tabs,
  });
  const [selectedProfilePageIndex, setSelectedProfilePageIndex] = React.useState(0);
  React.useEffect(() => {
    const previousBaseline = lastSavedProfile.current;
    lastSavedProfile.current = { sections: editable_profile.sections, tabs: editable_profile.tabs };
    setEditableProfile((prevProfile) =>
      isEqual(prevProfile.sections, previousBaseline.sections) && isEqual(prevProfile.tabs, previousBaseline.tabs)
        ? editable_profile
        : prevProfile,
    );
  }, [editable_profile]);
  const handleProfileEditorChange = React.useCallback((updates: ProfileEditorState & { selectedTabIndex: number }) => {
    setSelectedProfilePageIndex(updates.selectedTabIndex);
    setEditableProfile((prevProfile) =>
      isEqual(prevProfile.sections, updates.sections) && isEqual(prevProfile.tabs, updates.tabs)
        ? prevProfile
        : { ...prevProfile, ...updates },
    );
  }, []);
  const previewTabIndex = Math.min(selectedProfilePageIndex, Math.max(editableProfile.tabs.length - 1, 0));
  const selectedPreviewSectionIds = React.useMemo(
    () => new Set(editableProfile.tabs[previewTabIndex]?.sections ?? []),
    [editableProfile.tabs, previewTabIndex],
  );
  const previewSectionCount = editableProfile.sections.filter((section) =>
    selectedPreviewSectionIds.has(section.id),
  ).length;
  const previewDefaultSection = editableProfile.sections.length === 0 ? default_products_section : null;

  const [profileSettings, setProfileSettings] = React.useState(profile_settings);
  const lastSavedSettings = React.useRef(profile_settings);
  React.useEffect(() => {
    const previousBaseline = lastSavedSettings.current;
    lastSavedSettings.current = profile_settings;
    setProfileSettings((current) => rebaseProfileSettings(current, previousBaseline, profile_settings));
  }, [profile_settings]);
  const updateProfileSettings = (newSettings: Partial<ProfileSettingsForm>) =>
    setProfileSettings((prevSettings) => ({ ...prevSettings, ...newSettings }));
  // hide_follow_form must track the live toggle, not the saved profile, so the preview updates before saving.
  const previewCreatorProfile = React.useMemo(
    () => ({ ...creatorProfile, can_edit: false, hide_follow_form: profileSettings.hide_follow_form }),
    [creatorProfile, profileSettings.hide_follow_form],
  );

  const uid = React.useId();
  const [tab, setTab] = React.useState<ProfileSettingsTab>("about");
  const profileUrl = creatorProfile.subdomain ? Routes.root_url({ host: creatorProfile.subdomain }) : Routes.root_url();

  const [isSaving, setIsSaving] = React.useState(false);
  const followRedirectUrlRef = React.useRef<HTMLInputElement>(null);
  // A new object for each refused save, so a second refusal moves the seller to the field again.
  const [followRedirectUrlError, setFollowRedirectUrlError] = React.useState<{ message: string } | null>(null);
  React.useEffect(() => {
    if (!followRedirectUrlError) return;
    followRedirectUrlRef.current?.focus({ preventScroll: true });
    followRedirectUrlRef.current?.scrollIntoView({ block: "center" });
  }, [followRedirectUrlError]);
  const isEmailConfirmationRequired = email_confirmation != null;
  const canUpdate =
    Boolean(loggedInUser?.policies.settings_profile.update) && !isEmailConfirmationRequired && !isSaving;
  const isDirty =
    !isEqual(profileSettings, lastSavedSettings.current) ||
    !isEqual(editableProfile.sections, lastSavedProfile.current.sections) ||
    !isEqual(editableProfile.tabs, lastSavedProfile.current.tabs);
  const canSave = canUpdate && isDirty;

  const isDirtyRef = React.useRef(isDirty);
  isDirtyRef.current = isDirty;
  const headerRef = usePageHeaderOffset();
  // Remembers the user's most recent answer to the unsaved-changes prompt so that a burst of
  // navigation attempts (for example a caller that retries after being blocked, or several visits
  // queued while the dialog was open) reuses that answer instead of opening one dialog per attempt.
  // Without this, sellers saw the same confirm dialog dozens of times in a row. We record which
  // URL the answer was for and only reuse the answer for that same destination: a "leave" grant
  // must not let an unrelated navigation ride on it, and a "stay" refusal must not silently
  // swallow a deliberate click somewhere else — a new destination always prompts again.
  const lastLeaveAnswer = React.useRef<{ time: number; allowed: boolean; href: string } | null>(null);
  React.useEffect(() => {
    const beforeUnload = (e: BeforeUnloadEvent) => {
      if (isDirtyRef.current) e.preventDefault();
    };
    window.addEventListener("beforeunload", beforeUnload);
    const removeInertiaListener = router.on("before", (event) => {
      const visit = event.detail.visit;
      if (!isDirtyRef.current || visit.method !== "get") return;
      // Background requests never discard the editor's local state, so they must not prompt:
      // - prefetch: Inertia warming a link on hover
      // - async: polling-style requests that update props in place (router.reload sets this,
      //   which covers our own post-save reload and the preview refresh)
      // - preserveState visits: the component stays mounted with its state intact
      // Note we intentionally do NOT exempt plain same-path visits: a regular GET to the current
      // path defaults to preserveState: false, so Inertia's React adapter remounts the page with
      // a new key and the pending edits are lost — exactly the loss this prompt protects against.
      if (visit.prefetch || visit.async || visit.preserveState === true) return;
      const previousAnswer = lastLeaveAnswer.current;
      if (
        previousAnswer &&
        Date.now() - previousAnswer.time < LEAVE_ANSWER_REUSE_WINDOW_MS &&
        previousAnswer.href === visit.url.href
      ) {
        // Reuse the answer only for the same destination the user was asked about. A retry of
        // that navigation repeats their choice — "stay" blocks it again silently, "leave" lets it
        // through — while a click to a different destination is a genuinely new navigation and
        // falls through to a fresh prompt.
        if (!previousAnswer.allowed) {
          event.preventDefault();
        }
        return;
      }
      // eslint-disable-next-line no-alert
      const allowed = window.confirm(
        "You have unsaved changes that will be lost if you leave this page. Leave anyway?",
      );
      lastLeaveAnswer.current = { time: Date.now(), allowed, href: visit.url.href };
      if (!allowed) event.preventDefault();
    });
    return () => {
      window.removeEventListener("beforeunload", beforeUnload);
      removeInertiaListener();
    };
  }, []);

  const save = async (): Promise<boolean> => {
    if (!canUpdate) return false;
    setIsSaving(true);
    const settings = profileSettings;
    const previousSettings = lastSavedSettings.current;
    const changedSettings = changedProfileSettings(settings, previousSettings);
    const { sections, tabs } = editableProfile;
    // Only submit pages/sections when they actually changed. A save that left them untouched
    // (e.g. editing just the name or bio) must not resend a now-stale list, or the server would
    // prune sections another tab/device added in the meantime. When they did change, profileVersion
    // lets the server reject the save if the layout changed elsewhere since this editor loaded.
    const profileChanged =
      !isEqual(sections, lastSavedProfile.current.sections) || !isEqual(tabs, lastSavedProfile.current.tabs);
    try {
      await saveProfileSettings({
        ...changedSettings,
        ...(profileChanged
          ? {
              tabs,
              sections,
              displayedPostIds: editableProfile.posts.map((post) => post.id),
              profileVersion: profile_version,
              knownProductIdLimit: known_product_id_limit,
            }
          : {}),
      });
      lastSavedSettings.current = settings;
      lastSavedProfile.current = { sections, tabs };
      isDirtyRef.current = false;
      await new Promise<void>((resolve) => router.reload({ onFinish: () => resolve() }));
      showAlert("Changes saved!", "success");
      return true;
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
      if (e instanceof ProfileSettingsError && e.field === "follow_redirect_url") {
        setTab("about");
        setFollowRedirectUrlError({ message: e.message });
      }
      return false;
    } finally {
      setIsSaving(false);
    }
  };

  const isMobileAppWebView = Boolean(usePage<{ is_mobile_app_web_view?: boolean }>().props.is_mobile_app_web_view);

  useReactNativeMessage((data) => {
    if (data.type === "mobileAppSettingsSave") void save();
  });

  React.useEffect(() => {
    if (!isMobileAppWebView) return;
    postToMobileApp({ type: "settingsCanUpdate", canUpdate: canSave });
  }, [isMobileAppWebView, canSave]);

  // Pin the chosen background too: #ffffff is a saved theme value, not an instruction to inherit
  // the dashboard's colour scheme. The preview must match the buyer-facing stylesheet.
  // --radius-sm is derived from --radius on :root, so the preview has to restate it.
  const previewRadius = theme_options.border_radii[profileSettings.border_radius];
  const previewHoverOffset = theme_options.button_hover_offsets[profileSettings.button_hover];

  const customLandingPageActive = custom_html_pages_enabled && has_custom_landing_page;
  const showPagesTab = !customLandingPageActive;
  const showCustomLandingPagePreview = customLandingPageActive && tab !== "design";
  const showThemeWithoutPublicUrl = customLandingPageActive && tab === "design";

  const renderTab = (key: ProfileSettingsTab, label: string) => (
    <Tab
      isSelected={tab === key}
      className="cursor-pointer"
      onClick={() => setTab(key)}
      onKeyDown={(e) => {
        if (e.key === "Enter" || e.key === " ") {
          e.preventDefault();
          setTab(key);
        }
      }}
      tabIndex={0}
    >
      {label}
    </Tab>
  );

  const tabBar = (
    <Tabs aria-label="Profile settings sections">
      {renderTab("about", "About")}
      {renderTab("design", "Design")}
      {showPagesTab ? renderTab("pages", "Pages") : null}
      {renderTab("share", "Share")}
    </Tabs>
  );

  const previewSidebar = (
    <PreviewSidebar>
      <PreviewChrome
        title={profileSettings.name || username}
        url={showThemeWithoutPublicUrl ? undefined : profileUrl}
        link={
          showThemeWithoutPublicUrl
            ? undefined
            : (props) => (
                <NavigationButton
                  {...props}
                  disabled={isSaving}
                  href={profileUrl}
                  onClick={(evt) => {
                    evt.preventDefault();
                    // Persist pending edits before previewing, but only when there's something to save -
                    // an unconditional save from a stale, locally-clean tab creates needless writes.
                    if (canSave) {
                      // Open the tab NOW, while we still have the user's click activation, then point it
                      // at the profile once the save finishes. Calling window.open after the await instead
                      // gets popup-blocked on iOS Safari (the async gap consumes the transient activation),
                      // which matters because the mobile preview pane is this button's main audience.
                      // On a failed save, close the reserved tab so we don't surface a stale preview.
                      const previewWindow = window.open("about:blank", "_blank");
                      void save().then((saved) => {
                        if (!saved) previewWindow?.close();
                        else if (previewWindow) previewWindow.location.href = profileUrl;
                        else window.open(profileUrl, "_blank");
                      });
                    } else window.open(profileUrl, "_blank");
                  }}
                />
              )
        }
      >
        {showCustomLandingPagePreview ? (
          <ProfileLandingPagePreview username={username} name={profileSettings.name} bio={profileSettings.bio} />
        ) : (
          <Preview
            scaleFactor={0.4}
            style={themePreviewStyle({
              ...profileSettings,
              radius: previewRadius,
              hoverOffset: previewHoverOffset,
            })}
          >
            <div inert>
              <ProfileLayout
                creatorProfile={previewCreatorProfile}
                hideFollowForm={(!previewSectionCount && !previewDefaultSection) || profileSettings.hide_follow_form}
                layout={profileSettings.profile_layout}
                bio={profileSettings.bio}
                bannerUrl={bannerUrl}
              >
                <EditProfile
                  {...editableProfile}
                  creator_profile={previewCreatorProfile}
                  bio={profileSettings.bio}
                  banner_url={bannerUrl}
                  controls={false}
                  selectedTabIndex={previewTabIndex}
                  defaultSection={previewDefaultSection}
                />
              </ProfileLayout>
            </div>
          </Preview>
        )}
      </PreviewChrome>
    </PreviewSidebar>
  );

  return (
    <>
      {/* Outside the preview, which phones keep unmounted until it is opened. */}
      <link rel="preconnect" href="https://fonts.googleapis.com" crossOrigin="anonymous" />
      <link rel="preconnect" href="https://fonts.gstatic.com" crossOrigin="anonymous" />
      <link rel="stylesheet" href={seller_fonts_css_source} />
      {isMobileAppWebView ? (
        <div className="border-b border-border p-4 md:p-8">{tabBar}</div>
      ) : (
        <PageHeader
          ref={headerRef}
          className="sticky top-0 z-10 bg-body"
          title="Profile settings"
          actions={
            <Button color="accent" onClick={() => void save()} disabled={!canSave}>
              Update profile
            </Button>
          }
        >
          {tabBar}
        </PageHeader>
      )}
      <WithPreviewSidebar>
        <div>
          {email_confirmation ? (
            <div className="p-4 pb-0 md:p-8 md:pb-0">
              <EmailConfirmationBanner {...email_confirmation}>
                {email_confirmation.email ? (
                  <>
                    Confirm your email address (<b>{email_confirmation.email}</b>) before you can save changes to your
                    profile.
                  </>
                ) : (
                  <>Add and confirm an email address before you can save changes to your profile.</>
                )}
              </EmailConfirmationBanner>
            </div>
          ) : null}
          {tab === "about" ? (
            <section className="grid gap-8 p-4! md:p-8! mobile-app:gap-4">
              <header className="mobile-app:-mb-2">
                <h2>About you</h2>
              </header>
              <Fieldset>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-name`}>Name</Label>
                </FieldsetTitle>
                <Input
                  id={`${uid}-name`}
                  type="text"
                  value={profileSettings.name ?? ""}
                  disabled={!canUpdate}
                  onChange={(evt) => {
                    updateCreatorProfile({ name: evt.target.value });
                    updateProfileSettings({ name: evt.target.value });
                  }}
                />
              </Fieldset>
              <Fieldset>
                <FieldsetTitle>
                  <Label htmlFor={`${uid}-bio`}>Bio</Label>
                </FieldsetTitle>
                <Textarea
                  id={`${uid}-bio`}
                  value={profileSettings.bio ?? ""}
                  disabled={!canUpdate}
                  onChange={(e) => updateProfileSettings({ bio: e.target.value })}
                />
              </Fieldset>
              <LogoInput
                logoUrl={creatorProfile.avatar_url}
                onChange={(blob) => {
                  updateCreatorProfile({
                    avatar_url: blob ? Routes.s3_utility_cdn_url_for_blob_path({ key: blob.key }) : "",
                  });
                  updateProfileSettings({ profile_picture_blob_id: blob?.signedId ?? null });
                }}
                disabled={!canUpdate}
              />
              <Fieldset>
                <ToggleSettingRow
                  value={profileSettings.product_page_storefront_enabled}
                  onChange={(value) => updateProfileSettings({ product_page_storefront_enabled: value })}
                  disabled={!canUpdate}
                  label="Show your storefront on product pages"
                />
                <FieldsetDescription>
                  Product pages display your profile header above the product and the rest of your products below it, so
                  buyers landing on a shared link can browse your whole store.
                </FieldsetDescription>
              </Fieldset>
              <Fieldset>
                <ToggleSettingRow
                  value={profileSettings.hide_follow_form}
                  onChange={(value) => updateProfileSettings({ hide_follow_form: value })}
                  disabled={!canUpdate}
                  label="Hide the subscribe form in your storefront header"
                />
                <FieldsetDescription>
                  Removes the email subscribe box from the header shown across your storefront: your profile, product
                  pages, posts, wishlists, and your affiliate signup page. To redesign the whole page, use custom HTML
                  from Pages.
                </FieldsetDescription>
              </Fieldset>
              {profileSettings.follow_redirect_url !== null ? (
                <Fieldset state={followRedirectUrlError ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-follow-redirect-url`}>Where to send new subscribers</Label>
                  </FieldsetTitle>
                  <Input
                    ref={followRedirectUrlRef}
                    id={`${uid}-follow-redirect-url`}
                    type="url"
                    placeholder="https://example.com/welcome"
                    value={profileSettings.follow_redirect_url}
                    disabled={!canUpdate}
                    aria-invalid={followRedirectUrlError !== null}
                    aria-describedby={`${uid}-follow-redirect-url-description`}
                    onChange={(evt) => {
                      setFollowRedirectUrlError(null);
                      updateProfileSettings({ follow_redirect_url: evt.target.value });
                    }}
                  />
                  <FieldsetDescription id={`${uid}-follow-redirect-url-description`}>
                    {followRedirectUrlError?.message ??
                      "Subscribers land here after they confirm their email address. Leave it empty to send them to your Gumroad profile."}
                  </FieldsetDescription>
                </Fieldset>
              ) : null}
              {profileSettings.hide_wishlist_button !== null ? (
                <Fieldset>
                  <ToggleSettingRow
                    value={profileSettings.hide_wishlist_button}
                    onChange={(value) => updateProfileSettings({ hide_wishlist_button: value })}
                    disabled={!canUpdate}
                    label="Hide the wishlist button on your product pages"
                  />
                  <FieldsetDescription>Products that buyers already saved stay in their wishlists.</FieldsetDescription>
                </Fieldset>
              ) : null}
            </section>
          ) : tab === "design" ? (
            <section className="grid gap-8 p-4! md:p-8! mobile-app:gap-4">
              {customLandingPageActive ? (
                <Alert role="status" variant="info">
                  Your custom profile page uses its own design. This preview shows the theme used on your product pages
                  and other Gumroad surfaces.
                </Alert>
              ) : null}
              {profile_layouts_enabled && !customLandingPageActive ? (
                <LayoutInput
                  value={profileSettings.profile_layout}
                  onChange={(value) => updateProfileSettings({ profile_layout: value })}
                  disabled={!canUpdate}
                />
              ) : null}
              {profile_banner_enabled && !customLandingPageActive ? (
                <BannerInput
                  bannerUrl={bannerUrl}
                  onChange={(blob) => {
                    setBannerUrl(blob ? Routes.s3_utility_cdn_url_for_blob_path({ key: blob.key }) : null);
                    updateProfileSettings({ banner_blob_id: blob?.signedId ?? null });
                  }}
                  disabled={!canUpdate}
                />
              ) : null}
              <ThemeFields
                value={profileSettings}
                onChange={updateProfileSettings}
                borderRadii={theme_options.border_radii}
                disabled={!canUpdate}
              />
              <Fieldset>
                <ToggleSettingRow
                  value={profileSettings.button_hover === "lift"}
                  onChange={(value) => updateProfileSettings({ button_hover: value ? "lift" : "none" })}
                  disabled={!canUpdate}
                  label="Button hover effect"
                />
                <FieldsetDescription>
                  Buttons lift and show a shadow when a visitor points at them. Turn this off for static buttons.
                </FieldsetDescription>
              </Fieldset>
            </section>
          ) : tab === "pages" && showPagesTab ? (
            <>
              <section className="grid gap-8 p-4! md:p-8! mobile-app:gap-4">
                <Alert role="status" variant="info">
                  Use this editor to lay out your profile with sections. You can also build a fully custom page with
                  your own agent. Open your{" "}
                  <Link href={Routes.edit_page_path("profile")} className="underline">
                    Home page under Pages
                  </Link>{" "}
                  to get the prompt for it.
                </Alert>
                <AgentSupportFallbackNote subject="Help with my profile page" />
              </section>
              <section aria-label="Profile section editor">
                <ProfileSectionsForm
                  {...editableProfile}
                  creator_profile={creatorProfile}
                  bio={profileSettings.bio}
                  onChange={handleProfileEditorChange}
                  disabled={!canUpdate}
                />
              </section>
            </>
          ) : (
            <section className="grid gap-8 p-4! md:p-8! mobile-app:gap-4">
              <header className="mobile-app:-mb-2">
                <h2>Share</h2>
              </header>
              <ShareButtons
                url={profileUrl}
                twitterText={`Check out ${profileSettings.name || username} on @Gumroad`}
                facebookText={profileSettings.name || username}
              />
            </section>
          )}
        </div>
        {previewSidebar}
      </WithPreviewSidebar>
    </>
  );
}
