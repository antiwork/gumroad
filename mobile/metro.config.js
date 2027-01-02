const { withUniwindConfig } = require("uniwind/metro");
const { getSentryExpoConfig } = require("@sentry/react-native/metro");

const config = getSentryExpoConfig(__dirname, {
  annotateReactComponents: true,
});

config.resolver.blockList = [...(config.resolver.blockList || []), /\.env\.build\.local$/];

// Force @tanstack/query-core to resolve its legacy (CJS) build instead of the
// modern ESM build. The modern build uses native JS private fields (#field),
// which are incompatible with Babel's loose-mode class-properties transform
// shipped by @react-native/babel-preset. The mismatch causes a runtime
// "TypeError: attempted to use private field on non-instance" on Hermes.
config.resolver.resolveRequest = (context, moduleName, platform) => {
  if (moduleName === "@tanstack/query-core") {
    return context.resolveRequest({ ...context, unstable_conditionNames: ["require"] }, moduleName, platform);
  }
  return context.resolveRequest(context, moduleName, platform);
};

const uniwindConfig = withUniwindConfig(config, {
  cssEntryFile: "./app/global.css",
});

// Uniwind's resolver rewrites every `react-native` import outside react-native itself to
// `uniwind/components`, whose styled wrappers are not constructible — react-native-pdf
// subclasses FlatList, so that rewrite makes app/pdf-viewer.tsx throw at require time and the
// PDF screen never loads. Hand react-native-pdf the real module instead.
const resolvesWithUniwind = uniwindConfig.resolver.resolveRequest;

// Packages that only work on a phone. The web build takes the file named here in their place.
const webStandIns = {
  "@expo/ui/community/menu": require.resolve("./components/ui/menu.web.tsx"),
  "@sentry/react-native": require.resolve("./web-stand-ins/sentry.ts"),
  "expo-file-system": require.resolve("./web-stand-ins/expo-file-system.ts"),
  "expo-secure-store": require.resolve("./web-stand-ins/expo-secure-store.ts"),
  "react-native-context-menu-view": require.resolve("./web-stand-ins/react-native-context-menu-view.tsx"),
  "react-native-linear-gradient": require.resolve("./web-stand-ins/react-native-linear-gradient.tsx"),
  "react-native-pdf": require.resolve("./web-stand-ins/react-native-pdf.ts"),
  "react-native-track-player": require.resolve("./web-stand-ins/react-native-track-player.ts"),
  "react-native-webview": require.resolve("./web-stand-ins/react-native-webview.tsx"),
};

const layeredStyleSheet = require.resolve("./web-stand-ins/react-native-web-style-sheet.js");

const resolvesForWeb = (context, moduleName, platform) => {
  const standIn = webStandIns[moduleName];
  if (standIn) return { type: "sourceFile", filePath: standIn };
  // Uniwind has no web file for InputAccessoryView.
  if (moduleName.endsWith("/InputAccessoryView")) return context.resolveRequest(context, moduleName, platform);
  if (moduleName === "./createOrderedCSSStyleSheet") return { type: "sourceFile", filePath: layeredStyleSheet };
  // Each font has a copy beside it that is less than half the size and that only browsers can read.
  return resolvesWithUniwind(context, moduleName.replace(/\.ttf$/, ".woff2"), platform);
};

uniwindConfig.resolver.resolveRequest = (context, moduleName, platform) => {
  if (platform === "web") return resolvesForWeb(context, moduleName, platform);

  if (moduleName === "react-native" && context.originModulePath.includes("node_modules/react-native-pdf/")) {
    return context.resolveRequest(context, moduleName, platform);
  }

  return resolvesWithUniwind(context, moduleName, platform);
};

module.exports = uniwindConfig;
