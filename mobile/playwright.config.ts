import { defineConfig } from "@playwright/test";

const port = 8090;
const site = `http://gumroad.localhost:${port}`;

export default defineConfig({
  testDir: "tests/browser",
  testMatch: "*.e2e.ts",
  timeout: 60 * 1000,
  expect: { timeout: 15 * 1000 },
  use: { baseURL: site, channel: "chrome" },
  webServer: {
    command: "npm run build:web && node tests/browser/server.mjs",
    url: `http://localhost:${port}`,
    timeout: 10 * 60 * 1000,
    env: {
      PORT: String(port),
      EXPO_PUBLIC_GUMROAD_URL: site,
      EXPO_PUBLIC_GUMROAD_API_URL: `http://api.gumroad.localhost:${port}`,
      EXPO_PUBLIC_GUMROAD_CLIENT_ID: "phone-only-client-id",
      EXPO_PUBLIC_MOBILE_TOKEN: "phone-only-token",
    },
  },
});
