import { ArrowLeft, ArrowRight, FileCode, ListUl } from "@boxicons/react";
import { router } from "@inertiajs/react";
import * as React from "react";

import {
  bundleArchiveFailedMessage,
  getFolderArchiveDownloadUrl,
  getProductFileDownloadInfos,
  saveLastContentPage,
} from "$app/data/products";
import { RichContent, RichContentPage } from "$app/parsers/richContent";
import { assertDefined } from "$app/utils/assert";
import { classNames } from "$app/utils/classNames";
import FileUtils from "$app/utils/file";
import { assertString } from "$app/utils/guards";
import { purchaseConfirmationMessage } from "$app/utils/purchaseConfirmation";
import {
  generatePageIcon,
  PAGE_ICON_COMPONENTS,
  PAGE_ICON_LABELS,
  type PageIconType,
} from "$app/utils/rich_content_page";
import { SellerAnalyticsProps, trackSellerPurchaseEvent } from "$app/utils/user_analytics";

import { Button, NavigationButton } from "$app/components/Button";
import { DiscordButton } from "$app/components/DiscordButton";
import { DownloadAllButton } from "$app/components/Download/DownloadAllButton";
import { FileList as DownloadFileList, FileItem, FolderItem } from "$app/components/Download/FileList";
import { OpenInAppButton } from "$app/components/Download/OpenInAppButton";
import { PageList, PageListItem } from "$app/components/Download/PageListLayout";
import { DownloadPagePostList, Post } from "$app/components/Download/PostList";
import {
  FileDownloadInfo,
  FilesAndFoldersDownloadInfoProvider,
  RichContentView,
} from "$app/components/Download/RichContent";
import { TranscodingNoticeModal } from "$app/components/Download/TranscodingNoticeModal";
import { startZipDownload, ZipDownloadTray } from "$app/components/Download/ZipDownloads";
import { Popover, PopoverAnchor, PopoverClose, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { FileEmbed } from "$app/components/ProductEdit/ContentTab/FileEmbed";
import { showAlert } from "$app/components/server-components/Alert";
import { LicenseKey } from "$app/components/TiptapExtensions/LicenseKey";
import { PostsProvider } from "$app/components/TiptapExtensions/Posts";
import { Card, CardContent } from "$app/components/ui/Card";
import { Menu, MenuItemRadio } from "$app/components/ui/Menu";
import { useAddThirdPartyAnalytics } from "$app/components/useAddThirdPartyAnalytics";
import { useIsAboveBreakpoint } from "$app/components/useIsAboveBreakpoint";
import { useOriginalLocation } from "$app/components/useOriginalLocation";
import { useReactNativeMessage } from "$app/components/useReactNativeMessage";
import { useRunOnce } from "$app/components/useRunOnce";
import { WithTooltip } from "$app/components/WithTooltip";

import { initialContentPageIndex, scrollWithinScrollableAncestor, urlWithContentPage } from "./contentPageNavigation";
import { Layout, LayoutProps, PurchaseCustomField } from "./Layout";

export type { PurchaseCustomField };

// UrlRedirect#rich_content_json appends this page for a completed commission; it already embeds the deliverables.
const COMMISSION_DOWNLOADS_PAGE_ID = "";

const PageIcon = ({ iconKey }: { iconKey: PageIconType }) => {
  const Component = PAGE_ICON_COMPONENTS[iconKey];
  return <Component className="size-5 max-sm:shrink-0" aria-label={PAGE_ICON_LABELS[iconKey]} />;
};

// The app opens this URL on the product's own screen, and needs the ID to load its files there. An app that is not
// updated yet loads the URL in the web view, where `display` keeps the web header out.
const mobileAppProductUrl = ({ url, url_redirect_external_id }: { url: string; url_redirect_external_id: string }) =>
  `${url}?${new URLSearchParams({ display: "mobile_app", url_redirect_external_id }).toString()}`;

const ContentFilesContext = React.createContext<FileItem[] | null>(null);
export const ContentFilesProvider = ContentFilesContext.Provider;
export const useContentFiles = () =>
  assertDefined(React.useContext(ContentFilesContext), "ContentFilesProvider is missing");

const IsMobileAppViewContext = React.createContext<boolean | null>(null);
export const IsMobileAppViewProvider = IsMobileAppViewContext.Provider;
export const useIsMobileAppView = () =>
  assertDefined(React.useContext(IsMobileAppViewContext), "IsMobileAppViewProvider is missing");

// Whether the page wears the seller's store theme (flag `download_page_store_theme`, per seller).
const HasStoreThemeContext = React.createContext(false);
export const HasStoreThemeProvider = HasStoreThemeContext.Provider;
export const useHasStoreTheme = () => React.useContext(HasStoreThemeContext);

const PurchaseInfoContext = React.createContext<{
  purchaseId: string | null;
  redirectId: string;
  token: string;
  // Lets a video be sent to a Chromecast or AirPlay device (flag `video_casting`, per seller).
  videoCastingEnabled?: boolean;
} | null>(null);
export const PurchaseInfoProvider = PurchaseInfoContext.Provider;
export const usePurchaseInfo = () =>
  assertDefined(React.useContext(PurchaseInfoContext), "PurchaseInfoProvider is missing");

const MediaUrlsContext = React.createContext<
  [Record<string, string[]>, React.Dispatch<React.SetStateAction<Record<string, string[]>>>] | null
>(null);
export const MediaUrlsProvider = MediaUrlsContext.Provider;
export const useMediaUrls = () => assertDefined(React.useContext(MediaUrlsContext), "MediaUrlsProvider is missing");

const PurchaseCustomFieldsContext = React.createContext<PurchaseCustomField[]>([]);
export const PurchaseCustomFieldsProvider = PurchaseCustomFieldsContext.Provider;
export const usePurchaseCustomFields = () =>
  assertDefined(React.useContext(PurchaseCustomFieldsContext), "PurchaseCustomFieldsProvider is missing");

export type License = {
  license_key: string;
  is_multiseat_license: boolean;
  seats: number;
};

export type ContentProps = {
  rich_content_pages: RichContentPage[] | null;
  last_content_page_id: string | null;
  license: License | null;
  content_items: (FileItem | FolderItem)[];
  commission_deliverables?: FileItem[];
  bundle_products: {
    id: string;
    name: string;
    thumbnail_url: string | null;
    url: string;
    url_redirect_external_id: string;
  }[];
  // The page of a bundle with files of its own: those come first, then the products in the bundle.
  is_bundle_page: boolean;
  posts: Post[];
  video_transcoding_info: { transcode_on_first_sale: boolean } | null;
  custom_receipt: string | null;
  discord: { connected: boolean } | null;
  hide_gumroad_app_links: boolean;
  ios_app_url: string;
  android_app_url: string;
  download_all_button: { name: string } | null;
  community_chat_url: string | null;
};

export type { SellerAnalyticsProps };

export const WithContent = ({
  content,
  product_has_third_party_analytics,
  seller_analytics,
  audio_durations,
  latest_media_locations,
  video_casting_enabled,
  has_store_theme = false,
  ...props
}: LayoutProps & {
  content: ContentProps;
  product_has_third_party_analytics: boolean | null;
  seller_analytics: SellerAnalyticsProps | null;
  audio_durations?: Record<string, FileItem["duration"]> | undefined;
  latest_media_locations?: Record<string, FileItem["latest_media_location"]> | undefined;
  video_casting_enabled?: boolean | undefined;
  has_store_theme?: boolean;
}) => {
  const url = new URL(useOriginalLocation());
  const addThirdPartyAnalytics = useAddThirdPartyAnalytics();
  const contentFiles = React.useMemo(() => {
    const files = content.content_items.filter((item): item is FileItem => item.type === "file");
    return files.map((file) => {
      let updated = file;
      if (audio_durations) {
        const duration = audio_durations[file.id];
        if (duration !== null && duration !== undefined) {
          updated = { ...updated, duration, content_length: duration };
        }
      }
      if (latest_media_locations) {
        updated = { ...updated, latest_media_location: latest_media_locations[file.id] ?? null };
      }
      return updated;
    });
  }, [content.content_items, audio_durations, latest_media_locations]);

  const mediaUrlsValue = React.useState<Record<string, string[]>>({});

  useRunOnce(() => {
    if (url.searchParams.get("receipt") === "true" && props.purchase?.email) {
      showAlert(
        purchaseConfirmationMessage({
          free: props.purchase.free,
          sellerName: props.purchase.seller_name,
          email: props.purchase.email,
        }),
        "success",
      );
      url.searchParams.delete("receipt");
      router.replace({ url: url.toString(), preserveState: true, preserveScroll: true });

      if (product_has_third_party_analytics && props.purchase.product_permalink)
        addThirdPartyAnalytics({
          permalink: props.purchase.product_permalink,
          location: "receipt",
          purchaseId: props.purchase.id,
        });

      if (seller_analytics) trackSellerPurchaseEvent(seller_analytics);
    }
  });
  const isDesktop = useIsAboveBreakpoint("lg");
  const pages = content.rich_content_pages ?? [];
  const [activePageIndex, setActivePageIndex] = React.useState(() =>
    initialContentPageIndex(pages, url, content.last_content_page_id),
  );
  const activePage = pages[activePageIndex];
  const activePageId = activePage?.page_id ?? null;

  // On a long course the active page sits far down the list, so a buyer who refreshes would
  // otherwise see the list (and its highlight) starting from the first page and have to scroll to
  // find where they are.
  const scrollActivePageIntoView = React.useCallback(() => {
    if (!activePageId) return;
    const activePageElement = Array.from(document.querySelectorAll<HTMLElement>("[data-content-page-id]")).find(
      (element) => element.dataset.contentPageId === activePageId,
    );
    if (activePageElement) scrollWithinScrollableAncestor(activePageElement);
  }, [activePageId]);

  React.useEffect(() => {
    scrollActivePageIntoView();
  }, [scrollActivePageIntoView, isDesktop]);

  const handlePageChange = React.useCallback(
    (newIndex: number) => {
      setActivePageIndex(newIndex);
      const newPage = pages[newIndex];
      if (!newPage) return;
      // Keep the URL on the page being read even when there is no purchase to save it to, and
      // before the save below is known to have succeeded.
      window.history.replaceState(
        window.history.state,
        "",
        urlWithContentPage(new URL(window.location.href), newPage.page_id),
      );
      if (props.purchase) {
        void saveLastContentPage(props.token, newPage.page_id);
      }
    },
    [pages, props.token, props.purchase],
  );
  const showPageList = pages.length > 1 || (pages.length === 1 && (pages[0]?.title ?? "").trim() !== "");

  const pageIcons = React.useMemo(
    () =>
      pages.map(({ description }) =>
        generatePageIcon({
          hasLicense: description ? nodeHasLicense(description) : false,
          fileIds: description ? findFileEmbeds(description) : [],
          allFiles: contentFiles,
        }),
      ),
    [pages, contentFiles],
  );

  React.useEffect(() => {
    if (!window.ReactNativeWebView || !showPageList) return;
    window.ReactNativeWebView.postMessage(
      JSON.stringify({
        type: "tocData",
        payload: {
          pages: pages.map((page, index) => ({ page_id: page.page_id, title: page.title, icon: pageIcons[index] })),
          activePageIndex,
        },
      }),
    );
  }, [showPageList, activePageIndex, pages, pageIcons]);

  useReactNativeMessage((data) => {
    if (data.type === "mobileAppPageChange") {
      handlePageChange(data.payload.pageIndex);
    }
  });

  const hasPreviousPage = activePageIndex > 0;
  const hasNextPage = activePageIndex < pages.length - 1;
  const downloadableFiles: FileDownloadInfo[] = [];
  for (const f of contentFiles) {
    if (f.download_url && !f.external_link_url)
      downloadableFiles.push({ id: f.id, url: f.download_url, size: f.file_size || 0 });
  }
  const downloadInfo = {
    downloadableFiles,
    pdfStampingEnabled: contentFiles.some((f) => f.pdf_stamp_enabled),
    isMobileAppWebView: props.is_mobile_app_web_view,
    getFolderArchive: (folderId: string, signal: AbortSignal) =>
      getFolderArchiveDownloadUrl(
        Routes.url_redirect_download_archive_path(props.token, { folder_id: folderId }),
        signal,
      ),
    getDownloadUrlsForFiles: async (ids: string[]) =>
      getProductFileDownloadInfos(
        Routes.url_redirect_download_product_files_path(props.token, { product_file_ids: ids }),
      ),
    hasStreamable: (ids: string[]) =>
      contentFiles.some((f) => ids.includes(f.id) && FileUtils.isFileExtensionStreamable(f.extension)),
  };
  const postsContext = {
    posts: content.rich_content_pages
      ? content.posts.map((post) => ({
          id: post.id,
          name: post.name,
          date: { type: "date" as const, value: post.action_at },
          url: post.view_url,
        }))
      : [],
    total: content.rich_content_pages ? content.posts.length : 0,
  };

  const purchaseInfo = {
    purchaseId: props.purchase?.id ?? null,
    redirectId: props.redirect_id,
    token: props.token,
    videoCastingEnabled: video_casting_enabled ?? false,
  };

  const downloadAll = content.download_all_button;
  // Not a fragment: that is truthy even when nothing in it renders, and Layout hides the product name on a phone
  // whenever it gets header actions.
  const headerActions = [
    props.purchase && content.discord ? (
      <DiscordButton
        key="discord"
        purchaseId={props.purchase.id}
        token={props.token}
        connected={content.discord.connected}
      />
    ) : null,
    content.community_chat_url ? (
      <Button key="community" asChild color="accent">
        <a href={content.community_chat_url}>Community</a>
      </Button>
    ) : null,
    content.hide_gumroad_app_links ? null : (
      <OpenInAppButton key="app" iosAppUrl={content.ios_app_url} androidAppUrl={content.android_app_url} />
    ),
    downloadAll && content.is_bundle_page ? (
      <Button
        key="bundle-zip"
        onClick={(event) => {
          const zipPath = Routes.url_redirect_download_archive_path(props.token);
          startZipDownload({
            id: zipPath,
            name: downloadAll.name,
            fetchStatus: (signal) => getFolderArchiveDownloadUrl(zipPath, signal),
            failedMessage: bundleArchiveFailedMessage,
            returnFocusTo: event.currentTarget,
          });
        }}
      >
        <FileCode pack="filled" className="size-5" />
        Download all
      </Button>
    ) : downloadAll ? (
      <DownloadAllButton
        key={props.token}
        name={downloadAll.name}
        zip_path={Routes.url_redirect_download_archive_path(props.token)}
        getDropboxFiles={() =>
          getProductFileDownloadInfos(
            Routes.url_redirect_download_product_files_path(props.token, { all_post_files: true }),
          )
        }
      />
    ) : null,
  ].filter((action) => action !== null);

  const bundleProducts =
    content.bundle_products.length > 0 ? (
      <section
        aria-label="Products in this bundle"
        className={classNames("flex flex-col gap-4", content.is_bundle_page && "mt-4")}
      >
        {content.is_bundle_page ? <h3>Products in this bundle</h3> : null}
        {content.bundle_products.map((bundleProduct) => (
          <Card key={bundleProduct.id}>
            <CardContent>
              <div className="flex items-center gap-4">
                {bundleProduct.thumbnail_url ? (
                  <img src={bundleProduct.thumbnail_url} alt="" className="size-16 rounded object-cover" />
                ) : null}
                <h3>{bundleProduct.name}</h3>
              </div>
              <NavigationButton
                href={props.is_mobile_app_web_view ? mobileAppProductUrl(bundleProduct) : bundleProduct.url}
                color="accent"
              >
                View content
              </NavigationButton>
            </CardContent>
          </Card>
        ))}
      </section>
    ) : null;

  return (
    <Layout
      {...props}
      headerActions={headerActions.length > 0 ? headerActions : null}
      pageList={
        showPageList && isDesktop ? (
          <PageList aria-label="Table of Contents">
            {pages.map((page, index) => (
              <PageListItem
                key={page.page_id}
                isSelected={index === activePageIndex}
                onClick={() => handlePageChange(index)}
                role="tab"
                data-content-page-id={page.page_id}
              >
                <PageIcon iconKey={pageIcons[index] ?? "text-only"} />
                {/* dir="auto" lets an RTL page title pick its own direction. */}
                <span className="flex-1" dir="auto">
                  {page.title ?? "Untitled"}
                </span>
              </PageListItem>
            ))}
          </PageList>
        ) : null
      }
    >
      <PurchaseInfoProvider value={purchaseInfo}>
        <MediaUrlsProvider value={mediaUrlsValue}>
          <HasStoreThemeProvider value={has_store_theme}>
            <IsMobileAppViewProvider value={props.is_mobile_app_web_view}>
              {content.is_bundle_page ? null : bundleProducts}
              {content.rich_content_pages !== null &&
              activePage?.page_id !== COMMISSION_DOWNLOADS_PAGE_ID &&
              (content.commission_deliverables?.length ?? 0) > 0 ? (
                <section aria-label="Downloads" className="mb-4 flex flex-col gap-2">
                  <h3>Downloads</h3>
                  <DownloadFileList content_items={content.commission_deliverables ?? []} />
                </section>
              ) : null}
              {content.rich_content_pages !== null ? (
                activePage ? (
                  <ContentFilesProvider value={contentFiles}>
                    <FilesAndFoldersDownloadInfoProvider value={downloadInfo}>
                      <PostsProvider value={postsContext}>
                        <PurchaseCustomFieldsProvider value={props.purchase?.purchase_custom_fields ?? []}>
                          <RichContentView
                            key={activePage.page_id}
                            richContent={activePage.description}
                            layout={activePage.layout}
                            saleInfo={
                              props.purchase
                                ? {
                                    sale_id: props.purchase.id,
                                    product_id: props.purchase.product_id,
                                    product_permalink: props.purchase.product_permalink,
                                  }
                                : null
                            }
                            license={content.license}
                          />
                        </PurchaseCustomFieldsProvider>
                      </PostsProvider>
                    </FilesAndFoldersDownloadInfoProvider>
                  </ContentFilesProvider>
                ) : null
              ) : content.content_items.length > 0 ? (
                <DownloadFileList content_items={content.content_items} />
              ) : null}
              {content.is_bundle_page ? bundleProducts : null}
            </IsMobileAppViewProvider>
          </HasStoreThemeProvider>
        </MediaUrlsProvider>
      </PurchaseInfoProvider>
      <ZipDownloadTray floating={isDesktop} />

      {showPageList &&
      (!props.is_mobile_app_web_view || (typeof window !== "undefined" && !window.ReactNativeWebView)) ? (
        <div
          role="navigation"
          className="mt-auto flex gap-2 border-t border-border pt-4 sm:gap-4 lg:justify-end lg:pb-4"
        >
          {isDesktop ? null : (
            <Popover onOpenChange={(open) => open && window.requestAnimationFrame(scrollActivePageIntoView)}>
              <PopoverAnchor>
                <PopoverTrigger aria-label="Table of Contents" asChild>
                  <Button size="icon">
                    <ListUl className="size-5" />
                  </Button>
                </PopoverTrigger>
              </PopoverAnchor>
              <PopoverContent
                sideOffset={4}
                className="max-h-[var(--radix-popover-content-available-height,80vh)] overflow-auto border-0 p-0 shadow-none"
              >
                <Menu>
                  {pages.map((page, index) => (
                    <PopoverClose key={page.page_id} asChild>
                      <MenuItemRadio
                        checked={index === activePageIndex}
                        onClick={() => {
                          handlePageChange(index);
                        }}
                        data-content-page-id={page.page_id}
                      >
                        <PageIcon iconKey={pageIcons[index] ?? "text-only"} />
                        <span dir="auto">{page.title ?? "Untitled"}</span>
                      </MenuItemRadio>
                    </PopoverClose>
                  ))}
                </Menu>
              </PopoverContent>
            </Popover>
          )}
          <WithTooltip
            position="top"
            tip={hasPreviousPage ? null : "No more pages"}
            className="min-w-auto flex-auto sm:flex-none"
          >
            <Button disabled={!hasPreviousPage} onClick={() => handlePageChange(activePageIndex - 1)}>
              <ArrowLeft className="size-5 shrink-0" />
              Previous
            </Button>
          </WithTooltip>
          <WithTooltip
            position="top"
            tip={hasNextPage ? null : "No more pages"}
            className="min-w-auto flex-auto sm:flex-none"
          >
            <Button disabled={!hasNextPage} onClick={() => handlePageChange(activePageIndex + 1)}>
              Next
              <ArrowRight className="size-5 shrink-0" />
            </Button>
          </WithTooltip>
        </div>
      ) : null}

      {content.video_transcoding_info ? (
        <TranscodingNoticeModal transcodeOnFirstSale={content.video_transcoding_info.transcode_on_first_sale} />
      ) : null}

      {content.rich_content_pages === null && content.posts.length > 0 ? (
        <div className="flex flex-col gap-4">
          <DownloadPagePostList posts={content.posts} />
        </div>
      ) : null}
    </Layout>
  );
};

const findFileEmbeds = (node: RichContent): string[] =>
  node.content?.flatMap((child) => {
    if (child.type === FileEmbed.name && child.attrs?.id) return assertString(child.attrs.id);
    return findFileEmbeds(child);
  }) ?? [];

const COMMON_CONTAINER_NODE_TYPES = ["doc", "orderedList", "bulletList", "listItem", "blockquote"];
const nodeHasLicense = (node: RichContent) =>
  node.type === LicenseKey.name ||
  ((COMMON_CONTAINER_NODE_TYPES.includes(node.type ?? "") && node.content?.some(nodeHasLicense)) ?? false);
