import { ListMessage } from "@/components/list-message";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { PressableRow } from "@/components/ui/pressable-row";
import { SegmentedControl } from "@/components/ui/segmented-control";
import { Sheet, SheetContent, SheetHeader, SheetTitle } from "@/components/ui/sheet";
import { Text } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import { Image } from "expo-image";
import { memo, useCallback, useEffect, useState } from "react";
import { FlatList, Pressable, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { TableContent } from "react-native-pdf";
import { generateThumbnail } from "@/modules/pdf-thumbnail";
import { downloadFileWithRetry } from "@/lib/file-utils";
import { Paths } from "expo-file-system";

const THUMBNAIL_COLUMNS = 3;
const THUMBNAIL_GAP = 12;
const THUMBNAIL_HEIGHT_RATIO = 1.4;
const THUMBNAIL_BATCH_SIZE = 9;
const TOC_INDENT = 16;

type NavigationTab = "contents" | "pages";

const TABS: { label: string; value: NavigationTab }[] = [
  { label: "Contents", value: "contents" },
  { label: "Pages", value: "pages" },
];

type Thumbnail = { uri: string; aspectRatio: number };

type FlattenedTocItem = {
  title: string;
  pageIdx: number;
  depth: number;
};

const flattenToc = (items: TableContent[], depth = 0): FlattenedTocItem[] =>
  items.flatMap((item) => [
    { title: item.title, pageIdx: Number(item.pageIdx), depth },
    ...flattenToc(item.children ?? [], depth + 1),
  ]);

const fitInside = (aspectRatio: number, width: number, height: number) =>
  aspectRatio > width / height ? { width, height: width / aspectRatio } : { width: height * aspectRatio, height };

const PageThumbnail = memo(
  ({
    page,
    thumbnail,
    thumbnailWidth,
    thumbnailHeight,
    isCurrent,
    failed,
    onPress,
  }: {
    page: number;
    thumbnail: Thumbnail | undefined;
    thumbnailWidth: number;
    thumbnailHeight: number;
    isCurrent: boolean;
    failed: boolean;
    onPress: (page: number) => void;
  }) => (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={`Page ${page}`}
      accessibilityState={{ selected: isCurrent }}
      onPress={() => onPress(page)}
      className="active:opacity-60"
      style={{ width: thumbnailWidth }}
    >
      <View className="items-center justify-center" style={{ height: thumbnailHeight }}>
        <View
          style={
            thumbnail
              ? fitInside(thumbnail.aspectRatio, thumbnailWidth, thumbnailHeight)
              : { width: thumbnailWidth, height: thumbnailHeight }
          }
        >
          <View className="flex-1 overflow-hidden rounded-media border border-separator">
            {thumbnail ? (
              <Image source={{ uri: thumbnail.uri }} style={{ flex: 1 }} contentFit="cover" />
            ) : (
              <View className="flex-1 items-center justify-center bg-secondary">
                {failed ? <Text className="text-lg text-muted">{page}</Text> : <LoadingSpinner size="small" />}
              </View>
            )}
          </View>
          {isCurrent ? <View className="absolute inset-0 rounded-media border-2 border-accent" /> : null}
        </View>
      </View>
      <Text className={cn("mt-0.5 text-center text-xs", isCurrent ? "font-bold" : "text-muted")}>{page}</Text>
    </Pressable>
  ),
);
PageThumbnail.displayName = "PageThumbnail";

export const PdfNavigationSheet = ({
  open,
  onOpenChange,
  uri,
  tableOfContents,
  totalPages,
  currentPage,
  onPageSelect,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  uri: string;
  tableOfContents: TableContent[];
  totalPages: number;
  currentPage: number;
  onPageSelect: (page: number) => void;
}) => {
  const hasToc = tableOfContents.length > 0;
  const { bottom } = useSafeAreaInsets();
  const [activeTab, setActiveTab] = useState<NavigationTab>("pages");
  const [hasOpened, setHasOpened] = useState(open);
  const [cachedUri, setCachedUri] = useState<string | null>(null);
  const [downloadError, setDownloadError] = useState(false);
  const [containerWidth, setContainerWidth] = useState(0);
  const [thumbnails, setThumbnails] = useState<Map<number, Thumbnail>>(new Map());
  const [failedPages, setFailedPages] = useState<Set<number>>(new Set());
  const thumbnailWidth = (containerWidth - THUMBNAIL_GAP * (THUMBNAIL_COLUMNS + 1)) / THUMBNAIL_COLUMNS;
  const thumbnailHeight = thumbnailWidth * THUMBNAIL_HEIGHT_RATIO;
  const isLocalFile = uri.startsWith("file://");

  useEffect(() => {
    if (hasToc) setActiveTab("contents");
  }, [hasToc]);

  useEffect(() => {
    if (open) setHasOpened(true);
  }, [open]);

  const downloadPdf = useCallback(() => {
    let cancelled = false;
    setDownloadError(false);

    if (isLocalFile) {
      setCachedUri(uri);
      return () => {
        cancelled = true;
      };
    }

    setCachedUri(null);
    // The uri prop is usually the viewer's already-downloaded local file; a remote uri here has
    // no purchase context to derive a fresh URL from, so a stale-token 404 retries the same URL.
    downloadFileWithRetry(uri, Paths.cache)
      .then((result) => {
        if (!cancelled) setCachedUri(result.uri);
      })
      .catch((e) => {
        if (!cancelled) {
          console.error("Error downloading PDF", e);
          setDownloadError(true);
        }
      });

    return () => {
      cancelled = true;
    };
  }, [isLocalFile, uri]);

  // Generating thumbnails for every page of a large PDF is memory-heavy, so nothing runs
  // until the seller actually opens this sheet (it is always mounted alongside the viewer).
  useEffect(() => {
    if (!hasOpened) return;
    return downloadPdf();
  }, [hasOpened, downloadPdf]);

  useEffect(() => {
    if (!hasOpened || !cachedUri) return;
    let cancelled = false;
    const results = new Map<number, Thumbnail>();
    const failed = new Set<number>();

    const generateBatch = async (startPage: number) => {
      const batchEnd = Math.min(startPage + THUMBNAIL_BATCH_SIZE, totalPages);
      const promises = [];
      for (let i = startPage; i < batchEnd; i++) {
        promises.push(
          generateThumbnail(cachedUri, i, 60)
            .then(({ uri, width, height }) => ({
              page: i + 1,
              thumbnail: { uri, aspectRatio: width > 0 && height > 0 ? width / height : 1 / THUMBNAIL_HEIGHT_RATIO },
              ok: true as const,
            }))
            .catch(() => ({ page: i + 1, ok: false as const })),
        );
      }
      const batch = await Promise.all(promises);
      for (const result of batch) {
        if (result.ok) results.set(result.page, result.thumbnail);
        else failed.add(result.page);
      }
      if (!cancelled) {
        setThumbnails(new Map(results));
        setFailedPages(new Set(failed));
      }
      if (batchEnd < totalPages && !cancelled) {
        await generateBatch(batchEnd);
      }
    };

    generateBatch(0);
    return () => {
      cancelled = true;
    };
  }, [hasOpened, cachedUri, totalPages]);

  const handlePagePress = useCallback(
    (page: number) => {
      onPageSelect(page);
      onOpenChange(false);
    },
    [onPageSelect, onOpenChange],
  );

  const flattenedToc = flattenToc(tableOfContents);
  const pages = Array.from({ length: totalPages }, (_, i) => i + 1);

  const handleClose = () => onOpenChange(false);

  return (
    <Sheet open={open} onOpenChange={onOpenChange}>
      <SheetHeader className="pb-0" onClose={handleClose}>
        {hasToc ? (
          <SegmentedControl options={TABS} value={activeTab} onChange={setActiveTab} />
        ) : (
          <SheetTitle>Pages</SheetTitle>
        )}
      </SheetHeader>
      <SheetContent>
        {hasToc && activeTab === "contents" ? (
          <FlatList
            key="contents"
            data={flattenedToc}
            keyExtractor={(item, index) => `${item.pageIdx}-${index}`}
            contentContainerStyle={{ paddingBottom: bottom }}
            renderItem={({ item }) => (
              <PressableRow
                onPress={() => {
                  onPageSelect(item.pageIdx + 1);
                  handleClose();
                }}
                className="py-4 pr-4"
                style={{ paddingLeft: TOC_INDENT * (item.depth + 1) }}
              >
                <Text className="flex-1" numberOfLines={2}>
                  {item.title}
                </Text>
              </PressableRow>
            )}
          />
        ) : downloadError ? (
          <ListMessage
            className="flex-1 justify-center"
            title="Unable to load page thumbnails."
            action={{ label: "Try again", onPress: downloadPdf }}
          />
        ) : cachedUri && containerWidth > 0 ? (
          <FlatList
            key="pages"
            data={pages}
            numColumns={THUMBNAIL_COLUMNS}
            keyExtractor={(item) => String(item)}
            onLayout={(e) => setContainerWidth(e.nativeEvent.layout.width)}
            contentContainerStyle={{ paddingHorizontal: THUMBNAIL_GAP, paddingTop: 16, paddingBottom: bottom }}
            columnWrapperStyle={{ gap: THUMBNAIL_GAP, marginBottom: 16 }}
            initialNumToRender={THUMBNAIL_BATCH_SIZE}
            maxToRenderPerBatch={THUMBNAIL_BATCH_SIZE}
            windowSize={5}
            ListEmptyComponent={
              <View className="flex-1 items-center justify-center p-8">
                <LoadingSpinner size="small" />
              </View>
            }
            renderItem={({ item: page }) => (
              <PageThumbnail
                page={page}
                thumbnail={thumbnails.get(page)}
                thumbnailWidth={thumbnailWidth}
                thumbnailHeight={thumbnailHeight}
                isCurrent={page === currentPage}
                failed={failedPages.has(page)}
                onPress={handlePagePress}
              />
            )}
          />
        ) : (
          <View
            className="flex-1 items-center justify-center"
            onLayout={(e) => setContainerWidth(e.nativeEvent.layout.width)}
          >
            <LoadingSpinner size="small" />
          </View>
        )}
      </SheetContent>
    </Sheet>
  );
};
