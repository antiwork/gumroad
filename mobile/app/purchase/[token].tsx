import { ContentPageNav, TocPage } from "@/components/content-page-nav";
import { PurchaseMenu } from "@/components/library/purchase-menu";
import { fetchPurchaseDetail, usePurchase } from "@/components/library/use-purchases";
import { ListMessage } from "@/components/list-message";
import { MiniAudioPlayer } from "@/components/mini-audio-player";
import { PurchaseAudioFiles } from "@/components/purchase-audio-files";
import { StyledWebView } from "@/components/styled";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Screen } from "@/components/ui/screen";
import { ReadAloudControls } from "@/components/read-aloud-controls";
import { useAddRecentPurchase } from "@/components/library/use-recent-products";
import { useAudioPlayerSync } from "@/components/use-audio-player-sync";
import { useEpubReadAloud } from "@/components/use-epub-read-aloud";
import { assertDefined } from "@/lib/assert";
import { orderAudioFilesForPlayback } from "@/lib/audio-playlist";
import { productFileDownloadUrl } from "@/lib/download-url";
import { env } from "@/lib/env";
import { cacheFileDestination, downloadFileWithRetry, fileDisplayNames, FileUnavailableError } from "@/lib/file-utils";
import { safeOpenURL } from "@/lib/open-url";
import { shareFile } from "@/lib/share";
import { useWebViewSession } from "@/lib/use-webview-session";
import { WEBVIEW_STALL_TIMEOUT_MS } from "@/lib/webview-stall";
import {
  buildAuthenticatedWebViewUrl,
  bundledPurchaseFromUrl,
  isStorefrontUrl,
  isWebBuildPlayerUrl,
  webReaderUrl,
} from "@/lib/webview-url";
import { Stack, useLocalSearchParams, useRouter } from "expo-router";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import * as Sentry from "@sentry/react-native";
import { Alert, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { WebView as BaseWebView, WebViewMessageEvent } from "react-native-webview";
import type { WebViewHttpErrorEvent } from "react-native-webview/lib/WebViewTypes";

// See antiwork/gumroad:app/javascript/components/Download/Interactions.tsx
type ClickPayload = {
  resourceId: string;
  isDownload: boolean;
  isPost: boolean;
  type?: string | null;
  extension?: string | null;
  isPlaying?: "true" | "false" | null;
  resumeAt?: string | null;
  contentLength?: string | null;
};

type ClickMessage = {
  type: "click";
  payload: ClickPayload;
};

type TocDataMessage = {
  type: "tocData";
  payload: {
    pages: TocPage[];
    activePageIndex: number;
  };
};

const webViewInternalSchemes = ["about:", "data:", "blob:", "javascript:"];

const isWebViewInternalUrl = (url: string) => {
  const lower = url.toLowerCase();
  return webViewInternalSchemes.some((scheme) => lower.startsWith(scheme));
};

export default function DownloadScreen() {
  const { token, urlRedirectExternalId } = useLocalSearchParams<{ token: string; urlRedirectExternalId: string }>();
  const [isDownloading, setIsDownloading] = useState(false);
  const [loadFailed, setLoadFailed] = useState(false);
  const [reloadCount, setReloadCount] = useState(0);
  const webViewLoadedRef = useRef(false);
  const automaticRetryUsedRef = useRef(false);
  const [tocPages, setTocPages] = useState<TocDataMessage["payload"]["pages"]>([]);
  const [activePageIndex, setActivePageIndex] = useState(0);
  const purchase = usePurchase(urlRedirectExternalId);
  const addRecentPurchase = useAddRecentPurchase();
  const router = useRouter();
  const webViewRef = useRef<BaseWebView>(null);
  const buildPurchaseUrl = useCallback(
    (accessToken: string) =>
      buildAuthenticatedWebViewUrl(`/d/${encodeURIComponent(token)}`, accessToken, { display: "mobile_app" }),
    [token],
  );
  const {
    accessToken,
    handleAuthenticationHttpError,
    handleAuthenticationNavigation,
    handleSessionLoad,
    handleSessionLoadError,
    isLoading,
    url,
    webViewKey,
  } = useWebViewSession(buildPurchaseUrl);

  const { pauseAudio, playAudio, activeResourceId, isPlaying } = useAudioPlayerSync(webViewRef);
  const epubReadAloud = useEpubReadAloud(webViewRef);
  const { bottom } = useSafeAreaInsets();
  const audioFiles = purchase?.file_data?.filter((file) => file.filegroup === "audio") ?? [];
  const audioFileNames = useMemo(
    () =>
      fileDisplayNames(
        (purchase?.file_data ?? []).filter((file) => file.filegroup === "audio").map((file) => file.name),
      ),
    [purchase?.file_data],
  );
  const showAudioFiles = audioFiles.length > 0;

  // Download URLs embed the url_redirect token, which can go stale by the time the user taps a
  // file (for example after the app sat backgrounded). Refetching the purchase yields a current
  // token to rebuild the URL from.
  const refreshDownloadUrl = useCallback(
    async (productFileId: string) => {
      const detail = await fetchPurchaseDetail(assertDefined(urlRedirectExternalId), assertDefined(accessToken));
      return productFileDownloadUrl(detail.product.url_redirect_token, productFileId);
    },
    [urlRedirectExternalId, accessToken],
  );

  const downloadFile = (productFileId: string, fileName: string) =>
    downloadFileWithRetry(productFileDownloadUrl(token, productFileId), cacheFileDestination(productFileId, fileName), {
      refreshUrl: () => refreshDownloadUrl(productFileId),
    });

  useEffect(() => {
    if (purchase) addRecentPurchase(purchase);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [purchase?.unique_permalink]);

  useEffect(() => {
    if (url === null || isLoading || loadFailed) return;
    webViewLoadedRef.current = false;
    const timeout = setTimeout(() => {
      if (webViewLoadedRef.current) return;
      if (automaticRetryUsedRef.current) {
        Sentry.captureMessage("Purchase WebView stalled after the automatic retry", {
          level: "error",
          tags: { screen: "purchase" },
        });
        setLoadFailed(true);
        return;
      }
      automaticRetryUsedRef.current = true;
      Sentry.captureMessage("Purchase WebView stalled, reloading once", {
        level: "warning",
        tags: { screen: "purchase" },
      });
      setReloadCount((count) => count + 1);
    }, WEBVIEW_STALL_TIMEOUT_MS);
    return () => clearTimeout(timeout);
  }, [url, isLoading, reloadCount, loadFailed]);

  const handleWebViewRetry = useCallback(() => {
    webViewLoadedRef.current = false;
    automaticRetryUsedRef.current = false;
    setLoadFailed(false);
    setReloadCount((count) => count + 1);
  }, []);

  const handleShouldStartLoadWithRequest = useCallback(
    (request: { url: string; navigationType: string; mainDocumentURL?: string }) => {
      // Allow loading iframes, e.g. video embeds
      if (request.mainDocumentURL && request.url !== request.mainDocumentURL) return true;
      if (handleAuthenticationNavigation(request.url)) return false;
      if (isWebBuildPlayerUrl(request.url, token)) {
        router.push({ pathname: "/web-build-player", params: { token, title: purchase?.name ?? "" } });
        return false;
      }
      // A product of a bundle. This screen downloads and plays files with its own token, which does not cover them.
      const bundledPurchase = bundledPurchaseFromUrl(request.url);
      if (bundledPurchase && bundledPurchase.token !== token) {
        router.push({ pathname: "/purchase/[token]", params: bundledPurchase });
        return false;
      }
      if (isStorefrontUrl(request.url)) {
        safeOpenURL(request.url);
        return false;
      }
      if (
        request.url === url ||
        request.url.startsWith(env.EXPO_PUBLIC_GUMROAD_URL) ||
        request.url.startsWith("https://challenges.cloudflare.com/") ||
        request.url.startsWith("https://connect-js.stripe.com/") ||
        isWebViewInternalUrl(request.url)
      )
        return true;
      safeOpenURL(request.url);
      return false;
    },
    [handleAuthenticationNavigation, purchase?.name, router, token, url],
  );

  const handleNativePageChange = useCallback((pageIndex: number) => {
    webViewRef.current?.postMessage(JSON.stringify({ type: "mobileAppPageChange", payload: { pageIndex } }));
  }, []);

  const playAudioFile = useCallback(
    async (resourceId: string, resumeAt?: number) => {
      if (resourceId === activeResourceId && isPlaying) {
        await pauseAudio();
        return;
      }
      const allAudioFiles = purchase?.file_data?.filter((fileData) => fileData.filegroup === "audio") ?? [];
      const audioFileNamesById = new Map(allAudioFiles.map((file, index) => [file.id, audioFileNames[index]]));
      const allAudioTracks = orderAudioFilesForPlayback(allAudioFiles).map((fileData) => ({
        uri: productFileDownloadUrl(token, fileData.id),
        resourceId: fileData.id,
        title: audioFileNamesById.get(fileData.id) ?? purchase?.name,
        urlRedirectId: purchase?.url_redirect_external_id,
        purchaseId: purchase?.purchase_id,
        resumeAt: fileData.latest_media_location?.location,
        contentLength: fileData.content_length,
      }));
      await playAudio({
        resourceId,
        resumeAt,
        artist: purchase?.creator_name,
        artistUrl: purchase?.creator_profile_url,
        artwork: purchase?.thumbnail_url,
        tracks: allAudioTracks,
      });
    },
    [activeResourceId, isPlaying, pauseAudio, playAudio, purchase, token, audioFileNames],
  );

  const handleNativeAudioFilePlay = useCallback(
    async (resourceId: string) => {
      try {
        await playAudioFile(resourceId);
      } catch (error) {
        console.error("Audio playback failed:", error);
        Sentry.captureException(error);
        Alert.alert("Audio Playback Failed", error instanceof Error ? error.message : "Failed to play audio file");
      }
    },
    [playAudioFile],
  );

  const handleMessage = async (event: WebViewMessageEvent) => {
    const data = event.nativeEvent.data;
    try {
      const message = JSON.parse(data) as ClickMessage | TocDataMessage;
      if (epubReadAloud.handleMessage(message)) return;
      console.info("WebView message received:", message);

      if (message.type === "tocData") {
        const pages = message.payload.pages;
        setTocPages(pages);
        setActivePageIndex(Math.min(message.payload.activePageIndex, Math.max(pages.length - 1, 0)));
        return;
      }

      if (message.type !== "click") {
        console.warn("Unknown message from webview:", message);
        return;
      }

      const fileData = purchase?.file_data?.find((f) => f.id === message.payload.resourceId);

      if (message.payload.isPost) {
        router.push({
          pathname: "/post/[id]",
          params: {
            id: message.payload.resourceId,
            purchaseId: purchase?.purchase_id,
          },
        });
        return;
      }

      if (message.payload.extension === "PDF" && !message.payload.isDownload) {
        // A file the seller made stream-only has no download_url, and the native viewer needs a download.
        if (fileData && !fileData.download_url) {
          const readerUrl = JSON.stringify(webReaderUrl(token, message.payload.resourceId));
          webViewRef.current?.injectJavaScript(`window.location.assign(${readerUrl}); true;`);
          return;
        }
        router.push({
          pathname: "/pdf-viewer",
          params: {
            uri: productFileDownloadUrl(token, message.payload.resourceId),
            title: purchase?.name,
            fileName: fileData?.name,
            urlRedirectId: purchase?.url_redirect_external_id,
            productFileId: message.payload.resourceId,
            purchaseId: purchase?.purchase_id,
            initialPage: fileData?.latest_media_location?.location ?? message.payload.resumeAt,
          },
        });
        return;
      }
      if (message.payload.type === "audio" && !message.payload.isDownload) {
        // The web row's isPlaying claim can go stale (it only receives player-info messages for
        // the current track, so a row left behind by auto-advance or track end still claims to
        // be playing). Trust the native player's state instead of the row's.
        await playAudioFile(
          message.payload.resourceId,
          message.payload.resumeAt ? Number(message.payload.resumeAt) : undefined,
        );
        return;
      }
      if (fileData?.filegroup === "video" && !message.payload.isDownload) {
        router.push({
          pathname: "/video-player",
          params: {
            uri: productFileDownloadUrl(token, message.payload.resourceId),
            streamingUrl: fileData.streaming_url,
            title: purchase?.name,
            urlRedirectId: purchase?.url_redirect_external_id,
            productFileId: message.payload.resourceId,
            purchaseId: purchase?.purchase_id,
            initialPosition: fileData.latest_media_location?.location ?? message.payload.resumeAt ?? undefined,
            contentLength: fileData.content_length,
          },
        });
        return;
      }

      setIsDownloading(true);
      const fallbackName = message.payload.extension
        ? `${message.payload.resourceId}.${message.payload.extension.toLowerCase()}`
        : message.payload.resourceId;
      const downloadedFile = await downloadFile(message.payload.resourceId, fileData?.name ?? fallbackName);
      await shareFile(downloadedFile.uri);
    } catch (error) {
      console.error("Download failed:", error, data);
      if (!(error instanceof FileUnavailableError)) Sentry.captureException(error);
      Alert.alert("Download Failed", error instanceof Error ? error.message : "Failed to download file");
    } finally {
      setIsDownloading(false);
    }
  };

  if (isLoading || url === null) {
    return (
      <View className="flex-1 items-center justify-center bg-body-bg">
        <LoadingSpinner size="large" />
      </View>
    );
  }

  return (
    <Screen>
      <Stack.Screen options={{ title: purchase?.name ?? "" }} />
      {purchase ? <PurchaseMenu purchase={purchase} /> : null}
      <StyledWebView
        key={`${webViewKey}-${reloadCount}`}
        ref={webViewRef}
        source={{ uri: url }}
        className="flex-1 bg-transparent"
        webviewDebuggingEnabled
        incognito
        pullToRefreshEnabled
        thirdPartyCookiesEnabled
        mediaPlaybackRequiresUserAction={false}
        // On iPhone, WebKit refuses to play video inside the page unless this is on, and instead takes it over in a fullscreen player. Embedded players (like the Loom videos sellers put in course lessons) ask to stay inline and can stall when that takeover happens.
        allowsInlineMediaPlayback
        // Android blocks the HTML5 fullscreen API in WebViews unless this is enabled, so videos playing inline (like embedded players in rich content) would have a fullscreen button that does nothing. iOS ignores this prop.
        allowsFullscreenVideo
        originWhitelist={["*"]}
        onShouldStartLoadWithRequest={handleShouldStartLoadWithRequest}
        onOpenWindow={(event) => {
          const targetUrl = event.nativeEvent.targetUrl;
          if (
            handleShouldStartLoadWithRequest({ url: targetUrl, navigationType: "click" }) &&
            !isWebViewInternalUrl(targetUrl)
          )
            safeOpenURL(targetUrl);
        }}
        onLoadStart={epubReadAloud.reset}
        onLoad={(event) => {
          webViewLoadedRef.current = true;
          handleSessionLoad({ token: accessToken, url: event.nativeEvent.url });
        }}
        onError={() => {
          webViewLoadedRef.current = false;
          handleSessionLoadError({ token: accessToken });
        }}
        onHttpError={(event: WebViewHttpErrorEvent) => {
          handleAuthenticationHttpError(event.nativeEvent);
        }}
        onMessage={handleMessage}
      />
      {isDownloading && (
        <View className="absolute inset-0 items-center justify-center bg-scrim">
          <LoadingSpinner size="large" />
        </View>
      )}
      {loadFailed ? (
        <ListMessage
          className="absolute inset-0 justify-center bg-body-bg"
          title="This product didn't load"
          description="Check your connection and try again. If it keeps happening, close and reopen the app."
          action={{ label: "Try again", onPress: handleWebViewRetry }}
        />
      ) : null}
      {showAudioFiles && !epubReadAloud.isReaderOpen ? (
        <PurchaseAudioFiles
          files={audioFiles.map((file, index) => ({ id: file.id, name: audioFileNames[index] }))}
          onPlay={(id) => {
            void handleNativeAudioFilePlay(id);
          }}
          activeResourceId={activeResourceId}
        />
      ) : null}
      <View className="bg-body-bg">
        {epubReadAloud.isReaderOpen ? (
          <ReadAloudControls
            variant="bar"
            status={epubReadAloud.status}
            problem={epubReadAloud.problem}
            speed={epubReadAloud.speed}
            onPlay={epubReadAloud.play}
            onPause={epubReadAloud.pause}
            onStop={epubReadAloud.stop}
            onChangeSpeed={epubReadAloud.changeSpeed}
            onDismissProblem={epubReadAloud.dismissProblem}
          />
        ) : null}
        <MiniAudioPlayer />
      </View>
      {tocPages.length > 0 && !epubReadAloud.isReaderOpen && (
        <ContentPageNav pages={tocPages} activePageIndex={activePageIndex} onPageChange={handleNativePageChange} />
      )}
      <View style={{ paddingBottom: bottom }} />
    </Screen>
  );
}
