import { Archive, ArrowUpRight } from "@boxicons/react";
import classNames from "classnames";
import * as React from "react";

import {
  FeaturedProductSection as SavedFeaturedProductSection,
  PostsSection as SavedPostsSection,
  ProductsSection as SavedProductsSection,
  RichTextSection as SavedRichTextSection,
  SubscribeSection as SavedSubscribeSection,
  WishlistsSection as SavedWishlistsSection,
} from "$app/data/profile_settings";
import { SearchResults } from "$app/data/search";
import { CreatorProfile } from "$app/parsers/profile";
import { CurrencyCode } from "$app/utils/currency";
import { formatPostDate } from "$app/utils/date";
import { fetchWithOneRetry, lazyWithRetry } from "$app/utils/lazy_chunk";

import { FallbackOnError } from "$app/components/FallbackOnError";
import { Product, Props as ProductProps } from "$app/components/Product";
import { CardGrid, useSearchReducer } from "$app/components/Product/CardGrid";
import { CoffeeProduct } from "$app/components/Product/CoffeeProduct";
import { PriceSelection } from "$app/components/Product/ConfigurationSelector";
import { useSelectionDiscounts } from "$app/components/Product/selectionDiscounts";
import { FollowForm } from "$app/components/Profile/FollowForm";
import { useProfileLayout } from "$app/components/Profile/ProfileLayoutContext";
import { CardContent } from "$app/components/ui/Card";
import { Input } from "$app/components/ui/Input";
import { ProductCard, ProductCardFigure } from "$app/components/ui/ProductCard";
import { useUserAgentInfo } from "$app/components/UserAgent";
import { Card as WishlistCard, CardGrid as WishlistCardGrid, CardWishlist } from "$app/components/Wishlist/Card";

type BaseSection = {
  id: string;
  header: string | null;
};

type ProductsSection = BaseSection &
  Pick<SavedProductsSection, "type" | "show_filters" | "default_product_sort" | "pagination"> & {
    search_results: SearchResults;
    exclude_ids?: string[];
  };

export type Post = {
  id: string;
  slug: string;
  name: string;
  published_at: string | null;
  // Sent only where a grid can show them: a grid section on the profile, and the editor.
  featured_image_url?: string | null;
  message_snippet?: string;
};
export type PostsLayout = SavedPostsSection["layout"];
type PostsSection = BaseSection & {
  type: SavedPostsSection["type"];
  layout?: PostsLayout;
  posts: Post[];
};

type RichTextSection = BaseSection & Pick<SavedRichTextSection, "type" | "text">;

type SubscribeSection = BaseSection & Pick<SavedSubscribeSection, "type" | "button_label">;

type FeaturedProductSection = BaseSection & Pick<SavedFeaturedProductSection, "type"> & { props: ProductProps | null };

type WishlistsSection = BaseSection & Pick<SavedWishlistsSection, "type"> & { wishlists: CardWishlist[] };

export type Section =
  | ProductsSection
  | PostsSection
  | RichTextSection
  | SubscribeSection
  | FeaturedProductSection
  | WishlistsSection;

const PostCard = ({ post, locale }: { post: Post; locale: string }) => (
  <ProductCard className="h-full">
    <a
      href={Routes.custom_domain_view_post_path(post.slug)}
      className="flex h-full flex-col no-underline"
      aria-label={post.name}
    >
      {post.featured_image_url ? (
        <ProductCardFigure className="aspect-1800/1080">
          <img src={post.featured_image_url} alt="" loading="lazy" />
        </ProductCardFigure>
      ) : null}
      <div className="flex flex-1 flex-col gap-2 p-4">
        <h3 className="line-clamp-2">{post.name}</h3>
        {!post.featured_image_url && post.message_snippet ? (
          <p className="line-clamp-4 text-muted">{post.message_snippet}</p>
        ) : null}
        <time className="mt-auto text-muted">{formatPostDate(post.published_at, locale)}</time>
      </div>
    </a>
  </ProductCard>
);

export const PostsView = ({ posts, layout = "list" }: { posts: Post[]; layout?: PostsLayout | undefined }) => {
  const userAgentInfo = useUserAgentInfo();
  if (layout === "grid") {
    return (
      <div className="@container">
        <div className="grid grid-cols-1 gap-4 @md:grid-cols-2 @3xl:grid-cols-3" role="list">
          {posts.map((post) => (
            <div key={post.slug} role="listitem">
              <PostCard post={post} locale={userAgentInfo.locale} />
            </div>
          ))}
        </div>
      </div>
    );
  }
  return (
    <>
      {posts.map((post) => (
        <a
          key={post.slug}
          href={Routes.custom_domain_view_post_path(post.slug)}
          className="flex justify-between gap-4 border-b border-border py-8 no-underline first:pt-0 last:border-b-0 last:pb-0"
        >
          <div>
            <h2>{post.name}</h2>
            <time>{formatPostDate(post.published_at, userAgentInfo.locale)}</time>
          </div>
          <ArrowUpRight className="size-5 text-lg" />
        </a>
      ))}
    </>
  );
};

export const SubscribeView = ({
  creatorProfile,
  buttonLabel,
}: {
  creatorProfile: CreatorProfile;
  buttonLabel: string;
}) => (
  <div style={{ maxWidth: "500px" }}>
    <FollowForm creatorProfile={creatorProfile} buttonLabel={buttonLabel} buttonColor="primary" />
  </div>
);

// How each profile layout shows the products of a section.
export const PRODUCT_CARDS = { classic: "grid", centered: "covers", sidebar: "rows" } as const;

const ProductsSectionView = ({
  section,
  creatorProfile,
  currencyCode,
}: {
  section: ProductsSection;
  creatorProfile: CreatorProfile;
  currencyCode: CurrencyCode;
}) => {
  const defaultParams = {
    sort: section.default_product_sort,
    user_id: creatorProfile.external_id,
    section_id: section.id,
    ...(section.exclude_ids?.length ? { exclude_ids: section.exclude_ids } : {}),
  };
  const [state, dispatch] = useSearchReducer({
    params: defaultParams,
    results: section.search_results,
  });
  const profileLayout = useProfileLayout();
  const [enteredQuery, setEnteredQuery] = React.useState("");

  return (
    <CardGrid
      hideFilters={!section.show_filters}
      state={state}
      dispatchAction={dispatch}
      title={
        state.results
          ? state.results.total > 0
            ? `1-${state.results.products.length} of ${state.results.total} products`
            : "No products found"
          : "Loading products..."
      }
      currencyCode={currencyCode}
      defaults={defaultParams}
      // Scroll-only pagination renders the first page and leaves the rest unreachable until the
      // visitor scrolls, which is why the button is the default. Sellers can opt a section into
      // scrolling when the catalogue itself is the pitch.
      pagination={section.pagination ?? "button"}
      cards={PRODUCT_CARDS[profileLayout]}
      prependFilters={
        <CardContent>
          <Input
            aria-label="Search products"
            placeholder="Search products"
            value={enteredQuery}
            onChange={(e) => setEnteredQuery(e.target.value)}
            onKeyPress={(e) => {
              if (e.key === "Enter") {
                const { from: _, ...params } = state.params;
                dispatch({ type: "set-params", params: { ...params, query: enteredQuery } });
              }
            }}
            className="grow"
          />
        </CardContent>
      }
    />
  );
};

export const FeaturedProductView = ({ props }: { props: ProductProps }) => {
  const [selection, setSelection] = React.useState<PriceSelection>({
    recurrence: props.product.recurrences?.default ?? null,
    price: { error: false, value: null },
    quantity: 1,
    rent: false,
    optionId: null,
    callStartTime: null,
    payInInstallments: false,
    renewsAfterDuration: !!props.product.membership_length_choice?.renews_by_default,
  });
  const { discountCode, saleLabel, selectionDiscountCode, quote } = useSelectionDiscounts({
    product: props.product,
    discountCode: props.discount_code,
    saleLabel: props.sale_label ?? null,
    initial: props.selection_discounts,
    selection,
  });
  return props.product.native_type === "coffee" ? (
    <CoffeeProduct {...props} />
  ) : (
    <Product
      {...props}
      // The profile has a layout of its own; a product's layout is for that product's page.
      product={{ ...props.product, product_layout: "classic" }}
      discountCode={discountCode}
      saleLabel={saleLabel}
      selectionDiscountCode={selectionDiscountCode}
      quote={quote}
      selection={selection}
      setSelection={setSelection}
      scaleLongTitle={false}
    />
  );
};

export const WishlistsView = ({ wishlists }: { wishlists: CardWishlist[] }) =>
  wishlists.length > 0 ? (
    <WishlistCardGrid>
      {wishlists.map((wishlist) => (
        <WishlistCard key={wishlist.id} wishlist={wishlist} hideSeller />
      ))}
    </WishlistCardGrid>
  ) : (
    <div className="flex h-full flex-col content-center gap-4 text-center">
      <h1>
        <Archive pack="filled" className="size-5" />
      </h1>
      No wishlists selected
    </div>
  );

export const WishlistsSectionView = ({ section }: { section: WishlistsSection }) => (
  <WishlistsView wishlists={section.wishlists} />
);

const FeaturedProductSectionView = ({ section }: { section: FeaturedProductSection }) =>
  section.props ? <FeaturedProductView props={section.props} /> : null;

const PostsSectionView = ({ section }: { section: PostsSection }) => (
  <PostsView posts={section.posts} layout={section.layout} />
);

// Rich text sections are Tiptap JSON with no stored HTML to show first, so the page holds until the
// editor arrives (see LoggedInUserLayout). Pages without one never download it.
const importRichTextSection = () => import("$app/components/Profile/RichTextSection");
const LazyRichTextSection = lazyWithRetry(importRichTextSection, (module) => module.RichTextSection);

// Offline, the import would fail and React.lazy would keep that failure for the rest of the visit.
export const warmRichTextSection = () => {
  if (navigator.onLine) void fetchWithOneRetry(importRichTextSection).catch(() => {});
};

const RichTextSectionView = ({ section }: { section: RichTextSection }) => (
  <FallbackOnError fallback={null}>
    <LazyRichTextSection text={section.text} />
  </FallbackOnError>
);

const SubscribeSectionView = ({
  section,
  creatorProfile,
}: {
  section: SubscribeSection;
  creatorProfile: CreatorProfile;
}) => <SubscribeView creatorProfile={creatorProfile} buttonLabel={section.button_label} />;

export type PageProps = {
  currency_code: CurrencyCode;
  creator_profile: CreatorProfile;
  sections: Section[];
};

export const SectionLayout = ({
  children,
  className,
  ...props
}: { children: React.ReactNode } & React.ComponentProps<"section">) => (
  <section
    className={classNames(
      "relative border-b border-border px-4 py-8",
      useProfileLayout() === "sidebar" ? "lg:py-10 lg:pr-0 lg:pl-8 lg:last:border-b-0" : "lg:py-16",
      className,
    )}
    {...props}
  >
    <div className="mx-auto grid w-full max-w-6xl gap-6">{children}</div>
  </section>
);

export const SectionHeading = ({ children }: { children: React.ReactNode }) => (
  <h2 className={useProfileLayout() === "centered" ? "text-center" : undefined}>{children}</h2>
);

export const Section = ({
  section,
  creator_profile,
  currency_code,
  hideEmptyProductsSection = false,
}: { section: Section; hideEmptyProductsSection?: boolean } & PageProps) => {
  // On a product page the products section drops the product being viewed, so a one-product
  // storefront has nothing left to list: the empty state would sit under the buy button reading as
  // a publishing fault. Profiles keep it — there an empty section is actionable.
  if (
    hideEmptyProductsSection &&
    section.type === "SellerProfileProductsSection" &&
    section.search_results.total === 0
  ) {
    return null;
  }

  return (
    <SectionLayout id={section.id}>
      {section.header ? <SectionHeading>{section.header}</SectionHeading> : null}
      {section.type === "SellerProfileProductsSection" ? (
        <ProductsSectionView section={section} creatorProfile={creator_profile} currencyCode={currency_code} />
      ) : section.type === "SellerProfilePostsSection" ? (
        <PostsSectionView section={section} />
      ) : section.type === "SellerProfileRichTextSection" ? (
        <RichTextSectionView section={section} />
      ) : section.type === "SellerProfileSubscribeSection" ? (
        <SubscribeSectionView key={section.id} section={section} creatorProfile={creator_profile} />
      ) : section.type === "SellerProfileFeaturedProductSection" ? (
        <FeaturedProductSectionView key={section.id} section={section} />
      ) : (
        <WishlistsSectionView key={section.id} section={section} />
      )}
    </SectionLayout>
  );
};
