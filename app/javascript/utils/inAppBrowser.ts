const IN_APP_BROWSER_PATTERN =
  /FBAN|FBAV|Instagram|TikTok|musical_ly|Twitter for i|TwitterAndroid|com\.google\.ios\.youtube|YouTube|; wv\)|GSA\//u;

export const isInAppBrowser = (userAgent: string = typeof navigator === "undefined" ? "" : navigator.userAgent) =>
  IN_APP_BROWSER_PATTERN.test(userAgent);

// Shown only after a payment failed. The app is a possible cause, not a certain one.
export const IN_APP_BROWSER_NOTICE =
  "Your payment didn't go through. This can happen when this page is open inside another app. Copy the link and open it in Safari or Chrome to try again.";
