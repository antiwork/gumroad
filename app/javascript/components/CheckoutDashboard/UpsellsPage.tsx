import { ArrowRightCircle, XSquare } from "@boxicons/react";
import cx from "classnames";
import * as React from "react";

import { reorderPreservingMembership } from "$app/data/product_save_contract";
import {
  AffiliateProduct,
  createUpsell,
  deleteUpsell,
  findAffiliateProduct,
  getCartItem,
  getPagedUpsells,
  getStatistics,
  getUpsellOrder,
  InvalidUpsellField,
  InvalidUpsellFieldError,
  pauseUpsell,
  resumeUpsell,
  saveUpsellOrder,
  updateUpsell,
  UpsellPayload,
  UpsellStatistics,
} from "$app/data/upsells";
import { Discount } from "$app/parsers/checkout";
import { ProductNativeType } from "$app/parsers/product";
import { PLACEHOLDER_CART_ITEM } from "$app/utils/cart";
import { CurrencyCode, formatPriceCentsWithCurrencySymbol } from "$app/utils/currency";
import { asyncVoid } from "$app/utils/promise";
import { AbortError, assertResponseError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { CartItem, ProductToAdd } from "$app/components/Checkout/cartState";
import { CrossSellModal } from "$app/components/Checkout/CrossSellModal";
import { UpsellModal } from "$app/components/Checkout/UpsellModal";
import { CheckoutPreview } from "$app/components/CheckoutDashboard/CheckoutPreview";
import { DiscountInput, InputtedDiscount } from "$app/components/CheckoutDashboard/DiscountInput";
import { Layout, Page } from "$app/components/CheckoutDashboard/Layout";
import { Dropdown } from "$app/components/Dropdown";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { Modal } from "$app/components/Modal";
import { NumberInput } from "$app/components/NumberInput";
import { Pagination, PaginationProps } from "$app/components/Pagination";
import { WithPreviewSidebar } from "$app/components/PreviewSidebar";
import { applySelection } from "$app/components/Product/ConfigurationSelector";
import { Search } from "$app/components/Search";
import { Select } from "$app/components/Select";
import { showAlert } from "$app/components/server-components/Alert";
import { Skeleton } from "$app/components/Skeleton";
import { ReorderingHandle, SortableList } from "$app/components/SortableList";
import { Card, CardContent } from "$app/components/ui/Card";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Details, DetailsToggle } from "$app/components/ui/Details";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { InputGroup } from "$app/components/ui/InputGroup";
import { Label } from "$app/components/ui/Label";
import { PageHeader } from "$app/components/ui/PageHeader";
import { Pill } from "$app/components/ui/Pill";
import { Placeholder, PlaceholderImage } from "$app/components/ui/Placeholder";
import { Radio } from "$app/components/ui/Radio";
import { Row, RowContent, Rows } from "$app/components/ui/Rows";
import { Sheet, SheetHeader } from "$app/components/ui/Sheet";
import { Switch } from "$app/components/ui/Switch";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "$app/components/ui/Table";
import { Textarea } from "$app/components/ui/Textarea";
import { usePageHeaderOffset } from "$app/components/ui/usePageHeaderOffset";
import { useDebouncedCallback } from "$app/components/useDebouncedCallback";
import { useRunOnce } from "$app/components/useRunOnce";
import { Sort, useSortingTableDriver } from "$app/components/useSortingTableDriver";

import placeholder from "$assets/images/placeholders/upsells.png";

type Variant = {
  id: string;
  name: string;
};

export type Upsell = {
  id: string;
  name: string;
  text: string;
  description: string;
  universal: boolean;
  cross_sell: boolean;
  replace_selected_products: boolean;
  offer_matching_version: boolean;
  paused: boolean;
  product: {
    id: string;
    name: string;
    currency_type: CurrencyCode;
    variant: { id: string; name: string } | null;
  };
  discount: Discount | null;
  selected_products: { id: string; name: string }[];
  upsell_variants: {
    id: string;
    selected_variant: Variant;
    offered_variant: Variant;
  }[];
  affiliate_offer?: AffiliateOffer & { discount_code: string | null };
};

type AffiliateOffer = {
  status: "active" | "pending" | "declined" | "ended" | "unavailable";
  seller_name: string;
  commission_percentage: number | null;
};

export type Product = {
  id: string;
  name: string;
  has_multiple_versions: boolean;
  native_type: ProductNativeType;
  affiliate_offer?: { seller_name: string; commission_percentage: number | null };
};

export type SortKey = "name" | "revenue" | "uses" | "status";
export type QueryParams = {
  sort: Sort<SortKey> | null;
  query: string | null;
  page: number | null;
};

const formatOfferedProductName = (productName: string, variantName?: string) =>
  `${productName}${variantName ? ` - ${variantName}` : ""}`;

const formatProductOption = ({ id, name, affiliate_offer }: Pick<Product, "id" | "name" | "affiliate_offer">) => ({
  id,
  label: affiliate_offer ? `${name} (by ${affiliate_offer.seller_name})` : name,
});

const AFFILIATE_OFFER_STATUS_LABELS = {
  active: "Live",
  pending: "Waiting for approval",
  declined: "Declined",
  ended: "Unavailable",
  unavailable: "Unavailable",
};

const getStatus = ({ paused, affiliate_offer }: Upsell) =>
  paused ? "Paused" : AFFILIATE_OFFER_STATUS_LABELS[affiliate_offer?.status ?? "active"];

const getCommissionMessage = ({
  status,
  commission_percentage,
}: Pick<AffiliateOffer, "status" | "commission_percentage">) =>
  commission_percentage === null
    ? null
    : `You ${status === "active" ? "earn" : "asked for"} ${commission_percentage}% commission.`;

// Why checkout hides a live upsell.
const getHiddenReason = ({ status, seller_name }: AffiliateOffer) =>
  ({
    active: null,
    pending: `This upsell will appear at checkout once ${seller_name} approves your request.`,
    declined: `This upsell won't appear at checkout because ${seller_name} declined your request. Choose another product to offer.`,
    ended: `This upsell won't appear at checkout because you're no longer an affiliate for the offered product. Ask ${seller_name} to add you back.`,
    unavailable: "This upsell won't appear at checkout because the offered product isn't available right now.",
  })[status];

// Why a copy of the upsell can't be saved with the same product.
const getRefusal = ({ status, seller_name }: AffiliateOffer) => {
  if (status === "ended") return "You're no longer an affiliate for this product. Choose another one.";
  if (status === "declined") return `${seller_name} declined your request for this product. Choose another one.`;
  return null;
};

const getFoundProductMessage = ({ product, status, commission_percentage }: AffiliateProduct) => {
  if (status === "affiliated") return `You're already an affiliate and earn ${commission_percentage}% commission.`;
  if (status === "pending")
    return `You asked for ${commission_percentage}% commission. ${getHiddenReason({ status, seller_name: product.affiliate_offer.seller_name, commission_percentage })}`;
  return commission_percentage === null ? null : `The commission is ${commission_percentage}%.`;
};

const getSavedMessage = (
  { affiliateRequest, productId, paused }: UpsellPayload,
  upsells: Upsell[],
  message: string,
) => {
  if (!affiliateRequest || paused) return message;
  // An owner can approve every request at once, so the saved upsell says whether this one still waits.
  const status = upsells.find(({ product }) => product.id === productId)?.affiliate_offer?.status;
  if (status === "active") return "Upsell saved. It now appears at checkout.";
  return status === "pending" ? "Upsell saved. It will appear at checkout once the product's owner approves." : message;
};

const MIN_COMMISSION_PERCENTAGE = 1;
const MAX_COMMISSION_PERCENTAGE = 75;

// Revenue is in dollars, whatever currency the product is listed in.
const formatRevenue = (revenueCents: number) =>
  formatPriceCentsWithCurrencySymbol("usd", revenueCents, { symbolFormat: "short" });

export type UpsellsPageProps = {
  pages: Page[];
  upsells: Upsell[];
  products: Product[];
  pagination: PaginationProps;
  can_offer_other_sellers_products: boolean;
  can_reorder: boolean;
};

const UpsellsPage = (props: UpsellsPageProps) => {
  const loggedInUser = useLoggedInUser();
  const isReadOnly = !loggedInUser?.policies.upsell.create;

  const [{ upsells, pagination }, setState] = React.useState({ upsells: props.upsells, pagination: props.pagination });

  const [selectedUpsellId, setSelectedUpsellId] = React.useState<string | null>(null);
  const selectedUpsell = upsells.find(({ id }) => id === selectedUpsellId);

  const [view, setView] = React.useState<"list" | "create" | "edit">("list");
  const [isReordering, setIsReordering] = React.useState(false);

  const [isLoading, setIsLoading] = React.useState(false);

  const [sort, setSort] = React.useState<Sort<SortKey> | null>(null);
  const thProps = useSortingTableDriver<SortKey>(sort, (newSort) => {
    loadUpsells({ page: 1, query: searchQuery, sort: newSort });
    setSort(newSort);
  });

  const activeRequest = React.useRef<{ cancel: () => void } | null>(null);
  const loadUpsells = asyncVoid(async ({ page, query, sort }: QueryParams) => {
    try {
      activeRequest.current?.cancel();
      setIsLoading(true);

      const request = getPagedUpsells(page || 1, query, sort);
      activeRequest.current = request;

      setState(await request.response);
      setIsLoading(false);
      activeRequest.current = null;
    } catch (e) {
      if (e instanceof AbortError) return;
      assertResponseError(e);
      showAlert(e.message, "error");
    }
  });
  const debouncedLoadUpsells = useDebouncedCallback(() => loadUpsells({ page: 1, query: searchQuery, sort }), 300);

  const [upsellStatistics, setUpsellStatistics] = React.useState<Record<string, UpsellStatistics>>({});
  const upsellStatisticsRequests = React.useRef<Set<string>>(new Set());

  React.useEffect(() => {
    for (const { id } of upsells) {
      if (upsellStatisticsRequests.current.has(id)) continue;
      upsellStatisticsRequests.current.add(id);
      void getStatistics(id).then(
        (statistics) => setUpsellStatistics((prev) => ({ ...prev, [id]: statistics })),
        (err: unknown) => {
          if (err instanceof AbortError) return;
          assertResponseError(err);
          showAlert(err.message, "error");
          upsellStatisticsRequests.current.delete(id);
        },
      );
    }
  }, [upsells]);

  const [searchQuery, setSearchQuery] = React.useState<string | null>(null);

  const handleCancel = () => {
    setView("list");
    setSelectedUpsellId(null);
  };

  const handleSaveError = (e: unknown, onInvalidField: OnInvalidField) => {
    assertResponseError(e);
    if (e instanceof InvalidUpsellFieldError) {
      // The form explains the reason next to the input. Repeating it here would cover Save on a phone.
      onInvalidField(e.field, e.message);
      showAlert(INVALID_FIELD_ALERTS[e.field], "error");
    } else {
      showAlert(e.message, "error");
    }
  };

  const handleCreate = asyncVoid(async (upsellPayload: UpsellPayload, onInvalidField: OnInvalidField) => {
    try {
      setIsLoading(true);
      const updatedData = await createUpsell(upsellPayload);
      setState(updatedData);
      setView("list");
      setSelectedUpsellId(null);
      showAlert(getSavedMessage(upsellPayload, updatedData.upsells, "Successfully created upsell!"), "success");
    } catch (e) {
      handleSaveError(e, onInvalidField);
    }
    setIsLoading(false);
  });

  const handleUpdate = asyncVoid(async (upsellPayload: UpsellPayload, onInvalidField: OnInvalidField) => {
    if (!selectedUpsellId) return;
    try {
      setIsLoading(true);
      const updatedData = await updateUpsell(selectedUpsellId, upsellPayload);
      setState(updatedData);
      setView("list");
      setSelectedUpsellId(null);
      showAlert(getSavedMessage(upsellPayload, updatedData.upsells, "Successfully updated upsell!"), "success");
    } catch (e) {
      handleSaveError(e, onInvalidField);
    }
    setIsLoading(false);
  });

  const handleDelete = asyncVoid(async () => {
    if (!selectedUpsellId) return;
    try {
      setIsLoading(true);
      setState(await deleteUpsell(selectedUpsellId));
      setSelectedUpsellId(null);
      showAlert("Successfully deleted upsell!", "success");
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
    }
    setIsLoading(false);
  });

  const handleTogglePause = asyncVoid(async () => {
    if (!selectedUpsell) return;
    try {
      setIsLoading(true);
      if (selectedUpsell.paused) {
        await resumeUpsell(selectedUpsell.id);
        const status = selectedUpsell.affiliate_offer?.status ?? "active";
        showAlert(
          status === "active"
            ? "Upsell resumed and will appear at checkout."
            : `Upsell resumed, but it won't appear at checkout${status === "pending" ? " yet" : ""}.`,
          "success",
        );
      } else {
        await pauseUpsell(selectedUpsell.id);
        showAlert("Upsell paused and will not appear at checkout.", "success");
      }
      const updatedData = await getPagedUpsells(pagination.page, searchQuery, sort).response;
      setState(updatedData);
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
    }
    setIsLoading(false);
  });

  return view === "list" ? (
    <Layout
      currentPage="upsells"
      pages={props.pages}
      empty={upsells.length === 0 && !searchQuery}
      actions={
        <>
          {upsells.length > 0 || searchQuery ? (
            <Search
              onSearch={(query) => {
                setSearchQuery(query);
                debouncedLoadUpsells();
              }}
              value={searchQuery ?? ""}
            />
          ) : null}
          {props.can_reorder && (upsells.length > 1 || pagination.pages > 1 || searchQuery) ? (
            <Button onClick={() => setIsReordering(true)} disabled={isReadOnly}>
              Reorder
            </Button>
          ) : null}
          <Button color="accent" onClick={() => setView("create")} disabled={isReadOnly}>
            New upsell
          </Button>
        </>
      }
    >
      <section className="p-4 md:p-8">
        {upsells.length > 0 ? (
          <section className="flex flex-col gap-4">
            <Table
              aria-live="polite"
              className={cx(isLoading && "pointer-events-none opacity-50")}
              aria-label="Upsells"
            >
              <TableHeader>
                <TableRow>
                  <TableHead {...thProps("name")}>Upsell</TableHead>
                  <TableHead {...thProps("revenue")}>Revenue</TableHead>
                  <TableHead {...thProps("uses")}>Uses</TableHead>
                  <TableHead {...thProps("status")}>Status</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {upsells.map((upsell) => {
                  const statistics = upsellStatistics[upsell.id];
                  return (
                    <TableRow
                      key={upsell.id}
                      onClick={() => setSelectedUpsellId(upsell.id)}
                      selected={selectedUpsellId === upsell.id}
                    >
                      <TableCell>
                        <UpsellSummary upsell={upsell} />
                      </TableCell>
                      <TableCell aria-busy={!statistics}>
                        {statistics ? formatRevenue(statistics.revenue_cents) : <Skeleton className="w-16" />}
                        {statistics && upsell.affiliate_offer ? (
                          <FieldsetDescription>Commission</FieldsetDescription>
                        ) : null}
                      </TableCell>
                      <TableCell aria-busy={!statistics}>
                        {statistics ? statistics.uses.total : <Skeleton className="w-16" />}
                      </TableCell>
                      <TableCell>{getStatus(upsell)}</TableCell>
                    </TableRow>
                  );
                })}
              </TableBody>
            </Table>
            {pagination.pages > 1 ? (
              <Pagination
                onChangePage={(newPage) => loadUpsells({ page: newPage, query: searchQuery, sort })}
                pagination={pagination}
              />
            ) : null}
          </section>
        ) : (
          <Placeholder>
            <PlaceholderImage src={placeholder} />
            <h2>Offering an upsell at checkout</h2>
            Upsells allow you to suggest additional products to your customer at checkout. You can nudge them to
            purchase either an upgraded version or an extra product add-on.
            <Button color="accent" onClick={() => setView("create")}>
              New upsell
            </Button>
            <a href="/help/article/331-creating-upsells" target="_blank" rel="noreferrer">
              Learn more about upsells
            </a>
          </Placeholder>
        )}
        {selectedUpsell ? (
          <UpsellDrawer
            selectedUpsell={selectedUpsell}
            statistics={upsellStatistics[selectedUpsell.id] ?? null}
            onCreate={() => setView("create")}
            onEdit={() => setView("edit")}
            onDelete={handleDelete}
            onTogglePause={handleTogglePause}
            onClose={handleCancel}
            isLoading={isLoading}
          />
        ) : null}
        {isReordering ? <ReorderModal onClose={() => setIsReordering(false)} /> : null}
      </section>
    </Layout>
  ) : view === "create" ? (
    <Form
      title="Create an upsell"
      products={props.products}
      canOfferOtherSellersProducts={props.can_offer_other_sellers_products}
      upsell={selectedUpsell ? { ...selectedUpsell, name: `${selectedUpsell.name} (copy)` } : undefined}
      isCopy={!!selectedUpsell}
      onCancel={handleCancel}
      onSave={handleCreate}
      isLoading={isLoading}
    />
  ) : (
    <Form
      title="Edit upsell"
      products={props.products}
      canOfferOtherSellersProducts={props.can_offer_other_sellers_products}
      onCancel={handleCancel}
      upsell={selectedUpsell}
      onSave={handleUpdate}
      isLoading={isLoading}
    />
  );
};

const UpsellSummary = ({ upsell }: { upsell: Upsell }) => (
  <div>
    <div>
      <b>{upsell.name}</b>
    </div>
    <FieldsetDescription>
      {formatOfferedProductName(upsell.product.name, upsell.product.variant?.name)}
      {upsell.affiliate_offer ? ` (by ${upsell.affiliate_offer.seller_name})` : null}
    </FieldsetDescription>
  </div>
);

const UpsellRows = React.forwardRef<HTMLDivElement, React.HTMLProps<HTMLDivElement>>(({ children }, ref) => (
  <Rows ref={ref} role="list" aria-label="Upsells" className="min-h-32 overflow-y-auto">
    {children}
  </Rows>
));
UpsellRows.displayName = "UpsellRows";

const ReorderModal = ({ onClose }: { onClose: () => void }) => {
  const [upsells, setUpsells] = React.useState<Upsell[] | null>(null);
  const [isSaving, setIsSaving] = React.useState(false);

  useRunOnce(
    asyncVoid(async () => {
      try {
        setUpsells(await getUpsellOrder());
      } catch (e) {
        assertResponseError(e);
        showAlert(e.message, "error");
        onClose();
      }
    }),
  );

  const handleSave = asyncVoid(async () => {
    if (!upsells) return;
    setIsSaving(true);
    try {
      await saveUpsellOrder(upsells.map(({ id }) => id));
      showAlert("Changes saved!", "success");
      onClose();
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
      setIsSaving(false);
    }
  });

  return (
    <Modal
      open
      onClose={onClose}
      title="Reorder upsells"
      footer={
        <>
          <Button onClick={onClose}>Cancel</Button>
          <Button color="accent" onClick={handleSave} disabled={!upsells || isSaving}>
            {isSaving ? "Saving..." : "Save"}
          </Button>
        </>
      }
    >
      <p>Buyers see these one at a time, from the top. Checkout skips the ones that don't fit their cart.</p>
      {upsells ? (
        <SortableList
          currentOrder={upsells.map(({ id }) => id)}
          onReorder={(ids) => setUpsells(reorderPreservingMembership(upsells, ids))}
          tag={UpsellRows}
        >
          {upsells.map((upsell) => {
            const status = getStatus(upsell);
            return (
              <Row key={upsell.id} role="listitem" className="grid-cols-[1fr_auto]">
                <RowContent>
                  <ReorderingHandle />
                  <UpsellSummary upsell={upsell} />
                </RowContent>
                {status === AFFILIATE_OFFER_STATUS_LABELS.active ? null : <Pill size="small">{status}</Pill>}
              </Row>
            );
          })}
        </SortableList>
      ) : (
        <LoadingSpinner className="mx-auto size-8" />
      )}
    </Modal>
  );
};

const UpsellDrawer = ({
  selectedUpsell,
  statistics,
  onCreate,
  onEdit,
  onDelete,
  onTogglePause,
  onClose,
  isLoading,
}: {
  selectedUpsell: Upsell;
  statistics: UpsellStatistics | null;
  onCreate: () => void;
  onEdit: () => void;
  onDelete: () => void;
  onTogglePause: () => void;
  onClose: () => void;
  isLoading: boolean;
}) => {
  const loggedInUser = useLoggedInUser();
  const isReadOnly = !loggedInUser?.policies.upsell.create;
  const hiddenReason =
    !selectedUpsell.paused && selectedUpsell.affiliate_offer ? getHiddenReason(selectedUpsell.affiliate_offer) : null;
  return (
    <Sheet open onOpenChange={onClose}>
      <SheetHeader>{selectedUpsell.name}</SheetHeader>
      <Card asChild>
        <section>
          <CardContent asChild>
            <h3>Details</h3>
          </CardContent>
          <CardContent>
            <h5 className="grow font-bold">Offer text</h5>
            {selectedUpsell.text}
          </CardContent>
          {selectedUpsell.discount ? (
            <CardContent>
              <h5 className="grow font-bold">Discount</h5>
              {selectedUpsell.discount.type === "percent"
                ? `${selectedUpsell.discount.percents}%`
                : formatPriceCentsWithCurrencySymbol(
                    selectedUpsell.product.currency_type,
                    selectedUpsell.discount.cents,
                    {
                      symbolFormat: "long",
                    },
                  )}
            </CardContent>
          ) : null}
          {selectedUpsell.affiliate_offer?.discount_code ? (
            <CardContent>
              <h5 className="grow font-bold">Discount code</h5>
              {selectedUpsell.affiliate_offer.discount_code}
            </CardContent>
          ) : null}
          {statistics ? (
            <>
              <CardContent>
                <h5 className="grow font-bold">Uses</h5>
                {statistics.uses.total}
              </CardContent>
              <CardContent>
                <h5 className="grow font-bold">{selectedUpsell.affiliate_offer ? "Commission earned" : "Revenue"}</h5>
                {formatRevenue(statistics.revenue_cents)}
              </CardContent>
            </>
          ) : null}
          <CardContent>
            <h5 className="grow font-bold">Status</h5>
            <span>{getStatus(selectedUpsell)}</span>
            {hiddenReason ? <p>{hiddenReason}</p> : null}
          </CardContent>
        </section>
      </Card>
      <section className="grid auto-cols-fr grid-flow-col gap-4">
        <Button onClick={onTogglePause} disabled={isLoading || isReadOnly}>
          {selectedUpsell.paused ? "Resume upsell" : "Pause upsell"}
        </Button>
      </section>
      {selectedUpsell.cross_sell ? (
        <Card asChild>
          <section>
            <CardContent asChild>
              <h3>Selected products</h3>
            </CardContent>
            {selectedUpsell.universal ? (
              <CardContent>
                <h5 className="grow font-bold">All products</h5>
              </CardContent>
            ) : (
              selectedUpsell.selected_products.map(({ id, name }) => (
                <CardContent key={id}>
                  <div className="grow">
                    <h5 className="font-bold">{name}</h5>
                    {statistics
                      ? `${statistics.uses.selected_products[id] ?? 0} ${(statistics.uses.selected_products[id] ?? 0) === 1 ? "use" : "uses"} from this product`
                      : null}
                  </div>
                </CardContent>
              ))
            )}
          </section>
        </Card>
      ) : (
        <Card asChild>
          <section>
            <CardContent asChild>
              <h3>Selected product</h3>
            </CardContent>
            <CardContent>
              <h5 className="grow font-bold">{selectedUpsell.product.name}</h5>
            </CardContent>
          </section>
        </Card>
      )}
      {selectedUpsell.cross_sell ? (
        <Card asChild>
          <section>
            <CardContent asChild>
              <h3>Offered product</h3>
            </CardContent>
            <CardContent>
              <div className="grow">
                <h5 className="font-bold">
                  {formatOfferedProductName(selectedUpsell.product.name, selectedUpsell.product.variant?.name)}
                </h5>
                {selectedUpsell.offer_matching_version ? (
                  <p>Offers the version the buyer selected, matched by name.</p>
                ) : null}
                {selectedUpsell.affiliate_offer ? (
                  <p>
                    Sold by {selectedUpsell.affiliate_offer.seller_name}.{" "}
                    {getCommissionMessage(selectedUpsell.affiliate_offer)}
                  </p>
                ) : null}
              </div>
            </CardContent>
          </section>
        </Card>
      ) : (
        <Card asChild>
          <section>
            <CardContent asChild>
              <h3>Offers</h3>
            </CardContent>
            {selectedUpsell.upsell_variants.map((upsellVariant) => (
              <CardContent key={upsellVariant.id}>
                <div className="grow">
                  <h5 className="font-bold">{`${upsellVariant.selected_variant.name} → ${upsellVariant.offered_variant.name}`}</h5>
                  {statistics
                    ? `${statistics.uses.upsell_variants[upsellVariant.id] ?? 0} ${(statistics.uses.upsell_variants[upsellVariant.id] ?? 0) === 1 ? "use" : "uses"}`
                    : null}
                </div>
              </CardContent>
            ))}
          </section>
        </Card>
      )}
      <section className="grid auto-cols-fr grid-flow-row gap-4 sm:grid-flow-col">
        <Button onClick={onCreate} disabled={isLoading || isReadOnly}>
          Duplicate
        </Button>
        <Button onClick={onEdit} disabled={isLoading || isReadOnly}>
          Edit
        </Button>
        <Button onClick={onDelete} color="danger" disabled={isLoading || isReadOnly}>
          {isLoading ? "Deleting..." : "Delete"}
        </Button>
      </section>
    </Sheet>
  );
};

type OnInvalidField = (field: InvalidUpsellField, message: string) => void;

const INVALID_FIELD_ALERTS: Record<InvalidUpsellField, string> = {
  offer_code: "Please check the discount code.",
  product_id: "Please choose another product.",
  commission_percentage: "Review the new commission.",
};

const Form = ({
  title,
  upsell,
  isCopy = false,
  onSave,
  products,
  canOfferOtherSellersProducts,
  onCancel,
  isLoading,
}: {
  title: string;
  upsell?: Upsell | undefined;
  isCopy?: boolean;
  onSave: (upsell: UpsellPayload, onInvalidField: OnInvalidField) => void;
  products: Product[];
  canOfferOtherSellersProducts: boolean;
  onCancel: () => void;
  isLoading: boolean;
}) => {
  const uid = React.useId();
  const [name, setName] = React.useState<{ value: string; error?: boolean }>({ value: upsell?.name ?? "" });
  const [offerText, setOfferText] = React.useState<{ value: string; error?: boolean }>({ value: upsell?.text ?? "" });
  const [offerDescription, setOfferDescription] = React.useState(upsell?.description ?? "");
  const [offerMatchingVersion, setOfferMatchingVersion] = React.useState(upsell?.offer_matching_version ?? false);
  const [paused, setPaused] = React.useState(upsell?.paused ?? false);

  const [cartItems, setCartItems] = React.useState<Record<string, ProductToAdd>>({});

  const [type, setType] = React.useState(
    upsell
      ? upsell.cross_sell
        ? upsell.replace_selected_products
          ? "replacement-cross-sell"
          : "cross-sell"
        : "upsell"
      : "cross-sell",
  );
  const isCrossSell = type === "cross-sell" || type === "replacement-cross-sell";

  const [discount, setDiscount] = React.useState<null | InputtedDiscount>(
    upsell?.discount && !upsell.affiliate_offer
      ? upsell.discount.type === "percent"
        ? { type: "percent", value: upsell.discount.percents }
        : { type: "cents", value: upsell.discount.cents }
      : null,
  );
  const savedDiscountCode = upsell?.affiliate_offer?.discount_code;
  const [discountCode, setDiscountCode] = React.useState<null | { value: string; error?: boolean | string }>(
    savedDiscountCode ? { value: savedDiscountCode } : null,
  );

  const ownProducts = products.filter(({ affiliate_offer }) => !affiliate_offer);

  const [selectedProductId, setSelectedProductId] = React.useState<{ value: null | string; error?: boolean }>({
    value: upsell && !upsell.cross_sell ? upsell.product.id : null,
  });
  const selectedOption = products.find(({ id }) => id === selectedProductId.value);
  const selectedCartItem = selectedProductId.value ? cartItems[selectedProductId.value] : null;
  const selectedProduct = selectedCartItem?.product;
  const [universal, setUniversal] = React.useState(upsell?.universal ?? false);
  React.useEffect(
    () => setSelectedProductIds((selectedProductIds) => ({ ...selectedProductIds, error: false })),
    [universal],
  );

  const [variants, setVariants] = React.useState<{ selectedVariantId: string; offeredVariantId: string }[]>(
    upsell?.upsell_variants.map(({ selected_variant, offered_variant }) => ({
      selectedVariantId: selected_variant.id,
      offeredVariantId: offered_variant.id,
    })) ?? [],
  );
  const setVariant = (selectedVariantId: string, offeredVariantId: string | null) =>
    setVariants((prevVariants) => {
      const newVariants = prevVariants.filter((variant) => variant.selectedVariantId !== selectedVariantId);
      return offeredVariantId ? [...newVariants, { selectedVariantId, offeredVariantId }] : newVariants;
    });

  const [selectedProductIds, setSelectedProductIds] = React.useState<{ value: string[]; error?: boolean }>({
    value: upsell?.cross_sell ? upsell.selected_products.map(({ id }) => id) : [],
  });
  const selectedOptions = products.filter(({ id }) => selectedProductIds.value.includes(id));
  const selectedProducts = selectedProductIds.value.flatMap((id) => cartItems[id] ?? []);

  const [offeredProductId, setOfferedProductId] = React.useState<{ value: null | string; error?: boolean | string }>({
    value: upsell?.cross_sell ? upsell.product.id : null,
  });

  const [productLookup, setProductLookup] = React.useState<{
    url: string;
    isLoading?: boolean;
    error?: string;
    result?: AffiliateProduct;
  }>({ url: "" });
  const latestProductLookup = React.useRef(0);
  const [requestedCommission, setRequestedCommission] = React.useState<{ value: number | null; error?: boolean }>({
    value: null,
  });
  const [askOwner, setAskOwner] = React.useState<{ value: boolean; error?: boolean }>({ value: false });
  const foundProduct = productLookup.result;

  // Once an affiliation ends, its product is missing from `products` but its upsell can still be edited.
  const unlistedAffiliatedProduct =
    upsell?.affiliate_offer && !products.some(({ id }) => id === upsell.product.id)
      ? { id: upsell.product.id, name: upsell.product.name, affiliate_offer: upsell.affiliate_offer }
      : null;
  const offeredCartItem = offeredProductId.value ? cartItems[offeredProductId.value] : null;
  const offeredProduct = offeredCartItem?.product;
  const isFindingProduct = isCrossSell && (!!productLookup.isLoading || (!!offeredProductId.value && !offeredProduct));
  const offeredOption =
    products.find(({ id }) => id === offeredProductId.value) ??
    foundProduct?.product ??
    (unlistedAffiliatedProduct?.id === offeredProductId.value ? unlistedAffiliatedProduct : null);
  const offerableProducts = [
    ...products.filter(({ native_type }) => native_type !== "call"),
    ...(unlistedAffiliatedProduct ? [unlistedAffiliatedProduct] : []),
  ].filter(({ id }) => id !== offeredProductId.value);
  const affiliateOffer = isCrossSell ? offeredOption?.affiliate_offer : undefined;
  const isSavedProduct = offeredProductId.value === upsell?.product.id;
  const savedOffer = isCrossSell && isSavedProduct && !foundProduct ? upsell.affiliate_offer : undefined;
  const refusal = savedOffer && isCopy ? getRefusal(savedOffer) : null;
  const hiddenReason = savedOffer && !refusal ? getHiddenReason(savedOffer) : null;
  const offeredProductMessage =
    refusal ??
    (typeof offeredProductId.error === "string" ? offeredProductId.error : null) ??
    (affiliateOffer && !foundProduct ? getCommissionMessage({ status: "active", ...affiliateOffer }) : null);
  const enteredDiscountCode = discountCode?.value.trim();

  const [offeredVariantId, setOfferedVariantId] = React.useState<{ value: null | string; error?: boolean }>({
    value: upsell?.cross_sell ? (upsell.product.variant?.id ?? null) : null,
  });
  const offeredVariant = offeredProduct?.options.find(({ id }) => id === offeredVariantId.value);

  const offerProduct = (productId: string | null) => {
    if (productId !== offeredProductId.value) {
      setOfferedVariantId({ value: null });
      setOfferMatchingVersion(false);
      setDiscountCode(null);
    }
    setOfferedProductId({ value: productId });
  };

  const resetProductLookup = (url: string) => {
    latestProductLookup.current += 1;
    setProductLookup({ url });
    setRequestedCommission({ value: null });
    setAskOwner({ value: false });
  };

  const findProduct = asyncVoid(async (url: string, reconfirm = false) => {
    if (!url.trim()) return;
    const lookup = ++latestProductLookup.current;
    setProductLookup({ url, isLoading: true });
    try {
      const result = await findAffiliateProduct(url.trim());
      if (lookup !== latestProductLookup.current) return;
      setProductLookup({ url, result });
      setCartItems((prev) => ({ ...prev, [result.product.id]: result.cart_item }));
      offerProduct(result.product.id);
      if (reconfirm && result.status === "available") {
        setAskOwner({ value: false, error: true });
        setRefusedSaves((count) => count + 1);
      }
    } catch (e) {
      assertResponseError(e);
      if (lookup === latestProductLookup.current) setProductLookup({ url, error: e.message });
    }
  });

  const needsRequest = isCrossSell && foundProduct?.status === "available";
  const proposesCommission = needsRequest && foundProduct.commission_percentage === null;
  const hasInvalidCommission =
    proposesCommission &&
    (requestedCommission.value === null ||
      requestedCommission.value < MIN_COMMISSION_PERCENTAGE ||
      requestedCommission.value > MAX_COMMISSION_PERCENTAGE);
  const hasUntickedRequest = needsRequest && !askOwner.value;

  const hasMissingDiscount = affiliateOffer ? enteredDiscountCode === "" : discount?.value === null;

  // A refused save moves to the first input to fix, which can be far from Save on a phone.
  const formRef = React.useRef<HTMLFormElement>(null);
  const [refusedSaves, setRefusedSaves] = React.useState(0);
  React.useEffect(() => {
    const input = formRef.current?.querySelector<HTMLInputElement>("[aria-invalid=true]");
    input?.scrollIntoView({ behavior: "smooth", block: "center" });
    input?.focus({ preventScroll: true });
  }, [refusedSaves]);

  // Says what is wrong with the first input to fix, because the form moves to it.
  const getRefusedSaveAlert = () => {
    const hasEmptyInputAbove =
      name.value === "" || offerText.value === "" || (!universal && selectedProductIds.value.length === 0);
    if (isCrossSell && !hasEmptyInputAbove) {
      if (productLookup.error) return "Please check the product URL.";
      if (hasInvalidCommission && requestedCommission.value !== null)
        return `Enter a commission between ${MIN_COMMISSION_PERCENTAGE}% and ${MAX_COMMISSION_PERCENTAGE}%.`;
    }
    return "Please complete all required fields.";
  };

  const handleSubmit = () => {
    if (
      name.value === "" ||
      offerText.value === "" ||
      hasMissingDiscount ||
      hasInvalidCommission ||
      hasUntickedRequest ||
      (isCrossSell &&
        ((!universal && selectedProductIds.value.length === 0) ||
          !offeredProduct ||
          (offeredProduct.options.length > 0 && offeredVariantId.value === null))) ||
      (!isCrossSell && selectedProductId.value === null)
    ) {
      setName((name) => ({ ...name, error: name.value === "" }));
      setOfferText((offerText) => ({ ...offerText, error: offerText.value === "" }));

      if (isCrossSell) {
        if (!universal)
          setSelectedProductIds((selectedProductIds) => ({
            ...selectedProductIds,
            error: selectedProductIds.value.length === 0,
          }));
        setOfferedProductId((offeredProductId) => ({
          ...offeredProductId,
          error: offeredProductId.value === null && !productLookup.error,
        }));
        setRequestedCommission((requestedCommission) => ({ ...requestedCommission, error: hasInvalidCommission }));
        setAskOwner((askOwner) => ({ ...askOwner, error: hasUntickedRequest }));
        if (offeredProduct && offeredProduct.options.length > 0)
          setOfferedVariantId((offeredVariantId) => ({ ...offeredVariantId, error: offeredVariantId.value === null }));
      } else {
        setSelectedProductId((selectedProductId) => ({
          ...selectedProductId,
          error: selectedProductId.value === null,
        }));
      }

      if (discount) setDiscount({ ...discount, error: discount.value === null });
      if (discountCode) setDiscountCode({ ...discountCode, error: enteredDiscountCode === "" });
      setRefusedSaves((count) => count + 1);
      showAlert(getRefusedSaveAlert(), "error");
      return;
    }

    const payload: UpsellPayload = {
      name: name.value,
      text: offerText.value,
      description: offerDescription,
      isCrossSell,
      replaceSelectedProducts: type === "replacement-cross-sell",
      universal,
      productId: (isCrossSell ? offeredProductId.value : selectedProductId.value) ?? "",
      variantId: isCrossSell ? offeredVariantId.value : null,
      offerCode: affiliateOffer
        ? enteredDiscountCode
          ? { code: enteredDiscountCode }
          : null
        : isCrossSell && discount?.value
          ? discount.type === "cents"
            ? { amount_cents: discount.value }
            : { amount_percentage: discount.value }
          : null,
      productIds: isCrossSell ? selectedProductIds.value : [],
      upsellVariants: !isCrossSell ? variants : [],
      offerMatchingVersion: isCrossSell && offerMatchingVersion && (offeredProduct?.options.length ?? 0) > 0,
      paused,
      affiliateRequest:
        isCrossSell && foundProduct && foundProduct.status !== "affiliated"
          ? {
              productUrl: productLookup.url.trim(),
              commissionPercentage: foundProduct.commission_percentage ?? requestedCommission.value,
            }
          : null,
    };
    const submittedLookup = latestProductLookup.current;
    onSave(payload, (field, error) => {
      if (field === "commission_percentage") {
        if (submittedLookup !== latestProductLookup.current) return;
        resetProductLookup(productLookup.url);
        setOfferedProductId({ value: null });
        findProduct(productLookup.url, true);
        return;
      }
      if (field === "offer_code") setDiscountCode((discountCode) => discountCode && { ...discountCode, error });
      else setOfferedProductId((offeredProductId) => ({ ...offeredProductId, error }));
      setRefusedSaves((count) => count + 1);
    });
  };

  const previewCartItem: CartItem = {
    ...((isCrossSell ? selectedProducts[0] : selectedCartItem) ?? PLACEHOLDER_CART_ITEM),
    quantity: 1,
    url_parameters: {},
    referrer: "",
    recommender_model_name: null,
    pay_in_installments: false,
  };

  const useLoadCartItem = (productId: string | null) => {
    React.useEffect(() => {
      if (!productId || cartItems[productId]) return;
      void getCartItem(productId).then(
        (cartItem) => setCartItems((prev) => ({ ...prev, [productId]: cartItem })),
        (e: unknown) => {
          assertResponseError(e);
          showAlert(e.message, "error");
        },
      );
    }, [productId]);
  };
  useLoadCartItem(selectedProductId.value);
  useLoadCartItem(offeredProductId.value);
  useLoadCartItem(selectedProductIds.value[0] ?? null);

  const headerRef = usePageHeaderOffset();
  const handlePausedChange = (evt: React.ChangeEvent<HTMLInputElement>) => setPaused(evt.target.value === "true");

  return (
    <>
      <PageHeader
        ref={headerRef}
        className="sticky top-0 z-10 bg-body"
        title={title}
        actions={
          <>
            <Button onClick={onCancel} disabled={isLoading}>
              <XSquare className="size-5" />
              Cancel
            </Button>
            <Button type="submit" color="accent" onClick={handleSubmit} disabled={isLoading || isFindingProduct}>
              {isLoading ? "Saving..." : "Save"}
            </Button>
          </>
        }
      />
      <WithPreviewSidebar className="flex-1">
        <form ref={formRef}>
          <section className="grid gap-8 p-4! md:p-8!">
            <p>
              When a customer clicks "Pay", offer a version upgrade or another product with or without a discount.{" "}
              <a href="/help/article/331-creating-upsells" target="_blank" rel="noreferrer">
                Learn more
              </a>
            </p>
            <Fieldset state={name.error ? "danger" : undefined}>
              <FieldsetTitle>
                <Label htmlFor={`${uid}name`}>Name</Label>
              </FieldsetTitle>
              <Input
                type="text"
                id={`${uid}name`}
                placeholder="Complete course upsell"
                value={name.value}
                onChange={(evt) => setName({ value: evt.target.value })}
                aria-invalid={name.error}
              />
            </Fieldset>
            <Fieldset state={offerText.error ? "danger" : undefined}>
              <FieldsetTitle>
                <Label htmlFor={`${uid}offerText`}>Offer text</Label>
              </FieldsetTitle>
              <Input
                type="text"
                id={`${uid}offerText`}
                placeholder="Enhance your learning experience"
                value={offerText.value}
                onChange={(evt) => setOfferText({ value: evt.target.value })}
                aria-invalid={offerText.error}
              />
            </Fieldset>
            <Fieldset>
              <FieldsetTitle>
                <Label htmlFor={`${uid}offerDescription`}>Offer description</Label>
              </FieldsetTitle>
              <Textarea
                id={`${uid}offerDescription`}
                placeholder="You'll enjoy a range of exclusive features, including..."
                value={offerDescription}
                onChange={(evt) => setOfferDescription(evt.target.value)}
              />
            </Fieldset>
            <Fieldset>
              <FieldsetTitle>Status</FieldsetTitle>
              <Label>
                <Radio name="paused" value="false" checked={!paused} onChange={handlePausedChange} />
                Live
              </Label>
              <Label>
                <Radio name="paused" value="true" checked={paused} onChange={handlePausedChange} />
                Paused
              </Label>
              <FieldsetDescription>Paused upsells will not appear at checkout.</FieldsetDescription>
              {!paused && hiddenReason ? (
                <FieldsetDescription className="text-foreground">{hiddenReason}</FieldsetDescription>
              ) : null}
            </Fieldset>
            <Fieldset>
              <FieldsetTitle>Type of offer</FieldsetTitle>
              <Label>
                <Radio
                  checked={type === "cross-sell"}
                  name={`${uid}-offer_type`}
                  onChange={(evt) => {
                    if (evt.target.checked) setType("cross-sell");
                  }}
                />
                Add another product to the cart
              </Label>
              <Label>
                <Radio
                  checked={type === "replacement-cross-sell"}
                  name={`${uid}-offer_type`}
                  onChange={(evt) => {
                    if (evt.target.checked) setType("replacement-cross-sell");
                  }}
                />
                Replace the selected products with another product
              </Label>
              <Label>
                <Radio
                  checked={type === "upsell"}
                  name={`${uid}-offer_type`}
                  onChange={(evt) => {
                    if (evt.target.checked) setType("upsell");
                  }}
                />
                Replace the version selected with another version of the same product
              </Label>
            </Fieldset>
            {isCrossSell ? (
              <>
                <Fieldset state={selectedProductIds.error ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}selectedProducts`}>Apply to these products</Label>
                  </FieldsetTitle>
                  <Select
                    inputId={`${uid}selectedProducts`}
                    instanceId={`${uid}selectedProducts`}
                    options={ownProducts
                      .filter(({ id }) => id !== offeredProductId.value)
                      .map(({ id, name: label }) => ({ id, label }))}
                    value={selectedOptions.map(({ id, name }) => ({ id, label: name }))}
                    onChange={(selectedOptions) =>
                      setSelectedProductIds({ value: selectedOptions.map(({ id }) => id) })
                    }
                    isDisabled={universal}
                    isMulti
                    isClearable
                    aria-invalid={selectedProductIds.error}
                  />
                  <Label>
                    <Checkbox checked={universal} onChange={(evt) => setUniversal(evt.target.checked)} />
                    All products
                  </Label>
                </Fieldset>
                <Fieldset state={offeredProductId.error ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}offeredProduct`}>Product to offer</Label>
                  </FieldsetTitle>
                  <Select
                    inputId={`${uid}offeredProduct`}
                    instanceId={`${uid}offeredProduct`}
                    options={offerableProducts.map(formatProductOption)}
                    value={offeredOption ? formatProductOption(offeredOption) : null}
                    onChange={(selectedOption) => {
                      resetProductLookup("");
                      offerProduct(selectedOption?.id ?? null);
                    }}
                    isMulti={false}
                    isClearable
                    aria-invalid={!!offeredProductId.error}
                    aria-errormessage={offeredProductMessage ? `${uid}offeredProductMessage` : undefined}
                  />
                  {offeredProductMessage ? (
                    <FieldsetDescription id={`${uid}offeredProductMessage`}>
                      {offeredProductMessage}
                    </FieldsetDescription>
                  ) : null}
                </Fieldset>
                {canOfferOtherSellersProducts ? (
                  <Fieldset state={productLookup.error ? "danger" : undefined}>
                    <FieldsetTitle>Upsell someone else's product and earn a commission</FieldsetTitle>
                    <Label htmlFor={`${uid}productUrl`}>Product URL</Label>
                    <Input
                      type="url"
                      id={`${uid}productUrl`}
                      placeholder="https://seller.gumroad.com/l/product"
                      value={productLookup.url}
                      onChange={(evt) => {
                        const url = evt.target.value;
                        resetProductLookup(url);
                        offerProduct(null);
                        if (evt.nativeEvent instanceof InputEvent && evt.nativeEvent.inputType === "insertFromPaste")
                          findProduct(url);
                      }}
                      onBlur={() => {
                        if (!productLookup.isLoading && !productLookup.error && !foundProduct)
                          findProduct(productLookup.url);
                      }}
                      onKeyDown={(evt) => {
                        if (evt.key !== "Enter") return;
                        evt.preventDefault();
                        if (!productLookup.isLoading && !foundProduct) findProduct(productLookup.url);
                      }}
                      aria-invalid={!!productLookup.error}
                      aria-describedby={`${uid}productUrlDescription`}
                    />
                    <FieldsetDescription id={`${uid}productUrlDescription`} aria-live="polite">
                      {productLookup.error ??
                        (productLookup.isLoading ? (
                          "Looking for the product..."
                        ) : foundProduct ? (
                          <>
                            <b>{foundProduct.product.name}</b> by {foundProduct.product.affiliate_offer.seller_name}.{" "}
                            {getFoundProductMessage(foundProduct)}
                          </>
                        ) : (
                          "Paste the link to another seller's product page instead of choosing one above."
                        ))}
                    </FieldsetDescription>
                    {needsRequest ? (
                      <Dropdown className="gap-4">
                        {proposesCommission ? (
                          <Fieldset state={requestedCommission.error ? "danger" : undefined}>
                            <FieldsetTitle>
                              <Label htmlFor={`${uid}commission`}>Your commission</Label>
                            </FieldsetTitle>
                            <InputGroup>
                              <NumberInput
                                value={requestedCommission.value}
                                onChange={(value) => setRequestedCommission({ value })}
                              >
                                {(inputProps) => (
                                  <Input
                                    type="text"
                                    id={`${uid}commission`}
                                    autoComplete="off"
                                    aria-invalid={requestedCommission.error}
                                    aria-describedby={`${uid}commissionDescription`}
                                    {...inputProps}
                                  />
                                )}
                              </NumberInput>
                              <Pill className="-mr-2 shrink-0">%</Pill>
                            </InputGroup>
                            <FieldsetDescription id={`${uid}commissionDescription`}>
                              Choose the share of each sale to ask for, from {MIN_COMMISSION_PERCENTAGE}% to{" "}
                              {MAX_COMMISSION_PERCENTAGE}%.
                            </FieldsetDescription>
                          </Fieldset>
                        ) : null}
                        <Fieldset state={askOwner.error ? "danger" : undefined}>
                          <Label>
                            <Checkbox
                              checked={askOwner.value}
                              onChange={(evt) => setAskOwner({ value: evt.target.checked })}
                              aria-invalid={askOwner.error}
                              aria-describedby={`${uid}askOwnerError ${uid}askOwnerDescription`}
                            />
                            Ask {foundProduct.product.affiliate_offer.seller_name} to make me an affiliate for this
                            product
                          </Label>
                          {askOwner.error ? (
                            <FieldsetDescription id={`${uid}askOwnerError`}>
                              Check this box to offer this product.
                            </FieldsetDescription>
                          ) : null}
                          <FieldsetDescription id={`${uid}askOwnerDescription`} className="text-foreground">
                            When you save, we'll send them your name and email address with the request. The upsell will
                            appear at checkout once they approve it.
                          </FieldsetDescription>
                        </Fieldset>
                      </Dropdown>
                    ) : null}
                  </Fieldset>
                ) : null}
                {offeredProduct && offeredProduct.options.length > 0 ? (
                  <Fieldset state={offeredVariantId.error ? "danger" : undefined}>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}offeredVariant`}>Version to offer</Label>
                    </FieldsetTitle>
                    <Select
                      inputId={`${uid}offeredVariant`}
                      instanceId={`${uid}offeredVariant`}
                      options={offeredProduct.options.map(({ id, name }) => ({ label: name, id }))}
                      value={offeredVariant ? { id: offeredVariant.id, label: offeredVariant.name } : null}
                      onChange={(selectedOption) => setOfferedVariantId({ value: selectedOption?.id ?? null })}
                      isMulti={false}
                      isClearable
                      aria-invalid={offeredVariantId.error}
                    />
                  </Fieldset>
                ) : null}
                {offeredProduct && offeredProduct.options.length > 0 ? (
                  <Fieldset>
                    <Switch
                      checked={offerMatchingVersion}
                      onChange={(evt) => setOfferMatchingVersion(evt.target.checked)}
                      label="Offer the version the buyer selected"
                    />
                    <FieldsetDescription>
                      Uses the offered product's version with the same name; falls back to the version above when the
                      names differ.
                    </FieldsetDescription>
                  </Fieldset>
                ) : null}
                <Fieldset>
                  <FieldsetTitle>Settings</FieldsetTitle>
                  <Details open={affiliateOffer ? !!discountCode : !!discount}>
                    <DetailsToggle chevronPosition="none" className="mb-0">
                      <Switch
                        checked={affiliateOffer ? !!discountCode : !!discount}
                        onChange={(evt) => {
                          if (affiliateOffer) setDiscountCode(evt.target.checked ? { value: "" } : null);
                          else setDiscount(evt.target.checked ? { type: "percent", value: 0 } : null);
                        }}
                        label={
                          affiliateOffer
                            ? `Add a discount code from ${affiliateOffer.seller_name}`
                            : "Add discount to the offered product"
                        }
                      />
                    </DetailsToggle>
                    {affiliateOffer ? (
                      discountCode ? (
                        <Dropdown>
                          <Fieldset state={discountCode.error ? "danger" : undefined}>
                            <FieldsetTitle>
                              <Label htmlFor={`${uid}discountCode`}>Discount code</Label>
                            </FieldsetTitle>
                            <Input
                              type="text"
                              id={`${uid}discountCode`}
                              value={discountCode.value}
                              onChange={(evt) => setDiscountCode({ value: evt.target.value })}
                              aria-invalid={!!discountCode.error}
                              aria-describedby={`${uid}discountCodeDescription`}
                            />
                            <FieldsetDescription id={`${uid}discountCodeDescription`}>
                              {typeof discountCode.error === "string"
                                ? discountCode.error
                                : `Ask ${affiliateOffer.seller_name} for a code with no minimum purchase or other conditions.`}
                            </FieldsetDescription>
                          </Fieldset>
                        </Dropdown>
                      ) : null
                    ) : discount ? (
                      <Dropdown>
                        <DiscountInput discount={discount} setDiscount={setDiscount} currencyCode="usd" />
                      </Dropdown>
                    ) : null}
                  </Details>
                </Fieldset>
              </>
            ) : (
              <>
                <Fieldset state={selectedProductId.error ? "danger" : undefined}>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}selectedProduct`}>Apply to this product</Label>
                  </FieldsetTitle>
                  <Select
                    inputId={`${uid}selectedProduct`}
                    instanceId={`${uid}selectedProduct`}
                    options={ownProducts
                      .filter(({ has_multiple_versions }) => has_multiple_versions)
                      .map(({ id, name: label }) => ({ id, label }))}
                    value={selectedOption ? { label: selectedOption.name, id: selectedOption.id } : null}
                    onChange={(newOption) => {
                      if (newOption?.id !== selectedProductId.value) setVariants([]);
                      setSelectedProductId({ value: newOption?.id ?? null });
                    }}
                    isMulti={false}
                    isClearable
                    aria-invalid={selectedProductId.error}
                  />
                </Fieldset>
                {selectedProduct ? (
                  <div
                    // On a phone each version is above the one to offer for it, and so are the two headings.
                    className="grid grid-cols-[auto_1fr] items-center gap-2 sm:grid-cols-[1fr_auto_1fr]"
                    aria-label="Upsell versions"
                  >
                    <b className="max-sm:col-span-2">Version selected</b>
                    <div />
                    <b>Version to offer</b>
                    {selectedProduct.options.map((option) => {
                      const selectedOption = selectedProduct.options.find(
                        ({ id }) =>
                          id ===
                          variants.find(({ selectedVariantId }) => option.id === selectedVariantId)?.offeredVariantId,
                      );
                      return (
                        <React.Fragment key={option.id}>
                          <InputGroup className="max-sm:col-span-2 max-sm:mt-4 max-sm:py-2">{option.name}</InputGroup>
                          <ArrowRightCircle className="size-5" />
                          <Select
                            options={selectedProduct.options.flatMap(({ id, name: label }) =>
                              id !== option.id ? { id, label } : [],
                            )}
                            onChange={(newOption) => setVariant(option.id, newOption?.id ?? null)}
                            value={selectedOption ? { label: selectedOption.name, id: selectedOption.id } : null}
                            aria-label={`Version to offer for ${option.name}`}
                            isMulti={false}
                            isClearable
                          />
                        </React.Fragment>
                      );
                    })}
                  </div>
                ) : null}
              </>
            )}
          </section>
        </form>
        <CheckoutPreview cartItem={previewCartItem}>
          <Modal open modal={false} usePortal={false} title={offerText.value}>
            {isCrossSell ? (
              <CrossSellModal
                crossSell={{
                  id: "",
                  position: null,
                  replace_selected_products: type === "replacement-cross-sell",
                  text: offerText.value,
                  description: offerDescription,
                  offered_product: {
                    ...(offeredCartItem ?? PLACEHOLDER_CART_ITEM),
                    option_id: offeredVariantId.value ?? previewCartItem.option_id,
                    price: offeredCartItem
                      ? applySelection(offeredCartItem.product, null, {
                          rent: !!offeredCartItem.product.rental?.rent_only,
                          optionId: offeredVariantId.value,
                          price: { error: false, value: null },
                          quantity: 1,
                          recurrence: offeredCartItem.recurrence,
                          callStartTime: null,
                          payInInstallments: false,
                        }).priceCents
                      : 0,
                    accepted_offer: null,
                  },
                  offered_product_cross_sell_ids: [],
                  discount: affiliateOffer
                    ? isSavedProduct && enteredDiscountCode && enteredDiscountCode === savedDiscountCode
                      ? upsell.discount
                      : null
                    : discount?.value
                      ? {
                          ...(discount.type === "percent"
                            ? { type: "percent", percents: discount.value }
                            : { type: "fixed", cents: discount.value }),
                          product_ids: null,
                          minimum_quantity: null,
                          expires_at: null,
                          duration_in_billing_cycles: null,
                          minimum_amount_cents: null,
                        }
                      : null,
                  ratings: null,
                }}
                accept={() => {}}
                decline={() => {}}
                cart={{
                  items: [previewCartItem],
                  discountCodes: [],
                }}
              />
            ) : (
              <UpsellModal
                upsell={{
                  id: "",
                  position: null,
                  text: offerText.value,
                  description: offerDescription,
                  offeredOption: selectedProduct?.options.find(({ id }) =>
                    variants.some(({ offeredVariantId }) => offeredVariantId === id),
                  ) ?? {
                    id: "",
                    name: "",
                    quantity_left: null,
                    description: "",
                    price_difference_cents: 0,
                    recurrence_price_values: null,
                    is_pwyw: false,
                    duration_in_minutes: null,
                  },
                  item: previewCartItem,
                }}
                cart={{
                  items: [previewCartItem],
                  discountCodes: [],
                }}
                accept={() => {}}
                decline={() => {}}
              />
            )}
          </Modal>
        </CheckoutPreview>
      </WithPreviewSidebar>
    </>
  );
};

export default UpsellsPage;
