// @vitest-environment happy-dom
//
// Covers the three profile-section-editor gaps a seller reported after building a four-tab profile
// (gumroad-private#1714): a section could only be rebuilt by hand, a named section's row showed its
// heading with nothing tying it to the kind of block it labels, and a new subscribe section arrived
// with pre-filled copy that reads as intentional while every other section type starts blank.
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { assertDefined } from "$app/utils/assert";

import { type Section } from "$app/components/Profile/EditSections";
import { ProfileSectionsForm, type ProfileSectionsFormProps } from "$app/components/Profile/SectionsForm";

type FormState = Parameters<NonNullable<ProfileSectionsFormProps["onChange"]>>[0];

// A rich text section mounts UpsellSelectModal, which fetches its product list on mount. Both the
// route helper and the fetch have to exist or vitest reports the rejection as an unhandled error
// and fails the whole run, even though every assertion passed.
vi.stubGlobal("Routes", {
  root_url: () => "https://creator.gumroad.com/",
  checkout_upsells_products_path: () => "/checkout/upsells/products",
  rails_direct_uploads_path: () => "/rails/active_storage/direct_uploads",
  s3_utility_cdn_url_for_blob_path: () => "/s3_utility/cdn_url_for_blob",
});
const CDN_URL = "https://cdn.example/uploaded-image";
// Held open to keep an insert inside its blob: preview window; released to swap in the CDN URL.
const cdn = vi.hoisted((): { hold: boolean; release: (() => void)[] } => ({ hold: false, release: [] }));
type UploadCallback = (error: Error | null, blob: { key: string }) => void;
const uploads = vi.hoisted((): { pending: UploadCallback[] } => ({ pending: [] }));
vi.mock("@rails/activestorage", () => ({
  DirectUpload: class {
    create(callback: UploadCallback) {
      uploads.pending.push(callback);
    }
  },
}));
vi.mock("$app/utils/prepareImageForUpload", () => ({
  isLikelyImageFile: () => true,
  prepareImageForUpload: async (file: File) => file,
  heicDecodingLikely: () => false,
}));
// The picked-file snapshot machinery is not what this test is about, and happy-dom's FileList
// cannot answer its `item` calls.
vi.mock("$app/utils/snapshotPickedFile", () => ({
  snapshotPickedFiles: async (files: readonly File[]) => [...files],
  canResetFileInputAfterSnapshot: () => false,
  fileListMatchesPickedFiles: () => false,
}));
vi.stubGlobal("fetch", (url: string) => {
  const json = (body: string) => new Response(body, { status: 200, headers: { "Content-Type": "application/json" } });
  if (!String(url).includes("s3_utility")) return Promise.resolve(json("[]"));

  if (!cdn.hold) return Promise.resolve(json(JSON.stringify({ url: CDN_URL })));
  return new Promise<Response>((resolve) => cdn.release.push(() => resolve(json(JSON.stringify({ url: CDN_URL })))));
});
// `SSR` is a vite `define`, so it does not exist under vitest; RichTextEditor reads it at render.
vi.stubGlobal("SSR", false);

const props = (): ProfileSectionsFormProps => ({
  bio: null,
  currency_code: "usd",
  creator_profile: {
    external_id: "seller-1",
    avatar_url: "",
    name: "Creator",
    twitter_handle: null,
    subdomain: "creator.gumroad.com",
    is_verified: false,
    can_edit: true,
  },
  tabs: [{ name: "Home", sections: ["section-1"] }],
  sections: [
    {
      id: "section-1",
      type: "SellerProfilePostsSection",
      header: "About me",
      hide_header: false,
      shown_posts: [],
      add_new_posts: false,
    },
  ],
  products: [],
  posts: [],
  wishlist_options: [],
});

const sectionRows = () => within(screen.getByRole("list", { name: "Sections" })).getAllByRole("listitem");

const firstRow = () => assertDefined(sectionRows()[0]);

const trackState = () => {
  const states: FormState[] = [];
  return {
    onChange: (state: FormState) => void states.push(state),
    latest: () => assertDefined(states.at(-1)),
  };
};

const richTextSectionText = (state: FormState, id = "section-1"): string => {
  const section = assertDefined(state.sections.find((section) => section.id === id));
  if (section.type !== "SellerProfileRichTextSection")
    throw new Error(`expected a rich text section, got ${section.type}`);
  return JSON.stringify(section.text);
};

afterEach(() => {
  cleanup();
  uploads.pending.length = 0;
  cdn.hold = false;
  cdn.release.length = 0;
});

describe("ProfileSectionsForm", () => {
  it("duplicates a section directly below the original without touching the original", () => {
    const tracked = trackState();
    render(<ProfileSectionsForm {...props()} onChange={tracked.onChange} />);

    fireEvent.click(screen.getByRole("button", { name: "Duplicate section" }));

    const rows = sectionRows();
    expect(rows).toHaveLength(2);
    for (const row of rows) expect(within(row).getByRole("heading", { level: 3 }).textContent).toBe("About me");

    const state = tracked.latest();
    const [originalId, copyId] = assertDefined(state.tabs[0]).sections;
    expect(originalId).toBe("section-1");
    expect(copyId).not.toBe("section-1");
    // The copy carries the original's content; only its identity differs, so saving it creates a
    // second section rather than overwriting the one it was copied from.
    expect(state.sections.find(({ id }) => id === copyId)).toMatchObject({
      type: "SellerProfilePostsSection",
      header: "About me",
    });
  });

  it("inserts the copy after the section it came from, not at the end of the page", () => {
    const withThree = props();
    withThree.tabs = [{ name: "Home", sections: ["section-1", "section-2"] }];
    withThree.sections = [
      ...withThree.sections,
      {
        id: "section-2",
        type: "SellerProfilePostsSection",
        header: "Contact",
        hide_header: false,
        shown_posts: [],
        add_new_posts: false,
      },
    ];
    const tracked = trackState();
    render(<ProfileSectionsForm {...withThree} onChange={tracked.onChange} />);

    fireEvent.click(assertDefined(screen.getAllByRole("button", { name: "Duplicate section" })[0]));

    const ids = assertDefined(tracked.latest().tabs[0]).sections;
    expect(ids[0]).toBe("section-1");
    expect(ids[2]).toBe("section-2");
  });

  it("names the section type alongside a custom heading so the row says what it labels", () => {
    render(<ProfileSectionsForm {...props()} />);

    const row = firstRow();
    expect(within(row).getByRole("heading", { level: 3 }).textContent).toBe("About me");
    expect(row.querySelector("h3 + small")?.textContent).toBe("Posts");
  });

  it("does not repeat the type when the heading is already the type name", () => {
    const unnamed = props();
    unnamed.sections = [{ ...assertDefined(unnamed.sections[0]), header: "" }];
    render(<ProfileSectionsForm {...unnamed} />);

    expect(within(firstRow()).getByRole("heading", { level: 3 }).textContent).toBe("Posts");
    expect(firstRow().querySelector("h3 + small")).toBeNull();
  });

  it("gives a duplicated rich text section its own upsell cards", () => {
    const withUpsell = props();
    withUpsell.sections = [
      {
        id: "section-1",
        type: "SellerProfileRichTextSection",
        header: "Pitch",
        hide_header: false,
        text: {
          content: [
            { type: "upsellCard", attrs: { id: "upsell-1", productId: "prod-1" } },
            { type: "paragraph", attrs: { id: "keep-me" } },
          ],
        },
      },
    ];
    const tracked = trackState();
    render(<ProfileSectionsForm {...withUpsell} onChange={tracked.onChange} />);

    fireEvent.click(screen.getByRole("button", { name: "Duplicate section" }));

    const nodes = (section: Section): unknown[] => {
      if (section.type !== "SellerProfileRichTextSection") throw new Error("expected a rich text section");
      const content: unknown = section.text.content;
      if (!Array.isArray(content)) throw new Error("expected rich text content");
      return content;
    };

    const state = tracked.latest();
    // The card keeps everything the server needs to mint a replacement upsell; only the id of the
    // original's Upsell row is dropped, and only on the copy.
    const copied = nodes(assertDefined(state.sections.find(({ id }) => id !== "section-1")));
    expect(copied[0]).toEqual({ type: "upsellCard", attrs: { productId: "prod-1" } });
    expect(copied[1]).toEqual({ type: "paragraph", attrs: { id: "keep-me" } });
    expect(nodes(assertDefined(state.sections.find(({ id }) => id === "section-1")))[0]).toEqual({
      type: "upsellCard",
      attrs: { id: "upsell-1", productId: "prod-1" },
    });
  });

  it("gives a duplicated rich text section its own upsell cards even when nested in a blockquote", () => {
    const withNestedUpsell = props();
    withNestedUpsell.sections = [
      {
        id: "section-1",
        type: "SellerProfileRichTextSection",
        header: "Pitch",
        hide_header: false,
        text: {
          content: [
            {
              type: "blockquote",
              content: [{ type: "upsellCard", attrs: { id: "upsell-1", productId: "prod-1" } }],
            },
          ],
        },
      },
    ];
    const tracked = trackState();
    render(<ProfileSectionsForm {...withNestedUpsell} onChange={tracked.onChange} />);

    fireEvent.click(screen.getByRole("button", { name: "Duplicate section" }));

    const hasArrayContent = (node: unknown): node is { content: unknown[] } =>
      typeof node === "object" && node !== null && "content" in node && Array.isArray(node.content);

    const nestedCard = (section: Section): unknown => {
      if (section.type !== "SellerProfileRichTextSection") throw new Error("expected a rich text section");
      const content: unknown = section.text.content;
      if (!Array.isArray(content)) throw new Error("expected rich text content");
      const blockquote: unknown = content[0];
      if (!hasArrayContent(blockquote)) throw new Error("expected a blockquote node with content");
      return blockquote.content[0];
    };

    const state = tracked.latest();
    const copiedSection = assertDefined(state.sections.find(({ id }) => id !== "section-1"));
    expect(nestedCard(copiedSection)).toEqual({ type: "upsellCard", attrs: { productId: "prod-1" } });
    const originalSection = assertDefined(state.sections.find(({ id }) => id === "section-1"));
    expect(nestedCard(originalSection)).toEqual({ type: "upsellCard", attrs: { id: "upsell-1", productId: "prod-1" } });
  });

  it("select-all treats a stale persisted product ID as not shown, and selects the remaining available product", () => {
    const withProducts = props();
    withProducts.tabs = [{ name: "Home", sections: ["section-1"] }];
    withProducts.sections = [
      {
        id: "section-1",
        type: "SellerProfileProductsSection",
        header: "",
        hide_header: false,
        add_new_products: false,
        default_product_sort: "page_layout",
        show_filters: false,
        // "prod-stale" no longer exists in `products` below; only "prod-a" is available and shown.
        shown_products: ["prod-a", "prod-stale"],
        search_results: { products: [], total: 0, filetypes_data: [], tags_data: [], taxonomy_attributes_data: [] },
      },
    ];
    withProducts.products = [
      { id: "prod-a", name: "Product A" },
      { id: "prod-b", name: "Product B" },
    ];
    const tracked = trackState();
    render(<ProfileSectionsForm {...withProducts} onChange={tracked.onChange} />);

    // Only "prod-a" is actually shown among available products, so the control must read "Select
    // all" (not "Deselect all") and clicking it must add "prod-b" rather than clearing the section.
    expect(screen.getByRole("button", { name: "Select all" })).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Select all" }));
    expect(tracked.latest().sections[0]).toMatchObject({ shown_products: ["prod-a", "prod-b"] });
  });

  it("creates a subscribe section with an empty heading like every other section type", () => {
    const empty = props();
    empty.tabs = [{ name: "Home", sections: [] }];
    empty.sections = [];
    const tracked = trackState();
    render(<ProfileSectionsForm {...empty} onChange={tracked.onChange} />);

    fireEvent.click(screen.getByRole("button", { name: "Add section" }));
    fireEvent.click(screen.getByRole("menuitem", { name: "Subscribe" }));

    expect(tracked.latest().sections[0]).toMatchObject({
      type: "SellerProfileSubscribeSection",
      header: "",
      button_label: "Subscribe",
    });
  });

  it("adds a products section already showing the creator's catalog", () => {
    const withProducts = props();
    withProducts.tabs = [{ name: "Home", sections: [] }];
    withProducts.sections = [];
    withProducts.products = [
      { id: "prod-a", name: "Product A" },
      { id: "prod-b", name: "Product B" },
    ];
    const tracked = trackState();
    render(<ProfileSectionsForm {...withProducts} onChange={tracked.onChange} />);

    fireEvent.click(screen.getByRole("button", { name: "Add section" }));
    fireEvent.click(screen.getByRole("menuitem", { name: "Products" }));

    // An empty selection matches no product, so the public section rendered "No products found"
    // until products were picked by hand.
    expect(tracked.latest().sections[0]).toMatchObject({
      type: "SellerProfileProductsSection",
      shown_products: ["prod-a", "prod-b"],
    });
  });

  it("keeps an in-flight image's local preview out of the section text and then syncs its CDN URL", async () => {
    cdn.hold = true;
    const withRichText = props();
    withRichText.sections = [
      { id: "section-1", type: "SellerProfileRichTextSection", header: "", hide_header: false, text: {} },
    ];
    const tracked = trackState();
    const { container } = render(<ProfileSectionsForm {...withRichText} onChange={tracked.onChange} />);
    const sectionText = () => richTextSectionText(tracked.latest());

    fireEvent.click(screen.getByRole("button", { name: "Insert image" }));
    fireEvent.change(assertDefined(container.querySelector('input[type="file"]')), {
      target: { files: [new File(["pixels"], "photo.png", { type: "image/png" })] },
    });
    await waitFor(() => expect(uploads.pending).toHaveLength(1));
    assertDefined(uploads.pending.shift())(null, { key: "blob-key" });

    // The blob is up but the CDN lookup is open, so a save now would store a src the profile can
    // never render again.
    await waitFor(() => expect(cdn.release).toHaveLength(1));
    expect(sectionText()).not.toContain("blob:");

    cdn.release.forEach((release) => release());

    // The editor's own swap to the CDN URL is the update that lands the image in the section text.
    await waitFor(() => expect(sectionText()).toContain(CDN_URL));
  });

  // An image persisted as a blob: src outlives its session — the URL is dead, not in flight, so it
  // must not stop the section from syncing the edits made while repairing it.
  it("still syncs a section that already holds a dead blob: src from an earlier session", async () => {
    cdn.hold = true;
    const staleBlob = "blob:https://creator.gumroad.com/6f1c0f4e-stale";
    const withRichText = props();
    withRichText.sections = [
      {
        id: "section-1",
        type: "SellerProfileRichTextSection",
        header: "",
        hide_header: false,
        text: {
          type: "doc",
          content: [{ type: "image", attrs: { src: staleBlob, link: null, uploading: true } }, { type: "paragraph" }],
        },
      },
    ];
    const tracked = trackState();
    const { container } = render(<ProfileSectionsForm {...withRichText} onChange={tracked.onChange} />);

    fireEvent.click(screen.getByRole("button", { name: "Insert image" }));
    fireEvent.change(assertDefined(container.querySelector('input[type="file"]')), {
      target: { files: [new File(["pixels"], "photo.png", { type: "image/png" })] },
    });
    await waitFor(() => expect(uploads.pending).toHaveLength(1));
    assertDefined(uploads.pending.shift())(null, { key: "blob-key" });
    await waitFor(() => expect(cdn.release).toHaveLength(1));
    cdn.release.forEach((release) => release());

    const text = await waitFor(() => {
      const current = richTextSectionText(tracked.latest());
      expect(current).toContain(CDN_URL);
      return current;
    });
    expect(text).toContain(staleBlob);
  });

  it("adds a posts section that takes new posts by default", () => {
    const withPosts = props();
    withPosts.tabs = [{ name: "Home", sections: [] }];
    withPosts.sections = [];
    withPosts.posts = [
      { id: "post-a", slug: "post-a", name: "Post A", published_at: null },
      { id: "post-b", slug: "post-b", name: "Post B", published_at: null },
    ];
    const tracked = trackState();
    render(<ProfileSectionsForm {...withPosts} onChange={tracked.onChange} />);

    fireEvent.click(screen.getByRole("button", { name: "Add section" }));
    fireEvent.click(screen.getByRole("menuitem", { name: "Posts" }));

    // Like a products section, a new posts section starts with the creator's published posts and
    // keeps taking the ones published after it.
    expect(tracked.latest().sections[0]).toMatchObject({
      type: "SellerProfilePostsSection",
      shown_posts: ["post-a", "post-b"],
      add_new_posts: true,
      layout: "list",
    });
  });

  it("selects and clears every published post on a posts section", () => {
    const withPosts = props();
    withPosts.posts = [
      { id: "post-a", slug: "post-a", name: "Post A", published_at: null },
      { id: "post-b", slug: "post-b", name: "Post B", published_at: null },
    ];
    const tracked = trackState();
    render(<ProfileSectionsForm {...withPosts} onChange={tracked.onChange} />);

    fireEvent.click(screen.getByRole("button", { name: "Select all" }));
    expect(tracked.latest().sections[0]).toMatchObject({ shown_posts: ["post-a", "post-b"] });

    fireEvent.click(screen.getByRole("button", { name: "Deselect all" }));
    expect(tracked.latest().sections[0]).toMatchObject({ shown_posts: [] });
  });

  it("turns taking new posts by default on from the section", () => {
    const tracked = trackState();
    render(<ProfileSectionsForm {...props()} onChange={tracked.onChange} />);

    fireEvent.click(screen.getByRole("switch", { name: "Add new posts by default" }));

    expect(tracked.latest().sections[0]).toMatchObject({ add_new_posts: true });
  });

  it("switches a posts section between the list and the grid of cards", () => {
    const tracked = trackState();
    render(<ProfileSectionsForm {...props()} onChange={tracked.onChange} />);

    // A section saved before the layout existed starts as the list.
    fireEvent.click(screen.getByRole("switch", { name: "Show posts as a grid of cards", checked: false }));
    expect(tracked.latest().sections[0]).toMatchObject({ layout: "grid" });
  });

  it("lets a products section load more on scroll instead of the Load more button", () => {
    const withProducts = props();
    withProducts.tabs = [{ name: "Home", sections: [] }];
    withProducts.sections = [];
    withProducts.products = [
      { id: "prod-a", name: "Product A" },
      { id: "prod-b", name: "Product B" },
    ];
    const tracked = trackState();
    render(<ProfileSectionsForm {...withProducts} onChange={tracked.onChange} />);

    fireEvent.click(screen.getByRole("button", { name: "Add section" }));
    fireEvent.click(screen.getByRole("menuitem", { name: "Products" }));

    // Absent means the button, so a section that never opted in keeps today's behaviour.
    const paginationToggle = () =>
      screen.getByRole<HTMLInputElement>("switch", { name: "Load more products as the visitor scrolls" });
    expect(paginationToggle().checked).toBe(false);

    fireEvent.click(paginationToggle());
    expect(tracked.latest().sections[0]).toMatchObject({ pagination: "scroll" });

    fireEvent.click(paginationToggle());
    expect(tracked.latest().sections[0]).toMatchObject({ pagination: "button" });
  });
});
