import { ForceUpdateScreen } from "@/components/force-update-screen";
import { HeaderCloseButton } from "@/components/header-close-button";
import { RouteTeardownBreadcrumb, recordFocusedRoutePattern } from "@/components/route-teardown-breadcrumb";
import { useMinimumVersion } from "@/components/use-minimum-version";
import { useNavigationTheme } from "@/components/use-navigation-theme";
import { useNavigationContainerRef, useSegments, Stack, ThemeProvider } from "expo-router";
import * as ScreenOrientation from "expo-screen-orientation";
import { StatusBar } from "expo-status-bar";
import { useEffect } from "react";
import { Platform, StyleSheet, View } from "react-native";
import { GestureHandlerRootView } from "react-native-gesture-handler";
import { useCSSVariable } from "uniwind";
import { setupPlayer } from "../components/use-audio-player-sync";
import { usePushNotifications } from "../components/use-push-notifications";
import { useRevenueWidget } from "@/components/use-revenue-widget";
import { headerOptions } from "@/lib/header-options";
import { AuthProvider } from "../lib/auth-context";
import { QueryProvider } from "../lib/query-client";
import { Sentry, navigationIntegration } from "../lib/sentry";
import "./global.css";

const PushNotificationRegistrar = () => {
  usePushNotifications();
  return null;
};

const RevenueWidgetUpdater = () => {
  useRevenueWidget();
  return null;
};

const ForceUpdateGuard = () => {
  const { needsUpdate } = useMinimumVersion();
  if (!needsUpdate) return null;
  return (
    <View style={StyleSheet.absoluteFill} className="z-50">
      <ForceUpdateScreen />
    </View>
  );
};

const RootLayout = () => {
  const ref = useNavigationContainerRef();
  const [background, bodyBg, grouped] = useCSSVariable([
    "--color-background",
    "--color-body-bg",
    "--color-grouped",
  ]) as string[];
  const navigationTheme = useNavigationTheme();

  const settingsOptions = {
    headerStyle: Platform.OS === "android" ? { backgroundColor: grouped } : undefined,
    contentStyle: { backgroundColor: grouped },
  };

  // The stack default is the colour of gumroad.com for the web pages; a page drawn by the app sits on the app's.
  const nativePageOptions = { headerStyle: { backgroundColor: background } };

  recordFocusedRoutePattern(useSegments());

  useEffect(() => {
    if (ref?.current) {
      navigationIntegration.registerNavigationContainer(ref);
    }
  }, [ref]);

  useEffect(() => {
    setupPlayer().catch((error) => {
      console.error("Failed to setup player:", error);
    });
  }, []);

  useEffect(() => {
    const orientationRequest =
      Platform.OS === "ios" && Platform.isPad
        ? ScreenOrientation.unlockAsync()
        : ScreenOrientation.lockAsync(ScreenOrientation.OrientationLock.PORTRAIT_UP);
    orientationRequest.catch((error) => {
      console.error("Failed to lock app orientation:", error);
    });
  }, []);

  return (
    <GestureHandlerRootView style={{ flex: 1, backgroundColor: background }}>
      <QueryProvider>
        <AuthProvider>
          <PushNotificationRegistrar />
          <RevenueWidgetUpdater />
          <ForceUpdateGuard />
          <ThemeProvider value={navigationTheme}>
            <Stack
              screenLayout={(props) => <RouteTeardownBreadcrumb {...props} />}
              screenOptions={{
                ...headerOptions,
                headerStyle: { backgroundColor: bodyBg },
                headerBackButtonDisplayMode: "minimal",
              }}
            >
              <Stack.Screen name="login" options={{ title: "Sign in", headerShown: false, animation: "none" }} />
              <Stack.Screen name="index" options={{ headerShown: false, animation: "none" }} />
              <Stack.Screen name="(tabs)" options={{ title: "Back", headerShown: false, animation: "none" }} />
              <Stack.Screen name="purchase/[token]" options={{ title: "" }} />
              <Stack.Screen name="sales-export" options={{ title: "Export all sales" }} />
              <Stack.Screen name="settings/index" options={{ ...settingsOptions, title: "Account" }} />
              <Stack.Screen name="settings/preferences" options={{ ...settingsOptions, title: "Settings" }} />
              <Stack.Screen name="web/[page]" options={{ title: "" }} />
              <Stack.Screen name="settings/profile" options={{ title: "Edit profile" }} />
              <Stack.Screen name="settings/payments" options={{ title: "Payout settings" }} />
              <Stack.Screen
                name="create-product"
                options={{
                  title: "Create product",
                  animation: "slide_from_bottom",
                  gestureEnabled: false,
                  headerLeft: () => <HeaderCloseButton />,
                }}
              />
              <Stack.Screen
                name="edit-product"
                options={{ title: "Edit product", headerLeft: () => <HeaderCloseButton /> }}
              />
              <Stack.Screen name="post/[id]" options={{ ...nativePageOptions, title: "" }} />
              <Stack.Screen name="pdf-viewer" options={{ title: "PDF" }} />
              <Stack.Screen name="+not-found" options={{ ...nativePageOptions, title: "Not found" }} />
            </Stack>
          </ThemeProvider>
          {/* iOS already matches the status bar to the light or dark appearance. A style set here goes stale: web views save it when they mount and put it back later. */}
          {Platform.OS === "android" ? <StatusBar style="auto" /> : null}
        </AuthProvider>
      </QueryProvider>
    </GestureHandlerRootView>
  );
};

export default Sentry.wrap(RootLayout);
