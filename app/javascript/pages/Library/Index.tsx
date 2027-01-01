import {
  Archive,
  ArrowLeftRight,
  DotsHorizontalRounded,
  FileCode,
  Image as ImageIcon,
  Search,
  Trash,
} from "@boxicons/react";
import { router, usePage } from "@inertiajs/react";
import * as React from "react";

import { deletePurchasedProduct, setPurchaseArchived } from "$app/data/library";
import { bundleArchiveFailedMessage, getFolderArchiveDownloadUrl } from "$app/data/products";
import { AssetPreview, ProductNativeType } from "$app/parsers/product";
import { assertDefined } from "$app/utils/assert";
import { cast } from "$app/utils/cast";
import { classNames } from "$app/utils/classNames";
import { asyncVoid } from "$app/utils/promise";
import { purchaseConfirmationMessage } from "$app/utils/purchaseConfirmation";
import { assertResponseError } from "$app/utils/request";
import { SellerAnalyticsProps, trackSellerPurchaseEvent } from "$app/utils/user_analytics";

import { Button } from "$app/components/Button";
import { useDiscoverUrl } from "$app/components/DomainSettings";
import { startZipDownload, ZipDownloadTray } from "$app/components/Download/ZipDownloads";
import { HeaderNavContext } from "$app/components/HeaderNavContext";
import { BulkDownloadBar } from "$app/components/Library/BulkDownload";
import { Layout } from "$app/components/Library/Layout";
import { OpenFilesAction } from "$app/components/Library/OpenFilesAction";
import { PendingTransferAlert } from "$app/components/Library/PendingTransferAlert";
import { PurchaseConfirmationAlert } from "$app/components/Library/PurchaseConfirmationAlert";
import { TransferModal, type PendingTransfer } from "$app/components/Library/TransferModal";
import { Modal } from "$app/components/Modal";
import { useRegisterPageSearch } from "$app/components/PageSearch";
import { Pagination } from "$app/components/Pagination";
import { Popover, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { AuthorByline } from "$app/components/Product/AuthorByline";
import { Covers } from "$app/components/Product/Covers";
import { Thumbnail } from "$app/components/Product/Thumbnail";
import { Select } from "$app/components/Select";
import { showAlert } from "$app/components/server-components/Alert";
import { Alert } from "$app/components/ui/Alert";
import { CardContent, Card as UICard } from "$app/components/ui/Card";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { InputGroup } from "$app/components/ui/InputGroup";
import { Label } from "$app/components/ui/Label";
import { LinkButton } from "$app/components/ui/LinkButton";
import { Menu, MenuItem } from "$app/components/ui/Menu";
import { Placeholder, PlaceholderImage } from "$app/components/ui/Placeholder";
import { ProductCard, ProductCardFigure, ProductCardFooter, ProductCardHeader } from "$app/components/ui/ProductCard";
import { ProductCardGrid } from "$app/components/ui/ProductCardGrid";
import { Select as FormSelect } from "$app/components/ui/Select";
import { StretchedLink } from "$app/components/ui/StretchedLink";
import { useAddThirdPartyAnalytics } from "$app/components/useAddThirdPartyAnalytics";
import { useIsAboveBreakpoint } from "$app/components/useIsAboveBreakpoint";
import { useOriginalLocation } from "$app/components/useOriginalLocation";
import { useRunOnce } from "$app/components/useRunOnce";

import placeholder from "$assets/images/placeholders/library.png";

export type Result = {
  product: {
    name: string;
    creator: { name: string; profile_url: string; avatar_url: string | null } | null;
    thumbnail_url: string | null;
    preview_images: AssetPreview[];
    native_type: ProductNativeType;
  };
  purchase: {
    id: string;
    is_archived: boolean;
    download_url: string | null;
    variants: string | null;
    subscription?: { status_label: string; manage_label: string; manage_url: string | null };
  };
};

const PreviewGallery = ({ name, images }: { name: string; images: AssetPreview[] }) => {
  const [open, setOpen] = React.useState(false);
  const [activeId, setActiveId] = React.useState<string | null>(null);
  const triggerRef = React.useRef<HTMLButtonElement>(null);

  return (
    <>
      <Button
        ref={triggerRef}
        size="sm"
        color="filled"
        className="absolute right-2 bottom-2 z-10"
        aria-label={`View ${images.length} ${images.length === 1 ? "image" : "images"} for ${name}`}
        onClick={() => setOpen(true)}
      >
        <ImageIcon className="size-4" />
        {images.length}
      </Button>
      <Modal
        open={open}
        onClose={() => setOpen(false)}
        // Modal has no Dialog.Trigger, so Radix would drop focus to the body on close.
        onCloseAutoFocus={(event) => {
          event.preventDefault();
          triggerRef.current?.focus();
        }}
        title={name}
        className="w-full max-w-4xl"
      >
        <Covers
          covers={images}
          activeCoverId={activeId}
          setActiveCoverId={setActiveId}
          productName={name}
          // The dialog is a flex column and the figure is overflow-hidden, so without shrink-0 it shrinks to the
          // dialog's max height and crops the cover instead of letting the dialog scroll.
          className="shrink-0 rounded"
        />
      </Modal>
    </>
  );
};

const productNameWithVariants = ({ product, purchase }: Result) =>
  purchase.variants ? `${product.name} - ${purchase.variants}` : product.name;

export const Card = ({
  result,
  canTransfer,
  onArchive,
  onDelete,
  onTransfer,
  selection,
  openFilesAction = false,
}: {
  result: Result;
  canTransfer: boolean;
  onArchive: () => void;
  onDelete: (confirm?: boolean) => void;
  onTransfer: (returnFocusTo: HTMLElement | null) => void;
  selection?: { selected: boolean; onToggle: () => void } | undefined;
  openFilesAction?: boolean;
}) => {
  const { product, purchase } = result;
  const [isPopoverOpen, setIsPopoverOpen] = React.useState(false);
  const menuTriggerRef = React.useRef<HTMLButtonElement>(null);
  const openingTransferRef = React.useRef(false);
  // These ids stand for a subscription with no Library purchase behind it, so there is nothing to move.
  const isTransferable = canTransfer && !purchase.id.startsWith("subscription:");

  const toggleArchived = asyncVoid(async () => {
    const data = { purchase_id: result.purchase.id, is_archived: !result.purchase.is_archived };
    try {
      await setPurchaseArchived(data);
      onArchive();
      showAlert(result.purchase.is_archived ? "Product unarchived!" : "Product archived!", "success");
      setIsPopoverOpen(false);
    } catch (e) {
      assertResponseError(e);
      showAlert("Something went wrong.", "error");
    }
  });

  const name = productNameWithVariants(result);

  return (
    <ProductCard>
      <ProductCardFigure className="relative">
        <Thumbnail url={product.thumbnail_url} nativeType={product.native_type} />
        {product.preview_images.length > 0 ? <PreviewGallery name={name} images={product.preview_images} /> : null}
        {selection && purchase.download_url ? (
          <Checkbox
            wrapperClassName="!absolute top-2 left-2 z-10"
            className="before:absolute before:-inset-2 before:content-['']"
            aria-label={`Select ${name}`}
            checked={selection.selected}
            onChange={selection.onToggle}
          />
        ) : null}
      </ProductCardFigure>
      <ProductCardHeader>
        {purchase.download_url ? (
          <StretchedLink href={purchase.download_url} aria-label={name}>
            <h3 itemProp="name">{name}</h3>
          </StretchedLink>
        ) : (
          <h3 itemProp="name">{name}</h3>
        )}
        {purchase.subscription ? (
          // Archive and Remove only tidy the Library; this card stays here while it bills, so the
          // useful action is managing the subscription itself, when it can still be managed. It
          // sits under the status it acts on, which leaves the footer to the creator byline.
          <div className="flex flex-col gap-1 text-sm">
            <p className="text-muted">{purchase.subscription.status_label}</p>
            {purchase.subscription.manage_url ? (
              // The rest of the card is the download link, so the padding/negative-margin pair makes this
              // target 24px tall without moving its text.
              <a
                href={purchase.subscription.manage_url}
                className="relative -my-0.5 self-start py-0.5"
                aria-label={`${purchase.subscription.manage_label} for ${name}`}
              >
                {purchase.subscription.manage_label}
              </a>
            ) : null}
          </div>
        ) : null}
      </ProductCardHeader>
      <ProductCardFooter>
        <div className="flex-1 p-4">
          {product.creator ? (
            <AuthorByline
              name={product.creator.name}
              profileUrl={product.creator.profile_url}
              avatarUrl={product.creator.avatar_url ?? undefined}
            />
          ) : null}
        </div>
        {purchase.subscription && !isTransferable ? null : (
          <div>
            <Popover open={isPopoverOpen} onOpenChange={setIsPopoverOpen}>
              <PopoverTrigger ref={menuTriggerRef} aria-label="Open product action menu" className="relative p-4">
                <DotsHorizontalRounded className="size-5" />
              </PopoverTrigger>
              <PopoverContent
                className="border-0 p-0 shadow-none"
                usePortal
                onCloseAutoFocus={(event) => {
                  // The menu would pull focus back to its trigger after the transfer modal has taken it.
                  if (openingTransferRef.current) event.preventDefault();
                  openingTransferRef.current = false;
                }}
              >
                <Menu>
                  {purchase.subscription ? null : (
                    <MenuItem onClick={toggleArchived}>
                      <Archive className="size-5" />
                      {purchase.is_archived ? "Unarchive" : "Archive"}
                    </MenuItem>
                  )}
                  {isTransferable ? (
                    <MenuItem
                      asChild
                      onClick={() => {
                        openingTransferRef.current = true;
                        setIsPopoverOpen(false);
                        onTransfer(menuTriggerRef.current);
                      }}
                    >
                      <button type="button" className="w-full [font:inherit]">
                        <ArrowLeftRight className="size-5" />
                        Transfer
                      </button>
                    </MenuItem>
                  ) : null}
                  {purchase.subscription ? null : (
                    <MenuItem variant="danger" onClick={() => onDelete()}>
                      <Trash className="size-5" />
                      Remove from library
                    </MenuItem>
                  )}
                </Menu>
              </PopoverContent>
            </Popover>
          </div>
        )}
      </ProductCardFooter>
      {openFilesAction && purchase.download_url ? <OpenFilesAction /> : null}
    </ProductCard>
  );
};

export const DeleteProductModal = ({
  deleting,
  onCancel,
  onDelete,
}: {
  deleting: Result | null;
  onCancel: () => void;
  onDelete: (deleted: Result) => void;
}) => {
  const deletePurchase = asyncVoid(async (result: Result) => {
    try {
      await deletePurchasedProduct({ purchase_id: result.purchase.id });
      onDelete(result);
      showAlert("Removed from your library!", "success");
    } catch (e) {
      assertResponseError(e);
      showAlert("Something went wrong.", "error");
    }
  });

  return (
    <Modal
      open={!!deleting}
      onClose={onCancel}
      title="Remove from library"
      footer={
        <>
          <Button onClick={onCancel}>Cancel</Button>
          <Button color="danger" onClick={() => deletePurchase(assertDefined(deleting, "Invalid state"))}>
            Confirm
          </Button>
        </>
      }
    >
      <h4>Remove {deleting?.product.name ?? ""} from your library?</h4>
      <p>
        You keep access through your original download link, and our support team can put the card back if you change
        your mind.
      </p>
    </Modal>
  );
};

export type SearchParams = {
  sort: "recently_updated" | "purchase_date";
  query: string;
  creators: string[];
  bundles: string[];
  show_archived_only: boolean;
  subscriptions_only: boolean;
};

type Props = {
  results: Result[];
  pagination: { page: number; pages: number; from: number; to: number; count: number };
  creators: { id: string; name: string; count: number }[];
  bundles: { id: string; label: string }[];
  bundle_downloads: {
    id: string;
    label: string;
    download_url: string | null;
    // Set when the ZIP is not ready but can be built: clicking starts the build and polls this.
    zip_status_url: string | null;
    zip_unavailable_reason: "too_large" | "failed" | null;
    omits_granted_files: boolean;
  }[];
  archived_count: number;
  unarchived_count: number;
  search: SearchParams;
  can_transfer: boolean;
  pending_transfer: PendingTransfer | null;
  purchase_analytics: Record<string, SellerAnalyticsProps>;
  receipt_purchases: {
    id: string;
    email: string;
    free: boolean;
    seller_id: string;
    seller_name: string;
    permalink: string;
    has_third_party_analytics: boolean;
  }[];
  bulk_download?: { max_purchases: number } | null;
  open_files_action?: boolean;
};

export default function LibraryPage() {
  const {
    results,
    pagination,
    creators,
    bundles,
    bundle_downloads: bundleDownloads,
    archived_count: archivedCount,
    unarchived_count: unarchivedCount,
    search,
    can_transfer: canTransfer,
    pending_transfer: pendingTransfer,
    purchase_analytics,
    receipt_purchases,
    bulk_download,
    open_files_action: openFilesAction = false,
  } = cast<Props>(usePage().props);

  const discoverUrl = useDiscoverUrl();
  const [enteredQuery, setEnteredQuery] = React.useState(search.query);
  // Back/forward navigation swaps props without remounting; realign the input with the
  // committed query so a stale draft doesn't survive the history jump.
  const [prevQuery, setPrevQuery] = React.useState(search.query);
  if (search.query !== prevQuery) {
    setPrevQuery(search.query);
    setEnteredQuery(search.query);
  }

  // Two quick filter clicks would otherwise both build on the props of the page they were
  // clicked from, so the second visit silently reverts the first. Base each navigation and
  // every control's rendered state on the last requested params until that request settles
  // — a ref would fix the request but leave the checkboxes showing stale state, and the
  // toggles derive their next value from what is rendered.
  const [pendingSearch, setPendingSearch] = React.useState<SearchParams | null>(null);
  const activeSearch = pendingSearch ?? search;
  // Counts only the visits navigate() started. An interrupted filter visit must keep the
  // optimistic state when a newer filter click displaced it, but drop it when something
  // else did — router.reload() from an archive/delete also interrupts, and echoes the old
  // search, so trusting the interrupted flag alone would strand the controls permanently.
  const inFlightNavigations = React.useRef(0);

  const navigate = ({ page, ...updates }: Partial<SearchParams> & { page?: number }) => {
    const next = { ...activeSearch, ...updates };
    setPendingSearch(next);
    const data: Record<string, string> = { sort: next.sort };
    if (next.query) data.query = next.query;
    if (next.creators.length > 0) data.creators = next.creators.join(",");
    if (next.bundles.length > 0) data.bundles = next.bundles.join(",");
    if (next.show_archived_only) data.show_archived_only = "true";
    if (next.subscriptions_only) data.subscriptions_only = "true";
    if (page !== undefined && page > 1) data.page = page.toString();
    inFlightNavigations.current += 1;
    router.get(Routes.library_path(), data, {
      preserveState: true,
      preserveScroll: page === undefined,
      onFinish: () => {
        inFlightNavigations.current -= 1;
        // The last navigation to settle hands the controls back to the server's props,
        // whether it succeeded, failed or was displaced by a reload.
        if (inFlightNavigations.current === 0) setPendingSearch(null);
      },
    });
  };

  // Unarchiving the only archived purchase leaves the archived tab empty, so drop back to
  // the main library, like the pre-pagination page did.
  const refreshAfterArchiveChange = () => {
    if (search.show_archived_only && archivedCount === 1) {
      navigate({ show_archived_only: false });
    } else {
      router.reload();
    }
  };

  const isDesktop = useIsAboveBreakpoint("lg");
  const [mobileFiltersExpanded, setMobileFiltersExpanded] = React.useState(false);
  const [showingAllCreators, setShowingAllCreators] = React.useState(false);
  // On the Subscriptions tab the server counts every ongoing subscription as unarchived.
  const isLibraryEmpty = archivedCount + unarchivedCount === 0;
  const showArchivedNotice = !isLibraryEmpty && !search.show_archived_only && unarchivedCount === 0;
  const hasParams =
    activeSearch.show_archived_only ||
    activeSearch.query !== "" ||
    activeSearch.creators.length > 0 ||
    activeSearch.bundles.length > 0;
  const [deleting, setDeleting] = React.useState<Result | null>(null);
  const [transferring, setTransferring] = React.useState<{
    result: Result;
    returnFocusTo: HTMLElement | null;
  } | null>(null);

  // Kept across pages and filters, so a buyer can collect products from several of them.
  const [selected, setSelected] = React.useState<ReadonlySet<string>>(() => new Set());
  const toggleSelected = (id: string) =>
    setSelected((current) => {
      const next = new Set(current);
      if (!next.delete(id)) next.add(id);
      return next;
    });
  const unselect = (id: string) =>
    setSelected((current) => new Set([...current].filter((selectedId) => selectedId !== id)));

  const sortUid = React.useId();
  const bundlesUid = React.useId();

  const creatorsSortedByName = React.useMemo(
    () =>
      // Alphabetical order makes a long creator list scannable — buyers with large
      // libraries look for a specific creator by name, not by how many products they
      // own from them (see gumroad-private#1177).
      [...creators].sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: "base" })),
    [creators],
  );

  const deletePurchase = asyncVoid(async (result: Result) => {
    try {
      await deletePurchasedProduct({ purchase_id: result.purchase.id });
      unselect(result.purchase.id);
      router.reload();
      showAlert("Removed from your library!", "success");
    } catch (e) {
      assertResponseError(e);
      showAlert("Something went wrong.", "error");
    }
  });

  const [confirmation, setConfirmation] = React.useState<string | null>(null);

  const url = new URL(useOriginalLocation());
  const addThirdPartyAnalytics = useAddThirdPartyAnalytics();
  useRunOnce(() => {
    const purchaseIds = [
      ...new Set([...url.searchParams.getAll("purchase_id[]"), ...url.searchParams.getAll("purchase_id")]),
    ];
    if (purchaseIds.length === 0) return;

    url.searchParams.delete("purchase_id[]");
    url.searchParams.delete("purchase_id");
    router.replace({ url: url.pathname + url.search, preserveState: true, preserveScroll: true });

    const firstPurchase = receipt_purchases.find((purchase) => purchase.id === purchaseIds[0]);
    if (firstPurchase?.email) {
      const purchases = receipt_purchases.filter((purchase) => purchaseIds.includes(purchase.id));
      const sellerIds = new Set(purchases.map((purchase) => purchase.seller_id));
      const message = purchaseConfirmationMessage({
        free: purchases.every((purchase) => purchase.free),
        sellerName: sellerIds.size === 1 ? firstPurchase.seller_name : null,
        email: firstPurchase.email,
      });
      if (openFilesAction) setConfirmation(message);
      else showAlert(message, "success");
    }

    for (const purchaseId of purchaseIds) {
      const analytics = purchase_analytics[purchaseId];
      if (analytics) trackSellerPurchaseEvent(analytics);

      const receiptPurchase = receipt_purchases.find((purchase) => purchase.id === purchaseId);
      if (receiptPurchase?.has_third_party_analytics)
        addThirdPartyAnalytics({
          permalink: receiptPurchase.permalink,
          location: "receipt",
          purchaseId,
        });
    }
  });

  const commitQuery = () => {
    if (enteredQuery !== activeSearch.query) navigate({ query: enteredQuery });
  };

  const handleSearchKeyDown = (e: React.KeyboardEvent<HTMLInputElement>) => {
    if (e.nativeEvent.isComposing || e.nativeEvent.keyCode === 229) return; // IME composition
    if (e.key === "Enter") commitQuery();
  };

  // Under the header nav the dashboard's search bar searches the library too.
  const searchInBar = React.useContext(HeaderNavContext);
  useRegisterPageSearch(
    { label: "Search library", value: activeSearch.query, onSearch: (query) => navigate({ query }) },
    searchInBar,
  );

  const shouldShowFilter =
    !showArchivedNotice && (hasParams || archivedCount > 0 || archivedCount + unarchivedCount > 9);

  return (
    <Layout selectedTab={activeSearch.subscriptions_only ? "subscriptions" : "purchases"}>
      <section className="space-y-4 p-4 md:p-8">
        {openFilesAction ? (
          <PurchaseConfirmationAlert message={confirmation} onClose={() => setConfirmation(null)} />
        ) : null}
        {pendingTransfer ? <PendingTransferAlert transfer={pendingTransfer} /> : null}
        {isLibraryEmpty || showArchivedNotice ? (
          <Placeholder>
            {isLibraryEmpty ? (
              search.subscriptions_only ? (
                <>
                  <PlaceholderImage src={placeholder} />
                  <h2 className="library-header">You don't have any active subscriptions.</h2>
                  Subscriptions you buy will show up here.
                </>
              ) : (
                <>
                  <PlaceholderImage src={placeholder} />
                  <h2 className="library-header">You haven't bought anything... yet!</h2>
                  Once you do, it'll show up here so you can download, watch, read, or listen to all your purchases.
                  <Button asChild color="accent">
                    <a href={discoverUrl}>Discover products</a>
                  </Button>
                </>
              )
            ) : (
              <>
                <h2 className="library-header">You've archived all your products.</h2>
                <Button
                  color="accent"
                  onClick={(e) => {
                    e.preventDefault();
                    navigate({ show_archived_only: true });
                  }}
                >
                  See archive
                </Button>
              </>
            )}
          </Placeholder>
        ) : null}
        {archivedCount > 0 && !activeSearch.show_archived_only && !showArchivedNotice ? (
          <Alert role="status" variant="info" className="mb-5">
            You have {archivedCount} archived purchase{archivedCount === 1 ? "" : "s"}.{" "}
            <LinkButton onClick={() => navigate({ show_archived_only: true })}>Click here to view</LinkButton>
          </Alert>
        ) : null}
        {bundleDownloads.map((bundleDownload) => (
          <Alert key={bundleDownload.id} role="status" variant="info" className="mb-5 flex items-center gap-4">
            <div className="grow">
              {bundleDownload.zip_unavailable_reason === "too_large" ? (
                <>
                  <strong>{bundleDownload.label}</strong> is too large to download as one ZIP file. Download the
                  products below individually.
                </>
              ) : bundleDownload.zip_unavailable_reason === "failed" ? (
                <>
                  We could not prepare a ZIP file for <strong>{bundleDownload.label}</strong>. Download the products
                  below individually.
                </>
              ) : bundleDownload.omits_granted_files ? (
                <>
                  Download <strong>{bundleDownload.label}</strong> as one ZIP file. Some files are only available from
                  the products below.
                </>
              ) : (
                <>
                  Download everything included in <strong>{bundleDownload.label}</strong> as one ZIP file.
                </>
              )}
            </div>
            {bundleDownload.download_url ? (
              <Button asChild color="accent">
                <a href={bundleDownload.download_url}>
                  <FileCode pack="filled" className="size-5" />
                  Download all
                </a>
              </Button>
            ) : bundleDownload.zip_status_url ? (
              <Button
                color="accent"
                onClick={(event) => {
                  const statusUrl = bundleDownload.zip_status_url;
                  if (!statusUrl) return;
                  startZipDownload({
                    id: `bundle-${bundleDownload.id}`,
                    name: bundleDownload.label,
                    fetchStatus: (signal) => getFolderArchiveDownloadUrl(statusUrl, signal),
                    returnFocusTo: event.currentTarget,
                    failedMessage: bundleArchiveFailedMessage,
                  });
                }}
              >
                <FileCode pack="filled" className="size-5" />
                Download all
              </Button>
            ) : null}
          </Alert>
        ))}
        <div
          className={classNames(
            "grid grid-cols-1 items-start gap-x-16 gap-y-8",
            shouldShowFilter && "lg:grid-cols-[var(--grid-cols-sidebar)]",
          )}
        >
          {shouldShowFilter ? (
            <UICard
              className="overflow-y-auto lg:sticky lg:inset-y-4 lg:max-h-[calc(100vh-2rem-var(--dashboard-header-height,0px))]"
              aria-label="Filters"
            >
              <CardContent asChild>
                <header>
                  <div className="grow">
                    {pagination.count
                      ? `Showing ${pagination.from}-${pagination.to} of ${pagination.count} products`
                      : "No products found"}
                  </div>
                  {isDesktop ? null : (
                    <LinkButton onClick={() => setMobileFiltersExpanded(!mobileFiltersExpanded)}>Filter</LinkButton>
                  )}
                </header>
              </CardContent>
              {isDesktop || mobileFiltersExpanded ? (
                <>
                  <CardContent className={searchInBar ? "hidden" : undefined}>
                    <InputGroup className="grow">
                      <Search className="size-5 text-muted" />
                      <Input
                        className="search-products"
                        placeholder="Search products"
                        value={enteredQuery}
                        onChange={(e) => setEnteredQuery(e.target.value)}
                        onBlur={commitQuery}
                        onKeyDown={handleSearchKeyDown}
                      />
                    </InputGroup>
                  </CardContent>
                  <CardContent className="sort">
                    <Fieldset className="grow basis-0">
                      <FieldsetTitle>
                        <Label className="filter-header" htmlFor={sortUid}>
                          Sort by
                        </Label>
                      </FieldsetTitle>
                      <FormSelect
                        id={sortUid}
                        value={activeSearch.sort}
                        onChange={(e) =>
                          navigate({ sort: e.target.value === "purchase_date" ? "purchase_date" : "recently_updated" })
                        }
                      >
                        <option value="recently_updated">Recently Updated</option>
                        <option value="purchase_date">Purchase Date</option>
                      </FormSelect>
                    </Fieldset>
                  </CardContent>
                  {bundles.length > 0 ? (
                    <CardContent>
                      <Fieldset className="grow basis-0">
                        <FieldsetTitle>
                          <Label htmlFor={bundlesUid}>Bundles</Label>
                        </FieldsetTitle>
                        <Select
                          inputId={bundlesUid}
                          instanceId={bundlesUid}
                          options={bundles}
                          value={bundles.filter(({ id }) => activeSearch.bundles.includes(id))}
                          onChange={(selectedOptions) => navigate({ bundles: selectedOptions.map(({ id }) => id) })}
                          isMulti
                          isClearable
                        />
                      </Fieldset>
                    </CardContent>
                  ) : null}
                  <CardContent className="creator">
                    <Fieldset role="group" className="grow basis-0">
                      <FieldsetTitle className="filter-header">Creator</FieldsetTitle>
                      <Label className="w-full">
                        All Creators
                        <Checkbox
                          wrapperClassName="ml-auto"
                          checked={activeSearch.creators.length === 0}
                          onClick={() => navigate({ creators: [] })}
                          readOnly
                        />
                      </Label>
                      {(showingAllCreators ? creatorsSortedByName : creatorsSortedByName.slice(0, 5)).map((creator) => (
                        <Label key={creator.id} className="w-full">
                          {creator.name}
                          <span className="shrink-0 text-muted">{`(${creator.count})`}</span>
                          <Checkbox
                            wrapperClassName="ml-auto"
                            checked={activeSearch.creators.includes(creator.id)}
                            onClick={() =>
                              navigate({
                                creators: activeSearch.creators.includes(creator.id)
                                  ? activeSearch.creators.filter((id) => id !== creator.id)
                                  : [...activeSearch.creators, creator.id],
                              })
                            }
                            readOnly
                          />
                        </Label>
                      ))}
                      <div>
                        {creatorsSortedByName.length > 5 && !showingAllCreators ? (
                          <LinkButton onClick={() => setShowingAllCreators(true)}>Show more</LinkButton>
                        ) : null}
                      </div>
                    </Fieldset>
                  </CardContent>
                  {archivedCount > 0 ? (
                    <CardContent className="archived">
                      <Fieldset role="group" className="grow basis-0">
                        <Label className="justify-between">
                          Show archived only
                          <Checkbox
                            checked={activeSearch.show_archived_only}
                            readOnly
                            onClick={() => navigate({ show_archived_only: !activeSearch.show_archived_only })}
                          />
                        </Label>
                      </Fieldset>
                    </CardContent>
                  ) : null}
                </>
              ) : null}
            </UICard>
          ) : null}
          {/* Without the flag this wrapper takes no box, so the page layout is unchanged. */}
          <div className={bulk_download ? "grid gap-4" : "contents"}>
            {bulk_download ? (
              <BulkDownloadBar
                selected={selected}
                pageIds={results.flatMap(({ purchase }) => (purchase.download_url ? [purchase.id] : []))}
                maxPurchases={bulk_download.max_purchases}
                onChange={setSelected}
              />
            ) : null}
            <ProductCardGrid>
              {results.map((result) => (
                <Card
                  key={result.purchase.id}
                  selection={
                    bulk_download
                      ? {
                          selected: selected.has(result.purchase.id),
                          onToggle: () => toggleSelected(result.purchase.id),
                        }
                      : undefined
                  }
                  result={result}
                  canTransfer={canTransfer}
                  openFilesAction={openFilesAction}
                  onTransfer={(returnFocusTo) => setTransferring({ result, returnFocusTo })}
                  onArchive={refreshAfterArchiveChange}
                  onDelete={(confirm = true) => (confirm ? setDeleting(result) : deletePurchase(result))}
                />
              ))}
              {pagination.pages > 1 ? (
                <div className="col-[1/-1]">
                  <Pagination
                    pagination={{ pages: pagination.pages, page: pagination.page }}
                    onChangePage={(page) => navigate({ page })}
                  />
                </div>
              ) : null}
            </ProductCardGrid>
          </div>
        </div>
        {transferring ? (
          <TransferModal
            purchaseId={transferring.result.purchase.id}
            productName={productNameWithVariants(transferring.result)}
            pendingTransfer={pendingTransfer}
            returnFocusTo={transferring.returnFocusTo}
            onClose={() => setTransferring(null)}
            onSent={() => {
              setTransferring(null);
              router.reload();
            }}
          />
        ) : null}
        <DeleteProductModal
          deleting={deleting}
          onCancel={() => setDeleting(null)}
          onDelete={(deleted) => {
            unselect(deleted.purchase.id);
            router.reload();
            setDeleting(null);
          }}
        />
      </section>
      <ZipDownloadTray floating={isDesktop} />
    </Layout>
  );
}
