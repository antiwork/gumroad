import { ConfigContext, ExpoConfig } from "expo/config";

export default ({ config }: ConfigContext): ExpoConfig => ({
  ...config,
  name: "Gumroad",
  slug: "gumroad",
  version: "2026.12.24",
  orientation: "default",
  icon: "./assets/images/icon.png",
  scheme: "gumroadmobile",
  userInterfaceStyle: "automatic",
  ios: {
    buildNumber: "1",
    supportsTablet: true,
    bundleIdentifier: process.env.IOS_BUNDLE_NAME,
    icon: {
      light: "./assets/images/icon.png",
      dark: "./assets/images/icon-dark.png",
      tinted: "./assets/images/icon-tinted.png",
    },
    infoPlist: {
      UIBackgroundModes: ["audio", "remote-notification", "fetch"],
      ITSAppUsesNonExemptEncryption: false,
      UIDesignRequiresCompatibility: true,
      NSCameraUsageDescription:
        "Gumroad needs access to your camera when you choose to take a photo or video to upload.",
      NSMicrophoneUsageDescription:
        "Gumroad needs access to your microphone when you choose to record a video to upload.",
      NSPhotoLibraryAddUsageDescription:
        "Gumroad needs access to save files to your photo library when you choose to download content.",
    },
  },
  android: {
    adaptiveIcon: {
      backgroundColor: "#FFFFFF",
      foregroundImage: "./assets/images/android-icon-foreground.png",
      backgroundImage: "./assets/images/android-icon-background.png",
      monochromeImage: "./assets/images/android-icon-monochrome.png",
    },
    predictiveBackGestureEnabled: false,
    package: process.env.ANDROID_BUNDLE_NAME,
    googleServicesFile: "./google-services.json",
  },
  web: {
    output: "static",
    favicon: "./assets/images/favicon.png",
  },
  plugins: [
    "./plugins/gradle-memory",
    "./plugins/android-release-optimization",
    "./plugins/android-large-heap",
    "./plugins/android-portrait-orientation",
    "./plugins/ios-pod-deployment-target",
    "expo-router",
    [
      "expo-screen-orientation",
      {
        initialOrientation: "PORTRAIT_UP",
      },
    ],
    [
      "expo-font",
      {
        fonts: [
          "./assets/fonts/ABCFavorit-Regular-custom.ttf",
          "./assets/fonts/ABCFavorit-Bold-custom.ttf",
          "./assets/fonts/ABCFavorit-RegularItalic-custom.ttf",
          "./assets/fonts/ABCFavorit-BoldItalic-custom.ttf",
        ],
        android: {
          fonts: [
            {
              fontFamily: "ABC Favorit",
              fontDefinitions: [
                { path: "./assets/fonts/ABCFavorit-Regular-custom.ttf", weight: 400 },
                { path: "./assets/fonts/ABCFavorit-Bold-custom.ttf", weight: 700 },
                { path: "./assets/fonts/ABCFavorit-RegularItalic-custom.ttf", weight: 400, style: "italic" },
                { path: "./assets/fonts/ABCFavorit-BoldItalic-custom.ttf", weight: 700, style: "italic" },
              ],
            },
          ],
        },
      },
    ],
    [
      "expo-splash-screen",
      {
        image: "./assets/images/splash-icon.png",
        imageWidth: 200,
        resizeMode: "contain",
        backgroundColor: "#ffffff",
        dark: {
          backgroundColor: "#000000",
        },
      },
    ],
    "expo-secure-store",
    "expo-web-browser",
    [
      "expo-notifications",
      {
        sounds: ["./assets/sounds/chaching.wav"],
      },
    ],
    [
      "expo-video",
      {
        supportsPictureInPicture: true,
      },
    ],
    "expo-image",
    "expo-sharing",
    [
      "expo-widgets",
      {
        widgets: [
          {
            name: "RevenueWidget",
            displayName: "Gumroad",
            description: "Revenue totals",
            contentMarginsDisabled: true,
            supportedFamilies: ["systemSmall"],
          },
        ],
      },
    ],
    [
      "react-native-android-widget",
      {
        fonts: ["./assets/fonts/ABCFavorit-Regular-custom.ttf", "./assets/fonts/ABCFavorit-Bold-custom.ttf"],
        widgets: [
          {
            name: "RevenueWidget",
            label: "Gumroad",
            description: "Revenue totals",
            previewImage: "./assets/images/widget-preview.png",
            minWidth: "110dp",
            minHeight: "110dp",
            targetCellWidth: 2,
            targetCellHeight: 2,
            resizeMode: "horizontal|vertical",
            updatePeriodMillis: 1800000,
          },
        ],
      },
    ],
    [
      "@sentry/react-native/expo",
      {
        organization: process.env.SENTRY_ORG,
        project: process.env.SENTRY_PROJECT,
      },
    ],
  ],
  experiments: {
    typedRoutes: true,
    reactCompiler: true,
  },
  extra: {},
});
