import { assertDefined } from "@/lib/assert";

export const env = {
  EXPO_PUBLIC_GUMROAD_URL: assertDefined(process.env.EXPO_PUBLIC_GUMROAD_URL, "EXPO_PUBLIC_GUMROAD_URL is not set"),
  EXPO_PUBLIC_GUMROAD_API_URL: assertDefined(
    process.env.EXPO_PUBLIC_GUMROAD_API_URL,
    "EXPO_PUBLIC_GUMROAD_API_URL is not set",
  ),
  EXPO_PUBLIC_SENTRY_DSN: process.env.EXPO_PUBLIC_SENTRY_DSN,
};
