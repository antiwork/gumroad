import { StyledWebView } from "@/components/styled";
import { Button } from "@/components/ui/button";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Screen } from "@/components/ui/screen";
import { Text } from "@/components/ui/text";
import { useAuth } from "@/lib/auth-context";
import { env } from "@/lib/env";
import { safeOpenURL } from "@/lib/open-url";
import { useWebViewSession } from "@/lib/use-webview-session";
import { buildAuthenticatedWebViewUrl, nativeScreenForWebViewUrl } from "@/lib/webview-url";
import * as Sentry from "@sentry/react-native";
import { useFocusEffect, useRouter } from "expo-router";
import { useCallback, useEffect, useRef, useState } from "react";
import { View } from "react-native";
import { WebView as BaseWebView } from "react-native-webview";
import type {
  WebViewErrorEvent,
  WebViewHttpErrorEvent,
  WebViewOpenWindowEvent,
} from "react-native-webview/lib/WebViewTypes";

const gumroadOrigin = new URL(env.EXPO_PUBLIC_GUMROAD_URL).origin;

const webViewInternalSchemes = ["about:", "data:", "blob:", "javascript:"];

const isWebViewInternalUrl = (url: string) => {
  const lower = url.toLowerCase();
  return webViewInternalSchemes.some((scheme) => lower.startsWith(scheme));
};

const isAllowedInWebView = (url: string) => {
  try {
    return new URL(url).origin === gumroadOrigin;
  } catch {
    return false;
  }
};

const isProductEditUrl = (url: string) => {
  try {
    const parsed = new URL(url);
    return parsed.origin === gumroadOrigin && /^\/products\/[^/]+\/edit/.test(parsed.pathname);
  } catch {
    return false;
  }
};

const buildCreateProductUrl = (token: string) =>
  buildAuthenticatedWebViewUrl("/products/new", token, { display: "mobile_app" });

const PageLoading = () => (
  <View className="absolute inset-0 items-center justify-center bg-body-bg">
    <LoadingSpinner size="large" />
  </View>
);

const CreateProductScreen = () => {
  const router = useRouter();
  const webViewRef = useRef<BaseWebView>(null);
  const reloadOnReturnRef = useRef(false);
  const [hasError, setHasError] = useState(false);
  const [reloadKey, setReloadKey] = useState(0);
  const { refreshCreatorStatus } = useAuth();
  const hasCreatedProductRef = useRef(false);
  const {
    accessToken,
    handleAuthenticationHttpError,
    handleAuthenticationNavigation,
    handleSessionLoad,
    handleSessionLoadError,
    isLoading,
    url,
    webViewKey,
  } = useWebViewSession(buildCreateProductUrl, { syncExternalToken: false });

  const mainUrlRef = useRef(url);

  const handleShouldStartLoadWithRequest = useCallback(
    (request: { url: string; mainDocumentURL?: string }) => {
      if (request.mainDocumentURL && request.url !== request.mainDocumentURL) return true;
      if (handleAuthenticationNavigation(request.url)) return false;
      if (request.url === url || isWebViewInternalUrl(request.url)) return true;
      const nativeScreen = nativeScreenForWebViewUrl(request.url);
      if (nativeScreen) {
        reloadOnReturnRef.current = true;
        router.push(nativeScreen);
        return false;
      }
      if (isAllowedInWebView(request.url)) return true;
      safeOpenURL(request.url);
      return false;
    },
    [handleAuthenticationNavigation, router, url],
  );

  const handleOpenWindow = useCallback((event: WebViewOpenWindowEvent) => {
    safeOpenURL(event.nativeEvent.targetUrl);
  }, []);

  const handleRetry = useCallback(() => {
    mainUrlRef.current = url;
    setHasError(false);
    setReloadKey((k) => k + 1);
  }, [url]);

  const handleError = useCallback(
    (event: WebViewErrorEvent) => {
      handleSessionLoadError({ token: accessToken });
      if (event.nativeEvent.url !== mainUrlRef.current) return;
      setHasError(true);
      Sentry.captureException(new Error(`Create product WebView load error: ${event.nativeEvent.description}`));
    },
    [accessToken, handleSessionLoadError],
  );

  const handleHttpError = useCallback(
    (event: WebViewHttpErrorEvent) => {
      if (handleAuthenticationHttpError(event.nativeEvent)) return;
      if (event.nativeEvent.url !== mainUrlRef.current) return;
      setHasError(true);
      Sentry.captureException(
        new Error(
          `Create product WebView HTTP error ${event.nativeEvent.statusCode}: ${event.nativeEvent.description}`,
        ),
      );
    },
    [handleAuthenticationHttpError],
  );

  useEffect(() => {
    mainUrlRef.current = url;
    setHasError(false);
  }, [url]);

  useFocusEffect(
    useCallback(() => {
      if (!reloadOnReturnRef.current) return;
      reloadOnReturnRef.current = false;
      setHasError(false);
      webViewRef.current?.reload();
    }, []),
  );

  useEffect(
    () => () => {
      if (hasCreatedProductRef.current) void refreshCreatorStatus();
    },
    [refreshCreatorStatus],
  );

  if (isLoading || url === null) return <PageLoading />;

  return (
    <Screen>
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
        startInLoadingState
        renderLoading={() => <PageLoading />}
        onShouldStartLoadWithRequest={handleShouldStartLoadWithRequest}
        onOpenWindow={handleOpenWindow}
        onNavigationStateChange={(navState) => {
          mainUrlRef.current = navState.url;
          if (isProductEditUrl(navState.url)) hasCreatedProductRef.current = true;
        }}
        onLoad={(event) => {
          handleSessionLoad({ token: accessToken, url: event.nativeEvent.url });
        }}
        onError={handleError}
        onHttpError={handleHttpError}
      />
      {hasError ? (
        <View className="absolute inset-0 items-center justify-center gap-4 bg-body-bg p-6">
          <Text className="text-center text-lg font-bold text-foreground">Something went wrong</Text>
          <Text className="text-center font-sans text-muted">
            We couldn&apos;t load the product creation page. Please check your connection and try again.
          </Text>
          <Button onPress={handleRetry}>
            <Text>Retry</Text>
          </Button>
        </View>
      ) : null}
    </Screen>
  );
};

export default CreateProductScreen;
