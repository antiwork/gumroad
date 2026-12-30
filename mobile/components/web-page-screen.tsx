import { HeaderSaveButton } from "@/components/header-save-button";
import { ListMessage } from "@/components/list-message";
import { StyledWebView } from "@/components/styled";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Screen } from "@/components/ui/screen";
import { cacheFileDestination } from "@/lib/file-utils";
import { safeOpenURL } from "@/lib/open-url";
import { shareFile } from "@/lib/share";
import { useWebViewSession } from "@/lib/use-webview-session";
import {
  buildAuthenticatedWebViewUrl,
  gumroadPathname,
  isBrowserPageUrl,
  isSignedInPageUrl,
  nativeScreenForWebViewUrl,
  purchaseTokenFromUrl,
} from "@/lib/webview-url";
import * as Sentry from "@sentry/react-native";
import { type NavigationAction, Stack, useFocusEffect, useNavigation, usePreventRemove, useRouter } from "expo-router";
import { useCallback, useEffect, useRef, useState } from "react";
import { Alert, Platform, View } from "react-native";
import { WebView as BaseWebView, WebViewMessageEvent } from "react-native-webview";
import type {
  FileDownloadEvent,
  WebViewErrorEvent,
  WebViewHttpErrorEvent,
  WebViewOpenWindowEvent,
} from "react-native-webview/lib/WebViewTypes";

const allowedHostSuffixes = [".stripe.com", ".paypal.com", ".cloudflare.com"];

const webViewInternalSchemes = ["about:", "data:", "blob:", "javascript:"];

const isWebViewInternalUrl = (url: string) => {
  const lower = url.toLowerCase();
  return webViewInternalSchemes.some((scheme) => lower.startsWith(scheme));
};

const isPaymentProviderUrl = (url: string) => {
  try {
    const { hostname } = new URL(url);
    return allowedHostSuffixes.some((suffix) => hostname === suffix.slice(1) || hostname.endsWith(suffix));
  } catch {
    return false;
  }
};

const isAllowedInWebView = (url: string) =>
  isPaymentProviderUrl(url) || (gumroadPathname(url) !== null && !isBrowserPageUrl(url));

/** Fetches a file inside the page and posts its name and its content, or null when that fails. */
const fetchFileScript = (url: string) => `(async () => {
  const send = (name, data) =>
    window.ReactNativeWebView.postMessage(JSON.stringify({ type: "fileDownloaded", name, data }));
  try {
    const response = await fetch(${JSON.stringify(url)}, { credentials: "same-origin" });
    const disposition = response.headers.get("content-disposition");
    if (!response.ok || !disposition) throw new Error();
    const name = /filename="([^"]+)"/.exec(disposition)?.[1] ?? "file";
    const reader = new FileReader();
    reader.onload = () => send(name, reader.result.slice(reader.result.indexOf(",") + 1));
    reader.onerror = () => send("", null);
    reader.readAsDataURL(await response.blob());
  } catch {
    send("", null);
  }
})(); true;`;

/** Shows a signed-in page of gumroad.com as a screen of the app. */
export const WebPageScreen = ({ title, path, hasSave = false }: { title: string; path: string; hasSave?: boolean }) => {
  const webViewRef = useRef<BaseWebView>(null);
  const router = useRouter();
  const navigation = useNavigation();
  const [canSave, setCanSave] = useState(false);
  const [canGoBack, setCanGoBack] = useState(false);
  const [hasLoaded, setHasLoaded] = useState(false);
  const [hasError, setHasError] = useState(false);
  const [reloadKey, setReloadKey] = useState(0);
  const {
    accessToken,
    handleAuthenticationHttpError,
    handleAuthenticationNavigation,
    handleSessionLoad,
    handleSessionLoadError,
    isLoading,
    url,
    webViewKey,
  } = useWebViewSession(
    useCallback((token) => buildAuthenticatedWebViewUrl(path, token, { display: "mobile_app" }), [path]),
    { syncExternalToken: false },
  );

  const mainUrlRef = useRef(url);
  const downloadingUrlRef = useRef<string | null>(null);
  const reloadOnReturnRef = useRef(false);

  // Going back first retraces the steps taken inside the page, then leaves the screen. Any other navigation, such as a
  // deep link or signing out, leaves at once: it runs again after the render that stops holding the screen.
  const [leavingAction, setLeavingAction] = useState<NavigationAction | null>(null);
  usePreventRemove(canGoBack && !hasError && leavingAction === null, ({ data: { action } }) => {
    if (action.type === "POP" || action.type === "GO_BACK") webViewRef.current?.goBack();
    else setLeavingAction(action);
  });

  useEffect(() => {
    if (leavingAction !== null) navigation.dispatch(leavingAction);
  }, [leavingAction, navigation]);

  const handleSave = useCallback(() => {
    webViewRef.current?.postMessage(JSON.stringify({ type: "mobileAppSettingsSave" }));
  }, []);

  const handlePageFile = useCallback(async ({ name, data }: { name: string; data: string | null }) => {
    try {
      if (data === null) throw new Error("The page could not fetch the file");
      const file = cacheFileDestination("web-downloads", name);
      await file.write(data, { encoding: "base64" });
      await shareFile(file.uri);
    } catch (error) {
      Sentry.captureException(error);
      Alert.alert("Download failed", "Please check your connection and try again.");
    }
  }, []);

  const handleMessage = useCallback(
    (event: WebViewMessageEvent) => {
      let message: { type?: string; canUpdate?: boolean; name?: string; data?: string | null };
      try {
        message = JSON.parse(event.nativeEvent.data) as typeof message;
      } catch {
        return;
      }
      if (message.type === "settingsCanUpdate") setCanSave(Boolean(message.canUpdate));
      if (message.type === "fileDownloaded" && downloadingUrlRef.current !== null) {
        downloadingUrlRef.current = null;
        void handlePageFile({ name: message.name ?? "", data: message.data ?? null });
      }
    },
    [handlePageFile],
  );

  // The content of a purchase has its own screen, often the one this page was opened from.
  const openPurchase = useCallback(
    (targetUrl: string) => {
      const token = purchaseTokenFromUrl(targetUrl);
      if (token === null) return false;
      const { routes, index = 0 } = navigation.getState() ?? { routes: [] };
      const previousParams = routes[index - 1]?.params as { token?: string } | undefined;
      if (previousParams?.token === token)
        router.dismissTo({ pathname: "/purchase/[token]", params: { ...previousParams, token } });
      else router.push({ pathname: "/purchase/[token]", params: { token } });
      return true;
    },
    [navigation, router],
  );

  const handleShouldStartLoadWithRequest = useCallback(
    (request: { url: string; mainDocumentURL?: string }) => {
      if (request.mainDocumentURL && request.url !== request.mainDocumentURL) return true;
      // Starting a navigation cancels the page's running fetch, so a second tap on the same file must not start one.
      if (request.url === downloadingUrlRef.current) return false;
      if (handleAuthenticationNavigation(request.url)) return false;
      if (request.url === url || isWebViewInternalUrl(request.url)) return true;
      const nativeScreen = nativeScreenForWebViewUrl(request.url);
      if (nativeScreen !== null && nativeScreen !== path) {
        // That screen can change what this page shows. A reload would drop changes that are not saved yet.
        reloadOnReturnRef.current = !canSave;
        router.push(nativeScreen);
        return false;
      }
      if (openPurchase(request.url)) return false;
      if (isAllowedInWebView(request.url)) return true;
      safeOpenURL(request.url);
      return false;
    },
    [canSave, handleAuthenticationNavigation, openPurchase, path, router, url],
  );

  const handleOpenWindow = useCallback(
    (event: WebViewOpenWindowEvent) => {
      const { targetUrl } = event.nativeEvent;
      if (openPurchase(targetUrl)) return;
      if (isPaymentProviderUrl(targetUrl) || isSignedInPageUrl(targetUrl)) {
        webViewRef.current?.injectJavaScript(`window.location.href = ${JSON.stringify(targetUrl)}; true;`);
      } else {
        safeOpenURL(targetUrl);
      }
    },
    [openPurchase],
  );

  // iOS only: Android's web view saves files to Downloads by itself. The page fetches a file of Gumroad, because only the
  // page has the signed-in session.
  const handleFileDownload = useCallback(({ nativeEvent: { downloadUrl } }: FileDownloadEvent) => {
    if (gumroadPathname(downloadUrl) === null) {
      safeOpenURL(downloadUrl);
      return;
    }
    if (downloadingUrlRef.current !== null) return;
    downloadingUrlRef.current = downloadUrl;
    webViewRef.current?.injectJavaScript(fetchFileScript(downloadUrl));
  }, []);

  const resetPage = useCallback(() => {
    mainUrlRef.current = url;
    downloadingUrlRef.current = null;
    setCanSave(false);
    setCanGoBack(false);
    setHasLoaded(false);
    setHasError(false);
  }, [url]);

  const handleRetry = useCallback(() => {
    resetPage();
    setReloadKey((k) => k + 1);
  }, [resetPage]);

  const handleError = useCallback(
    (event: WebViewErrorEvent) => {
      handleSessionLoadError({ token: accessToken });
      // iOS only reports errors of the page itself, with the address of the page before it.
      if (Platform.OS !== "ios" && event.nativeEvent.url !== mainUrlRef.current) return;
      setCanSave(false);
      setHasError(true);
      Sentry.captureException(new Error(`${title} WebView load error: ${event.nativeEvent.description}`));
    },
    [accessToken, handleSessionLoadError, title],
  );

  const handleHttpError = useCallback(
    (event: WebViewHttpErrorEvent) => {
      if (handleAuthenticationHttpError(event.nativeEvent)) return;
      if (event.nativeEvent.url !== mainUrlRef.current) return;
      setCanSave(false);
      setHasError(true);
      Sentry.captureException(
        new Error(`${title} WebView HTTP error ${event.nativeEvent.statusCode}: ${event.nativeEvent.description}`),
      );
    },
    [handleAuthenticationHttpError, title],
  );

  useEffect(resetPage, [resetPage]);

  useFocusEffect(
    useCallback(() => {
      if (!reloadOnReturnRef.current) return;
      reloadOnReturnRef.current = false;
      setHasError(false);
      webViewRef.current?.reload();
    }, []),
  );

  if (isLoading || url === null) {
    return (
      <View className="flex-1 items-center justify-center bg-body-bg">
        <LoadingSpinner size="large" />
      </View>
    );
  }

  return (
    <Screen avoidKeyboard>
      <Stack.Screen
        options={{
          title,
          headerRight: hasSave
            ? () => <HeaderSaveButton disabled={!canSave || hasError} onPress={handleSave} />
            : undefined,
        }}
      />
      {hasLoaded ? null : (
        <View className="absolute inset-0 items-center justify-center">
          <LoadingSpinner size="large" />
        </View>
      )}
      <StyledWebView
        key={`${webViewKey}-${reloadKey}`}
        ref={webViewRef}
        source={{ uri: url }}
        className="flex-1 bg-transparent"
        webviewDebuggingEnabled={__DEV__}
        incognito
        pullToRefreshEnabled
        thirdPartyCookiesEnabled
        setSupportMultipleWindows
        javaScriptCanOpenWindowsAutomatically
        originWhitelist={["*"]}
        onMessage={handleMessage}
        onShouldStartLoadWithRequest={handleShouldStartLoadWithRequest}
        onOpenWindow={handleOpenWindow}
        onNavigationStateChange={(navState) => {
          mainUrlRef.current = navState.url;
          setCanGoBack(navState.canGoBack);
        }}
        onFileDownload={handleFileDownload}
        onLoad={(event) => {
          setHasLoaded(true);
          handleSessionLoad({ token: accessToken, url: event.nativeEvent.url });
        }}
        onError={handleError}
        onHttpError={handleHttpError}
      />
      {hasError ? (
        <ListMessage
          className="absolute inset-0 justify-center bg-body-bg"
          title="This page didn't load"
          description="Check your connection and try again."
          action={{ label: "Try again", onPress: handleRetry }}
        />
      ) : null}
    </Screen>
  );
};
