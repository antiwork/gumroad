const IN_APP_BROWSER_PATTERN =
  /FBAN|FBAV|Instagram|TikTok|musical_ly|Twitter for i|TwitterAndroid|com\.google\.ios\.youtube|YouTube|; wv\)|GSA\//u;

export const isInAppBrowser = (userAgent: string = typeof navigator === "undefined" ? "" : navigator.userAgent) =>
  IN_APP_BROWSER_PATTERN.test(userAgent);

export const IN_APP_BROWSER_NOTICE =
  "This page is open inside another app, where card and wallet payments can fail. Use the app's menu to open it in Safari or Chrome, then try again.";
