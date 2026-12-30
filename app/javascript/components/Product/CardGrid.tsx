import { Archive } from "@boxicons/react";
import * as React from "react";

import { getSearchResults, ProductFilter, SearchRequest, SearchResults } from "$app/data/search";
import { PROFILE_SORT_KEYS, SORT_KEYS } from "$app/parsers/product";
import { classNames } from "$app/utils/classNames";
import { CurrencyCode, getShortCurrencySymbol } from "$app/utils/currency";
import { asyncVoid } from "$app/utils/promise";
import { AbortError, RateLimitError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { NumberInput } from "$app/components/NumberInput";
import { showAlert } from "$app/components/server-components/Alert";
import { Skeleton } from "$app/components/Skeleton";
import { CardContent, Card as UICard } from "$app/components/ui/Card";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Details, DetailsToggle } from "$app/components/ui/Details";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { InputGroup } from "$app/components/ui/InputGroup";
import { Label } from "$app/components/ui/Label";
import { LinkButton } from "$app/components/ui/LinkButton";
import { Pill } from "$app/components/ui/Pill";
import { Placeholder } from "$app/components/ui/Placeholder";
import { ProductCardGrid } from "$app/components/ui/ProductCardGrid";
import { Radio } from "$app/components/ui/Radio";
import { useDebouncedCallback } from "$app/components/useDebouncedCallback";
import { useOnChange } from "$app/components/useOnChange";

import { Card, RowCard } from "./Card";

export const SORT_BY_LABELS = {
  default: "Default",
  highest_rated: "Highest rated",
  hot_and_new: "Hot and new",
  most_reviewed: "Most reviewed",
  newest: "Newest",
  page_layout: "Custom",
  price_asc: "Price (Low to High)",
  price_desc: "Price (High to Low)",
};

export type State = {
  params: SearchRequest;
  results: SearchResults | null;
  // The params `results` was actually fetched with. Requests are not cancelled on a param
  // change, so a slow older response can land after a newer one; anything reasoning about
  // whether `results` describes the current params must compare against this, not `params`.
  resultsParams?: SearchRequest | undefined;
  offset?: number | undefined;
  loading?: boolean;
};

export type Action =
  | { type: "set-params"; params: SearchRequest }
  | { type: "set-results"; results: SearchResults; params: SearchRequest }
  | { type: "load-more" }
  | { type: "load-error" };

// Every `set-params` is a new object, so a failed search is re-issued as soon as the same params come
// around again — thousands of requests a minute from one IP when a client is stuck that way. Hold the
// params that just failed for the server's own window (its Retry-After); params that actually changed
// still go through.
const DEFAULT_REQUEST_BACKOFF_SECONDS = 60;

export const useSearchReducer = (initial: Omit<State, "offset">) => {
  const activeRequest = React.useRef<{ cancel: () => void } | null>(null);
  const activeRequestKey = React.useRef<string | null>(null);
  // One cooldown per set of params, not one slot: two searches failing in the same window must each
  // keep their own, or switching between them walks straight past the guard.
  const backoff = React.useRef<{ key: string; until: number }[]>([]);

  const [state, dispatch] = React.useReducer(
    (state: State, action: Action) => {
      switch (action.type) {
        case "set-params": {
          const params = {
            ...action.params,
            taxonomy: action.params.taxonomy === "discover" ? undefined : action.params.taxonomy,
          };
          return { params, results: null, resultsParams: undefined, offset: action.params.from, loading: false };
        }
        case "set-results":
          return { ...state, results: action.results, resultsParams: action.params, loading: false };
        case "load-error":
          return { ...state, loading: false };
        case "load-more":
          if (
            !state.results ||
            state.results.total < (state.offset ?? 1) + state.results.products.length ||
            activeRequest.current
          )
            return state;
          return {
            ...state,
            loading: true,
            params: { ...state.params, from: (state.offset ?? 1) + state.results.products.length },
          };
      }
    },
    { ...initial, offset: initial.params.from },
  );

  useOnChange(
    asyncVoid(async () => {
      const requestKey = JSON.stringify(state.params);
      // Already asking for exactly this? One answer settles both.
      if (activeRequestKey.current === requestKey) return;
      const pending = backoff.current.find((entry) => entry.key === requestKey);
      if (pending && Date.now() < pending.until) return;

      activeRequestKey.current = requestKey;
      try {
        const requestParams = state.params;
        const request = getSearchResults(requestParams);
        activeRequest.current = request;
        const results = await request.response;
        dispatch({
          type: "set-results",
          params: requestParams,
          results:
            state.results == null
              ? results
              : { ...results, products: [...state.results.products, ...results.products] },
        });
      } catch (e) {
        if (e instanceof AbortError) {
          // The caller gave up on this request; it says nothing about the params.
          dispatch({ type: "load-error" });
        } else {
          const rateLimited = e instanceof RateLimitError ? e : null;
          backoff.current = [
            {
              key: requestKey,
              until: Date.now() + (rateLimited?.retryAfter ?? DEFAULT_REQUEST_BACKOFF_SECONDS) * 1000,
            },
            ...backoff.current.filter((entry) => entry.key !== requestKey),
          ].slice(0, 5);
          showAlert(
            // The server knows what the limit is; a generic failure for a wait the user has to sit
            // out reads as a fault in their account.
            rateLimited ? rateLimited.message : "Something went wrong. Please try refreshing the page.",
            "error",
          );
          dispatch({ type: "load-error" });
          if (!(e instanceof RateLimitError)) {
            // request() wraps 5xx and dropped connections as ResponseError; only a 429 is the
            // expected backoff path. Throwing here would take the alert down with it.
            // eslint-disable-next-line no-console
            console.error(e);
          }
        }
      } finally {
        if (activeRequestKey.current === requestKey) activeRequestKey.current = null;
        activeRequest.current = null;
      }
    }),
    [state.params],
  );
  return [state, dispatch] as const;
};

type Props = {
  state: State;
  dispatchAction: React.Dispatch<Action>;
  currencyCode: CurrencyCode;
  title?: string | null;
  hideFilters?: boolean;
  disableFilters?: boolean;
  defaults?: SearchRequest;
  hideSort?: boolean;
  prependFilters?: React.ReactNode;
  appendFilters?: React.ReactNode;
  pagination?: "scroll" | "button";
  // "covers" shows fewer, larger products and centers a row that is not full; "rows" lists them.
  cards?: "grid" | "covers" | "rows";
};

const CARD_GRIDS = {
  covers: "grid grid-cols-[repeat(auto-fit,minmax(min(100%,16rem),23rem))] justify-center gap-6",
  rows: "grid grid-cols-1 gap-4",
};

const FilterCheckboxes = ({
  selection,
  setSelection,
  filters,
  disabled,
}: {
  filters: ProductFilter[];
  selection: string[];
  setSelection: (value: string[]) => void;
  disabled: boolean;
}) => {
  const [showingAll, setShowingAll] = React.useState(false);
  return (
    <>
      {(showingAll ? filters : filters.slice(0, 5)).map((option) => (
        <Label key={option.key} className="w-full">
          {option.label ?? option.key} ({option.doc_count})
          <Checkbox
            wrapperClassName="ml-auto"
            checked={selection.includes(option.key)}
            disabled={disabled}
            onChange={() =>
              setSelection(
                selection.includes(option.key)
                  ? selection.filter((type) => type !== option.key)
                  : [...selection, option.key],
              )
            }
          />
        </Label>
      ))}
      {filters.length > 5 && !showingAll ? (
        <LinkButton onClick={() => setShowingAll(true)}>Show more</LinkButton>
      ) : null}
    </>
  );
};

export const CardGrid = ({
  state,
  dispatchAction,
  title,
  hideFilters,
  disableFilters,
  currencyCode,
  defaults = {},
  prependFilters,
  appendFilters,
  hideSort,
  pagination = "scroll",
  cards = "grid",
}: Props) => {
  const currencySymbol = getShortCurrencySymbol(currencyCode);
  const gridRef = React.useRef<HTMLDivElement | null>(null);

  const { results, params: searchParams } = state;
  useOnChange(() => {
    setEnteredMinPrice(searchParams.min_price ?? null);
    setEnteredMaxPrice(searchParams.max_price ?? null);
  }, [searchParams]);
  const updateParams = (newParams: Partial<SearchRequest>) => {
    const { from: _, ...params } = searchParams;
    dispatchAction({ type: "set-params", params: { ...params, ...newParams } });
  };

  const [enteredMinPrice, setEnteredMinPrice] = React.useState(searchParams.min_price ?? null);
  const [enteredMaxPrice, setEnteredMaxPrice] = React.useState(searchParams.max_price ?? null);

  const debouncedTrySetPrice = useDebouncedCallback((minPrice: number | null, maxPrice: number | null) => {
    trySetPrice(minPrice, maxPrice);
  }, 500);

  const trySetPrice = (minPrice: number | null, maxPrice: number | null) => {
    if (minPrice == null || maxPrice == null || maxPrice > minPrice) {
      updateParams({ min_price: minPrice ?? undefined, max_price: maxPrice ?? undefined });
    } else showAlert("Please set the price minimum to be lower than the maximum.", "error");
  };
  const resetFilters = () => dispatchAction({ type: "set-params", params: defaults });

  let anyFilters = false;
  for (const key of Object.keys(searchParams))
    if (
      !["from", "curated_product_ids"].includes(key) &&
      searchParams[key] != null &&
      searchParams[key] !== defaults[key]
    )
      anyFilters = true;

  React.useEffect(() => {
    if (pagination !== "scroll") return;
    const observer = new IntersectionObserver((e) => {
      if (e[0]?.isIntersecting) dispatchAction({ type: "load-more" });
    });
    if (results?.products && gridRef.current?.lastElementChild) observer.observe(gridRef.current.lastElementChild);
    return () => observer.disconnect();
  }, [pagination, results?.products]);

  // Drop taxonomy_attribute_filters tokens the server no longer recognizes for this taxonomy
  // (stale cross-taxonomy value, category switch, malformed input) so they can't keep rendering
  // as a checked 0-count facet indefinitely.
  React.useEffect(() => {
    if (!results) return;
    // Only prune against a facet set fetched for the taxonomy AND tokens we're about to judge.
    // Requests are not cancelled on a param change, so a slow older response can land last; a
    // response for another taxonomy (or older tokens) legitimately omits a token that is valid
    // here, and pruning on it would silently clear the user's just-picked filter and re-search
    // broadened.
    if (state.resultsParams?.taxonomy !== searchParams.taxonomy) return;
    const fetchedTokens = state.resultsParams?.taxonomy_attribute_filters;
    const current = searchParams.taxonomy_attribute_filters;
    if (!current?.length) return;
    if (
      !fetchedTokens ||
      fetchedTokens.length !== current.length ||
      fetchedTokens.some((token, i) => token !== current[i])
    )
      return;
    const validTokens = new Set(
      results.taxonomy_attributes_data.flatMap((attribute) => attribute.filters.map((f) => f.key)),
    );
    const pruned = current.filter((token) => validTokens.has(token));
    if (pruned.length !== current.length)
      updateParams({ taxonomy_attribute_filters: pruned.length ? pruned : undefined });
  }, [results]);

  const uid = React.useId();
  const minPriceUid = React.useId();
  const maxPriceUid = React.useId();
  const onProfile = !!searchParams.user_id;

  const concatFoundAndNotFound = (
    resultsData: ProductFilter[] | undefined,
    searchedKeys: ProductFilter["key"][] | undefined,
  ): ProductFilter[] => {
    const foundData = resultsData ?? [];
    const notFoundKeys = searchedKeys?.filter((s) => !foundData.some((f) => f.key === s)) ?? [];
    return notFoundKeys.map((key) => ({ key, doc_count: 0 })).concat(foundData);
  };
  const [tagsOpen, setTagsOpen] = React.useState(false);
  const [filetypesOpen, setFiletypesOpen] = React.useState(false);

  const ProductCard = cards === "rows" ? RowCard : Card;
  const productCards =
    // The first 4 images are above the fold, so we eagerily load them
    results?.products.map((result, idx) => <ProductCard key={result.permalink} product={result} eager={idx < 4} />) ??
    Array(6)
      .fill(0)
      .map((_, i) => <Skeleton key={i} className={cards === "rows" ? "h-28 sm:h-40" : "h-75 sm:h-95"} />);

  return (
    <div
      className={classNames(
        "grid grid-cols-1 items-start gap-x-16 gap-y-8",
        !hideFilters && "lg:grid-cols-[var(--grid-cols-sidebar)]",
      )}
    >
      {hideFilters ? null : (
        <UICard
          className="overflow-y-auto lg:sticky lg:inset-y-4 lg:max-h-[calc(100vh-2rem-var(--dashboard-header-height,0px))]"
          aria-label="Filters"
        >
          <CardContent asChild>
            <header>
              {title ?? "Filters"}
              {anyFilters ? (
                <div className="grow text-right">
                  <LinkButton onClick={resetFilters}>Clear</LinkButton>
                </div>
              ) : null}
            </header>
          </CardContent>
          {prependFilters}
          {hideSort ? null : (
            <CardContent asChild details>
              <Details>
                <DetailsToggle chevronPosition="right" className="grow">
                  Sort by
                </DetailsToggle>
                <Fieldset role="group">
                  {(onProfile ? PROFILE_SORT_KEYS : SORT_KEYS).map((key) => (
                    <Label key={key} className="w-full">
                      {SORT_BY_LABELS[key]}
                      <Radio
                        wrapperClassName="ml-auto"
                        disabled={disableFilters}
                        name={`${uid}-sortBy`}
                        checked={(searchParams.sort ?? defaults.sort) === key}
                        onChange={() => updateParams({ sort: key })}
                      />
                    </Label>
                  ))}
                </Fieldset>
              </Details>
            </CardContent>
          )}
          {results?.tags_data.length || searchParams.tags?.length || tagsOpen ? (
            <CardContent asChild details>
              <Details open={tagsOpen} onToggle={setTagsOpen}>
                <DetailsToggle chevronPosition="right" className="grow">
                  Tags
                </DetailsToggle>
                <Fieldset role="group">
                  <Label className="w-full">
                    All Products
                    <Checkbox
                      wrapperClassName="ml-auto"
                      checked={!searchParams.tags?.length}
                      disabled={disableFilters || !searchParams.tags?.length}
                      onChange={() => updateParams({ tags: undefined })}
                    />
                  </Label>
                  {results ? (
                    <FilterCheckboxes
                      filters={concatFoundAndNotFound(results.tags_data, searchParams.tags)}
                      selection={searchParams.tags ?? []}
                      setSelection={(tags) => updateParams({ tags })}
                      disabled={disableFilters ?? false}
                    />
                  ) : null}
                </Fieldset>
              </Details>
            </CardContent>
          ) : null}
          {results?.filetypes_data.length || searchParams.filetypes?.length || filetypesOpen ? (
            <CardContent asChild details>
              <Details open={filetypesOpen} onToggle={setFiletypesOpen}>
                <DetailsToggle chevronPosition="right" className="grow">
                  Contains
                </DetailsToggle>
                <Fieldset role="group">
                  {results ? (
                    <FilterCheckboxes
                      filters={concatFoundAndNotFound(results.filetypes_data, searchParams.filetypes)}
                      selection={searchParams.filetypes ?? []}
                      setSelection={(filetypes) => updateParams({ filetypes })}
                      disabled={disableFilters ?? false}
                    />
                  ) : null}
                </Fieldset>
              </Details>
            </CardContent>
          ) : null}
          {results?.taxonomy_attributes_data.map((attribute) => {
            const validKeys = new Set(attribute.filters.map((f) => f.key));
            const selectedAttributeFilters = searchParams.taxonomy_attribute_filters?.filter(
              (token) => token.startsWith(`${attribute.name}:`) && validKeys.has(token),
            );
            return (
              <CardContent key={attribute.name} asChild details>
                <Details>
                  <DetailsToggle chevronPosition="right" className="grow">
                    {attribute.label}
                  </DetailsToggle>
                  <Fieldset role="group">
                    <FilterCheckboxes
                      filters={concatFoundAndNotFound(attribute.filters, selectedAttributeFilters)}
                      selection={searchParams.taxonomy_attribute_filters ?? []}
                      setSelection={(taxonomy_attribute_filters) => updateParams({ taxonomy_attribute_filters })}
                      disabled={disableFilters ?? false}
                    />
                  </Fieldset>
                </Details>
              </CardContent>
            );
          })}
          <CardContent asChild details>
            <Details>
              <DetailsToggle chevronPosition="right" className="grow">
                Price
              </DetailsToggle>
              <div
                style={{
                  display: "grid",
                  gridTemplateColumns: "repeat(auto-fit, minmax(var(--dynamic-grid), 1fr))",
                  gridAutoFlow: "row",
                  gap: "var(--spacer-3)",
                }}
              >
                <Fieldset>
                  <FieldsetTitle>
                    <Label htmlFor={minPriceUid}>Minimum price</Label>
                  </FieldsetTitle>
                  <InputGroup>
                    <Pill className="-ml-2 shrink-0">{currencySymbol}</Pill>
                    <NumberInput
                      onChange={(value) => {
                        setEnteredMinPrice(value);
                        debouncedTrySetPrice(value, enteredMaxPrice);
                      }}
                      value={enteredMinPrice ?? null}
                    >
                      {(props) => <Input id={minPriceUid} placeholder="0" disabled={disableFilters} {...props} />}
                    </NumberInput>
                  </InputGroup>
                </Fieldset>
                <Fieldset>
                  <FieldsetTitle>
                    <Label htmlFor={maxPriceUid}>Maximum price</Label>
                  </FieldsetTitle>
                  <InputGroup>
                    <Pill className="-ml-2 shrink-0">{currencySymbol}</Pill>
                    <NumberInput
                      onChange={(value) => {
                        setEnteredMaxPrice(value);
                        debouncedTrySetPrice(enteredMinPrice, value);
                      }}
                      value={enteredMaxPrice ?? null}
                    >
                      {(props) => <Input id={maxPriceUid} placeholder="∞" disabled={disableFilters} {...props} />}
                    </NumberInput>
                  </InputGroup>
                </Fieldset>
              </div>
            </Details>
          </CardContent>
          {appendFilters}
        </UICard>
      )}
      {results?.products.length === 0 ? (
        <Placeholder>
          <Archive pack="filled" className="size-5" />
          No products found
        </Placeholder>
      ) : (
        <div>
          {cards === "grid" ? (
            <ProductCardGrid ref={gridRef}>{productCards}</ProductCardGrid>
          ) : (
            <div ref={gridRef} className={CARD_GRIDS[cards]}>
              {productCards}
            </div>
          )}
          {pagination === "button" &&
          !((state.results?.total ?? 0) < (state.offset ?? 1) + (state.results?.products.length ?? 0)) ? (
            <div className="mt-8 w-full text-center">
              <Button onClick={() => dispatchAction({ type: "load-more" })} disabled={state.loading}>
                {state.loading ? <LoadingSpinner /> : "Load more"}
              </Button>
            </div>
          ) : null}
        </div>
      )}
    </div>
  );
};
