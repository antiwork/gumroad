import { ListMessage } from "@/components/list-message";
import { PageIndicator } from "@/components/page-indicator";
import { PdfNavigationSheet } from "@/components/pdf-navigation-sheet";
import { PdfToolbar, type PdfViewMode } from "@/components/pdf-toolbar";
import { ReadAloudControls } from "@/components/read-aloud-controls";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Screen } from "@/components/ui/screen";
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
import { StyleSheet, View } from "react-native";
import Pdf, { PdfRef, TableContent } from "react-native-pdf";
import { useCSSVariable } from "uniwind";
import { safeOpenURL } from "@/lib/open-url";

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
  const backgroundColor = useCSSVariable("--color-body-bg") as string;
  const cancelDownloadRef = useRef<(() => void) | null>(null);
  const [currentPage, setCurrentPage] = useState(initialPage ? Number(initialPage) : 1);
  const currentPageRef = useRefToLatest(currentPage);
  const [totalPages, setTotalPages] = useState(0);
  const [viewMode, setViewMode] = useState<PdfViewMode>("single");
  const [startPage, setStartPage] = useState(currentPage);
  const [tableOfContents, setTableOfContents] = useState<TableContent[]>([]);
  const [showTocModal, setShowTocModal] = useState(false);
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

  const switchViewMode = (mode: PdfViewMode) => {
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

  const sharePdf = async () => {
    setIsSharing(true);
    try {
      const isAvailable = await Sharing.isAvailableAsync();
      if (!isAvailable) return;
      const sharedUri = cachedUri ?? (await downloadPdfFile()).uri;
      await shareFile(sharedUri);
    } finally {
      setIsSharing(false);
    }
  };

  return (
    <Screen>
      <Stack.Screen options={{ title: title ?? "PDF" }} />
      <PdfToolbar
        viewMode={viewMode}
        isSharing={isSharing}
        onShare={() => void sharePdf()}
        onOpenNavigation={() => setShowTocModal(true)}
        onChangeViewMode={switchViewMode}
      />
      {downloadError && fileUnavailable ? (
        <ListMessage
          className="flex-1 justify-center"
          title="This PDF isn't available in the app"
          description="Open the product on gumroad.com, or contact the seller if it doesn't open there."
        />
      ) : pdfError || downloadError ? (
        <ListMessage
          className="flex-1 justify-center"
          title="Unable to load this PDF"
          description="The file may be temporarily unavailable."
          action={{
            label: "Try again",
            onPress: () => {
              setPdfError(false);
              setPdfKey((k) => k + 1);
              if (downloadError) {
                cancelDownloadRef.current?.();
                cancelDownloadRef.current = downloadPdf();
              }
            },
          }}
        />
      ) : !cachedUri || isDownloading ? (
        <View className="flex-1 items-center justify-center">
          <LoadingSpinner testID="loading-spinner" />
        </View>
      ) : (
        <Pdf
          key={`${viewMode}-${pdfKey}`}
          ref={pdfRef}
          source={{ uri: cachedUri }}
          // The viewer is light gray by default, and Android paints white behind the page when this is transparent.
          style={[styles.pdf, { backgroundColor }]}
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
  },
});
