import {
  Bell,
  Box,
  ChevronDown,
  ChevronUp,
  Copy,
  CopyPlus,
  Envelope,
  FileDetail,
  Grid,
  Plus,
  Trash,
} from "@boxicons/react";
import { EditorContent } from "@tiptap/react";
import { isEqual, sortBy } from "lodash-es";
import * as React from "react";

import { PROFILE_SORT_KEYS, type ProfileSortKey } from "$app/parsers/product";
import GuidGenerator from "$app/utils/guid_generator";

import { Button } from "$app/components/Button";
import { Modal } from "$app/components/Modal";
import { Popover, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { SORT_BY_LABELS } from "$app/components/Product/CardGrid";
import { TabWithId, tabsWithoutIds, useTabs } from "$app/components/Profile";
import type { ProfileEditorProps, ProfileEditorState } from "$app/components/Profile/EditPage";
import { Section, useSectionImageUploadSettings } from "$app/components/Profile/EditSections";
import { reorderShownIds } from "$app/components/Profile/reorderShownIds";
import { ImageUploadSettingsContext, RichTextEditorToolbar, useRichTextEditor } from "$app/components/RichTextEditor";
import { showAlert } from "$app/components/server-components/Alert";
import { Drawer, ReorderingHandle, SortableList } from "$app/components/SortableList";
import { isPendingUploadUrl } from "$app/components/TiptapExtensions/Image";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { Menu, MenuItem } from "$app/components/ui/Menu";
import { Placeholder } from "$app/components/ui/Placeholder";
import { Row, RowActions, RowContent, RowDetails, RowDragHandle, Rows } from "$app/components/ui/Rows";
import { Select } from "$app/components/ui/Select";
import { Switch } from "$app/components/ui/Switch";
import { WithTooltip } from "$app/components/WithTooltip";

type ProfileSectionsFormState = ProfileEditorState & { selectedTabIndex: number };

export type ProfileSectionsFormProps = ProfileEditorProps & {
  onChange?: (state: ProfileSectionsFormState) => void;
  disabled?: boolean;
};

const SECTION_TYPE_LABELS: Record<Section["type"], string> = {
  SellerProfileProductsSection: "Products",
  SellerProfilePostsSection: "Posts",
  SellerProfileFeaturedProductSection: "Featured product",
  SellerProfileRichTextSection: "Rich text",
  SellerProfileSubscribeSection: "Subscribe",
  SellerProfileWishlistsSection: "Wishlists",
};

const SECTION_TYPE_ICONS: Record<Section["type"], React.ReactNode> = {
  SellerProfileProductsSection: <Grid className="size-5" />,
  SellerProfilePostsSection: <Envelope pack="filled" className="size-5" />,
  SellerProfileFeaturedProductSection: <Box className="size-5" />,
  SellerProfileRichTextSection: <FileDetail className="size-5" />,
  SellerProfileSubscribeSection: <Bell pack="filled" className="size-5" />,
  SellerProfileWishlistsSection: <FileDetail pack="filled" className="size-5" />,
};

const SECTION_TYPES: Section["type"][] = [
  "SellerProfileProductsSection",
  "SellerProfilePostsSection",
  "SellerProfileFeaturedProductSection",
  "SellerProfileRichTextSection",
  "SellerProfileSubscribeSection",
  "SellerProfileWishlistsSection",
];

const parseProfileSortKey = (value: string): ProfileSortKey | null =>
  PROFILE_SORT_KEYS.find((key) => key === value) ?? null;

const optionOrder = (ids: string[], shownIds: string[]) =>
  sortBy(ids, (id) => {
    const index = shownIds.indexOf(id);
    return index < 0 ? Infinity : index;
  });

const SortablePageRows = React.forwardRef<HTMLDivElement, React.HTMLProps<HTMLDivElement>>(({ children }, ref) => (
  <Rows ref={ref} role="list" aria-label="Pages">
    {children}
  </Rows>
));
SortablePageRows.displayName = "SortablePageRows";

const SortableSectionRows = React.forwardRef<HTMLDivElement, React.HTMLProps<HTMLDivElement>>(({ children }, ref) => (
  <Rows ref={ref} role="list" aria-label="Sections">
    {children}
  </Rows>
));
SortableSectionRows.displayName = "SortableSectionRows";

// A page-specific drag handle. Pages and the sections nested inside an open page are both sortable,
// so the page list grabs `[data-page-grabbed]` while sections keep the default `[aria-grabbed]`.
const PageDragHandle = ({ disabled }: { disabled: boolean }) => (
  <RowDragHandle data-page-grabbed draggable={!disabled} />
);

const PageRow = ({
  tab,
  isOpen,
  disabled,
  shouldFocusName,
  onToggle,
  updateName,
  onDelete,
  children,
}: {
  tab: { id: string; name: string };
  isOpen: boolean;
  disabled: boolean;
  shouldFocusName: boolean;
  onToggle: () => void;
  updateName: (name: string) => void;
  onDelete: () => void;
  children: React.ReactNode;
}) => {
  const nameInputRef = React.useRef<HTMLInputElement>(null);
  React.useEffect(() => {
    if (!shouldFocusName) return;
    const frame = requestAnimationFrame(() => nameInputRef.current?.focus());
    return () => cancelAnimationFrame(frame);
  }, [shouldFocusName]);

  return (
    <Row role="listitem" aria-label={`${tab.name || "Untitled"} page settings`}>
      <RowContent className="grow">
        <PageDragHandle disabled={disabled} />
        <Input
          ref={nameInputRef}
          type="text"
          aria-label="Page name"
          value={tab.name}
          onChange={(evt) => updateName(evt.target.value)}
        />
      </RowContent>
      <RowActions>
        <DrawerToggle isOpen={isOpen} onToggle={onToggle} label="page" />
        <WithTooltip tip="Remove">
          <Button size="icon" onClick={onDelete} aria-label="Remove page">
            <Trash className="size-5" />
          </Button>
        </WithTooltip>
      </RowActions>
      {isOpen ? (
        <RowDetails asChild>
          <Drawer className="grid gap-8">{children}</Drawer>
        </RowDetails>
      ) : null}
    </Row>
  );
};

const SortableProductRows = React.forwardRef<HTMLDivElement, React.HTMLProps<HTMLDivElement>>(({ children }, ref) => (
  <Rows ref={ref} role="list" aria-label="Products">
    {children}
  </Rows>
));
SortableProductRows.displayName = "SortableProductRows";

const SortableWishlistRows = React.forwardRef<HTMLDivElement, React.HTMLProps<HTMLDivElement>>(({ children }, ref) => (
  <Rows ref={ref} role="list" aria-label="Wishlists">
    {children}
  </Rows>
));
SortableWishlistRows.displayName = "SortableWishlistRows";

const DrawerToggle = ({ isOpen, onToggle, label }: { isOpen: boolean; onToggle: () => void; label: string }) => (
  <WithTooltip tip={isOpen ? "Close drawer" : "Open drawer"}>
    <Button size="icon" onClick={onToggle} aria-label={`${isOpen ? "Collapse" : "Expand"} ${label}`}>
      {isOpen ? <ChevronUp className="size-5" /> : <ChevronDown className="size-5" />}
    </Button>
  </WithTooltip>
);

const OptionRow = ({
  name,
  checked,
  draggable = false,
  disabled = false,
  onToggle,
}: {
  name: string;
  checked: boolean;
  draggable?: boolean;
  disabled?: boolean;
  onToggle: () => void;
}) => (
  <Row asChild>
    <Label role="listitem">
      <RowContent>
        {draggable ? <ReorderingHandle disabled={disabled} /> : null}
        <span className="truncate">{name}</span>
      </RowContent>
      <RowActions>
        <Checkbox checked={checked} onChange={onToggle} />
      </RowActions>
    </Label>
  </Row>
);

// Strips persisted `attrs.id` from every upsellCard node, at any depth (e.g. inside a
// blockquote), so a duplicated section never shares an Upsell row with its original — see
// withFreshUpsellCards below for why that sharing is dangerous.
const isRecord = (node: unknown): node is Record<string, unknown> => typeof node === "object" && node !== null;

// An image whose upload is still resolving — its src is a local preview this session created (see
// uploadImages). A blob: src loaded from a stored section is a dead link from an earlier session,
// not an upload in flight, so it must not block later edits.
const containsPendingUploadImage = (node: unknown): boolean => {
  if (!isRecord(node)) return false;
  const attrs = isRecord(node.attrs) ? node.attrs : null;
  if (node.type === "image" && typeof attrs?.src === "string" && isPendingUploadUrl(attrs.src)) return true;
  return Array.isArray(node.content) && node.content.some(containsPendingUploadImage);
};

const stripUpsellCardIds = (node: unknown): unknown => {
  if (!isRecord(node)) return node;
  const content = Array.isArray(node.content) ? node.content.map(stripUpsellCardIds) : node.content;
  if (isUpsellCard(node)) {
    const { id: _id, ...attrs } = node.attrs;
    return { ...node, attrs, ...(content !== undefined ? { content } : {}) };
  }
  return content !== undefined ? { ...node, content } : node;
};

const withFreshUpsellCards = (section: Section): Section => {
  if (section.type !== "SellerProfileRichTextSection") return section;
  // An upsellCard's `attrs.id` is a persisted Upsell row. SaveContentUpsellsService only mints a
  // new one for a card that arrives without an id, so a copy keeping the original's id makes both
  // sections share one Upsell — and removing the card from either then soft-deletes it (and its
  // offer code) out from under the other.
  const content = section.text.content;
  if (!Array.isArray(content)) return section;
  return {
    ...section,
    text: {
      ...section.text,
      content: content.map(stripUpsellCardIds),
    },
  };
};

const isUpsellCard = (node: unknown): node is { type: string; attrs: Record<string, unknown> } =>
  typeof node === "object" &&
  node !== null &&
  "type" in node &&
  node.type === "upsellCard" &&
  "attrs" in node &&
  typeof node.attrs === "object" &&
  node.attrs !== null;

const SectionRow = ({
  section,
  state,
  disabled,
  shouldFocusHeader,
  updateSection,
  onDuplicate,
  onDelete,
}: {
  section: Section;
  state: ProfileEditorProps;
  disabled: boolean;
  shouldFocusHeader: boolean;
  updateSection: (section: Section) => void;
  onDuplicate: () => void;
  onDelete: () => void;
}) => {
  const uid = React.useId();
  const [isOpen, setIsOpen] = React.useState(true);
  const headerInputRef = React.useRef<HTMLInputElement>(null);
  React.useEffect(() => {
    if (!shouldFocusHeader) return;
    const frame = requestAnimationFrame(() => headerInputRef.current?.focus());
    return () => cancelAnimationFrame(frame);
  }, [shouldFocusHeader]);
  const sectionTitle = section.header || SECTION_TYPE_LABELS[section.type];
  const update = (updated: Section) => updateSection(updated);
  const copyLink = () => {
    const profileUrl = state.creator_profile.subdomain
      ? Routes.root_url({ host: state.creator_profile.subdomain })
      : window.location.href;
    try {
      void navigator.clipboard
        .writeText(new URL(`?section=${section.id}#${section.id}`, profileUrl).toString())
        .then(() => showAlert("Section link copied!", "success"))
        .catch(() => showAlert("Clipboard is not available.", "error"));
    } catch {
      showAlert("Clipboard is not available.", "error");
    }
  };

  return (
    <Row role="listitem" aria-label={`${sectionTitle} section settings`}>
      <RowContent>
        <ReorderingHandle disabled={disabled} />
        {SECTION_TYPE_ICONS[section.type]}
        <h3>{sectionTitle}</h3>
        {/* A named section otherwise shows only its own heading, so several sections on one page
            read as a list of unrelated titles with no clue which block each one labels. */}
        {section.header ? <small>{SECTION_TYPE_LABELS[section.type]}</small> : null}
      </RowContent>
      <RowActions>
        <WithTooltip tip="Copy link">
          <Button size="icon" onClick={copyLink} aria-label="Copy link">
            <Copy className="size-5" />
          </Button>
        </WithTooltip>
        <WithTooltip tip="Duplicate">
          <Button size="icon" onClick={onDuplicate} disabled={disabled} aria-label="Duplicate section">
            <CopyPlus className="size-5" />
          </Button>
        </WithTooltip>
        <DrawerToggle
          isOpen={isOpen}
          onToggle={() => setIsOpen((prevIsOpen) => !prevIsOpen)}
          label={`${sectionTitle} section`}
        />
        <WithTooltip tip="Remove">
          <Button size="icon" onClick={onDelete} aria-label="Remove section">
            <Trash className="size-5" />
          </Button>
        </WithTooltip>
      </RowActions>
      {isOpen ? (
        <RowDetails asChild>
          <Drawer className="grid gap-6">
            <Fieldset>
              <Label htmlFor={`${uid}-header`}>Section name</Label>
              <Input
                ref={headerInputRef}
                id={`${uid}-header`}
                type="text"
                value={section.header}
                onChange={(evt) => update({ ...section, header: evt.target.value })}
              />
              <small>Leave blank to hide the section name.</small>
            </Fieldset>
            {section.type === "SellerProfileProductsSection" ? (
              <ProductsSectionFields section={section} state={state} update={update} disabled={disabled} />
            ) : section.type === "SellerProfilePostsSection" ? (
              <PostsSectionFields section={section} state={state} update={update} />
            ) : section.type === "SellerProfileRichTextSection" ? (
              <RichTextSectionFields section={section} update={update} disabled={disabled} />
            ) : section.type === "SellerProfileSubscribeSection" ? (
              <SubscribeSectionFields section={section} update={update} />
            ) : section.type === "SellerProfileFeaturedProductSection" ? (
              <FeaturedProductSectionFields section={section} state={state} update={update} />
            ) : (
              <WishlistsSectionFields section={section} state={state} update={update} disabled={disabled} />
            )}
          </Drawer>
        </RowDetails>
      ) : null}
    </Row>
  );
};

const ProductsSectionFields = ({
  section,
  state,
  update,
  disabled,
}: {
  section: Extract<Section, { type: "SellerProfileProductsSection" }>;
  state: ProfileEditorProps;
  update: (section: Section) => void;
  disabled: boolean;
}) => {
  const uid = React.useId();
  const [orderedProductIds, setOrderedProductIds] = React.useState(() =>
    optionOrder(
      state.products.map(({ id }) => id),
      section.shown_products,
    ),
  );
  const orderedProducts = orderedProductIds.flatMap((id) => state.products.find((product) => product.id === id) ?? []);
  const canReorder = section.default_product_sort === "page_layout";
  const allShown = orderedProductIds.every((id) => section.shown_products.includes(id));

  const toggleProduct = (id: string) =>
    update({
      ...section,
      shown_products: section.shown_products.includes(id)
        ? section.shown_products.filter((productId) => productId !== id)
        : orderedProductIds.filter((productId) => productId === id || section.shown_products.includes(productId)),
    });

  const reorderProducts = (newOrder: string[]) => {
    if (disabled || isEqual(newOrder, orderedProductIds)) return;
    setOrderedProductIds(newOrder);
    const reordered = reorderShownIds(section.shown_products, newOrder);
    if (!isEqual(reordered, section.shown_products)) update({ ...section, shown_products: reordered });
  };

  return (
    <>
      <Fieldset>
        <Label htmlFor={`${uid}-default-sort`}>Default sort order</Label>
        <Select
          id={`${uid}-default-sort`}
          value={section.default_product_sort}
          onChange={(evt) => {
            const default_product_sort = parseProfileSortKey(evt.target.value);
            if (default_product_sort) update({ ...section, default_product_sort });
          }}
        >
          {PROFILE_SORT_KEYS.map((key) => (
            <option key={key} value={key}>
              {SORT_BY_LABELS[key]}
            </option>
          ))}
        </Select>
      </Fieldset>
      <Switch
        checked={section.show_filters}
        onChange={() => update({ ...section, show_filters: !section.show_filters })}
        label="Show product filters"
      />
      <Switch
        checked={section.add_new_products}
        onChange={() => update({ ...section, add_new_products: !section.add_new_products })}
        label="Add new products by default"
      />
      <Switch
        checked={section.pagination === "scroll"}
        onChange={() => update({ ...section, pagination: section.pagination === "scroll" ? "button" : "scroll" })}
        label="Load more products as the visitor scrolls"
      />
      <Fieldset>
        <FieldsetTitle>
          Products
          {orderedProducts.length ? (
            <button
              type="button"
              className="cursor-pointer border-none bg-transparent p-0 text-sm font-normal underline"
              disabled={disabled}
              onClick={() =>
                update({
                  ...section,
                  // Compare against IDs actually shown, not raw shown_products.length, since it can carry
                  // stale IDs for products no longer in orderedProductIds.
                  shown_products: allShown ? [] : orderedProductIds,
                })
              }
            >
              {allShown ? "Deselect all" : "Select all"}
            </button>
          ) : null}
        </FieldsetTitle>
        {orderedProducts.length ? (
          <SortableList
            currentOrder={orderedProductIds}
            onReorder={reorderProducts}
            tag={SortableProductRows}
            disabled={disabled}
          >
            {orderedProducts.map((product) => (
              <OptionRow
                key={product.id}
                name={product.name}
                checked={section.shown_products.includes(product.id)}
                draggable={canReorder}
                disabled={disabled}
                onToggle={() => toggleProduct(product.id)}
              />
            ))}
          </SortableList>
        ) : (
          <p>No products available.</p>
        )}
      </Fieldset>
    </>
  );
};

const PostsSectionFields = ({
  section,
  state,
  update,
}: {
  section: Extract<Section, { type: "SellerProfilePostsSection" }>;
  state: ProfileEditorProps;
  update: (section: Section) => void;
}) => {
  const togglePost = (id: string) =>
    update({
      ...section,
      shown_posts: section.shown_posts.includes(id)
        ? section.shown_posts.filter((postId) => postId !== id)
        : [...section.shown_posts, id],
    });

  const allShown = state.posts.every((post) => section.shown_posts.includes(post.id));

  return (
    <>
      <Switch
        checked={section.add_new_posts}
        onChange={() => update({ ...section, add_new_posts: !section.add_new_posts })}
        label="Add new posts by default"
      />
      <Switch
        checked={section.layout === "grid"}
        onChange={() => update({ ...section, layout: section.layout === "grid" ? "list" : "grid" })}
        label="Show posts as a grid of cards"
      />
      <Fieldset>
        <FieldsetTitle>
          Posts
          {state.posts.length ? (
            <button
              type="button"
              className="cursor-pointer border-none bg-transparent p-0 text-sm font-normal underline"
              onClick={() => update({ ...section, shown_posts: allShown ? [] : state.posts.map((post) => post.id) })}
            >
              {allShown ? "Deselect all" : "Select all"}
            </button>
          ) : null}
        </FieldsetTitle>
        {state.posts.length ? (
          <Rows role="list" aria-label="Posts">
            {state.posts.map((post) => (
              <OptionRow
                key={post.id}
                name={post.name}
                checked={section.shown_posts.includes(post.id)}
                onToggle={() => togglePost(post.id)}
              />
            ))}
          </Rows>
        ) : (
          <p>No published profile posts available.</p>
        )}
      </Fieldset>
    </>
  );
};

const RichTextSectionFields = ({
  section,
  update,
  disabled,
}: {
  section: Extract<Section, { type: "SellerProfileRichTextSection" }>;
  update: (section: Section) => void;
  disabled: boolean;
}) => {
  const [initialValue] = React.useState(section.text);
  const editor = useRichTextEditor({ initialValue, placeholder: "Enter text here", editable: !disabled });
  const sectionRef = React.useRef(section);
  React.useEffect(() => {
    sectionRef.current = section;
  }, [section]);
  const imageUploadSettings = useSectionImageUploadSettings();

  React.useEffect(() => {
    if (!editor) return;
    const syncText = () => {
      if (disabled) return;
      // A save that serialized an in-flight image would store a src the profile can never render,
      // so skip while the document holds one. The editor's own swap to the CDN URL is the update
      // that lands the section text, and it carries the whole document, so skipped ones cost nothing.
      const text = editor.getJSON();
      if (containsPendingUploadImage(text)) return;
      update({ ...sectionRef.current, text });
    };
    // Sync on content changes only (not on focus/blur), so the preview stays live and an
    // explicit save right after typing serializes the current text — while merely focusing
    // and blurring an untouched empty section makes no change and so can't write the
    // editor's canonical empty doc over the stored value and spuriously mark the form dirty.
    editor.on("update", syncText);
    return () => {
      editor.off("update", syncText);
    };
  }, [disabled, editor]);

  return (
    <Fieldset>
      <FieldsetTitle>Text</FieldsetTitle>
      <ImageUploadSettingsContext.Provider value={imageUploadSettings}>
        <div className="grid grid-rows-[max-content_1fr] rounded">
          {editor && !disabled ? (
            <RichTextEditorToolbar
              editor={editor}
              className="rounded-t rounded-b-none border border-b-0 border-border"
            />
          ) : null}
          <EditorContent editor={editor} className="rich-text rounded-b border border-border p-4" />
        </div>
      </ImageUploadSettingsContext.Provider>
    </Fieldset>
  );
};

const SubscribeSectionFields = ({
  section,
  update,
}: {
  section: Extract<Section, { type: "SellerProfileSubscribeSection" }>;
  update: (section: Section) => void;
}) => (
  <Fieldset>
    <Label htmlFor={`${section.id}-button-label`}>Button label</Label>
    <Input
      id={`${section.id}-button-label`}
      type="text"
      value={section.button_label}
      onChange={(evt) => update({ ...section, button_label: evt.target.value })}
    />
  </Fieldset>
);

const FeaturedProductSectionFields = ({
  section,
  state,
  update,
}: {
  section: Extract<Section, { type: "SellerProfileFeaturedProductSection" }>;
  state: ProfileEditorProps;
  update: (section: Section) => void;
}) => (
  <Fieldset>
    <Label htmlFor={`${section.id}-featured-product`}>Featured product</Label>
    <Select
      id={`${section.id}-featured-product`}
      value={section.featured_product_id ?? ""}
      onChange={(evt) => update({ ...section, featured_product_id: evt.target.value || undefined })}
    >
      <option value="">Choose a product</option>
      {state.products.map((product) => (
        <option key={product.id} value={product.id}>
          {product.name}
        </option>
      ))}
    </Select>
  </Fieldset>
);

const WishlistsSectionFields = ({
  section,
  state,
  update,
  disabled,
}: {
  section: Extract<Section, { type: "SellerProfileWishlistsSection" }>;
  state: ProfileEditorProps;
  update: (section: Section) => void;
  disabled: boolean;
}) => {
  const [orderedWishlistIds, setOrderedWishlistIds] = React.useState(() =>
    optionOrder(
      state.wishlist_options.map(({ id }) => id),
      section.shown_wishlists,
    ),
  );
  const orderedWishlists = orderedWishlistIds.flatMap(
    (id) => state.wishlist_options.find((wishlist) => wishlist.id === id) ?? [],
  );

  const toggleWishlist = (id: string) =>
    update({
      ...section,
      shown_wishlists: section.shown_wishlists.includes(id)
        ? section.shown_wishlists.filter((wishlistId) => wishlistId !== id)
        : orderedWishlistIds.filter((wishlistId) => wishlistId === id || section.shown_wishlists.includes(wishlistId)),
    });

  const reorderWishlists = (newOrder: string[]) => {
    if (disabled || isEqual(newOrder, orderedWishlistIds)) return;
    setOrderedWishlistIds(newOrder);
    const reordered = reorderShownIds(section.shown_wishlists, newOrder);
    if (!isEqual(reordered, section.shown_wishlists)) update({ ...section, shown_wishlists: reordered });
  };

  return (
    <Fieldset>
      <FieldsetTitle>Wishlists</FieldsetTitle>
      {orderedWishlists.length ? (
        <SortableList
          currentOrder={orderedWishlistIds}
          onReorder={reorderWishlists}
          tag={SortableWishlistRows}
          disabled={disabled}
        >
          {orderedWishlists.map((wishlist) => (
            <OptionRow
              key={wishlist.id}
              name={wishlist.name}
              checked={section.shown_wishlists.includes(wishlist.id)}
              draggable
              disabled={disabled}
              onToggle={() => toggleWishlist(wishlist.id)}
            />
          ))}
        </SortableList>
      ) : (
        <p>No wishlists available.</p>
      )}
    </Fieldset>
  );
};

export const ProfileSectionsForm = ({ onChange, disabled = false, ...props }: ProfileSectionsFormProps) => {
  const [sections, setSections] = React.useState(props.sections);
  const { tabs, setTabs, selectedTab, setSelectedTab } = useTabs(props.tabs);
  const [deletionModalPageId, setDeletionModalPageId] = React.useState<string | null>(null);
  const [deletionModalSectionId, setDeletionModalSectionId] = React.useState<string | null>(null);
  const [addSectionMenuOpen, setAddSectionMenuOpen] = React.useState(false);
  const [lastAddedPageId, setLastAddedPageId] = React.useState<string | null>(null);
  const [lastAddedSectionId, setLastAddedSectionId] = React.useState<string | null>(null);
  const [collapsed, setCollapsed] = React.useState(false);
  React.useEffect(() => {
    setSections((currentSections) => (isEqual(currentSections, props.sections) ? currentSections : props.sections));
  }, [props.sections]);

  const selectedTabIndex = Math.max(
    tabs.findIndex((tab) => tab.id === selectedTab?.id),
    0,
  );
  const visibleSectionIds = selectedTab?.sections ?? [];
  const visibleSections = visibleSectionIds.flatMap((id) => sections.find((section) => section.id === id) ?? []);

  const deletionModalPage = tabs.find(({ id }) => id === deletionModalPageId);
  const deletionModalSection = sections.find(({ id }) => id === deletionModalSectionId);
  const deletionModalSectionTitle = deletionModalSection
    ? deletionModalSection.header || SECTION_TYPE_LABELS[deletionModalSection.type]
    : "";

  React.useEffect(() => {
    // Braces, not a concise body: React reads a returned value as a cleanup function, and `onChange`
    // is typed `=> void`, which does not stop a caller returning something.
    onChange?.({ sections, tabs: tabsWithoutIds(tabs), selectedTabIndex });
  }, [onChange, sections, selectedTabIndex, tabs]);

  const updateSection = (updated: Section) => {
    if (disabled) return;
    setSections((currentSections) => currentSections.map((section) => (section.id === updated.id ? updated : section)));
  };

  const addPage = () => {
    if (disabled) return;

    const tab = { id: GuidGenerator.generate(), name: "New page", sections: [] };
    setLastAddedPageId(tab.id);
    setSelectedTab(tab);
    setCollapsed(false);
    setTabs([...tabs, tab]);
  };

  const togglePage = (tab: TabWithId) => {
    if (tab.id === selectedTab?.id) {
      setCollapsed((prevCollapsed) => !prevCollapsed);
    } else {
      setSelectedTab(tab);
      setCollapsed(false);
    }
  };

  const updatePageName = (tabId: string, name: string) => {
    if (disabled) return;
    setTabs(tabs.map((tab) => (tab.id === tabId ? { ...tab, name } : tab)));
  };

  const removePage = (tabId: string) => {
    if (disabled) return;
    const removedTab = tabs.find(({ id }) => id === tabId);
    if (!removedTab) return;
    const removedSectionIds = new Set(removedTab.sections);
    const nextTabs = tabs.filter(({ id }) => id !== tabId);
    if (selectedTab?.id === tabId && nextTabs[0]) setSelectedTab(nextTabs[0]);
    setCollapsed(false);
    setTabs(nextTabs);
    setSections((currentSections) => currentSections.filter((section) => !removedSectionIds.has(section.id)));
  };

  const reorderPages = (newOrder: string[]) => {
    if (disabled) return;
    setTabs(newOrder.flatMap((id) => tabs.find((tab) => tab.id === id) ?? []));
  };

  const createSection = (type: Section["type"]): Section => {
    const commonProps = { id: GuidGenerator.generate(), header: "", hide_header: false, product_id: props.product_id };

    switch (type) {
      case "SellerProfileProductsSection":
        return {
          ...commonProps,
          type,
          // A new products section starts with the creator's current catalog: an empty list
          // matches no product, so the public section read "No products found" until products
          // were picked by hand.
          shown_products: props.products.map(({ id }) => id),
          default_product_sort: "page_layout",
          show_filters: false,
          add_new_products: true,
          search_results: { products: [], total: 0, filetypes_data: [], tags_data: [], taxonomy_attributes_data: [] },
        };
      case "SellerProfilePostsSection":
        return {
          ...commonProps,
          type,
          shown_posts: props.posts.map((post) => post.id),
          add_new_posts: true,
          layout: "list" as const,
        };
      case "SellerProfileRichTextSection":
        return {
          ...commonProps,
          type,
          text: {},
        };
      case "SellerProfileSubscribeSection":
        return {
          ...commonProps,
          type,
          button_label: "Subscribe",
        };
      case "SellerProfileFeaturedProductSection":
        return {
          ...commonProps,
          type,
        };
      case "SellerProfileWishlistsSection":
        return {
          ...commonProps,
          type,
          shown_wishlists: [],
        };
    }
  };

  const addSection = (type: Section["type"]) => {
    // "Add section" only exists inside an open page, so there is always a selected tab to add to.
    if (disabled || !selectedTab) return;

    const section = createSection(type);
    const nextTabs = tabs.map((tab) =>
      tab.id === selectedTab.id ? { ...tab, sections: [...tab.sections, section.id] } : tab,
    );
    setLastAddedSectionId(section.id);
    setSections((currentSections) => [...currentSections, section]);
    setSelectedTab(nextTabs.find((tab) => tab.id === selectedTab.id) ?? selectedTab);
    setTabs(nextTabs);
  };

  const duplicateSection = (sectionId: string) => {
    if (disabled || !selectedTab) return;

    const original = sections.find((section) => section.id === sectionId);
    if (!original) return;
    // The duplicate button only renders for sections on the selected tab, but guard anyway:
    // without this, an id not on selectedTab.sections would still get appended to `sections`
    // with no tab referencing it, leaving an orphan no page can show or manage. Past this point
    // `indexOf` below can't be -1: `useTabs` derives `selectedTab` from `tabs`, so the selected
    // tab's `sections` is the same array this closure maps over.
    if (!selectedTab.sections.includes(sectionId)) return;

    const copy = withFreshUpsellCards({ ...original, id: GuidGenerator.generate() });
    const nextTabs = tabs.map((tab) => {
      if (tab.id !== selectedTab.id) return tab;
      const index = tab.sections.indexOf(sectionId);
      const nextSections = [...tab.sections];
      nextSections.splice(index + 1, 0, copy.id);
      return { ...tab, sections: nextSections };
    });
    setLastAddedSectionId(copy.id);
    setSections((currentSections) => [...currentSections, copy]);
    setSelectedTab(nextTabs.find((tab) => tab.id === selectedTab.id) ?? selectedTab);
    setTabs(nextTabs);
  };

  const removeSection = (sectionId: string) => {
    if (disabled) return;

    setTabs(tabs.map((tab) => ({ ...tab, sections: tab.sections.filter((id) => id !== sectionId) })));
    setSections((currentSections) => currentSections.filter((section) => section.id !== sectionId));
  };

  const reorderSections = (newOrder: string[]) => {
    if (disabled || !selectedTab) return;
    setTabs(tabs.map((tab) => (tab.id === selectedTab.id ? { ...tab, sections: newOrder } : tab)));
  };

  const addPageButton = (
    <Button color="primary" onClick={addPage}>
      <Plus className="size-5" />
      Add page
    </Button>
  );

  const addSectionButton = (
    <Popover open={addSectionMenuOpen} onOpenChange={setAddSectionMenuOpen}>
      <PopoverTrigger asChild>
        <Button color="primary">
          <Plus className="size-5" />
          Add section
        </Button>
      </PopoverTrigger>
      <PopoverContent className="border-0 p-0 shadow-none">
        <Menu onClick={() => setAddSectionMenuOpen(false)}>
          {SECTION_TYPES.map((type) => (
            <MenuItem key={type} onClick={() => addSection(type)}>
              {SECTION_TYPE_ICONS[type]}
              {SECTION_TYPE_LABELS[type]}
            </MenuItem>
          ))}
        </Menu>
      </PopoverContent>
    </Popover>
  );

  const sectionsBlock =
    visibleSections.length === 0 ? (
      <Placeholder>
        <h2>Build your page</h2>
        Add sections to showcase your products, posts, and more.
        {addSectionButton}
      </Placeholder>
    ) : (
      <div className="grid gap-8">
        <SortableList
          currentOrder={visibleSections.map(({ id }) => id)}
          onReorder={reorderSections}
          tag={SortableSectionRows}
          disabled={disabled}
        >
          {visibleSections.map((section) => (
            <SectionRow
              key={section.id}
              section={section}
              state={{ ...props, sections }}
              disabled={disabled}
              shouldFocusHeader={section.id === lastAddedSectionId}
              updateSection={updateSection}
              onDuplicate={() => duplicateSection(section.id)}
              onDelete={() => setDeletionModalSectionId(section.id)}
            />
          ))}
        </SortableList>
        {addSectionButton}
      </div>
    );

  return (
    <>
      {deletionModalPage ? (
        <Modal
          open
          onClose={() => setDeletionModalPageId(null)}
          title={`Remove ${deletionModalPage.name || "Untitled"}?`}
          footer={
            <>
              <Button onClick={() => setDeletionModalPageId(null)}>No, cancel</Button>
              <Button
                color="accent"
                onClick={() => {
                  setDeletionModalPageId(null);
                  removePage(deletionModalPage.id);
                }}
              >
                Yes, remove
              </Button>
            </>
          }
        >
          If you remove this page, all of its sections will be deleted as well. This action cannot be undone.
        </Modal>
      ) : null}
      {deletionModalSection ? (
        <Modal
          open
          onClose={() => setDeletionModalSectionId(null)}
          title={`Remove ${deletionModalSectionTitle}?`}
          footer={
            <>
              <Button onClick={() => setDeletionModalSectionId(null)}>No, cancel</Button>
              <Button
                color="accent"
                onClick={() => {
                  setDeletionModalSectionId(null);
                  removeSection(deletionModalSection.id);
                }}
              >
                Yes, remove
              </Button>
            </>
          }
        >
          This will permanently delete the section and its settings. Your products, posts, and wishlists themselves
          won't be affected.
        </Modal>
      ) : null}

      <section className="grid gap-8 border-t border-border p-4! md:p-8!">
        <header className="grid content-start gap-3">
          <h2>Pages</h2>
          <small>Each page is a tab on your profile.</small>
        </header>
        <Fieldset disabled={disabled}>
          {tabs.length === 0 ? (
            <Placeholder>
              <h2>Build your profile</h2>
              Add a page to start showcasing your products, posts, and more.
              {addPageButton}
            </Placeholder>
          ) : (
            <div className="grid gap-4">
              <SortableList
                currentOrder={tabs.map(({ id }) => id)}
                onReorder={reorderPages}
                tag={SortablePageRows}
                handle="[data-page-grabbed]"
                disabled={disabled}
              >
                {tabs.map((tab) => {
                  const isOpen = tab.id === selectedTab?.id && !collapsed;
                  return (
                    <PageRow
                      key={tab.id}
                      tab={tab}
                      isOpen={isOpen}
                      disabled={disabled}
                      shouldFocusName={tab.id === lastAddedPageId}
                      onToggle={() => togglePage(tab)}
                      updateName={(name) => updatePageName(tab.id, name)}
                      onDelete={() => setDeletionModalPageId(tab.id)}
                    >
                      {isOpen ? sectionsBlock : null}
                    </PageRow>
                  );
                })}
              </SortableList>
              {addPageButton}
            </div>
          )}
        </Fieldset>
      </section>
    </>
  );
};
