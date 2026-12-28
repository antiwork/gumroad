import { LineIcon, SolidIcon } from "@/components/icon";
import { PageIndicator } from "@/components/page-indicator";
import { PdfNavigationSheet } from "@/components/pdf-navigation-sheet";
import { ReadAloudControls } from "@/components/read-aloud-controls";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Screen } from "@/components/ui/screen";
import { Sheet, SheetContent, SheetHeader, SheetTitle } from "@/components/ui/sheet";
import { Text } from "@/components/ui/text";
import { useReadAloud } from "@/components/use-read-aloud";
import { useRefToLatest } from "@/components/use-ref-to-latest";
import { fetchPurchaseDetail } from "@/components/library/use-purchases";
import { useAuth } from "@/lib/auth-context";
import { productFileDownloadUrl } from "@/lib/download-url";
import { cacheFileDestination, downloadFileWithRetry, FileUnavailableError } from "@/lib/file-utils";
import { updateMediaLocation } from "@/lib/media-location";
import * as Sharing from "expo-sharing";
import * as Sentry from "@sentry/react-native";
import { shareFile } from "@/lib/share";
import { useQueryClient } from "@tanstack/react-query";
import { Stack, useLocalSearchParams } from "expo-router";
import { useCallback, useEffect, useRef, useState } from "react";
import { Platform, StyleSheet, TouchableOpacity, View } from "react-native";
import Pdf, { PdfRef, TableContent } from "react-native-pdf";
import { cn } from "@/lib/utils";
import { safeOpenURL } from "@/lib/open-url";
import { Button } from "@/components/ui/button";

const STALE_BLOB_ERROR = "Unable to resolve data for blob:";
const DEFAULT_PDF_FILE_NAME = "document.pdf";

export default function PdfViewerScreen() {
  const { uri, title, fileName, urlRedirectId, productFileId, purchaseId, initialPage } = useLocalSearchParams<{
    uri: string;
    title?: string;
    fileName?: string;
    urlRedirectId?: string;
    productFileId?: string;
    purchaseId?: string;
    initialPage?: string;
  }>();
  const { accessToken } = useAuth();
  const queryClient = useQueryClient();
  const pdfRef = useRef<PdfRef>(null);
  const cancelDownloadRef = useRef<(() => void) | null>(null);
  const [currentPage, setCurrentPage] = useState(initialPage ? Number(initialPage) : 1);
  const currentPageRef = useRefToLatest(currentPage);
  const [totalPages, setTotalPages] = useState(0);
  const [viewMode, setViewMode] = useState<"single" | "continuous">("single");
  const [startPage, setStartPage] = useState(currentPage);
  const [tableOfContents, setTableOfContents] = useState<TableContent[]>([]);
  const [showTocModal, setShowTocModal] = useState(false);
  const [showViewModeModal, setShowViewModeModal] = useState(false);
  const [isSharing, setIsSharing] = useState(false);
  const [pdfError, setPdfError] = useState(false);
  const [pdfKey, setPdfKey] = useState(0);
  const [cachedUri, setCachedUri] = useState<string | null>(null);
  const [downloadError, setDownloadError] = useState(false);
  const [fileUnavailable, setFileUnavailable] = useState(false);
  const [isDownloading, setIsDownloading] = useState(true);

  const readAloud = useReadAloud({
    uri: cachedUri,
    currentPage,
    totalPages,
    followsPageTurns: viewMode === "single",
    onPageChange: (page) => pdfRef.current?.setPage(page),
  });

  const downloadDestination = useCallback(
    () => cacheFileDestination(productFileId ?? "pdf-viewer", fileName ?? DEFAULT_PDF_FILE_NAME),
    [productFileId, fileName],
  );

  // The uri param embeds a url_redirect token that can be stale by the time this screen
  // downloads (for example when the app was backgrounded on the purchase screen). When we know
  // which purchase and file this is, a fresh purchase fetch yields a current token to rebuild
  // the URL from; otherwise the helper retries the original URL once.
  const downloadPdfFile = useCallback(
    () =>
      downloadFileWithRetry(
        uri,
        downloadDestination(),
        urlRedirectId && productFileId && accessToken
          ? {
              refreshUrl: async () => {
                const detail = await fetchPurchaseDetail(urlRedirectId, accessToken);
                return productFileDownloadUrl(detail.product.url_redirect_token, productFileId);
              },
            }
          : undefined,
      ),
    [uri, downloadDestination, urlRedirectId, productFileId, accessToken],
  );

  const downloadPdf = useCallback(() => {
    let cancelled = false;
    setDownloadError(false);
    setFileUnavailable(false);
    setCachedUri(null);
    setIsDownloading(true);
    downloadPdfFile()
      .then((result) => {
        if (!cancelled) setCachedUri(result.uri);
      })
      .catch((e) => {
        if (!cancelled) {
          console.error("Error downloading PDF", e);
          setDownloadError(true);
          setFileUnavailable(e instanceof FileUnavailableError);
        }
      })
      .finally(() => {
        if (!cancelled) setIsDownloading(false);
      });

    return () => {
      cancelled = true;
    };
  }, [downloadPdfFile]);

  useEffect(() => {
    cancelDownloadRef.current = downloadPdf();

    return () => {
      cancelDownloadRef.current?.();
      cancelDownloadRef.current = null;
    };
  }, [downloadPdf]);

  const switchViewMode = (mode: "single" | "continuous") => {
    setStartPage(currentPage);
    setViewMode(mode);
  };

  useEffect(() => {
    if (!urlRedirectId || !productFileId) return;

    const timer = setTimeout(() => {
      updateMediaLocation({
        urlRedirectId,
        productFileId,
        purchaseId,
        location: currentPage,
        accessToken,
      });
    }, 10_000);

    return () => clearTimeout(timer);
  }, [urlRedirectId, productFileId, purchaseId, currentPage, accessToken]);

  useEffect(
    () => () => {
      if (!urlRedirectId || !productFileId) return;

      updateMediaLocation({
        urlRedirectId,
        productFileId,
        purchaseId,
        // We deliberately use the latest value of the ref for the latest media location
        location: currentPageRef.current,
        accessToken,
      }).then(() => queryClient.invalidateQueries({ queryKey: ["purchase", urlRedirectId] }));
    },
    [urlRedirectId, productFileId, purchaseId, currentPageRef, accessToken, queryClient],
  );

  const handlePageSelect = (page: number) => {
    pdfRef.current?.setPage(page);
  };

  return (
    <Screen>
      <Stack.Screen
        options={{
          title: title ?? "PDF",
          headerRight: () => (
            <View className="flex-row items-center gap-1">
              <TouchableOpacity
                testID="share-pdf-button"
                accessibilityRole="button"
                accessibilityLabel="Share PDF"
                disabled={isSharing}
                onPress={async () => {
                  setIsSharing(true);
                  try {
                    const isAvailable = await Sharing.isAvailableAsync();
                    if (!isAvailable) return;
                    const sharedUri = cachedUri ?? (await downloadPdfFile()).uri;
                    await shareFile(sharedUri);
                  } finally {
                    setIsSharing(false);
                  }
                }}
                className={cn("p-2", isSharing && "opacity-50")}
              >
                <LineIcon
                  name={Platform.OS === "ios" ? "arrow-out-right-square-half" : "share"}
                  size={24}
                  className={cn("text-foreground", Platform.OS === "ios" && "-rotate-90")}
                />
              </TouchableOpacity>
              <TouchableOpacity
                accessibilityRole="button"
                accessibilityLabel="Page navigation"
                onPress={() => setShowTocModal(true)}
                className="p-2"
              >
                <SolidIcon name="book-content" size={24} className="text-foreground" />
              </TouchableOpacity>
              <TouchableOpacity
                accessibilityRole="button"
                accessibilityLabel="View mode"
                onPress={() => setShowViewModeModal(true)}
                className="p-2"
              >
                {viewMode === "continuous" ? (
                  <LineIcon name="move-vertical" size={24} className="text-foreground" />
                ) : (
                  <SolidIcon name="gallery-horizontal" size={24} className="text-foreground" />
                )}
              </TouchableOpacity>
            </View>
          ),
        }}
      />
      {downloadError && fileUnavailable ? (
        <View className="flex-1 items-center justify-center gap-4 px-8">
          <Text className="text-center text-lg text-foreground">
            This PDF isn&apos;t available in the app. Open the product on gumroad.com, or contact the seller if it
            doesn&apos;t open there.
          </Text>
        </View>
      ) : pdfError || downloadError ? (
        <View className="flex-1 items-center justify-center gap-4 px-8">
          <Text className="text-center text-lg text-foreground">
            Unable to load this PDF. The file may be temporarily unavailable.
          </Text>
          <Button
            onPress={() => {
              setPdfError(false);
              setPdfKey((k) => k + 1);
              if (downloadError) {
                cancelDownloadRef.current?.();
                cancelDownloadRef.current = downloadPdf();
              }
            }}
          >
            <Text className="text-base font-semibold text-white">Try Again</Text>
          </Button>
        </View>
      ) : !cachedUri || isDownloading ? (
        <View className="flex-1 items-center justify-center">
          <LoadingSpinner testID="loading-spinner" />
        </View>
      ) : (
        <Pdf
          key={`${viewMode}-${pdfKey}`}
          ref={pdfRef}
          source={{ uri: cachedUri }}
          style={styles.pdf}
          trustAllCerts={false}
          fitPolicy={0}
          enablePaging={viewMode === "single"}
          enableAnnotationRendering
          horizontal={viewMode === "single"}
          page={startPage}
          onLoadComplete={(numberOfPages, _path, _size, toc) => {
            setTotalPages(numberOfPages);
            setTableOfContents(toc ?? []);
          }}
          onPageChanged={(page) => setCurrentPage(page)}
          onPressLink={(url) => safeOpenURL(url)}
          onError={(error) => {
            const message = error instanceof Error ? error.message : String(error);
            if (!message.includes(STALE_BLOB_ERROR)) {
              Sentry.captureException(error);
            }
            console.error("PDF Error:", error);
            setPdfError(true);
          }}
        />
      )}

      <PdfNavigationSheet
        open={showTocModal}
        onOpenChange={setShowTocModal}
        uri={cachedUri ?? uri}
        tableOfContents={tableOfContents}
        totalPages={totalPages}
        currentPage={currentPage}
        onPageSelect={handlePageSelect}
      />

      <Sheet open={showViewModeModal} onOpenChange={setShowViewModeModal}>
        <SheetHeader onClose={() => setShowViewModeModal(false)}>
          <SheetTitle>View Mode</SheetTitle>
        </SheetHeader>
        <SheetContent className="p-4">
          <TouchableOpacity
            onPress={() => {
              switchViewMode("single");
              setShowViewModeModal(false);
            }}
            className="flex-row items-center justify-between border-b border-border py-4"
          >
            <View className="flex-row items-center gap-3">
              <SolidIcon name="gallery-horizontal" size={24} className="text-foreground" />
              <Text className="text-base text-foreground">Single Page</Text>
            </View>
            {viewMode === "single" && <LineIcon name="check" size={24} className="text-foreground" />}
          </TouchableOpacity>
          <TouchableOpacity
            onPress={() => {
              switchViewMode("continuous");
              setShowViewModeModal(false);
            }}
            className="flex-row items-center justify-between border-b border-border py-4"
          >
            <View className="flex-row items-center gap-3">
              <LineIcon name="move-vertical" size={24} className="text-foreground" />
              <Text className="text-base text-foreground">Continuous</Text>
            </View>
            {viewMode === "continuous" && <LineIcon name="check" size={24} className="text-foreground" />}
          </TouchableOpacity>
        </SheetContent>
      </Sheet>

      {totalPages > 0 && (
        <PageIndicator
          currentPage={currentPage}
          totalPages={totalPages}
          onJumpToPage={(page) => pdfRef.current?.setPage(page)}
        />
      )}

      {totalPages > 0 && (
        <ReadAloudControls
          status={readAloud.status}
          problem={readAloud.problem}
          readingPage={readAloud.readingPage}
          speed={readAloud.speed}
          currentPage={currentPage}
          onPlay={readAloud.play}
          onPause={readAloud.pause}
          onStop={readAloud.stop}
          onChangeSpeed={readAloud.changeSpeed}
          onDismissProblem={readAloud.dismissProblem}
          onShowPage={(page) => pdfRef.current?.setPage(page)}
        />
      )}
    </Screen>
  );
}

const styles = StyleSheet.create({
  pdf: {
    // Fills Screen's rail-inset content box; window dimensions would run under the rail.
    flex: 1,
    // The viewer is light gray by default, which glares around the page in dark mode.
    backgroundColor: "transparent",
  },
});
