import { ArrowLeft, ArrowRight, X } from "@boxicons/react";
import { Deferred, Link, router, usePage } from "@inertiajs/react";
import { range } from "lodash-es";
import * as React from "react";

import { SearchRequest, SearchResults } from "$app/data/search";
import { useScrollToElement } from "$app/hooks/useScrollToElement";
import { CardProduct } from "$app/parsers/product";
import { last } from "$app/utils/array";
import { cast } from "$app/utils/cast";
import { classNames } from "$app/utils/classNames";
import { CurrencyCode, formatPriceCentsWithCurrencySymbol } from "$app/utils/currency";
import { discoverTitleGenerator, Taxonomy } from "$app/utils/discover";
import { isString } from "$app/utils/guards";

import { useCurrentSeller } from "$app/components/CurrentSeller";
import { Layout } from "$app/components/Discover/Layout";
import { RecentlyViewed, RecentlyViewedProps } from "$app/components/Discover/RecentlyViewed";
import { RecommendedWishlists } from "$app/components/Discover/RecommendedWishlists";
import { HomeFooter } from "$app/components/Home/Shared/Footer";
import { HorizontalCard } from "$app/components/Product/Card";
import { CardGrid, useSearchReducer } from "$app/components/Product/CardGrid";
import { RatingStars } from "$app/components/RatingStars";
import { Skeleton } from "$app/components/Skeleton";
import { CardContent } from "$app/components/ui/Card";
import { Details, DetailsToggle } from "$app/components/ui/Details";
import { Fieldset } from "$app/components/ui/Fieldset";
import { Label } from "$app/components/ui/Label";
import { Radio } from "$app/components/ui/Radio";
import { Tab, Tabs } from "$app/components/ui/Tabs";
import { useScrollableCarousel } from "$app/components/useScrollableCarousel";
import { CardWishlist } from "$app/components/Wishlist/Card";

import blackFridayImage from "$assets/images/illustrations/black_friday.svg";
import saleImage from "$assets/images/illustrations/sale.svg";

type Props = {
  currency_code: CurrencyCode;
  search_results: SearchResults;
  taxonomies_for_nav: Taxonomy[];
  recommended_products?: CardProduct[];
  recommended_wishlists?: CardWishlist[];
  recently_viewed?: RecentlyViewedProps | null;
  curated_product_ids: string[];
  show_black_friday_hero?: boolean;
  is_black_friday_page: boolean;
  black_friday_offer_code: string;
  black_friday_stats?: {
    active_deals_count: number;
    revenue_cents: number;
    average_discount_percentage: number;
  } | null;
  sell_3d_url: string | null;
};

// Keep equal to the noscript heading DiscoverController renders for the Discover root.
const ROOT_HEADING = "Discover digital products from independent creators";

const sortTitles = {
  curated: "Curated for you",
  trending: "On the market",
  hot_and_new: "Hot and new products",
  best_sellers: "Best selling products",
};

const isSortKey = (sort: unknown): sort is keyof typeof sortTitles =>
  isString(sort) && Object.prototype.hasOwnProperty.call(sortTitles, sort);

const ProductsCarousel = ({ products, title }: { products: CardProduct[]; title: string }) => {
  const [active, setActive] = React.useState(0);
  const { itemsRef, handleScroll, getPreviousIndex } = useScrollableCarousel(active, setActive);
  const [dragStart, setDragStart] = React.useState<number | null>(null);

  return (
    <section className="grid gap-4">
      <header className="flex items-center justify-between">
        <h2>{title}</h2>
        <div className="flex items-center gap-2">
          <button
            aria-label="Previous product"
            className="cursor-pointer all-unset"
            onClick={() => setActive(getPreviousIndex(products.length))}
          >
            <ArrowLeft className="size-6" />
          </button>
          {active + 1} / {products.length}
          <button
            className="cursor-pointer all-unset"
            aria-label="Next product"
            onClick={() => setActive((active + products.length + 1) % products.length)}
          >
            <ArrowRight className="size-6" />
          </button>
        </div>
      </header>
      <div className="relative">
        <div
          className="override grid min-h-96 [scrollbar-width:none] auto-cols-[min(20rem,60vw)] grid-flow-col gap-6 overflow-x-auto pb-1 lg:auto-cols-[44rem] [&::-webkit-scrollbar]:hidden"
          ref={itemsRef}
          style={{ scrollSnapType: dragStart != null ? "none" : undefined }}
          onScroll={handleScroll}
          onMouseDown={(e) => setDragStart(e.clientX)}
          onMouseMove={(e) => {
            if (dragStart == null || !itemsRef.current) return;
            itemsRef.current.scrollLeft -= e.movementX;
          }}
          onClick={(e) => {
            if (dragStart != null && Math.abs(e.clientX - dragStart) > 30) e.preventDefault();
            setDragStart(null);
          }}
          onMouseOut={() => setDragStart(null)}
        >
          {products.map((product, idx) => (
            // Only the first 3 cards are visible, so we can set eager loading for them
            <HorizontalCard key={product.id} product={product} big eager={idx < 3} />
          ))}
        </div>
      </div>
    </section>
  );
};

const ProductsCarouselSkeleton = () => (
  <section className="grid gap-4">
    <header>
      <h2>Featured products</h2>
    </header>
    <div className="override grid min-h-96 [scrollbar-width:none] auto-cols-[min(20rem,60vw)] grid-flow-col gap-6 overflow-x-auto pb-1 lg:auto-cols-[44rem] [&::-webkit-scrollbar]:hidden">
      {Array.from({ length: 3 }, (_, index) => (
        <Skeleton key={index} className="h-96" />
      ))}
    </div>
  </section>
);

// Exported for tests.
export const BlackFridayBanner = ({
  stats,
}: {
  stats: { active_deals_count: number; revenue_cents: number; average_discount_percentage: number };
}) => (
  <div className="flex h-full shrink-0 items-center gap-x-4 [&>*]:flex-shrink-0">
    <span className="mx-2 inline-block text-lg text-black">✦</span>
    <span className="flex items-center text-xl font-medium text-black">BLACK FRIDAY IS LIVE</span>
    {stats.active_deals_count > 0 && (
      <>
        <span className="mx-2 inline-block text-lg text-black">✦</span>
        <span className="flex items-center text-xl font-medium text-black">
          <span className="mr-1.5 font-bold">{stats.active_deals_count.toLocaleString()}</span>ACTIVE DEALS
        </span>
      </>
    )}
    <span className="mx-2 inline-block text-lg text-black">✦</span>
    <span className="flex items-center text-xl font-medium text-black">CREATOR-MADE PRODUCTS</span>
    {stats.revenue_cents > 0 && (
      <>
        <span className="mx-2 inline-block text-lg text-black">✦</span>
        <span className="flex items-center text-xl font-medium text-black">
          <span className="mr-1.5 font-bold">
            {formatPriceCentsWithCurrencySymbol("usd", stats.revenue_cents, { symbolFormat: "short" })}
          </span>
          IN SALES SO FAR
        </span>
      </>
    )}
    <span className="mx-2 inline-block text-lg text-black">✦</span>
    <span className="flex items-center text-xl font-medium text-black">BIG SAVINGS</span>
    {stats.average_discount_percentage > 0 && (
      <>
        <span className="mx-2 inline-block text-lg text-black">✦</span>
        <span className="flex items-center text-xl font-medium text-black">
          <span className="mr-1.5 font-bold">{stats.average_discount_percentage}%</span>AVERAGE DISCOUNT
        </span>
      </>
    )}
  </div>
);

// Featured products and search results overlap when there are no filters, so we skip over the featured products in the search request
// See DiscoverController::RECOMMENDED_PRODUCTS_COUNT
const recommendedProductsCount = 8;
const addInitialOffset = (params: SearchRequest) =>
  Object.entries(params).every(([key, value]) => !value || ["taxonomy", "curated_product_ids"].includes(key))
    ? { ...params, from: recommendedProductsCount + 1 }
    : params;

const BlackFridayButton = ({
  variant = "pink",
  size = "default",
  offerCode,
  taxonomy = undefined,
}: {
  variant?: "light" | "dark" | "pink";
  size?: "small" | "default";
  offerCode: string;
  taxonomy: string | undefined;
}) => {
  const variantClasses = {
    light: "bg-black text-white",
    dark: "bg-white text-black",
    pink: "bg-pink text-black",
  };

  const sizeClasses = {
    small: "h-12 px-3 text-base lg:h-12 lg:px-6 lg:text-base",
    default: "h-14 px-8 text-xl lg:h-16 lg:px-10 lg:text-xl",
  };

  const buttonClasses = classNames(
    "relative inline-flex rounded-sm no-underline items-center justify-center border border-black transition-all duration-150 group-hover:-translate-x-2 group-hover:-translate-y-2 z-3 w-full lg:w-auto",
    variantClasses[variant],
    sizeClasses[size],
  );

  const url = taxonomy
    ? Routes.discover_taxonomy_path(taxonomy, { offer_code: offerCode })
    : Routes.discover_path({ offer_code: offerCode });

  return (
    <div className="group relative inline-block">
      <div className="absolute inset-0 z-2 rounded-sm border border-black bg-yellow transition-transform duration-150"></div>
      <div className="absolute inset-0 z-1 rounded-sm border border-black bg-red transition-transform duration-150 group-hover:translate-x-2 group-hover:translate-y-2"></div>
      <Link href={url} className={buttonClasses}>
        Get Black Friday deals
      </Link>
    </div>
  );
};

const parseUrlParams = (href: string, curatedProductIds: string[], defaultSortOrder: string | undefined) => {
  const url = new URL(href);
  const parsedParams: SearchRequest = {
    taxonomy: url.pathname === Routes.discover_path() ? undefined : url.pathname.replace("/", ""),
    curated_product_ids: curatedProductIds.slice(
      url.pathname === Routes.discover_path() ? recommendedProductsCount : 0,
    ),
  };

  function parseParams<T extends keyof SearchRequest>(keys: T[], transform: (value: string) => SearchRequest[T]) {
    for (const key of keys) {
      const value = url.searchParams.get(key);
      parsedParams[key] = value ? transform(value) : undefined;
    }
  }

  const sortWasExplicit = url.searchParams.has("sort");
  parseParams(["sort", "query", "offer_code"], (value) => value);
  parseParams(["min_price", "max_price", "rating"], (value) => Number(value));
  parseParams(["filetypes", "tags", "taxonomy_attribute_filters"], (value) => value.split(","));
  if (!parsedParams.sort) parsedParams.sort = defaultSortOrder;
  return { params: parsedParams, sortWasExplicit };
};

export const Sell3dLink = ({ url, taxonomyPath }: { url: string | null; taxonomyPath: string | undefined }) => {
  const currentSeller = useCurrentSeller();

  if (!url || taxonomyPath?.split("/")[0] !== "3d" || currentSeller?.has_published_products) return null;

  // The negative margin equals the height of one line plus its top padding, so the link sits in
  // the top padding of the product sections and does not push them down.
  return (
    <p className="relative -mb-10 px-4 pt-4 text-base text-muted lg:px-16">
      Make 3D work?{" "}
      <a href={url} className="text-foreground">
        Sell 3D models and assets
      </a>
    </p>
  );
};

function DiscoverIndex() {
  const props = cast<Props>(usePage().props);
  const defaultSortOrder = props.curated_product_ids.length > 0 ? "curated" : undefined;

  const initialParsed = parseUrlParams(window.location.href, props.curated_product_ids, defaultSortOrder);
  // Whether the CURRENT sort came from an explicit `?sort=` param (URL nav, popstate) vs. only
  // the implicit curated default — used to keep the SEO title suffix off a page the user
  // explicitly navigated to with `?sort=curated`, even though that equals the default value.
  const sortWasExplicitRef = React.useRef(initialParsed.sortWasExplicit);
  const ratingFilterName = React.useId();

  const [state, dispatch] = useSearchReducer({
    params: addInitialOffset(initialParsed.params),
    results: props.search_results,
  });

  const isBlackFridayPage = state.params.offer_code === props.black_friday_offer_code;
  const showBlackFridayHero = props.show_black_friday_hero ?? false;

  const resultsRef = useScrollToElement(isBlackFridayPage && showBlackFridayHero, undefined, [state.params]);

  React.useEffect(() => {
    const url = new URL(window.location.href);
    if (state.params.taxonomy) {
      url.pathname = state.params.taxonomy;
    } else if (url.pathname !== Routes.discover_path()) {
      url.pathname = Routes.discover_path();
    }

    const serializeParams = <T extends keyof SearchRequest>(
      keys: T[],
      transform: (value: NonNullable<SearchRequest[T]>) => string,
    ) => {
      for (const key of keys) {
        const value = state.params[key];
        if (value && (!Array.isArray(value) || value.length)) url.searchParams.set(key, transform(value));
        else url.searchParams.delete(key);
      }
    };
    serializeParams(["sort", "query", "offer_code"], (value) => value);
    serializeParams(["min_price", "max_price", "rating"], (value) => value.toString());
    serializeParams(["filetypes", "tags", "taxonomy_attribute_filters"], (value) => value.join(","));

    const urlString = url.pathname + url.search;
    const currentUrlString = window.location.pathname + window.location.search;
    if (urlString !== currentUrlString) {
      const shouldFetchRecommendations =
        url.pathname !== new URL(window.location.href).pathname ||
        state.params.offer_code !==
          parseUrlParams(window.location.href, props.curated_product_ids, defaultSortOrder).params.offer_code;

      if (shouldFetchRecommendations) {
        router.get(
          url.toString(),
          {},
          {
            preserveState: true,
            preserveScroll: true,
          },
        );
      } else {
        router.get(
          url.toString(),
          {},
          {
            preserveState: true,
            preserveScroll: true,
            only: ["search_results"],
          },
        );
      }
    }

    document.title = discoverTitleGenerator(
      state.params,
      props.taxonomies_for_nav,
      url.search,
      sortWasExplicitRef.current ? undefined : defaultSortOrder,
    );
  }, [state.params, props.taxonomies_for_nav, defaultSortOrder, props.curated_product_ids]);

  React.useEffect(() => {
    const handlePopstate = () => {
      const { params: newParams, sortWasExplicit } = parseUrlParams(
        window.location.href,
        props.curated_product_ids,
        defaultSortOrder,
      );
      sortWasExplicitRef.current = sortWasExplicit;
      dispatch({
        type: "set-params",
        params: addInitialOffset(newParams),
      });
    };
    window.addEventListener("popstate", handlePopstate);
    return () => window.removeEventListener("popstate", handlePopstate);
  }, [defaultSortOrder, props.curated_product_ids]);

  const taxonomyPath = state.params.taxonomy;

  const updateParams = (newParams: Partial<SearchRequest>) => {
    if ("sort" in newParams) sortWasExplicitRef.current = true;
    dispatch({ type: "set-params", params: { ...state.params, from: undefined, ...newParams } });
  };

  const hasOfferCode = !!state.params.offer_code;

  const recommendedProducts = props.recommended_products ?? [];
  const isCuratedProducts = (() => {
    try {
      if (!recommendedProducts.length || !recommendedProducts[0]?.url) return false;
      const u = new URL(recommendedProducts[0].url, window.location.origin);
      return u.searchParams.get("recommended_by") === "products_for_you";
    } catch {
      return false;
    }
  })();

  const showRecommendationSections = !state.params.query && !hasOfferCode;
  const recommendedWishlistsTitle = taxonomyPath
    ? `Wishlists for ${props.taxonomies_for_nav.find((t) => t.slug === last(taxonomyPath.split("/")))?.label}`
    : "Wishlists you might like";

  const handleTaxonomyChange = (newTaxonomyPath: string | undefined) => {
    const currentOfferCode = state.params.offer_code;
    dispatch({
      type: "set-params",
      params: addInitialOffset({
        taxonomy: newTaxonomyPath,
        curated_product_ids: newTaxonomyPath ? [] : props.curated_product_ids.slice(recommendedProductsCount),
        offer_code: newTaxonomyPath && currentOfferCode ? currentOfferCode : undefined,
      }),
    });
  };

  return (
    <>
      <Layout
        taxonomyPath={taxonomyPath}
        taxonomiesForNav={props.taxonomies_for_nav}
        showTaxonomy
        rootHeading={state.params.query?.trim() || state.params.tags?.some(Boolean) ? undefined : ROOT_HEADING}
        onTaxonomyChange={handleTaxonomyChange}
        query={state.params.query}
        setQuery={(query) => dispatch({ type: "set-params", params: { query, taxonomy: taxonomyPath } })}
      >
        {showBlackFridayHero ? (
          <header className="relative flex flex-col items-center justify-center">
            <div className="relative flex min-h-[72vh] w-full flex-col items-center justify-center bg-black">
              <img
                src={saleImage}
                alt="Sale"
                className="absolute top-1/2 left-40 hidden w-32 -translate-y-1/2 rotate-[-24deg] object-contain md:left-12 md:block md:w-40 lg:left-36 lg:w-48 xl:left-60 xl:w-60"
                draggable={false}
              />
              <div className="relative">
                <img src={blackFridayImage} alt="Black Friday" className="max-w-96 object-contain" draggable={false} />
                <img
                  src={saleImage}
                  alt="Sale"
                  className="absolute right-0 bottom-0 w-27.5 rotate-[16deg] object-contain md:hidden"
                  draggable={false}
                />
              </div>
              <img
                src={saleImage}
                alt="Sale"
                className="absolute top-1/2 right-40 hidden w-32 -translate-y-1/2 rotate-[24deg] object-contain md:right-12 md:block md:w-40 lg:right-36 lg:w-48 xl:right-60 xl:w-60"
                draggable={false}
              />
              <div className="font-regular mx-12 text-center text-xl text-white">
                Snag creator-made deals <br className="block sm:hidden" /> before they're gone.
              </div>
              {!isBlackFridayPage && (
                <div className="mt-8 text-base">
                  <BlackFridayButton offerCode={props.black_friday_offer_code} taxonomy={taxonomyPath} />
                </div>
              )}
            </div>
            <div className="h-14 w-full overflow-hidden border-b border-black bg-yellow-400">
              <div className="flex h-14 min-w-fit items-center gap-x-4 whitespace-nowrap hover:[animation-play-state:paused] motion-safe:animate-[marquee-scroll_80s_linear_infinite] motion-reduce:animate-none">
                {props.black_friday_stats ? (
                  <>
                    {(() => {
                      const stats = props.black_friday_stats;
                      return Array.from({ length: 5 }, (_, i) => <BlackFridayBanner key={i} stats={stats} />);
                    })()}
                  </>
                ) : null}
              </div>
            </div>
          </header>
        ) : null}
        {showRecommendationSections ? <Sell3dLink url={props.sell_3d_url} taxonomyPath={taxonomyPath} /> : null}
        <div className="grid gap-16! px-4 py-16 lg:ps-16 lg:pe-16">
          {showRecommendationSections ? (
            <Deferred data={["recommended_products"]} fallback={<ProductsCarouselSkeleton />}>
              {recommendedProducts.length ? (
                <ProductsCarousel
                  products={recommendedProducts}
                  title={isCuratedProducts ? "Recommended" : "Featured products"}
                />
              ) : null}
            </Deferred>
          ) : null}
          {showRecommendationSections ? (
            <Deferred data={["recently_viewed"]} fallback={null}>
              <RecentlyViewed data={props.recently_viewed} />
            </Deferred>
          ) : null}
          <section ref={resultsRef} className="flex flex-col gap-4">
            <div style={{ display: "flex", justifyContent: "space-between", gap: "var(--spacer-2)", flexWrap: "wrap" }}>
              <h2>
                {state.params.query || hasOfferCode
                  ? state.results?.products.length
                    ? `Showing 1-${state.results.products.length} of ${state.results.total} products`
                    : null
                  : sortTitles[isSortKey(state.params.sort) ? state.params.sort : "trending"]}
              </h2>
              {state.params.query || hasOfferCode ? null : (
                <Tabs>
                  {props.curated_product_ids.length > 0 ? (
                    <Tab
                      isSelected={state.params.sort === "curated"}
                      onClick={() =>
                        updateParams({
                          sort: "curated",
                          curated_product_ids: props.curated_product_ids.slice(recommendedProductsCount),
                        })
                      }
                    >
                      Curated
                    </Tab>
                  ) : null}
                  <Tab
                    isSelected={!state.params.sort || state.params.sort === "default"}
                    onClick={() => updateParams({ sort: undefined })}
                  >
                    Trending
                  </Tab>
                  {props.curated_product_ids.length === 0 ? (
                    <Tab
                      isSelected={state.params.sort === "best_sellers"}
                      onClick={() => updateParams({ sort: "best_sellers" })}
                    >
                      Best Sellers
                    </Tab>
                  ) : null}
                  <Tab
                    isSelected={state.params.sort === "hot_and_new"}
                    onClick={() => updateParams({ sort: "hot_and_new" })}
                  >
                    Hot &amp; New
                  </Tab>
                </Tabs>
              )}
            </div>
            <CardGrid
              state={state}
              dispatchAction={dispatch}
              currencyCode={props.currency_code}
              hideSort={!state.params.query && !hasOfferCode}
              defaults={{
                taxonomy: state.params.taxonomy,
                query: state.params.query,
                sort: state.params.query || hasOfferCode ? "default" : state.params.sort,
              }}
              appendFilters={
                <>
                  <CardContent asChild details>
                    <Details>
                      <DetailsToggle chevronPosition="right" className="grow">
                        Rating
                      </DetailsToggle>
                      <Fieldset role="group">
                        {range(4, 0).map((number) => (
                          <Label key={number} className="w-full">
                            <span className="flex shrink-0 items-center gap-1">
                              <RatingStars rating={number} />
                              and up
                            </span>
                            <Radio
                              wrapperClassName="ml-auto"
                              value={number}
                              aria-label={`${number} ${number === 1 ? "star" : "stars"} and up`}
                              name={ratingFilterName}
                              checked={number === state.params.rating}
                              readOnly
                              onClick={() =>
                                updateParams(
                                  state.params.rating === number ? { rating: undefined } : { rating: number },
                                )
                              }
                            />
                          </Label>
                        ))}
                      </Fieldset>
                    </Details>
                  </CardContent>
                  {hasOfferCode ? (
                    <CardContent asChild details>
                      <Details open>
                        <DetailsToggle chevronPosition="right" className="grow">
                          Offer code
                        </DetailsToggle>
                        <div className="flex items-center justify-between gap-2 py-1">
                          <span>{props.black_friday_offer_code}</span>
                          <button
                            onClick={() => updateParams({ offer_code: undefined })}
                            className="flex cursor-pointer items-center justify-center all-unset"
                            aria-label="Remove offer code filter"
                          >
                            <X className="size-4" />
                          </button>
                        </div>
                      </Details>
                    </CardContent>
                  ) : null}
                </>
              }
              pagination="button"
            />
          </section>
          {showRecommendationSections ? (
            <Deferred
              data={["recommended_wishlists"]}
              fallback={<RecommendedWishlists wishlists={null} title={recommendedWishlistsTitle} />}
            >
              <RecommendedWishlists wishlists={props.recommended_wishlists ?? null} title={recommendedWishlistsTitle} />
            </Deferred>
          ) : null}
        </div>
      </Layout>
      <HomeFooter currencySelector />
    </>
  );
}

DiscoverIndex.loggedInUserLayout = true;
export default DiscoverIndex;
