import { Copy, DotsHorizontalRounded, Link, Pencil, RefreshCcw, Trash, X } from "@boxicons/react";
import cx from "classnames";
import * as React from "react";
import { GroupBase, SelectInstance } from "react-select";

import {
  OfferCodeStatistics,
  createDiscount,
  deleteDiscount,
  getPagedDiscounts,
  getStatistics,
  updateDiscount,
} from "$app/data/offer_code";
import { classNames } from "$app/utils/classNames";
import { CurrencyCode, formatPriceCentsWithCurrencySymbol } from "$app/utils/currency";
import { isNumber, isOneOf, isRecord, isString } from "$app/utils/guards";
import { between } from "$app/utils/math";
import { asyncVoid } from "$app/utils/promise";
import { AbortError, assertResponseError } from "$app/utils/request";
import { writeQueryParams } from "$app/utils/url";

import { Button, NavigationButton } from "$app/components/Button";
import { DiscountInput, InputtedDiscount } from "$app/components/CheckoutDashboard/DiscountInput";
import { Layout, Page } from "$app/components/CheckoutDashboard/Layout";
import { CopyToClipboard } from "$app/components/CopyToClipboard";
import { useCurrentSeller } from "$app/components/CurrentSeller";
import { DateInput } from "$app/components/DateInput";
import { Dropdown } from "$app/components/Dropdown";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { NumberInput } from "$app/components/NumberInput";
import { Pagination, PaginationProps } from "$app/components/Pagination";
import { Popover, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { PriceInput } from "$app/components/PriceInput";
import { Search } from "$app/components/Search";
import { Select, Option } from "$app/components/Select";
import { showAlert } from "$app/components/server-components/Alert";
import { Skeleton } from "$app/components/Skeleton";
import { TypeSafeOptionSelect } from "$app/components/TypeSafeOptionSelect";
import { Alert } from "$app/components/ui/Alert";
import { Card, CardContent } from "$app/components/ui/Card";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Details, DetailsToggle } from "$app/components/ui/Details";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { FormSection } from "$app/components/ui/FormSection";
import { Input } from "$app/components/ui/Input";
import { InputGroup } from "$app/components/ui/InputGroup";
import { Label } from "$app/components/ui/Label";
import { Menu, MenuItem } from "$app/components/ui/Menu";
import { PageHeader, PlaceholderAction } from "$app/components/ui/PageHeader";
import { Pill } from "$app/components/ui/Pill";
import { Placeholder, PlaceholderImage } from "$app/components/ui/Placeholder";
import { Sheet, SheetHeader } from "$app/components/ui/Sheet";
import { Switch } from "$app/components/ui/Switch";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "$app/components/ui/Table";
import { useDebouncedCallback } from "$app/components/useDebouncedCallback";
import { useGlobalEventListener } from "$app/components/useGlobalEventListener";
import { useOriginalLocation } from "$app/components/useOriginalLocation";
import { useUserAgentInfo } from "$app/components/UserAgent";
import { useSortingTableDriver, Sort } from "$app/components/useSortingTableDriver";

import blackFridayIllustration from "$assets/images/illustrations/black_friday.svg";
import placeholder from "$assets/images/placeholders/discounts.png";

// Mirrors OfferCode::MAX_SALE_LABEL_LENGTH; the server rejects anything longer.
export const MAX_SALE_LABEL_LENGTH = 32;

type ProductScopeKind = "product" | "option" | "deleted";

type Product = {
  id: string;
  name: string;
  currency_type: CurrencyCode;
  url: string;
  is_tiered_membership: boolean;
  is_recurring_billing: boolean;
  archived: boolean;
  options?: { id: string; name: string }[];
};

export type Duration = 1;

export type OwnershipDurationTier = { months: number; amount_percentage: number };

export type OfferCode = {
  id: string;
  can_update: boolean;
  name: string;
  code: string;
  products: Product[] | null;
  excluded_products: Product[];
  discount: { type: "cents" | "percent"; value: number };
  limit: number | null;
  currency_type: CurrencyCode;
  valid_at: string | null;
  expires_at: string | null;
  duration_in_billing_cycles: Duration | null;
  minimum_quantity: number | null;
  minimum_amount_cents: number | null;
  once_per_cart: boolean;
  existing_customers_only: boolean;
  new_customers_only: boolean;
  auto_apply: boolean;
  sale_label: string | null;
  ownership_products: Product[];
  ownership_option_ids_by_product: Record<string, string[]>;
  ownership_options: Record<string, { name: string; deleted: boolean }>;
  ownership_duration_tiers: OwnershipDurationTier[] | null;
  option_ids_by_product: Record<string, string[]>;
};

export type SortKey = "name" | "revenue" | "uses" | "term";
export type QueryParams = {
  sort: Sort<SortKey> | null;
  query: string | null;
  page: number | null;
};

export const isQueryParams = (value: unknown): value is QueryParams =>
  isRecord(value) &&
  (value.sort === null ||
    (isRecord(value.sort) &&
      isOneOf(value.sort.key, ["name", "revenue", "uses", "term"]) &&
      isOneOf(value.sort.direction, ["asc", "desc"]))) &&
  (value.query === null || isString(value.query)) &&
  (value.page === null || isNumber(value.page));

const formatProductNames = (products: Product[]) => {
  const names = products
    .slice(0, 2)
    .map(({ name }) => name)
    .join(", ");
  return products.length > 2
    ? `${names}, and ${products.length - 2} ${products.length - 2 === 1 ? "other" : "others"}`
    : names;
};
const formatOptionScope = (offerCode: OfferCode, product: Product) => {
  const ids = offerCode.option_ids_by_product[product.id];
  if (ids === undefined) return "All options";
  return (
    product.options
      ?.filter(({ id }) => ids.includes(id))
      .map(({ name }) => name)
      .join(", ") || "No eligible options"
  );
};
const formatProducts = (offerCode: OfferCode, products: Product[]) => {
  if (!offerCode.products) {
    return offerCode.excluded_products.length > 0
      ? `all products except ${formatProductNames(offerCode.excluded_products)}`
      : "all products";
  }
  return formatProductNames(
    offerCode.products.map((product) => ({
      ...product,
      name:
        offerCode.option_ids_by_product[product.id] === undefined
          ? product.name
          : `${product.name} (${formatOptionScope(offerCode, products.find(({ id }) => id === product.id) ?? product)})`,
    })),
  );
};
const formatAmount = (offerCode: OfferCode) => {
  if (offerCode.ownership_duration_tiers?.length) {
    const percentages = offerCode.ownership_duration_tiers.map(({ amount_percentage }) => amount_percentage);
    const minPercentage = Math.min(...percentages);
    const maxPercentage = Math.max(...percentages);
    return minPercentage === maxPercentage ? `${minPercentage}%` : `${minPercentage}%–${maxPercentage}%`;
  }

  return offerCode.discount.type === "cents"
    ? formatPriceCentsWithCurrencySymbol(offerCode.currency_type, offerCode.discount.value, {
        symbolFormat: "short",
      })
    : `${offerCode.discount.value}%`;
};
const formatRevenue = (revenue: number) => formatPriceCentsWithCurrencySymbol("usd", revenue, { symbolFormat: "long" });
const formatUses = (uses: number, limit: number | null) => `${uses}/${limit ?? "∞"}`;

// Exported for tests.
export const extractParams = (rawParams: URLSearchParams): QueryParams => {
  const column = rawParams.get("column");
  let sort: Sort<SortKey> | null = null;
  switch (column) {
    case "name":
    case "revenue":
    case "uses":
    case "term":
      sort = {
        direction: rawParams.get("sort") === "desc" ? "desc" : "asc",
        key: column,
      };
      break;
    default:
      break;
  }
  const query = rawParams.get("query");
  const pageStr = rawParams.get("page");
  const page = pageStr ? parseInt(pageStr, 10) : 1;
  return {
    // URLSearchParams.get() already percent-decodes the value. Decoding again
    // threw URIError on queries containing a literal "%" (e.g. "100%"), which
    // crashed the page on reload / direct navigation.
    query: query ?? "",
    sort,
    page,
  };
};

const year = new Date().getFullYear();

// A whole-product scope drops that product's own row from the menu, which would leave its option
// rows sitting under the previous product's header. Mark those rows as top-level instead.
export const findWholeProductScopeIds = (
  selectedProducts: Pick<Product, "id">[],
  optionIdsByProduct: Record<string, string[]>,
): Set<string> =>
  new Set(selectedProducts.filter(({ id }) => optionIdsByProduct[id] === undefined).map(({ id }) => id));

export type OwnershipScopeTarget = { productId: string; optionIds: string[]; kind: "product" | "option" | "deleted" };

// The "Must have purchased" picker mirrors the product picker: an option row carries that option
// into the per-product map, a product row stays a whole-product requirement, and adding one kind
// replaces the other for that product (a whole-product row would make its option rows moot).
export const ownershipScopesFromSelection = (
  selectedIds: string[],
  targets: Record<string, OwnershipScopeTarget>,
  addedId?: string,
): { productIds: string[]; optionIdsByProduct: Record<string, string[]> } => {
  const added = addedId === undefined ? undefined : targets[addedId];
  const productIds: string[] = [];
  const optionIdsByProduct: Record<string, string[]> = {};

  for (const id of selectedIds) {
    const target = targets[id];
    if (!target) continue;
    if (added && target.productId === added.productId && (target.kind === "product") !== (added.kind === "product"))
      continue;
    if (target.kind === "product") productIds.push(target.productId);
    else (optionIdsByProduct[target.productId] ??= []).push(...target.optionIds);
  }

  return { productIds, optionIdsByProduct };
};

export type DiscountsPageProps = {
  offer_codes: OfferCode[];
  pages: Page[];
  products: Product[];
  pagination: PaginationProps;
  show_black_friday_banner: boolean;
  black_friday_code: string;
  black_friday_code_name: string;
  flash_sale_enabled?: boolean | undefined;
};

const DiscountsPage = ({
  offer_codes,
  pages,
  products,
  pagination: initialPagination,
  show_black_friday_banner,
  black_friday_code,
  black_friday_code_name,
  flash_sale_enabled,
}: DiscountsPageProps) => {
  const loggedInUser = useLoggedInUser();
  const [{ offerCodes, pagination }, setState] = React.useState<{
    offerCodes: OfferCode[];
    pagination: PaginationProps;
  }>({
    offerCodes: offer_codes.map((offerCode) => ({ ...offerCode, revenue_cents: null, uses: null })),
    pagination: initialPagination,
  });

  const [offerCodeStatistics, setOfferCodeStatistics] = React.useState<Record<string, OfferCodeStatistics>>({});
  const offerCodeStatisticsRequests = React.useRef<Set<string>>(new Set());

  React.useEffect(() => {
    for (const { id } of offerCodes) {
      if (offerCodeStatisticsRequests.current.has(id)) continue;
      offerCodeStatisticsRequests.current.add(id);
      void getStatistics(id).then(
        (statistics) => setOfferCodeStatistics((prev) => ({ ...prev, [id]: statistics })),
        (err: unknown) => {
          if (err instanceof AbortError) return;
          assertResponseError(err);
          showAlert(err.message, "error");
          offerCodeStatisticsRequests.current.delete(id);
        },
      );
    }
  }, [offerCodes]);

  const [view, setView] = React.useState<"list" | "create" | "edit">("list");
  const [isBlackFridayMode, setIsBlackFridayMode] = React.useState(false);

  const [selectedOfferCodeId, setSelectedOfferCodeId] = React.useState<string | null>(null);
  const selectedOfferCode = offerCodes.find(({ id }) => id === selectedOfferCodeId);
  const selectedOfferCodeStatistics = offerCodeStatistics[selectedOfferCodeId ?? ""];

  // Handle browser actions for navigating to the previous/next page
  useGlobalEventListener("popstate", (e: PopStateEvent) => {
    const params = isQueryParams(e.state) ? e.state : extractParams(new URLSearchParams(window.location.search));
    const newSort = params.sort;
    const newQuery = params.query;
    const page = params.page ?? 1;
    setSort(newSort);
    setSearchQuery(newQuery);
    setState({ offerCodes, pagination: { ...pagination, page } });
    loadDiscounts({ page, query: newQuery, sort: newSort, keepUrl: true });
  });
  const setUrlQueryParams = (params: QueryParams): void => {
    const currentUrl = new URL(window.location.href);
    const newUrl = writeQueryParams(currentUrl, {
      page: params.page?.toString() || null,
      query: params.query || null,
      sort: params.sort?.direction || null,
      column: params.sort?.key || null,
    });
    if (newUrl.toString() !== window.location.href) window.history.pushState(params, document.title, newUrl.toString());
  };

  const resetQueryState = () => {
    setSort(null);
    setSearchQuery(null);
    setUrlQueryParams({
      query: null,
      sort: null,
      page: null,
    });
  };

  const [popoverOfferCodeId, setPopoverOfferCodeId] = React.useState<string | null>(null);
  const [isLoading, setIsLoading] = React.useState(false);
  const activeRequest = React.useRef<{ cancel: () => void } | null>(null);

  const originalLocation = useOriginalLocation();
  const initialQueryParams = extractParams(new URL(originalLocation).searchParams);

  const [sort, setSort] = React.useState<Sort<SortKey> | null>(initialQueryParams.sort);
  const thProps = useSortingTableDriver<SortKey>(sort, (newSort) => {
    loadDiscounts({ page: 1, query: searchQuery, sort: newSort });
    setSort(newSort);
  });

  const [searchQuery, setSearchQuery] = React.useState<string | null>(initialQueryParams.query);
  const hasSearchableContent = offerCodes.length > 0 || !!searchQuery;
  const isSearchVisible = React.useRef(hasSearchableContent);
  isSearchVisible.current ||= hasSearchableContent;

  const loadDiscounts = asyncVoid(async ({ page, query, sort, keepUrl }: QueryParams & { keepUrl?: boolean }) => {
    activeRequest.current?.cancel();
    setIsLoading(true);

    if (!keepUrl)
      setUrlQueryParams({
        query,
        sort,
        page: pagination.pages > 1 ? page : null,
      });

    const request = getPagedDiscounts(page || 1, query, sort);
    activeRequest.current = request;

    try {
      const { offer_codes: offerCodes, pagination: newPagination } = await request.response;
      setState({ offerCodes, pagination: newPagination });
    } catch (e) {
      if (!(e instanceof AbortError)) {
        assertResponseError(e);
        showAlert(e.message, "error");
      }
    } finally {
      // Only the newest request owns the flag: a failed or superseded one must not leave the page
      // loading forever, and a cancelled one must not clear the flag of the request that replaced it.
      if (activeRequest.current === request) {
        activeRequest.current = null;
        setIsLoading(false);
      }
    }
  });

  const reloadDiscounts = () => loadDiscounts({ page: pagination.page, query: searchQuery, sort });

  const debouncedLoadDiscounts = useDebouncedCallback(() => loadDiscounts({ page: 1, query: searchQuery, sort }), 300);

  const deleteOfferCode = async (id: string) => {
    await deleteDiscount(id);
    reloadDiscounts();
    showAlert("Successfully deleted discount!", "success");
  };

  const currentSeller = useCurrentSeller();
  if (!currentSeller) return null;

  const userAgentInfo = useUserAgentInfo();

  const formatDateTime = (date: Date) =>
    date.toLocaleDateString(userAgentInfo.locale, {
      month: "short",
      day: "numeric",
      year: date.getFullYear() !== year ? "numeric" : undefined,
      hour: "numeric",
      timeZone: currentSeller.timeZone.name,
    });
  const formatDate = (date: Date) =>
    date.toLocaleDateString(userAgentInfo.locale, {
      day: "numeric",
      month: "short",
      year: date.getFullYear() !== year ? "numeric" : undefined,
      timeZone: currentSeller.timeZone.name,
    });

  return view === "list" ? (
    <Layout
      currentPage="discounts"
      pages={pages}
      empty={!hasSearchableContent}
      actions={
        <>
          {isSearchVisible.current ? (
            <Search
              onSearch={(query) => {
                setSearchQuery(query);
                debouncedLoadDiscounts();
              }}
              value={searchQuery ?? ""}
            />
          ) : null}
          <Button
            color="accent"
            onClick={() => {
              setIsBlackFridayMode(false);
              setSelectedOfferCodeId(null);
              setView("create");
            }}
            disabled={!loggedInUser?.policies.checkout_offer_code.create}
          >
            New discount
          </Button>
        </>
      }
    >
      <section className="p-4 md:p-8">
        {show_black_friday_banner && !offerCodes.some((offerCode) => offerCode.code === black_friday_code) ? (
          <Alert className="mb-8 mobile-app:mb-4" role="status" variant="accent">
            <div className="flex items-center gap-4">
              <img src={blackFridayIllustration} alt="Black Friday" className="size-12" />
              <div className="flex-1 text-sm md:text-base">
                <span className="font-bold">Black Friday is here!</span> Be part of it on Discover. Join Black Friday
                Deals to create your discount and get featured.
              </div>
              <Button
                color="primary"
                className="w-max"
                onClick={() => {
                  setIsBlackFridayMode(true);
                  setSelectedOfferCodeId(null);
                  setView("create");
                }}
              >
                Join Black Friday Deals
              </Button>
            </div>
          </Alert>
        ) : null}
        {offerCodes.length > 0 ? (
          <section className="flex flex-col gap-4">
            <Table aria-live="polite" className={cx(isLoading && "pointer-events-none opacity-50")}>
              <TableHeader>
                <TableRow>
                  <TableHead {...thProps("name")}>Discount</TableHead>
                  <TableHead {...thProps("revenue")}>Revenue</TableHead>
                  <TableHead {...thProps("uses")}>Uses</TableHead>
                  <TableHead {...thProps("term")}>Term</TableHead>
                  <TableHead>Status</TableHead>
                  <TableHead />
                </TableRow>
              </TableHeader>
              <TableBody>
                {offerCodes.map((offerCode) => {
                  const validAt = offerCode.valid_at ? new Date(offerCode.valid_at) : null;
                  const expiresAt = offerCode.expires_at ? new Date(offerCode.expires_at) : null;
                  const currentDate = new Date();
                  const statistics = offerCodeStatistics[offerCode.id];

                  return (
                    <TableRow
                      key={offerCode.id}
                      selected={offerCode.id === selectedOfferCodeId}
                      onClick={() => setSelectedOfferCodeId(offerCode.id)}
                    >
                      <TableCell hideLabel>
                        <div className="grid gap-2 mobile-app:gap-0.5">
                          <div>
                            <Pill size="small" className="mr-2" aria-label="Offer code">
                              {offerCode.code.toUpperCase()}
                            </Pill>
                            <b>{offerCode.name}</b>
                          </div>
                          <FieldsetDescription>
                            {formatAmount(offerCode)} off of {formatProducts(offerCode, products)}
                          </FieldsetDescription>
                        </div>
                      </TableCell>
                      <TableCell className="whitespace-nowrap" aria-busy={!statistics}>
                        {statistics ? formatRevenue(statistics.revenue_cents) : <Skeleton className="w-16" />}
                      </TableCell>
                      <TableCell className="whitespace-nowrap" aria-busy={!statistics}>
                        {statistics ? (
                          formatUses(statistics.uses.total, offerCode.limit)
                        ) : (
                          <Skeleton className="w-16" />
                        )}
                      </TableCell>
                      <TableCell>{`${validAt ? `${formatDate(validAt)} - ` : ""}${
                        expiresAt ? formatDate(expiresAt) : "No end date"
                      }`}</TableCell>
                      <TableCell className="whitespace-nowrap">
                        <div className="grid grid-cols-[min-content_1fr] gap-2">
                          {validAt && currentDate < validAt ? (
                            <>Scheduled</>
                          ) : expiresAt && currentDate > expiresAt ? (
                            <>Expired</>
                          ) : (
                            <>Live</>
                          )}
                        </div>
                      </TableCell>
                      <TableCell>
                        <div className="flex flex-wrap gap-3 lg:justify-end">
                          <Button
                            size="icon"
                            aria-label="Edit"
                            disabled={!offerCode.can_update || isLoading}
                            onClick={() => {
                              setSelectedOfferCodeId(offerCode.id);
                              setView("edit");
                            }}
                          >
                            <Pencil className="size-5" />
                          </Button>
                          <Popover
                            open={popoverOfferCodeId === offerCode.id}
                            onOpenChange={(open) => {
                              setPopoverOfferCodeId(open ? offerCode.id : null);
                            }}
                          >
                            <PopoverTrigger asChild>
                              <Button
                                size="icon"
                                aria-label="Open discount action menu"
                                onClick={(e) => e.stopPropagation()}
                              >
                                <DotsHorizontalRounded className="size-5" />
                              </Button>
                            </PopoverTrigger>
                            <PopoverContent sideOffset={4} className="border-0 p-0 shadow-none" usePortal>
                              <Menu>
                                <MenuItem
                                  inert={!offerCode.can_update || isLoading}
                                  className={classNames((!offerCode.can_update || isLoading) && "opacity-30")}
                                  onClick={() => {
                                    setPopoverOfferCodeId(null);
                                    setSelectedOfferCodeId(offerCode.id);
                                    setView("create");
                                  }}
                                >
                                  <Copy className="size-5" />
                                  Duplicate
                                </MenuItem>
                                <MenuItem
                                  variant="danger"
                                  inert={!offerCode.can_update || isLoading}
                                  className={!offerCode.can_update || isLoading ? "opacity-30" : undefined}
                                  onClick={asyncVoid(async (e) => {
                                    e.stopPropagation();
                                    try {
                                      setIsLoading(true);
                                      setPopoverOfferCodeId(null);
                                      await deleteOfferCode(offerCode.id);
                                    } catch (e) {
                                      // Only clear here: on success the reload owns the flag until it settles.
                                      setIsLoading(false);
                                      assertResponseError(e);
                                      showAlert(e.message, "error");
                                    }
                                  })}
                                >
                                  <Trash className="size-5" />
                                  Delete
                                </MenuItem>
                              </Menu>
                            </PopoverContent>
                          </Popover>
                        </div>
                      </TableCell>
                    </TableRow>
                  );
                })}
              </TableBody>
            </Table>
            {pagination.pages > 1 ? (
              <Pagination
                onChangePage={(newPage) => loadDiscounts({ page: newPage, query: searchQuery, sort })}
                pagination={pagination}
              />
            ) : null}
          </section>
        ) : (
          <Placeholder>
            <PlaceholderImage src={placeholder} />
            <div>
              <h2>No discounts yet</h2>
              <p>Use discounts to create sweet deals for your customers</p>
              {!searchQuery ? (
                <PlaceholderAction>
                  <Button
                    color="accent"
                    onClick={() => {
                      setIsBlackFridayMode(false);
                      setSelectedOfferCodeId(null);
                      setView("create");
                    }}
                    disabled={!loggedInUser?.policies.checkout_offer_code.create}
                  >
                    New discount
                  </Button>
                </PlaceholderAction>
              ) : null}
              <p>
                <a href="/help/article/128-discount-codes" target="_blank" rel="noreferrer">
                  Learn more about discount codes
                </a>
              </p>
            </div>
          </Placeholder>
        )}
        {flash_sale_enabled ? (
          <Alert className="mt-8 mobile-app:mt-4" variant="info" role="status">
            <div className="flex flex-wrap items-center justify-between gap-4">
              <div className="grid gap-1 mobile-app:gap-0.5">
                <strong>Run a flash sale</strong>
                <span>Put every product on sale for 48 hours and email your audience when it starts.</span>
              </div>
              <NavigationButton color="accent" href={Routes.new_checkout_flash_sale_path()}>
                Set up a flash sale
              </NavigationButton>
            </div>
          </Alert>
        ) : null}
        {selectedOfferCode ? (
          <Sheet open onOpenChange={() => setSelectedOfferCodeId(null)}>
            <SheetHeader>{selectedOfferCode.name || selectedOfferCode.code.toUpperCase()}</SheetHeader>
            <Card asChild>
              <section>
                <CardContent asChild>
                  <h3>Details</h3>
                </CardContent>
                <CardContent>
                  <h5 className="grow font-bold">Code</h5>
                  <Pill size="small">{selectedOfferCode.code.toUpperCase()}</Pill>
                </CardContent>
                <CardContent>
                  <h5 className="grow font-bold">Discount</h5>
                  {formatAmount(selectedOfferCode)}
                </CardContent>
                {selectedOfferCodeStatistics != null ? (
                  <>
                    <CardContent>
                      <h5 className="grow font-bold">Uses</h5>
                      {formatUses(selectedOfferCodeStatistics.uses.total, selectedOfferCode.limit)}
                    </CardContent>
                    <CardContent>
                      <h5 className="grow font-bold">Revenue</h5>
                      {formatRevenue(selectedOfferCodeStatistics.revenue_cents)}
                    </CardContent>
                  </>
                ) : null}
                {selectedOfferCode.valid_at ? (
                  <CardContent>
                    <h5 className="grow font-bold">Start date</h5>
                    {formatDateTime(new Date(selectedOfferCode.valid_at))}
                  </CardContent>
                ) : null}
                {selectedOfferCode.expires_at ? (
                  <CardContent>
                    <h5 className="grow font-bold">End date</h5>
                    {formatDateTime(new Date(selectedOfferCode.expires_at))}
                  </CardContent>
                ) : null}
                {selectedOfferCode.minimum_quantity !== null ? (
                  <CardContent>
                    <h5 className="grow font-bold">Minimum quantity</h5>
                    {selectedOfferCode.minimum_quantity}
                  </CardContent>
                ) : null}
                {selectedOfferCode.once_per_cart ? (
                  <CardContent>
                    <h5 className="grow font-bold">Fixed amount</h5>
                    Once per cart
                  </CardContent>
                ) : null}
                {(selectedOfferCode.products ?? products).some(({ is_tiered_membership }) => is_tiered_membership) ? (
                  <CardContent>
                    <h5 className="grow font-bold">Discount duration for memberships</h5>
                    {selectedOfferCode.duration_in_billing_cycles === 1
                      ? "Once (first billing period only)"
                      : "Forever"}
                  </CardContent>
                ) : null}
                {selectedOfferCode.auto_apply ? (
                  <CardContent>
                    <h5 className="grow font-bold">Applied automatically</h5>
                    {selectedOfferCode.sale_label
                      ? `On product pages (${selectedOfferCode.sale_label})`
                      : "On product pages"}
                  </CardContent>
                ) : null}
                {selectedOfferCode.minimum_amount_cents !== null ? (
                  <CardContent>
                    <h5 className="grow font-bold">Minimum amount</h5>
                    {formatPriceCentsWithCurrencySymbol(
                      selectedOfferCode.currency_type,
                      selectedOfferCode.minimum_amount_cents,
                      {
                        symbolFormat: "short",
                      },
                    )}
                  </CardContent>
                ) : null}
              </section>
            </Card>
            {selectedOfferCode.products ? (
              <Card asChild>
                <section>
                  <CardContent asChild>
                    <h3>Products</h3>
                  </CardContent>
                  {selectedOfferCode.products.map((product) => {
                    const uses =
                      selectedOfferCodeStatistics != null
                        ? (selectedOfferCodeStatistics.uses.products[product.id] ?? 0)
                        : null;
                    return (
                      <CardContent key={product.id} className="grid grid-cols-[1fr_auto] gap-2">
                        <div className="grow">
                          <h5 className="font-bold">{product.name}</h5>
                          {Object.keys(selectedOfferCode.option_ids_by_product).length > 0 ? (
                            <p>
                              {formatOptionScope(
                                selectedOfferCode,
                                products.find(({ id }) => id === product.id) ?? product,
                              )}
                            </p>
                          ) : null}
                          {uses != null ? `${uses} ${uses === 1 ? "use" : "uses"}` : null}
                        </div>
                        <CopyToClipboard
                          tooltipPosition="bottom"
                          copyTooltip="Copy link with discount"
                          text={`${product.url}/${selectedOfferCode.code}`}
                        >
                          <Button size="icon" aria-label="Copy link with discount">
                            <Link className="size-5" />
                          </Button>
                        </CopyToClipboard>
                      </CardContent>
                    );
                  })}
                </section>
              </Card>
            ) : null}
            {selectedOfferCode.excluded_products.length > 0 ? (
              <Card asChild>
                <section>
                  <CardContent asChild>
                    <h3>Excluded products</h3>
                  </CardContent>
                  {selectedOfferCode.excluded_products.map((product) => (
                    <CardContent key={product.id}>
                      <h5 className="font-bold">{product.name}</h5>
                    </CardContent>
                  ))}
                </section>
              </Card>
            ) : null}
            <section className="grid auto-cols-fr grid-flow-row gap-4 sm:grid-flow-col">
              <Button onClick={() => setView("create")} disabled={!selectedOfferCode.can_update || isLoading}>
                Duplicate
              </Button>
              <Button onClick={() => setView("edit")} disabled={!selectedOfferCode.can_update || isLoading}>
                Edit
              </Button>
              <Button
                color="danger"
                onClick={asyncVoid(async () => {
                  if (!selectedOfferCodeId) return;
                  try {
                    setIsLoading(true);
                    await deleteOfferCode(selectedOfferCodeId);
                    setSelectedOfferCodeId(null);
                  } catch (e) {
                    // Only clear here: on success the reload owns the flag until it settles.
                    setIsLoading(false);
                    assertResponseError(e);
                    showAlert(e.message, "error");
                  }
                })}
                disabled={!selectedOfferCode.can_update || isLoading}
              >
                {isLoading ? "Deleting..." : "Delete"}
              </Button>
            </section>
          </Sheet>
        ) : null}
      </section>
    </Layout>
  ) : view === "edit" ? (
    <Form
      black_friday_code={black_friday_code}
      black_friday_code_name={black_friday_code_name}
      title="Edit discount"
      submitLabel={isLoading ? "Saving changes..." : "Save changes"}
      readOnlyCode
      offerCode={selectedOfferCode}
      cancel={() => setView("list")}
      save={asyncVoid(async (offerCode) => {
        if (!selectedOfferCode) return;
        try {
          setIsLoading(true);
          const { offer_codes: offerCodes, pagination } = await updateDiscount(selectedOfferCode.id, {
            name: offerCode.name,
            code: offerCode.code,
            maxQuantity: offerCode.limit,
            discount: offerCode.discount,
            selectedProductIds: offerCode.products?.map(({ id }) => id) ?? [],
            selectedOptionIds: Object.values(offerCode.option_ids_by_product).flat(),
            excludedProductIds: offerCode.excluded_products.map(({ id }) => id),
            currencyCode: offerCode.discount.type === "cents" ? offerCode.currency_type : null,
            universal: !offerCode.products,
            validAt: offerCode.valid_at,
            expiresAt: offerCode.expires_at,
            minimumQuantity: offerCode.minimum_quantity,
            durationInBillingCycles: offerCode.duration_in_billing_cycles,
            minimumAmount: offerCode.minimum_amount_cents,
            oncePerCart: offerCode.once_per_cart,
            existingCustomersOnly: offerCode.existing_customers_only,
            newCustomersOnly: offerCode.new_customers_only,
            autoApply: offerCode.auto_apply,
            saleLabel: offerCode.sale_label,
            ownershipProductIds: offerCode.ownership_products.map(({ id }) => id),
            ownershipOptionIds: Object.values(offerCode.ownership_option_ids_by_product).flat(),
            ownershipDurationTiers: offerCode.ownership_duration_tiers,
          });
          resetQueryState();
          setState({ offerCodes, pagination });
          showAlert("Successfully updated discount!", "success");
          setView("list");
        } catch (e) {
          assertResponseError(e);
          showAlert(e.message, "error");
        } finally {
          setIsLoading(false);
        }
      })}
      products={products}
      isLoading={isLoading}
    />
  ) : (
    <Form
      black_friday_code={black_friday_code}
      black_friday_code_name={black_friday_code_name}
      title="Create discount"
      submitLabel={isLoading ? "Adding discount..." : "Add discount"}
      offerCode={
        selectedOfferCode ? { ...selectedOfferCode, code: "", auto_apply: false, sale_label: null } : undefined
      }
      isBlackFridayMode={isBlackFridayMode}
      cancel={() => {
        setIsBlackFridayMode(false);
        setView("list");
      }}
      save={asyncVoid(async (offerCode) => {
        try {
          setIsLoading(true);
          const { offer_codes: offerCodes, pagination } = await createDiscount({
            name: offerCode.name,
            code: offerCode.code,
            maxQuantity: offerCode.limit,
            discount: offerCode.discount,
            selectedProductIds: offerCode.products?.map(({ id }) => id) ?? [],
            selectedOptionIds: Object.values(offerCode.option_ids_by_product).flat(),
            excludedProductIds: offerCode.excluded_products.map(({ id }) => id),
            currencyCode: offerCode.discount.type === "cents" ? offerCode.currency_type : null,
            universal: !offerCode.products,
            validAt: offerCode.valid_at,
            expiresAt: offerCode.expires_at,
            minimumQuantity: offerCode.minimum_quantity,
            durationInBillingCycles: offerCode.duration_in_billing_cycles,
            minimumAmount: offerCode.minimum_amount_cents,
            oncePerCart: offerCode.once_per_cart,
            existingCustomersOnly: offerCode.existing_customers_only,
            newCustomersOnly: offerCode.new_customers_only,
            autoApply: offerCode.auto_apply,
            saleLabel: offerCode.sale_label,
            ownershipProductIds: offerCode.ownership_products.map(({ id }) => id),
            ownershipOptionIds: Object.values(offerCode.ownership_option_ids_by_product).flat(),
            ownershipDurationTiers: offerCode.ownership_duration_tiers,
          });
          resetQueryState();
          setState({ offerCodes, pagination });
          setSelectedOfferCodeId(offerCodes[0]?.id ?? null);
          showAlert("Successfully created discount!", "success");
          setView("list");
        } catch (e) {
          assertResponseError(e);
          showAlert(e.message, "error");
        } finally {
          setIsLoading(false);
        }
      })}
      products={products}
      isLoading={isLoading}
    />
  );
};

const generateCode = () => Math.random().toString(36).substring(2, 9);

const TierField = ({
  value,
  onChange,
  ariaLabel,
  ariaInvalid,
  ariaDescribedBy,
  suffix,
  onBlur,
  inputRef,
}: {
  value: number | null;
  onChange: (value: number | null) => void;
  ariaLabel: string;
  ariaInvalid: boolean;
  ariaDescribedBy?: string | undefined;
  suffix: string;
  onBlur?: () => void;
  inputRef?: (node: HTMLInputElement | null) => void;
}) => (
  <InputGroup className="w-fit">
    <NumberInput value={value} onChange={onChange}>
      {(inputProps) => (
        <Input
          ref={inputRef}
          {...inputProps}
          aria-label={ariaLabel}
          className="w-12 !px-0 text-center tabular-nums"
          maxLength={3}
          aria-invalid={ariaInvalid}
          aria-describedby={ariaDescribedBy}
          onBlur={onBlur}
        />
      )}
    </NumberInput>
    <span className="text-muted-foreground -mr-2 flex h-12 items-center border-l border-border pl-2">{suffix}</span>
  </InputGroup>
);

const Form = ({
  title,
  offerCode,
  readOnlyCode,
  submitLabel,
  cancel,
  save,
  products,
  isLoading,
  black_friday_code,
  black_friday_code_name,
  isBlackFridayMode = false,
}: {
  title: string;
  offerCode?: OfferCode | undefined;
  readOnlyCode?: boolean;
  submitLabel: string;
  cancel: () => void;
  save: (offerCode: Omit<OfferCode, "id" | "can_update">) => void;
  products: Product[];
  isLoading: boolean;
  black_friday_code: string;
  black_friday_code_name: string;
  isBlackFridayMode?: boolean;
}) => {
  const [name, setName] = React.useState<{ value: string; error?: boolean }>({
    value: isBlackFridayMode ? black_friday_code_name : (offerCode?.name ?? ""),
  });
  const [code, setCode] = React.useState<{ value: string; error?: boolean }>({
    value: isBlackFridayMode ? black_friday_code : offerCode?.code || generateCode(),
  });

  const [discount, setDiscount] = React.useState<InputtedDiscount>(
    offerCode?.discount ?? {
      type: "percent",
      value: 0,
    },
  );

  const nameFieldRef = React.useRef<HTMLInputElement>(null);
  const codeFieldRef = React.useRef<HTMLInputElement>(null);
  const selectedProductsFieldRef = React.useRef<SelectInstance<Option, true, GroupBase<Option>>>(null);

  const [universal, setUniversal] = React.useState(offerCode ? offerCode.products === null : false);
  const [selectedProductIds, setSelectedProductIds] = React.useState<{ value: string[]; error?: boolean }>({
    value: offerCode?.products?.map(({ id }) => id) ?? [],
  });
  const selectedProducts = products.filter(({ id }) => selectedProductIds.value.includes(id));
  const [optionIdsByProduct, setOptionIdsByProduct] = React.useState<Record<string, string[]>>(
    offerCode?.option_ids_by_product ?? {},
  );
  const [excludedProductIds, setExcludedProductIds] = React.useState<string[]>(
    offerCode?.excluded_products.map(({ id }) => id) ?? [],
  );
  const excludableProductsById = new Map(
    [...(offerCode?.excluded_products ?? []), ...products].map((product) => [product.id, product]),
  );
  const excludedProducts = excludedProductIds.flatMap((id) => excludableProductsById.get(id) ?? []);

  const [limitQuantity, setLimitQuantity] = React.useState(!!offerCode?.limit);
  const [maxQuantity, setMaxQuantity] = React.useState<{ value: number | null; error?: boolean }>({
    value: offerCode?.limit ?? null,
  });
  const [oncePerCart, setOncePerCart] = React.useState(!!offerCode?.once_per_cart);

  const [limitValidity, setLimitValidity] = React.useState(!!offerCode?.valid_at);
  const [validAt, setValidAt] = React.useState(offerCode?.valid_at ? new Date(offerCode.valid_at) : new Date());
  const [expiresAt, setExpiresAt] = React.useState<{ error?: boolean; value: Date }>({
    value: offerCode?.expires_at
      ? new Date(offerCode.expires_at)
      : new Date(new Date().setHours(new Date().getHours() + 1)),
  });
  const [hasNoEndDate, setHasNoEndDate] = React.useState(!offerCode?.expires_at);

  const [hasMinimumQuantity, setHasMinimumQuantity] = React.useState(!!offerCode?.minimum_quantity);
  const [minimumQuantity, setMinimumQuantity] = React.useState<{ value: number | null; error?: boolean }>({
    value: offerCode?.minimum_quantity ?? null,
  });

  const [hasMinimumAmount, setHasMinimumAmount] = React.useState(!!offerCode?.minimum_amount_cents);
  const [minimumAmount, setMinimumAmount] = React.useState<{ value: number | null; error?: boolean }>({
    value: offerCode?.minimum_amount_cents ?? null,
  });

  const [currencyCode, setCurrencyCode] = React.useState(
    offerCode?.currency_type ?? selectedProducts[0]?.currency_type ?? products[0]?.currency_type ?? "usd",
  );
  const wholeProductScopeIds = findWholeProductScopeIds(selectedProducts, optionIdsByProduct);
  // One picker holds both scopes: a product row means all of its options, an option row limits the
  // product to that option. A product limited only to deleted options keeps a "deleted" chip so the
  // restriction survives until the seller removes it.
  const productScopeTargets = new Map<string, { productId: string; optionId?: string; kind: ProductScopeKind }>();
  const productScopeOption = (product: Product): Option => {
    productScopeTargets.set(product.id, { productId: product.id, kind: "product" });
    return { id: product.id, label: product.name };
  };
  const optionScopeOption = (product: Product, option: { id: string; name: string }): Option => {
    const id = `${product.id}:${option.id}`;
    productScopeTargets.set(id, { productId: product.id, optionId: option.id, kind: "option" });
    return {
      id,
      label: `${product.name} (${option.name})`,
      isSubOption: !wholeProductScopeIds.has(product.id),
    };
  };
  const productScopeOptions = products
    .filter(
      ({ currency_type }) =>
        discount.type !== "cents" || selectedProductIds.value.length === 0 || currency_type === currencyCode,
    )
    .filter((product) => !product.archived || selectedProductIds.value.includes(product.id))
    .flatMap((product) => [
      productScopeOption(product),
      ...(product.options ?? []).map((option) => optionScopeOption(product, option)),
    ]);
  const selectedProductScopes = selectedProducts.flatMap((product) => {
    const optionIds = optionIdsByProduct[product.id];
    if (optionIds === undefined) return [productScopeOption(product)];
    const eligibleOptions = (product.options ?? []).filter(({ id }) => optionIds.includes(id));
    if (eligibleOptions.length > 0) return eligibleOptions.map((option) => optionScopeOption(product, option));
    const id = `${product.id}:deleted`;
    productScopeTargets.set(id, { productId: product.id, kind: "deleted" });
    return [{ id, label: `${product.name} (deleted options)` }];
  });

  const canSetDuration = (universal ? products : selectedProducts).some(
    ({ is_recurring_billing }) => is_recurring_billing,
  );
  const [durationInBillingCycles, setDurationInMonths] = React.useState(offerCode?.duration_in_billing_cycles ?? null);

  const [existingCustomersOnly, setExistingCustomersOnly] = React.useState(!!offerCode?.existing_customers_only);
  const [newCustomersOnly, setNewCustomersOnly] = React.useState(!!offerCode?.new_customers_only);
  const [autoApply, setAutoApply] = React.useState(!!offerCode?.auto_apply);
  const [saleLabel, setSaleLabel] = React.useState(offerCode?.sale_label ?? "");
  const [ownershipProductIds, setOwnershipProductIds] = React.useState<{ value: string[]; error?: boolean }>({
    value: offerCode?.ownership_products.map(({ id }) => id) ?? [],
  });
  const ownershipProductsFieldRef = React.useRef<SelectInstance<Option, true, GroupBase<Option>>>(null);
  // Focus targets for the fields below that can fail validation without a message of their own.
  const discountFieldRef = React.useRef<HTMLInputElement>(null);
  const maxQuantityFieldRef = React.useRef<HTMLInputElement>(null);
  const expiresAtFieldRef = React.useRef<HTMLInputElement>(null);
  const minimumAmountFieldRef = React.useRef<HTMLInputElement>(null);
  const minimumQuantityFieldRef = React.useRef<HTMLInputElement>(null);
  // Keyed by row id and field name; only a row that is still rendered is ever looked up.
  const tierFieldNodes = React.useRef(new Map<string, HTMLInputElement | null>());
  const setTierFieldNode = (key: string, node: HTMLInputElement | null) => {
    if (node) tierFieldNodes.current.set(key, node);
    else tierFieldNodes.current.delete(key);
  };
  const ownershipProducts = products.filter(({ id }) => ownershipProductIds.value.includes(id));
  const [ownershipOptionIdsByProduct, setOwnershipOptionIdsByProduct] = React.useState<Record<string, string[]>>(
    offerCode?.ownership_option_ids_by_product ?? {},
  );
  const ownershipOptionIds = Object.values(ownershipOptionIdsByProduct).flat();
  // Same two row kinds as the "Products" picker: a product row still requires any option of that
  // product, an option row requires that option alone.
  const wholeOwnershipProductIds = findWholeProductScopeIds(ownershipProducts, ownershipOptionIdsByProduct);
  const ownershipScopeTargets: Record<string, OwnershipScopeTarget> = {};
  const ownershipProductOption = (product: Product): Option => {
    ownershipScopeTargets[product.id] = { productId: product.id, optionIds: [], kind: "product" };
    return { id: product.id, label: product.name };
  };
  const ownershipOptionRow = (product: Product, option: { id: string; name: string }): Option => {
    const id = `${product.id}:${option.id}`;
    ownershipScopeTargets[id] = { productId: product.id, optionIds: [option.id], kind: "option" };
    return {
      id,
      label: `${product.name} (${option.name})`,
      isSubOption: !wholeOwnershipProductIds.has(product.id),
    };
  };
  const ownershipScopeOptions = products
    .filter((product) => !product.archived)
    .flatMap((product) => [
      ownershipProductOption(product),
      ...(product.options ?? []).map((option) => ownershipOptionRow(product, option)),
    ]);
  const ownershipOptionDetails = offerCode?.ownership_options ?? {};
  // Past buyers of a since-deleted option still qualify, so each saved id keeps a named chip of its
  // own instead of being dropped the next time the picker changes. A saved option the product's
  // list leaves out but that isn't deleted (one in a second category) stays an ordinary option chip.
  const ownershipOptionRows = Object.entries(ownershipOptionIdsByProduct).flatMap(([productId, optionIds]) => {
    const product = products.find(({ id }) => id === productId);
    const productName = product?.name ?? "Deleted product";
    const unnamedOptionIds: string[] = [];
    const rows = optionIds.flatMap((optionId): Option[] => {
      const listed = product?.options?.find(({ id }) => id === optionId);
      if (product && listed) return [ownershipOptionRow(product, listed)];
      const details = ownershipOptionDetails[optionId];
      if (!details) {
        unnamedOptionIds.push(optionId);
        return [];
      }
      const id = `${productId}:${optionId}`;
      // A deleted product keeps its options alive, but they can't be picked again either.
      const deleted = details.deleted || !product;
      const name = details.name === "Untitled" && product ? product.name : details.name;
      ownershipScopeTargets[id] = { productId, optionIds: [optionId], kind: deleted ? "deleted" : "option" };
      return [{ id, label: deleted ? `${productName} (${name}, deleted)` : `${productName} (${name})` }];
    });
    if (unnamedOptionIds.length === 0) return rows;
    const id = `${productId}:deleted`;
    ownershipScopeTargets[id] = { productId, optionIds: unnamedOptionIds, kind: "deleted" };
    const count = unnamedOptionIds.length;
    return [...rows, { id, label: `${productName} (${count} deleted ${count === 1 ? "option" : "options"})` }];
  });
  const selectedOwnershipScopes = [...ownershipProducts.map(ownershipProductOption), ...ownershipOptionRows];
  const hasDeletedOwnershipOptions = selectedOwnershipScopes.some(
    ({ id }) => ownershipScopeTargets[id]?.kind === "deleted",
  );

  const initialTiers = offerCode?.ownership_duration_tiers ?? null;
  const tierIdRef = React.useRef(0);
  const nextTierId = () => `tier-${++tierIdRef.current}`;
  type TierRow = {
    id: string;
    months: number | null;
    amountPercentage: number | null;
    monthsError?: string | null;
    percentError?: string | null;
  };
  // A field that can take focus, paired with the reason it is invalid.
  type InvalidField = { ref: { current: { focus: () => void } | null }; message: string };
  const [useTieredDiscounts, setUseTieredDiscounts] = React.useState(!!initialTiers?.length);
  const [tiers, setTiers] = React.useState<TierRow[]>(() => {
    if (initialTiers?.length) {
      return initialTiers.map((tier) => ({
        id: nextTierId(),
        months: tier.months,
        amountPercentage: tier.amount_percentage,
      }));
    }
    return [{ id: nextTierId(), months: 0, amountPercentage: 0 }];
  });

  const [isFirstTierStartSubmitted, setIsFirstTierStartSubmitted] = React.useState(false);
  const isFirstTierStartInvalid = Math.min(...tiers.map((tier) => tier.months ?? Infinity)) !== 0;
  // Derived, so whichever tier ends up starting at 0 months clears it.
  const isFirstTierStartErrorShown = isFirstTierStartSubmitted && isFirstTierStartInvalid;
  const firstTierStartErrorMessage = "The first tier must start at 0 months.";
  const duplicateTierMonthsErrorMessage = "Each tier needs a different starting month.";
  // Derived, so changing the earlier tier it duplicates clears it too.
  const tierMonthsErrors = tiers.map((tier, index) =>
    tier.monthsError === duplicateTierMonthsErrorMessage &&
    !tiers.slice(0, index).some((other) => other.months === tier.months)
      ? null
      : tier.monthsError,
  );

  const updateTier = (id: string, patch: Partial<TierRow>) =>
    setTiers((prev) => prev.map((row) => (row.id === id ? { ...row, ...patch } : row)));
  // The first tier has no starting month input, so a problem with its start is reported on its percentage.
  const tierMonthsFieldKey = (id: string, index: number) => `${id}:${index === 0 ? "percentage" : "months"}`;
  const byMonths = (a: TierRow, b: TierRow) => (a.months ?? Infinity) - (b.months ?? Infinity);
  const sortTiersByMonths = () =>
    setTiers((prev) => {
      const sorted = [...prev].sort(byMonths);
      return sorted.every((tier, index) => tier.id === prev[index]?.id) ? prev : sorted;
    });
  const sortedTiers = React.useMemo(() => [...tiers].sort(byMonths), [tiers]);
  const rangeLabelFor = (tierId: string) => {
    const idx = sortedTiers.findIndex((tier) => tier.id === tierId);
    if (idx === -1) return "";
    const current = sortedTiers[idx];
    const next = sortedTiers[idx + 1];
    if (!current) return "";
    const start = current.months ?? 0;
    return next ? `${start}–${next.months ?? 0} months` : `${start}+ months`;
  };

  const uid = React.useId();

  // These settings can't be combined, so each one is disabled with the reason while a conflicting one
  // is on, rather than silently switching the other off. A switch that is already on stays enabled, so
  // a conflicting pair can always be undone. The server enforces the same rules.
  const newCustomersConflicts = [
    existingCustomersOnly ? "Limit to existing customers" : null,
    useTieredDiscounts ? "Tier discount by ownership duration" : null,
    universal && autoApply ? "Apply automatically on product pages" : null,
  ].filter((label): label is string => label !== null);
  const newCustomersOnlyReason = "Turn off “Limit to new customers” to use this setting.";
  // A reason is the seller's next step, so it reads as body text: text-muted measures about 3.9:1 here.
  const reasonClassName = "text-foreground";

  const discountErrorMessage = "Please enter a discount amount.";
  const maxQuantityErrorMessage = "Please enter a quantity.";
  const expiresAtErrorMessage = "The discount code's start date must be earlier than its end date.";
  const minimumAmountErrorMessage = "Please enter a minimum amount.";
  const minimumQuantityErrorMessage = "Please enter a minimum quantity.";

  const isExpiresAtBeforeValidAt = !hasNoEndDate && validAt >= expiresAt.value;
  // Derived, so correcting "Valid from" or choosing no end date clears it too.
  const isExpiresAtErrorShown = !!expiresAt.error && isExpiresAtBeforeValidAt;

  const handleSubmit = () => {
    const isNameInvalid = name.value === "";
    const isCodeInvalid = code.value === "";
    const isDiscountInvalid = !useTieredDiscounts && discount.value === null;
    const isMaxQuantityInvalid = limitQuantity && maxQuantity.value === null;
    const isExpiresAtInvalid = limitValidity && isExpiresAtBeforeValidAt;
    const isSelectedProductsInvalid = !universal && selectedProductIds.value.length === 0;
    const isMinimumQuantityInvalid = hasMinimumQuantity && minimumQuantity.value === null;
    const isMinimumAmountInvalid = hasMinimumAmount && minimumAmount.value === null;
    const isOwnershipProductsInvalid =
      existingCustomersOnly && ownershipProductIds.value.length === 0 && ownershipOptionIds.length === 0;

    let tierErrors: TierRow[] = tiers;
    let isTiersInvalid = false;
    let firstTierError: { key: string; message: string } | null = null;
    if (useTieredDiscounts) {
      const seenMonths = new Set<number>();
      tierErrors = tiers.map((tier, index) => {
        const monthsValid =
          tier.months !== null && Number.isFinite(tier.months) && tier.months >= 0 && Number.isInteger(tier.months);
        const duplicate = tier.months !== null && seenMonths.has(tier.months);
        if (tier.months !== null) seenMonths.add(tier.months);
        const percentValid =
          tier.amountPercentage !== null &&
          Number.isFinite(tier.amountPercentage) &&
          tier.amountPercentage >= 0 &&
          tier.amountPercentage <= 100;
        const monthsError =
          tier.months === null
            ? "Please enter a starting month."
            : duplicate
              ? duplicateTierMonthsErrorMessage
              : monthsValid
                ? null
                : "Each tier must start at a whole number of months (0 or more).";
        const percentError = percentValid ? null : "Each tier percentage must be between 0 and 100.";
        if (monthsError || percentError) isTiersInvalid = true;
        if (percentError && !firstTierError) {
          firstTierError = { key: `${tier.id}:percentage`, message: percentError };
        } else if (monthsError && !firstTierError) {
          firstTierError = { key: tierMonthsFieldKey(tier.id, index), message: monthsError };
        }
        return { ...tier, monthsError, percentError };
      });
      if (isFirstTierStartInvalid) {
        isTiersInvalid = true;
        const [firstTier] = tierErrors;
        if (firstTier && !firstTier.percentError && !firstTier.monthsError) {
          firstTierError = { key: `${firstTier.id}:percentage`, message: firstTierStartErrorMessage };
        }
      }
    }

    const hasValidationErrors =
      isNameInvalid ||
      isCodeInvalid ||
      isDiscountInvalid ||
      isMaxQuantityInvalid ||
      isExpiresAtInvalid ||
      isSelectedProductsInvalid ||
      isMinimumQuantityInvalid ||
      isMinimumAmountInvalid ||
      isOwnershipProductsInvalid ||
      isTiersInvalid;

    if (useTieredDiscounts) setTiers(tierErrors);
    if (hasValidationErrors) {
      setName((prev) => ({ ...prev, error: isNameInvalid }));
      setCode((prev) => ({ ...prev, error: isCodeInvalid }));
      setDiscount((prev) => ({ ...prev, error: isDiscountInvalid }));
      setMaxQuantity((prev) => ({ ...prev, error: isMaxQuantityInvalid }));
      setExpiresAt((prev) => ({ ...prev, error: isExpiresAtInvalid }));
      setSelectedProductIds((prev) => ({ ...prev, error: isSelectedProductsInvalid }));
      setMinimumQuantity((prev) => ({ ...prev, error: isMinimumQuantityInvalid }));
      setMinimumAmount((prev) => ({ ...prev, error: isMinimumAmountInvalid }));
      setOwnershipProductIds((prev) => ({ ...prev, error: isOwnershipProductsInvalid }));
      if (useTieredDiscounts) setIsFirstTierStartSubmitted(isFirstTierStartInvalid);

      // In form order, so the topmost problem is the one that takes focus and the alert names it: a
      // filled-in field must not be reported as a field the seller has not filled out.
      const invalidFields: (InvalidField | false)[] = [
        isNameInvalid && { ref: nameFieldRef, message: "Please fill out the required fields." },
        isCodeInvalid && { ref: codeFieldRef, message: "Please fill out the required fields." },
        isSelectedProductsInvalid && { ref: selectedProductsFieldRef, message: "Please fill out the required fields." },
        isDiscountInvalid && { ref: discountFieldRef, message: discountErrorMessage },
        isMaxQuantityInvalid && { ref: maxQuantityFieldRef, message: maxQuantityErrorMessage },
        isExpiresAtInvalid && {
          ref: expiresAtFieldRef,
          message: expiresAtErrorMessage,
        },
        isOwnershipProductsInvalid && {
          ref: ownershipProductsFieldRef,
          message: "Please fill out the required fields.",
        },
        firstTierError
          ? {
              ref: { current: tierFieldNodes.current.get(firstTierError.key) ?? null },
              message: firstTierError.message,
            }
          : false,
        isMinimumAmountInvalid && { ref: minimumAmountFieldRef, message: minimumAmountErrorMessage },
        isMinimumQuantityInvalid && { ref: minimumQuantityFieldRef, message: minimumQuantityErrorMessage },
      ];

      const firstInvalidField = invalidFields.find((field): field is InvalidField => field !== false);
      if (firstInvalidField) {
        firstInvalidField.ref.current?.focus();
        showAlert(firstInvalidField.message, "error");
      }

      return;
    }

    const tieredPayload: OwnershipDurationTier[] | null = useTieredDiscounts
      ? sortedTiers.map((tier) => ({ months: tier.months ?? 0, amount_percentage: tier.amountPercentage ?? 0 }))
      : null;

    save({
      name: name.value,
      code: code.value,
      products: universal ? null : selectedProducts.map((product) => ({ ...product, uses: 0 })),
      excluded_products: universal ? excludedProducts : [],
      discount: useTieredDiscounts
        ? { type: "percent", value: sortedTiers[0]?.amountPercentage ?? 0 }
        : { type: discount.type, value: discount.value ?? 0 },
      limit: limitQuantity ? maxQuantity.value : null,
      currency_type: currencyCode,
      valid_at: limitValidity ? validAt.toISOString() : null,
      expires_at: limitValidity && !hasNoEndDate ? expiresAt.value.toISOString() : null,
      minimum_quantity: hasMinimumQuantity ? minimumQuantity.value : null,
      duration_in_billing_cycles: canSetDuration && !useTieredDiscounts ? durationInBillingCycles : null,
      minimum_amount_cents: hasMinimumAmount ? minimumAmount.value : null,
      once_per_cart: discount.type === "cents" && !useTieredDiscounts && oncePerCart,
      existing_customers_only: existingCustomersOnly,
      new_customers_only: newCustomersOnly,
      auto_apply: universal && autoApply,
      sale_label: universal && autoApply && saleLabel.trim() ? saleLabel.trim() : null,
      ownership_products: existingCustomersOnly ? ownershipProducts : [],
      ownership_option_ids_by_product: existingCustomersOnly ? ownershipOptionIdsByProduct : {},
      ownership_options: existingCustomersOnly ? ownershipOptionDetails : {},
      ownership_duration_tiers: tieredPayload,
      option_ids_by_product: universal ? {} : optionIdsByProduct,
    });
  };

  return (
    <div>
      <PageHeader
        className="max-sm:sticky max-sm:top-0 max-sm:z-10 max-sm:bg-body"
        title={title}
        actions={
          <>
            <Button onClick={cancel} disabled={isLoading}>
              Cancel
            </Button>
            <Button color="accent" onClick={handleSubmit} disabled={isLoading}>
              {submitLabel}
            </Button>
          </>
        }
      />
      <form>
        <FormSection
          className="p-8! mobile-app:max-md:p-4!"
          header={
            <div className="flex flex-col gap-4">
              <div>
                Once the code is created, you can share it or copy a unique link per product that automatically applies
                the discount.
              </div>
              <div>
                <a href="/help/article/128-discount-codes" target="_blank" rel="noreferrer">
                  Learn more
                </a>
              </div>
            </div>
          }
        >
          <Fieldset state={name.error ? "danger" : undefined}>
            <FieldsetTitle>
              <Label htmlFor={`${uid}name`}>Name</Label>
            </FieldsetTitle>
            <Input
              type="text"
              id={`${uid}name`}
              placeholder="Black Friday"
              value={name.value}
              ref={nameFieldRef}
              onChange={(evt) => setName({ value: evt.target.value })}
              aria-invalid={name.error}
            />
          </Fieldset>
          <Fieldset state={code.error ? "danger" : undefined}>
            <FieldsetTitle>
              <Label htmlFor={`${uid}code`}>Discount code</Label>
            </FieldsetTitle>
            <div className="grid grid-cols-[1fr_auto] gap-2">
              <Input
                type="text"
                id={`${uid}code`}
                value={code.value}
                ref={codeFieldRef}
                onChange={(evt) => {
                  setCode({ value: evt.target.value });
                }}
                aria-invalid={code.error}
                readOnly={readOnlyCode || isBlackFridayMode}
              />
              <Button
                onClick={() => {
                  setCode({ value: generateCode() });
                }}
                aria-label="Generate new discount"
                disabled={readOnlyCode || isBlackFridayMode}
              >
                <RefreshCcw className="size-5" />
              </Button>
            </div>
            {isBlackFridayMode ? (
              <Alert className="mt-2" variant="info">
                By using this discount, your product will be featured in Black Friday Deals on Discover.
              </Alert>
            ) : null}
          </Fieldset>
          <Fieldset state={selectedProductIds.error ? "danger" : undefined}>
            <FieldsetTitle>
              <Label htmlFor={`${uid}products`}>Products</Label>
            </FieldsetTitle>
            <Select
              ref={selectedProductsFieldRef}
              inputId={`${uid}products`}
              instanceId={`${uid}products`}
              options={productScopeOptions}
              value={selectedProductScopes}
              isMulti
              isClearable
              onChange={(selected, { action, option }) => {
                const added = action === "select-option" && option ? productScopeTargets.get(option.id) : undefined;
                const scopes = selected.flatMap(({ id }) => {
                  const scope = productScopeTargets.get(id);
                  if (!scope) return [];
                  const replacedByAdded = added && scope.productId === added.productId && scope.kind !== added.kind;
                  return replacedByAdded ? [] : [scope];
                });
                const productIds = [...new Set(scopes.map(({ productId }) => productId))];
                const nextOptionIdsByProduct: Record<string, string[]> = {};
                for (const { productId, optionId, kind } of scopes) {
                  if (kind === "option" && optionId) (nextOptionIdsByProduct[productId] ??= []).push(optionId);
                  if (kind === "deleted") nextOptionIdsByProduct[productId] = optionIdsByProduct[productId] ?? [];
                }
                setSelectedProductIds({ value: productIds });
                setOptionIdsByProduct(nextOptionIdsByProduct);
                setCurrencyCode(
                  (prevCurrencyCode) =>
                    products.find(({ id }) => id === productIds[0])?.currency_type ?? prevCurrencyCode,
                );
              }}
              isDisabled={universal}
              aria-invalid={selectedProductIds.error}
            />
            <Label>
              <Checkbox
                checked={universal}
                onChange={(evt) => {
                  setUniversal(evt.target.checked);
                  setSelectedProductIds({ value: [] });
                  setOptionIdsByProduct({});
                  // Automatic application only exists for all products; left on while hidden, it would
                  // block the new-customer limit unseen.
                  if (!evt.target.checked) setAutoApply(false);
                }}
                aria-invalid={selectedProductIds.error}
              />
              All products
            </Label>
          </Fieldset>
          {universal ? (
            <Fieldset>
              <FieldsetTitle>
                <Label htmlFor={`${uid}excludedProducts`}>Excluded products</Label>
              </FieldsetTitle>
              <Select
                inputId={`${uid}excludedProducts`}
                instanceId={`${uid}excludedProducts`}
                options={products
                  .filter(({ currency_type }) => discount.type !== "cents" || currency_type === currencyCode)
                  .filter((product) => !product.archived)
                  .map((product) => ({ id: product.id, label: product.name }))}
                value={excludedProducts.map(({ id, name: label }) => ({ id, label }))}
                isMulti
                isClearable
                onChange={(selectedIds) => setExcludedProductIds(selectedIds.map(({ id }) => id))}
              />
              <FieldsetDescription>
                The discount applies to all current and future products except the ones you exclude here.
              </FieldsetDescription>
            </Fieldset>
          ) : null}
          {universal ? (
            <Fieldset>
              <Switch
                checked={autoApply}
                onChange={(evt) => setAutoApply(evt.target.checked)}
                disabled={newCustomersOnly ? !autoApply : false}
                aria-describedby={`${uid}autoApplyDescription`}
                label="Apply automatically on product pages"
              />
              <FieldsetDescription
                id={`${uid}autoApplyDescription`}
                className={newCustomersOnly ? reasonClassName : undefined}
              >
                {newCustomersOnly
                  ? newCustomersOnlyReason
                  : "Buyers see the discounted price on your product pages without a link or code. Use the validity period below to schedule the sale. A discount set on a single product still takes priority."}
              </FieldsetDescription>
            </Fieldset>
          ) : null}
          {universal && autoApply ? (
            <Fieldset>
              <FieldsetTitle>
                <Label htmlFor={`${uid}saleLabel`}>Sale label (optional)</Label>
              </FieldsetTitle>
              <Input
                type="text"
                id={`${uid}saleLabel`}
                placeholder="Black Friday"
                maxLength={MAX_SALE_LABEL_LENGTH}
                aria-describedby={`${uid}saleLabelDescription`}
                value={saleLabel}
                onChange={(evt) => setSaleLabel(evt.target.value)}
              />
              <FieldsetDescription id={`${uid}saleLabelDescription`}>
                Shown with the discounted price on your product pages and profile, or "Sale" if left empty (
                {saleLabel.length} of {MAX_SALE_LABEL_LENGTH} characters used).
              </FieldsetDescription>
            </Fieldset>
          ) : null}
          {canSetDuration && !useTieredDiscounts ? (
            <Fieldset>
              <FieldsetTitle>
                <Label htmlFor={`${uid}duration`}>Discount duration for memberships</Label>
              </FieldsetTitle>
              <TypeSafeOptionSelect
                id={`${uid}duration`}
                value={durationInBillingCycles === null ? "forever" : "once"}
                onChange={(id) => setDurationInMonths(id === "forever" ? null : 1)}
                options={[
                  { id: "forever", label: "Forever" },
                  { id: "once", label: "Once (first billing period only)" },
                ]}
              />
            </Fieldset>
          ) : null}
          {useTieredDiscounts ? null : (
            <Fieldset>
              <FieldsetTitle>Type</FieldsetTitle>
              <DiscountInput
                ref={discountFieldRef}
                ariaDescribedBy={discount.error ? `${uid}discountError` : undefined}
                discount={discount}
                setDiscount={setDiscount}
                currencyCode={currencyCode}
                currencyCodeSelector={
                  universal
                    ? {
                        options: [...new Set(products.map(({ currency_type }) => currency_type))],
                        onChange: setCurrencyCode,
                      }
                    : undefined
                }
                disableFixedAmount={
                  discount.type === "percent" &&
                  !universal &&
                  !selectedProducts.every(({ currency_type }) => currency_type === currencyCode)
                }
              />
              {discount.error ? (
                <FieldsetDescription id={`${uid}discountError`} className="text-danger-text">
                  {discountErrorMessage}
                </FieldsetDescription>
              ) : null}
            </Fieldset>
          )}
          <Fieldset className="gap-4">
            <FieldsetTitle>Settings</FieldsetTitle>
            {discount.type === "cents" && !useTieredDiscounts ? (
              <Fieldset>
                <Switch
                  checked={oncePerCart}
                  onChange={(evt) => setOncePerCart(evt.target.checked)}
                  label="Apply once per cart"
                />
                <FieldsetDescription>
                  Deduct this fixed amount once from the cart instead of once per item.
                </FieldsetDescription>
              </Fieldset>
            ) : null}
            <Details open={limitQuantity}>
              <DetailsToggle chevronPosition="none" className="mb-0">
                <Switch
                  checked={limitQuantity}
                  onChange={(evt) => setLimitQuantity(evt.target.checked)}
                  label="Limit quantity"
                />
              </DetailsToggle>
              <Dropdown>
                <Fieldset state={maxQuantity.error ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}quantity`}>Quantity</Label>
                  </FieldsetTitle>
                  <NumberInput
                    value={maxQuantity.value}
                    onChange={(value) => {
                      if (value === null || value >= 0) setMaxQuantity({ value });
                    }}
                  >
                    {(props) => (
                      <Input
                        ref={maxQuantityFieldRef}
                        id={`${uid}quantity`}
                        placeholder="0"
                        aria-invalid={maxQuantity.error}
                        aria-describedby={maxQuantity.error ? `${uid}quantityError` : undefined}
                        {...props}
                      />
                    )}
                  </NumberInput>
                  {maxQuantity.error ? (
                    <FieldsetDescription id={`${uid}quantityError`}>{maxQuantityErrorMessage}</FieldsetDescription>
                  ) : null}
                  <p className="text-muted-foreground text-sm">
                    {discount.type === "cents" && !useTieredDiscounts && oncePerCart
                      ? "Each checkout uses one, regardless of the number of items."
                      : "Each item a customer buys uses one. A customer checking out with five items uses five, whether that is five products or five copies of one."}
                  </p>
                </Fieldset>
              </Dropdown>
            </Details>
            <Details open={limitValidity}>
              <DetailsToggle chevronPosition="none" className="mb-0">
                <Switch
                  checked={limitValidity}
                  onChange={(evt) => setLimitValidity(evt.target.checked)}
                  label="Limit validity period"
                />
              </DetailsToggle>
              <Dropdown className="gap-4 lg:grid-cols-2">
                <Fieldset>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}validAt`}>Valid from</Label>
                  </FieldsetTitle>
                  <DateInput
                    withTime
                    id={`${uid}validAt`}
                    value={validAt}
                    onChange={(date) => {
                      if (date) setValidAt(date);
                    }}
                  />
                  <Label>
                    <Checkbox checked={hasNoEndDate} onChange={(evt) => setHasNoEndDate(evt.target.checked)} />
                    No end date
                  </Label>
                </Fieldset>
                <Fieldset state={isExpiresAtErrorShown ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}expiresAt`}>Valid until</Label>
                  </FieldsetTitle>
                  <DateInput
                    ref={expiresAtFieldRef}
                    withTime
                    id={`${uid}expiresAt`}
                    value={expiresAt.value}
                    onChange={(value) => {
                      if (value) setExpiresAt({ value });
                    }}
                    disabled={hasNoEndDate}
                    aria-invalid={isExpiresAtErrorShown}
                    aria-describedby={isExpiresAtErrorShown ? `${uid}expiresAtError` : undefined}
                  />
                  {isExpiresAtErrorShown ? (
                    <FieldsetDescription id={`${uid}expiresAtError`}>{expiresAtErrorMessage}</FieldsetDescription>
                  ) : null}
                </Fieldset>
              </Dropdown>
            </Details>
            <Details open={existingCustomersOnly}>
              <DetailsToggle chevronPosition="none" className="mb-0">
                <Switch
                  checked={existingCustomersOnly}
                  onChange={(evt) => setExistingCustomersOnly(evt.target.checked)}
                  disabled={newCustomersOnly ? !existingCustomersOnly : false}
                  aria-describedby={newCustomersOnly ? `${uid}existingCustomersReason` : undefined}
                  label="Limit to existing customers"
                />
              </DetailsToggle>
              <Dropdown className="gap-4">
                <Fieldset state={ownershipProductIds.error ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}ownershipProducts`}>Must have purchased</Label>
                  </FieldsetTitle>
                  <Select
                    ref={ownershipProductsFieldRef}
                    inputId={`${uid}ownershipProducts`}
                    instanceId={`${uid}ownershipProducts`}
                    options={ownershipScopeOptions}
                    value={selectedOwnershipScopes}
                    isMulti
                    isClearable
                    pinClearIndicator
                    placeholder="Choose products or options"
                    onChange={(selected, { action, option }) => {
                      const next = ownershipScopesFromSelection(
                        selected.map(({ id }) => id),
                        ownershipScopeTargets,
                        action === "select-option" ? option?.id : undefined,
                      );
                      setOwnershipProductIds({ value: next.productIds });
                      setOwnershipOptionIdsByProduct(next.optionIdsByProduct);
                    }}
                    aria-invalid={ownershipProductIds.error}
                  />
                  {hasDeletedOwnershipOptions ? (
                    <FieldsetDescription>
                      Buyers of a deleted option still qualify. Once removed, a deleted option can't be added back.
                    </FieldsetDescription>
                  ) : null}
                </Fieldset>
              </Dropdown>
            </Details>
            {newCustomersOnly ? (
              <FieldsetDescription id={`${uid}existingCustomersReason`} className={reasonClassName}>
                {newCustomersOnlyReason}
              </FieldsetDescription>
            ) : null}
            <Fieldset>
              <Switch
                checked={newCustomersOnly}
                onChange={(evt) => setNewCustomersOnly(evt.target.checked)}
                disabled={newCustomersConflicts.length > 0 && !newCustomersOnly}
                aria-describedby={`${uid}newCustomersDescription`}
                label="Limit to new customers"
              />
              <FieldsetDescription
                id={`${uid}newCustomersDescription`}
                className={newCustomersConflicts.length > 0 ? reasonClassName : undefined}
              >
                {newCustomersConflicts.length > 0
                  ? // Every conflicting setting has to go, so they are joined with "and", not "or".
                    `To use this setting, turn off ${new Intl.ListFormat("en", { type: "conjunction" }).format(newCustomersConflicts.map((label) => `“${label}”`))}.`
                  : "Only buyers who haven't purchased from your store before can use this code. Buyers are recognized by their Gumroad account or the email they check out with."}
              </FieldsetDescription>
            </Fieldset>
            <Details open={useTieredDiscounts}>
              <DetailsToggle chevronPosition="none" className="mb-0">
                <Switch
                  checked={useTieredDiscounts}
                  onChange={(evt) => setUseTieredDiscounts(evt.target.checked)}
                  disabled={newCustomersOnly ? !useTieredDiscounts : false}
                  aria-describedby={newCustomersOnly ? `${uid}tiersReason` : undefined}
                  label="Tier discount by ownership duration"
                />
              </DetailsToggle>
              <Dropdown>
                <Fieldset className="gap-3 mobile-app:gap-4">
                  <div className="flex flex-col gap-2 mobile-app:gap-4">
                    {tiers.map((tier, index) => (
                      <div
                        key={tier.id}
                        className="rounded border border-border p-3 text-sm sm:flex sm:flex-wrap sm:items-center sm:gap-1 mobile-app:py-4"
                      >
                        <div className="flex items-start justify-between gap-2 sm:contents">
                          <span className="sm:text-muted-foreground text-base font-semibold whitespace-nowrap tabular-nums sm:w-[5.5rem] sm:text-sm sm:font-normal">
                            {rangeLabelFor(tier.id)}
                          </span>
                          {index > 0 ? (
                            <button
                              type="button"
                              aria-label={`Remove tier ${index + 1}`}
                              className="cursor-pointer rounded p-1 all-unset focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-accent sm:order-last sm:ml-auto"
                              onClick={() => setTiers((prev) => prev.filter((row) => row.id !== tier.id))}
                            >
                              <X className="size-5" />
                            </button>
                          ) : null}
                        </div>
                        <div className="mt-2 grid w-fit grid-cols-[auto_auto] items-center gap-x-2 gap-y-2 sm:mt-0 sm:contents">
                          <span className="text-muted-foreground sm:hidden">Discount</span>
                          <TierField
                            value={tier.amountPercentage}
                            ariaLabel={`Tier ${index + 1} percentage`}
                            ariaInvalid={
                              !!tier.percentError ||
                              (index === 0 && (!!tierMonthsErrors[index] || isFirstTierStartErrorShown))
                            }
                            ariaDescribedBy={
                              [
                                tier.percentError && `${uid}${tier.id}percentError`,
                                index === 0 && tierMonthsErrors[index] && `${uid}${tier.id}monthsError`,
                                index === 0 && isFirstTierStartErrorShown && `${uid}firstTierStartError`,
                              ]
                                .filter(Boolean)
                                .join(" ") || undefined
                            }
                            suffix="%"
                            inputRef={(node) => setTierFieldNode(`${tier.id}:percentage`, node)}
                            onChange={(value) => {
                              updateTier(tier.id, {
                                amountPercentage: value === null ? null : between(value, 0, 100),
                                percentError: null,
                              });
                            }}
                          />
                          <span
                            className={classNames(
                              "text-muted-foreground hidden sm:inline",
                              index > 0 && "sm:after:content-[',']",
                            )}
                          >
                            discount
                          </span>
                          {index > 0 ? (
                            <>
                              <span className="text-muted-foreground sm:hidden">Starts after</span>
                              <span className="text-muted-foreground hidden sm:inline">starts after</span>
                              <TierField
                                value={tier.months}
                                ariaLabel={`Tier ${index + 1} starting month`}
                                ariaInvalid={!!tierMonthsErrors[index]}
                                ariaDescribedBy={tierMonthsErrors[index] ? `${uid}${tier.id}monthsError` : undefined}
                                suffix="months"
                                inputRef={(node) => setTierFieldNode(`${tier.id}:months`, node)}
                                onBlur={sortTiersByMonths}
                                onChange={(value) => {
                                  if (value !== null && value < 0) return;
                                  updateTier(tier.id, { months: value, monthsError: null });
                                }}
                              />
                            </>
                          ) : null}
                        </div>
                        {tier.percentError ? (
                          <FieldsetDescription
                            id={`${uid}${tier.id}percentError`}
                            className="mt-2 text-danger-text sm:order-last sm:mt-0 sm:basis-full"
                          >
                            {tier.percentError}
                          </FieldsetDescription>
                        ) : null}
                        {tierMonthsErrors[index] ? (
                          <FieldsetDescription
                            id={`${uid}${tier.id}monthsError`}
                            className="mt-2 text-danger-text sm:order-last sm:mt-0 sm:basis-full"
                          >
                            {tierMonthsErrors[index]}
                          </FieldsetDescription>
                        ) : null}
                        {index === 0 && isFirstTierStartErrorShown ? (
                          <FieldsetDescription
                            id={`${uid}firstTierStartError`}
                            className="mt-2 text-danger-text sm:order-last sm:mt-0 sm:basis-full"
                          >
                            {firstTierStartErrorMessage}
                          </FieldsetDescription>
                        ) : null}
                      </div>
                    ))}
                  </div>
                  <Button
                    onClick={() => {
                      const maxMonths = Math.max(...tiers.map((tier) => tier.months ?? 0), 0);
                      setTiers((prev) => [...prev, { id: nextTierId(), months: maxMonths + 1, amountPercentage: 0 }]);
                    }}
                  >
                    Add tier
                  </Button>
                </Fieldset>
              </Dropdown>
            </Details>
            {newCustomersOnly ? (
              <FieldsetDescription id={`${uid}tiersReason`} className={reasonClassName}>
                {newCustomersOnlyReason}
              </FieldsetDescription>
            ) : null}
            <Details open={hasMinimumAmount}>
              <DetailsToggle chevronPosition="none" className="mb-0">
                <Switch
                  checked={hasMinimumAmount}
                  onChange={(evt) => setHasMinimumAmount(evt.target.checked)}
                  label="Set a minimum qualifying amount"
                />
              </DetailsToggle>
              <Dropdown>
                <Fieldset state={minimumAmount.error ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}minimumAmount`}>Minimum amount</Label>
                  </FieldsetTitle>
                  <PriceInput
                    ref={minimumAmountFieldRef}
                    id={`${uid}minimumAmount`}
                    currencyCode={currencyCode}
                    cents={minimumAmount.value}
                    onChange={(value) => setMinimumAmount({ value })}
                    placeholder="0"
                    hasError={minimumAmount.error ?? false}
                    ariaDescribedBy={minimumAmount.error ? `${uid}minimumAmountError` : undefined}
                  />
                  {minimumAmount.error ? (
                    <FieldsetDescription id={`${uid}minimumAmountError`}>
                      {minimumAmountErrorMessage}
                    </FieldsetDescription>
                  ) : null}
                </Fieldset>
              </Dropdown>
            </Details>
            <Details open={hasMinimumQuantity}>
              <DetailsToggle chevronPosition="none" className="mb-0">
                <Switch
                  checked={hasMinimumQuantity}
                  onChange={(evt) => setHasMinimumQuantity(evt.target.checked)}
                  label="Set a minimum quantity"
                />
              </DetailsToggle>
              <Dropdown>
                <Fieldset state={minimumQuantity.error ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}minimumQuantity`}>Minimum quantity per product</Label>
                  </FieldsetTitle>
                  <NumberInput
                    value={minimumQuantity.value}
                    onChange={(value) => {
                      if (value === null || value >= 0) setMinimumQuantity({ value });
                    }}
                  >
                    {(props) => (
                      <Input
                        ref={minimumQuantityFieldRef}
                        id={`${uid}minimumQuantity`}
                        placeholder="0"
                        aria-invalid={minimumQuantity.error}
                        aria-describedby={minimumQuantity.error ? `${uid}minimumQuantityError` : undefined}
                        {...props}
                      />
                    )}
                  </NumberInput>
                  {minimumQuantity.error ? (
                    <FieldsetDescription id={`${uid}minimumQuantityError`}>
                      {minimumQuantityErrorMessage}
                    </FieldsetDescription>
                  ) : null}
                </Fieldset>
              </Dropdown>
            </Details>
          </Fieldset>
        </FormSection>
      </form>
    </div>
  );
};

export default DiscountsPage;
