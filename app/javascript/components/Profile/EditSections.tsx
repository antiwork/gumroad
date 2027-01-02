import {
  ArrowDown,
  ArrowUp,
  Bell,
  Box,
  ChevronLeft,
  ChevronRight,
  DotsHorizontalRounded,
  Envelope,
  FileDetail,
  Grid,
  Link,
  Plus,
  Trash,
} from "@boxicons/react";
import { DirectUpload } from "@rails/activestorage";
import { EditorContent } from "@tiptap/react";
import { debounce, isEqual, sortBy } from "lodash-es";
import * as React from "react";
import { ReactSortable as Sortable } from "react-sortablejs";

import {
  Section as BaseSection,
  FeaturedProductSection as SavedFeaturedProductSection,
  getProduct,
  PostsSection,
  RichTextSection,
  ProductsSection as SavedProductsSection,
  SubscribeSection,
  WishlistsSection,
} from "$app/data/profile_settings";
import { SearchResults } from "$app/data/search";
import { PROFILE_SORT_KEYS } from "$app/parsers/product";
import { assertDefined } from "$app/utils/assert";
import { cast } from "$app/utils/cast";
import { classNames } from "$app/utils/classNames";
import { ALLOWED_EXTENSIONS } from "$app/utils/file";
import { assertResponseError, request, ResponseError } from "$app/utils/request";

import { Popover, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { Props as ProductProps } from "$app/components/Product";
import { CardGrid, SORT_BY_LABELS, useSearchReducer } from "$app/components/Product/CardGrid";
import { WishlistsSectionView } from "$app/components/Profile/EditSections/WishlistsSectionView";
import { useProfileLayout } from "$app/components/Profile/ProfileLayoutContext";
import { RichTextEditorToolbar, useImageUploadSettings, useRichTextEditor } from "$app/components/RichTextEditor";
import { Select } from "$app/components/Select";
import { showAlert } from "$app/components/server-components/Alert";
import { Skeleton } from "$app/components/Skeleton";
import { TypeSafeOptionSelect } from "$app/components/TypeSafeOptionSelect";
import { CardContent } from "$app/components/ui/Card";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { Menu, MenuItem } from "$app/components/ui/Menu";
import { Row, RowActions, RowContent, RowDragHandle, Rows } from "$app/components/ui/Rows";
import { Switch } from "$app/components/ui/Switch";
import { useOnChange } from "$app/components/useOnChange";
import { useRefToLatest } from "$app/components/useRefToLatest";

import {
  PageProps as BasePageProps,
  FeaturedProductView,
  Post,
  PostsView,
  PRODUCT_CARDS,
  SectionHeading,
  SubscribeView,
} from "./Sections";

type ProductsSection = SavedProductsSection & { search_results: SearchResults };
// Only the seller's view of a product page carries `props`; the profile editor fetches the product.
type FeaturedProductSection = SavedFeaturedProductSection & { props?: ProductProps | null };
type EditProduct = { id: string; name: string };
export type Section =
  | ProductsSection
  | PostsSection
  | RichTextSection
  | SubscribeSection
  | FeaturedProductSection
  | WishlistsSection;

export type PageProps = Omit<BasePageProps, "sections"> & {
  sections: Section[];
  products: EditProduct[];
  posts: Post[];
  wishlist_options: { id: string; name: string }[];
  product_id?: string;
};

export type Action =
  | { type: "add-section"; index: number; section: Promise<Section> } // use a Promise so the wrapping component can keep track of where the new section should be displayed
  | { type: "update-section"; updated: Section }
  | { type: "move-section-up"; id: string }
  | { type: "move-section-down"; id: string }
  | { type: "remove-section"; id: string };
export const ReducerContext = React.createContext<readonly [PageProps, React.Dispatch<Action>] | null>(null);
export const useReducer = () => assertDefined(React.useContext(ReducerContext));

const useSaveSection = (initialSection: Section) => {
  const [savedSection, setSavedSection] = React.useState(initialSection);
  return async (section: Section) => {
    if (isEqual(savedSection, section)) return;
    try {
      const response = await request({
        method: "PATCH",
        url: Routes.profile_section_path(section.id),
        data: section,
        accept: "json",
      });
      if (!response.ok) throw new ResponseError(cast<{ error: string }>(await response.json()).error);
      showAlert("Changes saved!", "success");
      setSavedSection(section);
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
    }
  };
};

export const useSectionImageUploadSettings = () => {
  const [imagesUploading, setImagesUploading] = React.useState<Set<File>>(new Set());
  const imageUploadSettings = React.useMemo(
    () => ({
      isUploading: imagesUploading.size > 0,
      onUpload: (file: File) => {
        setImagesUploading((prev) => new Set(prev).add(file));
        // Stay uploading until the CDN URL resolves, not just until the blob lands: the editor keeps
        // the local blob: preview until then, and the sanitizer drops blob: srcs — a save in that
        // window persists the page without the image.
        const settled = () =>
          setImagesUploading((prev) => {
            const updated = new Set(prev);
            updated.delete(file);
            return updated;
          });
        return new Promise<string>((resolve, reject) => {
          const upload = new DirectUpload(file, Routes.rails_direct_uploads_path());
          upload.create((error, blob) => {
            if (error) {
              settled();
              reject(error);
            } else
              request({
                method: "GET",
                accept: "json",
                url: Routes.s3_utility_cdn_url_for_blob_path({ key: blob.key }),
              })
                .then((response) => response.json())
                .then((data) => {
                  settled();
                  resolve(cast<{ url: string }>(data).url);
                })
                .catch((e: unknown) => {
                  settled();
                  assertResponseError(e);
                  reject(e);
                });
          });
        });
      },
      allowedExtensions: ALLOWED_EXTENSIONS,
    }),
    [imagesUploading.size],
  );

  React.useEffect(() => {
    if (imagesUploading.size === 0) return;

    const beforeUnload = (e: BeforeUnloadEvent) => e.preventDefault();
    window.addEventListener("beforeunload", beforeUnload);

    return () => window.removeEventListener("beforeunload", beforeUnload);
  }, [imagesUploading]);

  return imageUploadSettings;
};

const sectionButtonClasses =
  "cursor-pointer w-[calc(1lh+--spacing(2))] py-1 text-center hover:bg-gray-300/50 all-unset";

type SubmenuProps = { heading: string; children: React.ReactNode; text: React.ReactNode };
export const EditorSubmenu = ({ children }: SubmenuProps) => children;
export const EditorMenu = ({
  onClose,
  children,
  label,
}: {
  onClose: () => void;
  children: React.ReactNode;
  label: string;
}) => {
  const items = React.Children.toArray(children);
  const [menuState, setMenuState] = React.useState<number | "menu">("menu");
  const activeSubmenu = typeof menuState === "number" ? items[menuState] : null;
  const isSubmenu = (element: React.ReactNode): element is React.ReactElement<SubmenuProps> =>
    React.isValidElement(element) && element.type === EditorSubmenu;

  return (
    <Popover
      onOpenChange={(open) => {
        if (!open) onClose();
        setMenuState("menu");
      }}
    >
      <PopoverTrigger aria-label={label} className={sectionButtonClasses}>
        <DotsHorizontalRounded className="size-5" />
      </PopoverTrigger>
      <PopoverContent className="p-0!" arrowClassName="dark:fill-[rgb(var(--parent-color)/var(--border-alpha))]">
        {isSubmenu(activeSubmenu) ? (
          <div className="flex w-75 flex-col gap-4 p-4">
            <h4 className="grid grid-cols-[1em_1fr_1em]">
              <button className="cursor-pointer all-unset" onClick={() => setMenuState("menu")} aria-label="Go back">
                <ChevronLeft className="size-5" />
              </button>
              <div className="text-center">{activeSubmenu.props.heading}</div>
            </h4>
            {activeSubmenu}
          </div>
        ) : (
          <div className="grid w-75 divide-y divide-solid divide-border">
            {items.map((item, key) =>
              isSubmenu(item) ? (
                <CardContent className="p-0" key={key}>
                  <button
                    className="flex w-full cursor-pointer items-center justify-between p-4 all-unset"
                    onClick={() => setMenuState(key)}
                  >
                    <h5 className="grow font-bold">{item.props.heading}</h5>
                    <div>
                      {item.props.text} <ChevronRight className="size-5" />
                    </div>
                  </button>
                </CardContent>
              ) : (
                <div className="grid" key={key}>
                  {item}
                </div>
              ),
            )}
          </div>
        )}
      </PopoverContent>
    </Popover>
  );
};

export const SectionToolbar = ({ children }: { children: React.ReactNode }) => (
  <div
    role="toolbar"
    className="top-4 left-4 flex w-min gap-1 rounded border border-border hover:shadow md:flex-col lg:absolute"
  >
    {children}
  </div>
);

export const SectionLayout = ({
  section,
  children,
  controls = true,
  menuItems = [],
}: {
  section: Section;
  children: React.ReactNode;
  controls?: boolean;
  menuItems?: React.ReactElement[];
}) => {
  const [state, dispatch] = useReducer();
  const [linkCopied, setLinkCopied] = React.useState(false);
  const updateSection = (updated: Partial<BaseSection>) =>
    dispatch({ type: "update-section", updated: { ...section, ...updated } });
  const saveSection = useSaveSection(section);
  const scrollRef = React.useRef<HTMLDivElement>(null);
  const index = state.sections.indexOf(section);
  const imageUploadSettings = useImageUploadSettings();

  const remove = async () => {
    try {
      await request({
        method: "DELETE",
        url: Routes.profile_section_path(section.id),
        accept: "json",
      });
      dispatch({ type: "remove-section", id: section.id });
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
    }
  };

  const move = (type: "move-section-up" | "move-section-down") => {
    dispatch({ type, id: section.id });
    requestAnimationFrame(() => scrollRef.current?.scrollIntoView({ block: "center", behavior: "smooth" }));
  };

  const copyLink = () =>
    void navigator.clipboard
      .writeText(new URL(`?section=${section.id}#${section.id}`, window.location.href).toString())
      .then(() => setLinkCopied(true));

  const onClose = () => {
    if (!imageUploadSettings?.isUploading) void saveSection(section);
    setLinkCopied(false);
  };

  return (
    <>
      {section.header ? <SectionHeading>{section.header}</SectionHeading> : null}
      {controls ? (
        <SectionToolbar>
          <EditorMenu label="Edit section" onClose={onClose}>
            <EditorSubmenu heading="Name" text={section.header}>
              <Fieldset>
                <Input
                  aria-label="Name"
                  value={section.header}
                  onChange={(e) => updateSection({ header: e.target.value })}
                  placeholder="Leave blank to hide"
                />
              </Fieldset>
            </EditorSubmenu>
            {menuItems}
            <CardContent asChild>
              <button className="cursor-pointer all-unset" onClick={copyLink} type="button">
                <h5 className="grow font-bold">{linkCopied ? "Copied!" : "Copy link"}</h5>
                <Link className="size-5" />
              </button>
            </CardContent>
            <CardContent asChild>
              <button className="cursor-pointer text-danger-text all-unset" onClick={() => void remove()} type="button">
                <h5 className="grow font-bold">Remove</h5>
                <Trash className="size-5" />
              </button>
            </CardContent>
          </EditorMenu>
          <button
            aria-label="Move section up"
            disabled={index === 0}
            onClick={() => move("move-section-up")}
            className={sectionButtonClasses}
            type="button"
          >
            <ArrowUp className="size-5" />
          </button>
          <button
            aria-label="Move section down"
            disabled={index === state.sections.length - 1}
            onClick={() => move("move-section-down")}
            className={sectionButtonClasses}
            type="button"
          >
            <ArrowDown className="size-5" />
          </button>
        </SectionToolbar>
      ) : null}
      <div ref={scrollRef} className="absolute" />
      <div className="mx-auto w-full max-w-6xl">{children}</div>
    </>
  );
};

export const ProductList = React.forwardRef<HTMLDivElement, React.HTMLProps<HTMLDivElement>>(({ children }, ref) => (
  <Rows role="list" ref={ref} aria-label="Products">
    {children}
  </Rows>
));
ProductList.displayName = "ProductList";

const ProductsSettings = ({ section }: { section: ProductsSection }) => {
  const [state, dispatch] = useReducer();
  const updateSection = (updated: Partial<ProductsSection>) =>
    dispatch({ type: "update-section", updated: { ...section, ...updated } });
  const uid = React.useId();

  const [products, setProducts] = React.useState<(EditProduct & { chosen?: boolean })[]>(
    sortBy(state.products, (product) => {
      const index = section.shown_products.indexOf(product.id);
      return index < 0 ? Infinity : index;
    }),
  );

  React.useEffect(
    () =>
      updateSection({
        shown_products: sortBy(section.shown_products, (id) => products.findIndex((product) => product.id === id)),
      }),
    [products],
  );

  return (
    <div className="flex flex-col gap-4 overflow-auto" style={{ maxHeight: "min(100vh, 500px)" }}>
      <Fieldset>
        <FieldsetTitle>
          <Label htmlFor={`${uid}-defaultProductSort`}>Default sort order</Label>
        </FieldsetTitle>
        <TypeSafeOptionSelect
          id={`${uid}-defaultProductSort`}
          value={section.default_product_sort}
          onChange={(key) => updateSection({ default_product_sort: key })}
          options={PROFILE_SORT_KEYS.map((key) => ({
            id: key,
            label: SORT_BY_LABELS[key],
          }))}
        />
      </Fieldset>
      <Switch
        checked={section.show_filters}
        onChange={() => updateSection({ show_filters: !section.show_filters })}
        label="Show product filters"
      />
      <Switch
        checked={section.add_new_products}
        onChange={() => updateSection({ add_new_products: !section.add_new_products })}
        label="Add new products by default"
      />
      <Switch
        checked={section.pagination === "scroll"}
        onChange={() => updateSection({ pagination: section.pagination === "scroll" ? "button" : "scroll" })}
        label="Load more products as the visitor scrolls"
      />
      {products.length > 0 ? (
        <Sortable list={products} setList={setProducts} tag={ProductList} handle="[aria-grabbed]" fallbackOnBody>
          {products.map((product) => {
            const productVisibilityUID = `${uid}-productVisibility-${product.id}`;
            return (
              <Row
                role="listitem"
                key={product.id}
                className={classNames(product.chosen && "border border-border")}
                asChild
              >
                <Label>
                  <RowContent>
                    {section.default_product_sort === "page_layout" ? (
                      <RowDragHandle aria-grabbed={product.chosen} />
                    ) : null}
                    <span className="truncate">{product.name}</span>
                  </RowContent>
                  <RowActions>
                    <Checkbox
                      id={productVisibilityUID}
                      checked={section.shown_products.includes(product.id)}
                      onChange={() => {
                        updateSection({
                          shown_products: section.shown_products.includes(product.id)
                            ? section.shown_products.filter((id) => id !== product.id)
                            : products.flatMap(({ id }) =>
                                product.id === id || section.shown_products.includes(id) ? id : [],
                              ),
                        });
                      }}
                    />
                  </RowActions>
                </Label>
              </Row>
            );
          })}
        </Sortable>
      ) : null}
    </div>
  );
};

const ProductsSectionView = ({ section, controls = true }: { section: ProductsSection; controls?: boolean }) => {
  const profileLayout = useProfileLayout();
  const [state] = useReducer();
  const params = {
    sort: section.default_product_sort,
    user_id: state.creator_profile.external_id,
    section_id: section.shown_products.length > 0 ? section.id : undefined,
    ids: section.shown_products,
  };
  const [searchState, searchDispatch] = useSearchReducer({ params, results: section.search_results });
  useOnChange(
    () => searchDispatch({ type: "set-params", params }),
    [JSON.stringify(section.shown_products), section.default_product_sort],
  );
  // A section created with the creator's catalog arrives with ids and no results fetched for them,
  // and the handler above only fires on a change: fetch once for that selection or the grid renders
  // the empty state until the seller touches it.
  const paramsRef = useRefToLatest(params);
  const fetchedInitialSelection = React.useRef(false);
  React.useEffect(() => {
    if (fetchedInitialSelection.current) return;
    if (section.search_results.total !== 0 || section.shown_products.length === 0) return;
    fetchedInitialSelection.current = true;
    searchDispatch({ type: "set-params", params: paramsRef.current });
  }, [section.search_results.total, section.shown_products.length, searchDispatch, paramsRef]);
  const selectedProductsCount = state.products.filter((product) => section.shown_products.includes(product.id)).length;
  const totalProductsCount = state.products.length;

  return (
    <SectionLayout
      section={section}
      controls={controls}
      menuItems={
        controls
          ? [
              <EditorSubmenu
                key="0"
                heading="Products"
                text={`${selectedProductsCount}/${totalProductsCount} ${
                  totalProductsCount === 1 ? "product" : "products"
                }`}
              >
                <ProductsSettings section={section} />
              </EditorSubmenu>,
            ]
          : []
      }
    >
      <CardGrid
        hideFilters={!section.show_filters}
        state={searchState}
        dispatchAction={searchDispatch}
        title={
          searchState.results
            ? searchState.results.total > 0
              ? `1-${searchState.results.products.length} of ${searchState.results.total} products`
              : "No products found"
            : "Loading products..."
        }
        currencyCode={state.currency_code}
        defaults={params}
        disableFilters
        // Match the live section, so the preview pages the way the storefront will.
        pagination={section.pagination ?? "button"}
        cards={PRODUCT_CARDS[profileLayout]}
      />
    </SectionLayout>
  );
};

const PostsSectionView = ({ section, controls = true }: { section: PostsSection; controls?: boolean }) => {
  const [state] = useReducer();

  return (
    <SectionLayout section={section} controls={controls}>
      <PostsView posts={state.posts.filter((post) => section.shown_posts.includes(post.id))} layout={section.layout} />
    </SectionLayout>
  );
};

const RichTextSectionView = ({ section, controls = true }: { section: RichTextSection; controls?: boolean }) => {
  const [_, dispatch] = useReducer();
  const [initialValue] = React.useState(section.text);
  const [focused, setFocused] = React.useState(false);
  const saveSection = useSaveSection(section);
  React.useEffect(() => {
    const listener = (e: FocusEvent) => {
      if (e.target !== document.body && e.target instanceof Node && !toolbarRef.current?.contains(e.target))
        setFocused(false);
    };
    window.addEventListener("focusin", listener);
    return () => window.removeEventListener("focusin", listener);
  }, []);
  const editor = useRichTextEditor({
    initialValue: controls ? initialValue : section.text,
    placeholder: "Enter text here",
    editable: controls,
  });
  const toolbarRef = React.useRef<HTMLDivElement>(null);
  const sectionRef = useRefToLatest(section);

  const imageUploadSettings = useImageUploadSettings();
  const isUploadingRef = React.useRef(imageUploadSettings?.isUploading);
  React.useEffect(() => {
    isUploadingRef.current = imageUploadSettings?.isUploading;
  }, [imageUploadSettings?.isUploading]);

  React.useEffect(() => {
    if (!controls) return;
    if (!editor) return;
    const update = () => {
      if (isUploadingRef.current) return;

      const text = editor.getJSON();
      dispatch({ type: "update-section", updated: { ...sectionRef.current, text } });
      void saveSection({ ...sectionRef.current, text });
    };
    const debouncedUpdate = debounce(update, 2000);
    editor.on("blur", update);
    editor.on("update", debouncedUpdate);
    return () => {
      editor.off("blur", update);
      editor.off("update", debouncedUpdate);
    };
  }, [controls, editor]);

  return (
    <SectionLayout section={section} controls={controls}>
      {editor ? (
        <div
          ref={toolbarRef}
          onMouseDown={() => setFocused(true)}
          // Conditionally rendering this breaks on Safari, so we use hidden instead
          className={classNames(!editor.isFocused && !focused ? "hidden" : "contents")}
        >
          <RichTextEditorToolbar
            editor={editor}
            productId={section.id}
            // Cancel out the element's height to prevent scroll jumping
            className="border !bg-white !text-black shadow lg:-mt-[calc(1lh+--spacing(4)+2px)]"
          />
        </div>
      ) : null}
      <EditorContent editor={editor} className="rich-text" />
    </SectionLayout>
  );
};

const SubscribeSectionView = ({ section, controls = true }: { section: SubscribeSection; controls?: boolean }) => {
  const [state, dispatch] = useReducer();
  const updateSection = (updated: Partial<SubscribeSection>) =>
    dispatch({ type: "update-section", updated: { ...section, ...updated } });
  return (
    <SectionLayout
      section={section}
      controls={controls}
      menuItems={
        controls
          ? [
              <EditorSubmenu key="0" heading="Button Label" text={section.button_label}>
                <Input
                  type="text"
                  aria-label="Button Label"
                  value={section.button_label}
                  onChange={(evt) => updateSection({ button_label: evt.target.value })}
                />
              </EditorSubmenu>,
            ]
          : []
      }
    >
      <SubscribeView creatorProfile={state.creator_profile} buttonLabel={section.button_label} />
    </SectionLayout>
  );
};

const FeaturedProductSectionView = ({
  section,
  controls = true,
}: {
  section: FeaturedProductSection;
  controls?: boolean;
}) => {
  const uid = React.useId();
  const [state, dispatch] = useReducer();
  const product = state.products.find(({ id }) => id === section.featured_product_id);
  const updateSection = (updated: Partial<FeaturedProductSection>) =>
    dispatch({ type: "update-section", updated: { ...section, ...updated } });

  // With controls the selection can change, so only a read-only view can rely on the embedded product.
  const embeddedProps = controls ? undefined : section.props;
  const isEmbedded = embeddedProps !== undefined;
  const [fetchedProps, setProps] = React.useState<ProductProps | null>(null);
  const props = isEmbedded ? embeddedProps : fetchedProps;
  React.useEffect(() => {
    if (isEmbedded || !section.featured_product_id) return;
    setProps(null);
    void getProduct(section.featured_product_id).then(setProps, (e: unknown) => {
      assertResponseError(e);
      showAlert(e.message, "error");
    });
  }, [section.featured_product_id, isEmbedded]);

  return (
    <SectionLayout
      section={section}
      controls={controls}
      menuItems={
        controls
          ? [
              <EditorSubmenu key="0" heading="Featured Product" text={product?.name}>
                <Select
                  inputId={uid}
                  options={state.products.map(({ id, name }) => ({ id, label: name }))}
                  value={product ? { id: product.id, label: product.name } : null}
                  onChange={(option) => updateSection(option ? { featured_product_id: option.id } : {})}
                  placeholder="Search products"
                  aria-label="Featured Product"
                  isMulti={false}
                  autoFocus
                />
              </EditorSubmenu>,
            ]
          : []
      }
    >
      {props ? (
        <FeaturedProductView props={props} />
      ) : section.featured_product_id && !isEmbedded ? (
        <Skeleton className="h-128" />
      ) : null}
    </SectionLayout>
  );
};

export const AddSectionButton = ({ side, index }: { index: number; side?: "top" | "bottom" }) => {
  const [open, setOpen] = React.useState(false);
  const [state, dispatch] = useReducer();

  const addSection = (type: Section["type"]) => {
    const add = async () => {
      try {
        const section = (() => {
          const commonProps = { header: "", hide_header: false, product_id: state.product_id };
          switch (type) {
            case "SellerProfileProductsSection":
              return {
                ...commonProps,
                type,
                // A new products section starts with the creator's current catalog: an empty
                // list matches no product, so the public section read "No products found"
                // until products were picked by hand.
                shown_products: state.products.map(({ id }) => id),
                default_product_sort: "page_layout" as const,
                show_filters: false,
                add_new_products: true,
                pagination: "button" as const,
                search_results: {
                  products: [],
                  total: 0,
                  filetypes_data: [],
                  tags_data: [],
                  taxonomy_attributes_data: [],
                },
              };
            case "SellerProfilePostsSection":
              return {
                ...commonProps,
                type,
                shown_posts: state.posts.map((post) => post.id),
                add_new_posts: true,
                layout: "list" as const,
              };
            case "SellerProfileRichTextSection":
              return { ...commonProps, type, text: {} };
            case "SellerProfileSubscribeSection":
              return {
                ...commonProps,
                type,
                button_label: "Subscribe",
              };
            case "SellerProfileFeaturedProductSection":
              return { ...commonProps, type };
            case "SellerProfileWishlistsSection":
              return { ...commonProps, type, shown_wishlists: [] };
          }
        })();
        const response = await request({
          method: "POST",
          url: Routes.profile_sections_path(),
          data: section,
          accept: "json",
        });
        const json: unknown = await response.json();
        if (!response.ok) throw new ResponseError(cast<{ error: string }>(json).error);
        const { id } = cast<{ id: string }>(json);
        return { ...section, id };
      } catch (e) {
        if (e instanceof ResponseError) showAlert(e.message, "error");
        throw e;
      }
    };
    dispatch({ type: "add-section", index, section: add() });
  };

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger aria-label="Add section" asChild>
        <button
          className={classNames(
            "absolute -top-px box-border aspect-square cursor-pointer place-self-center font-[inherit] text-[inherit] all-unset",
            { "top-full": side === "top" },
            sectionButtonClasses,
            "rounded-b border",
          )}
          type="button"
        >
          <Plus className="size-5" />
        </button>
      </PopoverTrigger>
      <PopoverContent
        side={side === "top" ? "top" : "bottom"}
        className="border-0 p-0 shadow-none"
        arrowClassName="dark:fill-[rgb(var(--parent-color)/var(--border-alpha))]"
      >
        <Menu onClick={() => setOpen(false)}>
          <MenuItem onClick={() => addSection("SellerProfileProductsSection")}>
            <Grid className="size-5" />
            Products
          </MenuItem>
          <MenuItem onClick={() => addSection("SellerProfilePostsSection")}>
            <Envelope pack="filled" className="size-5" />
            Posts
          </MenuItem>
          <MenuItem onClick={() => addSection("SellerProfileFeaturedProductSection")}>
            <Box className="size-5" />
            Featured Product
          </MenuItem>
          <MenuItem onClick={() => addSection("SellerProfileRichTextSection")}>
            <FileDetail className="size-5" />
            Rich text
          </MenuItem>
          <MenuItem onClick={() => addSection("SellerProfileSubscribeSection")}>
            <Bell pack="filled" className="size-5" />
            Subscribe
          </MenuItem>
          <MenuItem onClick={() => addSection("SellerProfileWishlistsSection")}>
            <FileDetail pack="filled" className="size-5" />
            Wishlists
          </MenuItem>
        </Menu>
      </PopoverContent>
    </Popover>
  );
};

export const EditSection = ({ section, controls = true }: { section: Section; controls?: boolean }) => {
  switch (section.type) {
    case "SellerProfileProductsSection":
      return <ProductsSectionView section={section} controls={controls} />;
    case "SellerProfilePostsSection":
      return <PostsSectionView section={section} controls={controls} />;
    case "SellerProfileRichTextSection":
      return <RichTextSectionView section={section} controls={controls} />;
    case "SellerProfileSubscribeSection":
      return <SubscribeSectionView section={section} controls={controls} />;
    case "SellerProfileFeaturedProductSection":
      return <FeaturedProductSectionView section={section} controls={controls} />;
    case "SellerProfileWishlistsSection":
      return <WishlistsSectionView section={section} controls={controls} />;
  }
};
