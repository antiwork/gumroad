// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { ProfileSettingsForm } from "$app/pages/Settings/Profile/profileSettingsForm";
// Imported statically: transforming the page's component tree inside a hook exceeds
// vitest's default hookTimeout.
import SettingsPage from "$app/pages/Settings/Profile/Show";

import { UserAgentProvider } from "$app/components/UserAgent";

vi.stubGlobal("SSR", false);
vi.stubGlobal(
  "Routes",
  new Proxy({}, { get: (_target, name: string) => () => `/${name.replace(/_path$|_url$/u, "")}` }),
);

// usePage reads from a store so router.reload can hand the page fresh server props, as Inertia does.
const page = vi.hoisted(() => {
  const listeners = new Set<() => void>();
  const state: { props: Record<string, unknown>; reloadProps: Record<string, unknown> | null } = {
    props: {},
    reloadProps: null,
  };
  return {
    state,
    set: (props: Record<string, unknown>) => {
      state.props = props;
      listeners.forEach((listener) => listener());
    },
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
  };
});
vi.mock("@inertiajs/react", () => ({
  usePage: () => ({ props: React.useSyncExternalStore(page.subscribe, () => page.state.props) }),
  router: {
    on: () => () => {},
    reload: ({ onFinish }: { onFinish: () => void }) => {
      if (page.state.reloadProps) page.set(page.state.reloadProps);
      onFinish();
    },
  },
  Link: ({ href, children }: { href: string; children: React.ReactNode }) => <a href={href}>{children}</a>,
}));
const canUpdate = vi.hoisted(() => ({ current: true }));
vi.mock("$app/components/LoggedInUser", () => ({
  useLoggedInUser: () => ({ policies: { settings_profile: { update: canUpdate.current } } }),
}));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));
// The storefront inside the preview needs app-wide providers; these tests read the theme variables
// the real Preview wrapper carries, not the page rendered in it.
vi.mock("$app/components/Profile/Layout", () => ({
  Layout: ({
    layout,
    hideFollowForm,
    children,
  }: {
    layout: string;
    hideFollowForm: boolean;
    children: React.ReactNode;
  }) => (
    <div data-testid="preview-layout" data-layout={layout} data-hide-follow-form={hideFollowForm}>
      {children}
    </div>
  ),
}));
// Its iframe would navigate for real in happy-dom.
vi.mock("$app/components/Profile/LandingPagePreview", () => ({ ProfileLandingPagePreview: () => null }));
vi.mock("$app/components/Profile/EditPage", () => ({
  EditProfile: ({
    banner_url,
    defaultSection,
  }: {
    banner_url?: string | null;
    defaultSection?: { id: string } | null;
  }) => (
    <>
      {banner_url ? <img alt="Preview banner" src={banner_url} /> : null}
      {defaultSection ? <div data-testid="preview-default-section">{defaultSection.id}</div> : null}
    </>
  ),
}));
// The real updateProfileSettings runs, so the save goes through its seller_profile/user split.
const request = vi.hoisted(() => vi.fn<(options: { data: Record<string, unknown> }) => Promise<Response>>());
vi.mock("$app/utils/request", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/utils/request")>()),
  request,
}));

const creatorProfile = {
  external_id: "seller-external-id",
  avatar_url: "https://example.com/avatar.png",
  name: "Seller",
  twitter_handle: null,
  subdomain: "seller.example.com",
  is_verified: false,
  can_edit: true,
  hide_follow_form: false,
  hide_wishlist_button: null,
};

const settings = (overrides: Partial<ProfileSettingsForm> = {}): ProfileSettingsForm => ({
  name: "Seller",
  bio: null,
  font: "ABC Favorit",
  background_color: "#ffffff",
  highlight_color: "#ff90e8",
  border_radius: "small",
  button_hover: "lift",
  profile_layout: "classic",
  profile_picture_blob_id: null,
  banner_blob_id: null,
  product_page_storefront_enabled: false,
  hide_follow_form: false,
  hide_wishlist_button: null,
  follow_redirect_url: null,
  ...overrides,
});

// Mirrors SellerProfile::BORDER_RADIUS_CHOICES and BUTTON_HOVER_OFFSETS as ProfilePresenter sends them.
const pageProps = (profileSettings: ProfileSettingsForm) => ({
  creator_profile: creatorProfile,
  currency_code: "usd",
  sections: [],
  tabs: [],
  bio: null,
  profile_settings: profileSettings,
  editable_profile: {
    creator_profile: creatorProfile,
    currency_code: "usd",
    sections: [],
    tabs: [],
    bio: null,
    products: [],
    posts: [],
    wishlist_options: [],
  },
  profile_version: "layout-version",
  known_product_id_limit: 0,
  custom_html_pages_enabled: false,
  has_custom_landing_page: false,
  // A data: URL, so happy-dom loads the preview stylesheet without a network lookup.
  seller_fonts_css_source: "data:text/css,",
  theme_options: {
    border_radii: { none: "0rem", small: "0.25rem", medium: "0.5rem", large: "1rem" },
    button_hover_offsets: { lift: "0.25rem", none: "0rem" },
  },
  profile_banner_enabled: false,
  banner_url: null,
  profile_layouts_enabled: false,
  username: "seller",
  email_confirmation: null,
});

const openDesignTab = (props: Record<string, unknown>) => {
  page.set(props);
  render(
    <UserAgentProvider value={{ isMobile: false, locale: "en" }}>
      <SettingsPage />
    </UserAgentProvider>,
  );
  fireEvent.click(screen.getByRole("tab", { name: "Design" }));
};

const renderDesignTab = (profileSettings = settings()) => openDesignTab(pageProps(profileSettings));

const radio = (group: string, name: string) =>
  within(screen.getByRole("radiogroup", { name: group })).getByRole("radio", { name });

const checkedRadio = (group: string) =>
  [...screen.getByRole("radiogroup", { name: group }).querySelectorAll("[role=radio]")]
    .filter((element) => element.getAttribute("aria-checked") === "true")
    .map((element) => element.textContent);

const tabStops = (group: string) =>
  [...screen.getByRole("radiogroup", { name: group }).querySelectorAll<HTMLElement>("[role=radio]")]
    .filter((element) => element.tabIndex === 0)
    .map((element) => element.textContent);

const previewStyle = () => {
  const scaled = screen.getByRole("document").firstElementChild;
  if (!(scaled instanceof HTMLElement)) throw new Error("preview is not rendered");
  return scaled.style;
};

beforeEach(() => {
  // happy-dom has no stylesheet, so without this the page settles below lg and hides the preview.
  document.documentElement.style.setProperty("--breakpoint-lg", `${window.innerWidth}px`);
  canUpdate.current = true;
  page.state.reloadProps = null;
  request.mockResolvedValue(new Response(JSON.stringify({ success: true })));
});

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe("Profile settings banner", () => {
  const withBanner = (bannerUrl: string | null, blobId: string | null, overrides = {}) => ({
    ...pageProps(settings({ banner_blob_id: blobId })),
    profile_banner_enabled: true,
    banner_url: bannerUrl,
    ...overrides,
  });

  it("hides the banner control while banners are off", () => {
    renderDesignTab();

    expect(screen.queryByText("Banner")).toBeNull();
  });

  it("hides the banner control when a custom page replaces the profile", () => {
    openDesignTab(withBanner(null, null, { custom_html_pages_enabled: true, has_custom_landing_page: true }));

    expect(screen.queryByText("Banner")).toBeNull();
  });

  it("removes the banner from the preview at once and sends the removal on save", async () => {
    openDesignTab(withBanner("https://example.com/banner.png", "banner-1"));
    expect(screen.getByAltText("Preview banner")).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Edit" }));
    fireEvent.click(await screen.findByText("Remove"));

    expect(screen.queryByAltText("Preview banner")).toBeNull();
    page.state.reloadProps = withBanner(null, null);
    fireEvent.click(screen.getByRole("button", { name: "Update profile" }));

    await waitFor(() => expect(request).toHaveBeenCalledOnce());
    const data = request.mock.calls[0]?.[0].data;
    expect(data).toMatchObject({ banner_blob_id: null, user: {} });
  });
});

describe("Profile settings layout", () => {
  const withLayouts = (overrides = {}) => ({ ...pageProps(settings()), profile_layouts_enabled: true, ...overrides });
  const layoutRadio = (name: string) =>
    within(screen.getByRole("radiogroup", { name: "Layout" })).getByRole("radio", {
      name: new RegExp(`^${name}`, "u"),
    });

  it("hides the layout control while layouts are off", () => {
    renderDesignTab();

    expect(screen.queryByRole("radiogroup", { name: "Layout" })).toBeNull();
  });

  it("hides the layout control when a custom page replaces the profile", () => {
    openDesignTab(withLayouts({ custom_html_pages_enabled: true, has_custom_landing_page: true }));

    expect(screen.queryByRole("radiogroup", { name: "Layout" })).toBeNull();
  });

  it("shows the picked layout in the preview at once and saves only the layout", async () => {
    openDesignTab(withLayouts());
    expect(layoutRadio("Classic").getAttribute("aria-checked")).toBe("true");
    expect(screen.getByTestId("preview-layout").dataset.layout).toBe("classic");

    fireEvent.click(layoutRadio("Sidebar"));

    expect(layoutRadio("Sidebar").getAttribute("aria-checked")).toBe("true");
    expect(screen.getByTestId("preview-layout").dataset.layout).toBe("sidebar");
    page.state.reloadProps = withLayouts({ profile_settings: settings({ profile_layout: "sidebar" }) });
    fireEvent.click(screen.getByRole("button", { name: "Update profile" }));

    await waitFor(() => expect(request).toHaveBeenCalledOnce());
    expect(request.mock.calls[0]?.[0].data).toMatchObject({ user: {}, seller_profile: { profile_layout: "sidebar" } });
  });
});

describe("Profile settings design tab", () => {
  it("selects the matching color preset when the stored colors are uppercase", () => {
    renderDesignTab(settings({ background_color: "#FFFFFF", highlight_color: "#000000" }));

    expect(checkedRadio("Color presets")).toEqual(["Black and white"]);
    expect(tabStops("Color presets")).toEqual(["Black and white"]);
  });

  it("saves a preset, corner and hover choice and keeps them selected after the reload", async () => {
    renderDesignTab();

    fireEvent.click(radio("Color presets", "Dark"));
    fireEvent.click(radio("Corners", "Large"));
    fireEvent.click(screen.getByRole("switch", { name: "Button hover effect" }));

    expect(previewStyle().getPropertyValue("--radius")).toBe("1rem");
    expect(previewStyle().getPropertyValue("--radius-sm")).toBe("1rem");
    expect(previewStyle().getPropertyValue("--button-hover-offset")).toBe("0rem");

    const saved = {
      background_color: "#000000",
      highlight_color: "#ffffff",
      border_radius: "large",
      button_hover: "none",
    };
    page.state.reloadProps = pageProps(settings(saved));
    fireEvent.click(screen.getByRole("button", { name: "Update profile" }));

    await waitFor(() => expect(request).toHaveBeenCalledOnce());
    const data = request.mock.calls[0]?.[0].data;
    expect(data?.seller_profile).toEqual(saved);
    expect(data?.user).toEqual({});

    await waitFor(() =>
      expect(screen.getByRole("button", { name: "Update profile" })).toHaveProperty("disabled", true),
    );
    expect(checkedRadio("Color presets")).toEqual(["Dark"]);
    expect(checkedRadio("Corners")).toEqual(["Large"]);
    expect(screen.getByRole("switch", { name: "Button hover effect" })).toHaveProperty("checked", false);
    expect(previewStyle().getPropertyValue("--radius")).toBe("1rem");
  });

  it("makes each group a single tab stop on its selected choice", () => {
    renderDesignTab();

    expect(tabStops("Color presets")).toEqual(["Default"]);
    expect(tabStops("Corners")).toEqual(["Small"]);
  });

  it("puts the color presets' tab stop on the first preset when the colors are custom", () => {
    renderDesignTab(settings({ background_color: "#123456", highlight_color: "#abcdef" }));

    expect(checkedRadio("Color presets")).toEqual([]);
    expect(tabStops("Color presets")).toEqual(["Default"]);
  });

  it("moves focus and selection through the corners with the arrow keys, wrapping at the ends", () => {
    renderDesignTab();
    const small = radio("Corners", "Small");
    small.focus();

    fireEvent.keyDown(small, { key: "ArrowRight" });
    expect(document.activeElement).toBe(radio("Corners", "Medium"));
    expect(checkedRadio("Corners")).toEqual(["Medium"]);

    fireEvent.keyDown(radio("Corners", "Medium"), { key: "ArrowDown" });
    fireEvent.keyDown(radio("Corners", "Large"), { key: "ArrowRight" });
    expect(document.activeElement).toBe(radio("Corners", "Square"));
    expect(checkedRadio("Corners")).toEqual(["Square"]);
    expect(tabStops("Corners")).toEqual(["Square"]);
    expect(previewStyle().getPropertyValue("--radius")).toBe("0rem");

    fireEvent.keyDown(radio("Corners", "Square"), { key: "ArrowLeft" });
    expect(document.activeElement).toBe(radio("Corners", "Large"));
    expect(checkedRadio("Corners")).toEqual(["Large"]);

    fireEvent.keyDown(radio("Corners", "Large"), { key: "ArrowUp" });
    expect(checkedRadio("Corners")).toEqual(["Medium"]);
  });

  it("keeps the font group reachable when the stored font is no longer a choice", () => {
    renderDesignTab(settings({ font: "Wingdings" }));
    const fontRadios = [
      ...screen.getByRole("radiogroup", { name: "Font" }).querySelectorAll<HTMLElement>("[role=radio]"),
    ];
    const [firstFont, secondFont] = fontRadios;
    if (!firstFont || !secondFont) throw new Error("expected at least two font choices");

    expect(fontRadios.filter((element) => element.tabIndex === 0)).toEqual([firstFont]);

    fireEvent.keyDown(firstFont, { key: "ArrowRight" });

    expect(document.activeElement).toBe(secondFont);
    expect(secondFont.getAttribute("aria-checked")).toBe("true");
  });

  it("applies a color preset from the keyboard, wrapping from the first to the last", () => {
    renderDesignTab();
    const defaultPreset = radio("Color presets", "Default");
    defaultPreset.focus();

    fireEvent.keyDown(defaultPreset, { key: "ArrowLeft" });

    expect(document.activeElement).toBe(radio("Color presets", "Dark"));
    expect(checkedRadio("Color presets")).toEqual(["Dark"]);
    expect(screen.getByLabelText("Background color")).toHaveProperty("value", "#000000");
    expect(screen.getByLabelText("Highlight color")).toHaveProperty("value", "#ffffff");
  });

  it("leaves the choices disabled and unchanged by arrow keys without update permission", () => {
    canUpdate.current = false;
    renderDesignTab();
    const small = radio("Corners", "Small");

    fireEvent.keyDown(small, { key: "ArrowRight" });

    expect(small).toHaveProperty("disabled", true);
    expect(checkedRadio("Corners")).toEqual(["Small"]);
    expect(checkedRadio("Color presets")).toEqual(["Default"]);
  });
});

describe("Profile settings pages tab", () => {
  it("sends the posts the editor displayed with each posts section", async () => {
    const props = pageProps(settings());
    page.set({
      ...props,
      editable_profile: {
        ...props.editable_profile,
        tabs: [{ name: "Home", sections: ["section-1"] }],
        sections: [
          {
            id: "section-1",
            type: "SellerProfilePostsSection",
            header: "",
            hide_header: true,
            shown_posts: [],
            add_new_posts: false,
          },
        ],
        posts: [
          { id: "post-a", slug: "post-a", name: "Post A", published_at: null },
          { id: "post-b", slug: "post-b", name: "Post B", published_at: null },
        ],
      },
    });
    render(
      <UserAgentProvider value={{ isMobile: false, locale: "en" }}>
        <SettingsPage />
      </UserAgentProvider>,
    );
    fireEvent.click(screen.getByRole("tab", { name: "Pages" }));
    fireEvent.click(screen.getByRole("button", { name: "Select all" }));
    fireEvent.click(screen.getByRole("button", { name: "Update profile" }));

    await waitFor(() => expect(request).toHaveBeenCalledOnce());
    expect(request.mock.calls[0]?.[0].data.sections).toEqual([
      expect.objectContaining({ shown_posts: ["post-a", "post-b"], displayed_posts: ["post-a", "post-b"] }),
    ]);
  });

  it("sends the product list version the editor loaded back with a products section", async () => {
    const props = pageProps(settings());
    page.set({
      ...props,
      editable_profile: {
        ...props.editable_profile,
        tabs: [{ name: "Home", sections: ["section-1"] }],
        sections: [
          {
            id: "section-1",
            type: "SellerProfileProductsSection",
            header: "",
            hide_header: true,
            add_new_products: true,
            default_product_sort: "page_layout",
            show_filters: false,
            shown_products: [],
            shown_products_version: "loaded-list-version",
            search_results: { products: [], total: 0, filetypes_data: [], tags_data: [], taxonomy_attributes_data: [] },
          },
        ],
        products: [{ id: "prod-a", name: "Product A" }],
      },
    });
    render(
      <UserAgentProvider value={{ isMobile: false, locale: "en" }}>
        <SettingsPage />
      </UserAgentProvider>,
    );
    fireEvent.click(screen.getByRole("tab", { name: "Pages" }));
    fireEvent.click(screen.getByRole("button", { name: "Select all" }));
    fireEvent.click(screen.getByRole("button", { name: "Update profile" }));

    await waitFor(() => expect(request).toHaveBeenCalledOnce());
    expect(request.mock.calls[0]?.[0].data.sections).toEqual([
      expect.objectContaining({ shown_products: ["prod-a"], shown_products_version: "loaded-list-version" }),
    ]);
  });
});

describe("Profile settings preview without saved sections", () => {
  const defaultSection = {
    id: "default-products",
    type: "SellerProfileProductsSection",
    header: null,
    show_filters: false,
    default_product_sort: "page_layout",
    pagination: "button",
    search_results: { products: [], total: 1, filetypes_data: [], tags_data: [], taxonomy_attributes_data: [] },
  };
  const savedSection = {
    id: "section-1",
    type: "SellerProfileSubscribeSection",
    header: "Newsletter",
    hide_header: false,
    button_label: "Subscribe",
  };
  const renderPage = (props: Record<string, unknown>) => {
    page.set(props);
    render(
      <UserAgentProvider value={{ isMobile: false, locale: "en" }}>
        <SettingsPage />
      </UserAgentProvider>,
    );
  };
  const hidesFollowForm = () => screen.getByTestId("preview-layout").dataset.hideFollowForm;

  it("shows the products and the subscribe form in the header, as the public page does", () => {
    renderPage({ ...pageProps(settings()), default_products_section: defaultSection });

    expect(screen.getByTestId("preview-default-section").textContent).toBe("default-products");
    expect(hidesFollowForm()).toBe("false");
  });

  it("keeps the header form hidden when the seller turned it off", () => {
    renderPage({ ...pageProps(settings({ hide_follow_form: true })), default_products_section: defaultSection });

    expect(screen.getByTestId("preview-default-section")).toBeTruthy();
    expect(hidesFollowForm()).toBe("true");
  });

  it("shows no products section when there are no products", () => {
    renderPage({ ...pageProps(settings()), default_products_section: null });

    expect(screen.queryByTestId("preview-default-section")).toBeNull();
    expect(hidesFollowForm()).toBe("true");
  });

  it("leaves an empty tab alone when another section is saved", () => {
    const props = pageProps(settings());
    renderPage({
      ...props,
      default_products_section: defaultSection,
      editable_profile: {
        ...props.editable_profile,
        tabs: [
          { name: "Empty", sections: [] },
          { name: "Home", sections: ["section-1"] },
        ],
        sections: [savedSection],
      },
    });

    expect(screen.queryByTestId("preview-default-section")).toBeNull();
    expect(hidesFollowForm()).toBe("true");
  });

  it("shows the products once the last section is removed, and saves only the removal", async () => {
    const props = pageProps(settings());
    renderPage({
      ...props,
      default_products_section: defaultSection,
      editable_profile: {
        ...props.editable_profile,
        tabs: [{ name: "Home", sections: ["section-1"] }],
        sections: [savedSection],
      },
    });
    expect(screen.queryByTestId("preview-default-section")).toBeNull();

    fireEvent.click(screen.getByRole("tab", { name: "Pages" }));
    fireEvent.click(screen.getByRole("button", { name: "Remove section" }));
    fireEvent.click(screen.getByRole("button", { name: "Yes, remove" }));

    await waitFor(() => expect(screen.getByTestId("preview-default-section")).toBeTruthy());
    fireEvent.click(screen.getByRole("button", { name: "Update profile" }));
    await waitFor(() => expect(request).toHaveBeenCalledOnce());
    expect(request.mock.calls[0]?.[0].data).toMatchObject({ sections: [], tabs: [{ name: "Home", sections: [] }] });
  });
});

describe("Profile settings wishlist button", () => {
  const label = "Hide the wishlist button on your product pages";
  const renderSettings = (hide_wishlist_button: boolean | null) => {
    page.set(pageProps(settings({ hide_wishlist_button })));
    render(
      <UserAgentProvider value={{ isMobile: false, locale: "en" }}>
        <SettingsPage />
      </UserAgentProvider>,
    );
  };

  it("leaves the setting out while the feature is off", () => {
    renderSettings(null);

    expect(screen.queryByRole("switch", { name: label })).toBeNull();
  });

  it("saves the setting when the seller turns it on", async () => {
    renderSettings(false);
    fireEvent.click(screen.getByRole("switch", { name: label }));
    page.state.reloadProps = pageProps(settings({ hide_wishlist_button: true }));
    fireEvent.click(screen.getByRole("button", { name: "Update profile" }));

    await waitFor(() => expect(request).toHaveBeenCalledOnce());
    expect(request.mock.calls[0]?.[0].data).toMatchObject({ user: { hide_wishlist_button: true } });
  });
});

describe("Profile settings page for new subscribers", () => {
  const label = "Where to send new subscribers";
  const renderSettings = (follow_redirect_url: string | null) => {
    page.set(pageProps(settings({ follow_redirect_url })));
    render(
      <UserAgentProvider value={{ isMobile: false, locale: "en" }}>
        <SettingsPage />
      </UserAgentProvider>,
    );
  };

  it("leaves the field out for a seller who cannot use it", () => {
    renderSettings(null);

    expect(screen.queryByLabelText(label)).toBeNull();
  });

  it("saves the URL the seller typed", async () => {
    renderSettings("");
    fireEvent.change(screen.getByLabelText(label), { target: { value: "example.com/welcome" } });
    page.state.reloadProps = pageProps(settings({ follow_redirect_url: "https://example.com/welcome" }));
    fireEvent.click(screen.getByRole("button", { name: "Update profile" }));

    await waitFor(() => expect(request).toHaveBeenCalledOnce());
    expect(request.mock.calls[0]?.[0].data).toMatchObject({ user: { follow_redirect_url: "example.com/welcome" } });
    await waitFor(() => expect(screen.getByLabelText(label)).toHaveProperty("value", "https://example.com/welcome"));
  });

  it("marks the field when the server refuses the URL, until the seller edits it", async () => {
    const message = "Please enter a valid URL.";
    const { scrollIntoView } = Element.prototype;
    Element.prototype.scrollIntoView = vi.fn();
    request.mockResolvedValueOnce(
      new Response(JSON.stringify({ success: false, error_message: message, error_field: "follow_redirect_url" })),
    );
    renderSettings("");
    fireEvent.change(screen.getByLabelText(label), { target: { value: "ftp://example.com" } });
    fireEvent.click(screen.getByRole("button", { name: "Update profile" }));

    await waitFor(() => expect(screen.getByLabelText(label).getAttribute("aria-invalid")).toBe("true"));
    expect(document.activeElement).toBe(screen.getByLabelText(label));
    expect(screen.getByText(message)).toBeTruthy();

    fireEvent.change(screen.getByLabelText(label), { target: { value: "https://example.com" } });
    expect(screen.getByLabelText(label).getAttribute("aria-invalid")).toBe("false");
    expect(screen.queryByText(message)).toBeNull();
    Element.prototype.scrollIntoView = scrollIntoView;
  });
});
