import type * as PhoneSentry from "@sentry/react-native";

export { addBreadcrumb, captureEvent, captureException, captureMessage, init, setUser } from "@sentry/react";

export const wrap: typeof PhoneSentry.wrap = (component) => component;

export const reactNavigationIntegration = () => ({
  name: "ReactNavigation",
  registerNavigationContainer: () => undefined,
});
