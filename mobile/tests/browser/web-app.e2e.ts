import { expect, type Page, test } from "@playwright/test";
import fs from "node:fs";
import path from "node:path";
import { brotliCompressSync } from "node:zlib";

const LIBRARY_JAVASCRIPT_LIMIT_KB = 500;

const root = path.join(__dirname, "../..");
const filesIn = (folder: string) => fs.readdirSync(path.join(root, folder), { recursive: true, encoding: "utf8" });

const signedIn = { name: "signed_in", value: "yes", domain: ".gumroad.localhost", path: "/" };

const expectProduct = (page: Page) => expect(page.getByText("A field guide to moss").first()).toBeVisible();

test("the Library of a signed-in buyer shows a product", async ({ context, page }) => {
  await context.addCookies([signedIn]);
  await page.goto("/library");
  await expectProduct(page);
});

test("a signed-out buyer goes to the login page, which knows the way back", async ({ page }) => {
  await page.goto("/library");
  await expect(page).toHaveURL("/login?next=%2Flibrary");
  await expect(page.getByText("A page of gumroad.com")).toBeVisible();
});

test("Log out ends the session", async ({ context, page }) => {
  await context.addCookies([signedIn]);
  await page.goto("/settings");
  await page.getByText("Log out").click();
  await expect(page).toHaveURL("/login?next=%2Fsettings");
  await expect(page.getByText("A page of gumroad.com")).toBeVisible();
});

test("the header draws its buttons, and they work", async ({ context, page }) => {
  await context.addCookies([signedIn]);
  await page.goto("/library");
  await page.getByRole("button", { name: "Filter library" }).click();
  await expect(page.getByText("Oldest first")).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(page.getByText("Oldest first")).toBeHidden();
  await page.getByRole("button", { name: "Account" }).click();
  await expect(page).toHaveURL("/settings");
});

test("a purchase page stays once it has loaded, and opens its files itself", async ({ context, page }) => {
  await context.addCookies([signedIn]);
  await page.clock.install();
  await page.goto("/purchase/1?id=1&urlRedirectExternalId=1&title=Moss&uri=%2Fmoss.pdf", {
    waitUntil: "networkidle",
  });
  const purchase = page.frameLocator("iframe");
  await expect(purchase.getByText("A page of gumroad.com")).toBeVisible();
  expect(await purchase.locator("body").evaluate(() => "ReactNativeWebView" in window)).toBe(false);
  // Without a word from the frame, the screen loads the page again after 15 seconds and shows an error after 30.
  for (let round = 0; round < 3; round++) await page.clock.fastForward(16_000);
  await expect(page.getByText("This product didn't load")).toBeHidden();
});

test("a post shows its text, and a script in it cannot act for the buyer", async ({ context, page }) => {
  await context.addCookies([signedIn]);
  await page.goto("/post/1");
  const post = page.frameLocator("iframe");
  await expect(post.getByText("It stays green under the snow.")).toBeVisible();
  await expect(post.getByText("My origin is null")).toBeVisible();
});

test("a link in a post opens in a tab that has its own sign-in and storage", async ({ baseURL, context, page }) => {
  await context.addCookies([signedIn]);
  await page.goto("/post/1");
  const opened = context.waitForEvent("page");
  await page.frameLocator("iframe").getByText("More about moss").click();
  const tab = await opened;
  await tab.waitForURL("/terms");
  expect(await tab.evaluate(() => window.origin)).toBe(baseURL);
});

test("a link to a file in a post downloads it", async ({ context, page }) => {
  await context.addCookies([signedIn]);
  await page.goto("/post/1");
  const download = page.waitForEvent("download");
  await page.frameLocator("iframe").getByText("Pictures of moss").click();
  expect((await download).suggestedFilename()).toBe("moss.zip");
});

test("the Library stays under its limit of JavaScript", async ({ context, page }) => {
  await context.addCookies([signedIn]);
  const scripts: Promise<Buffer>[] = [];
  page.on("response", (response) => {
    if (response.request().resourceType() === "script") scripts.push(response.body());
  });
  await page.goto("/library", { waitUntil: "networkidle" });
  await expectProduct(page);
  const sizes = (await Promise.all(scripts)).map((script) => brotliCompressSync(script).length / 1024);
  const total = sizes.reduce((sum, size) => sum + size, 0);
  expect(total).toBeGreaterThan(0);
  expect(total).toBeLessThanOrEqual(LIBRARY_JAVASCRIPT_LIMIT_KB);
});

test("the build holds no key of the phone apps", () => {
  const scripts = filesIn("dist").filter((file) => file.endsWith(".js"));
  expect(scripts).not.toEqual([]);
  expect(
    scripts.filter((file) => fs.readFileSync(path.join(root, "dist", file), "utf8").includes("phone-only")),
  ).toEqual([]);
});

const pages = filesIn("app")
  .filter((file) => file.endsWith(".tsx") && !/_layout|\+|\.web\./.test(file))
  .map((file) =>
    `/${file}`
      .replace(/\/\(.+?\)|(\/index)?\.tsx$/g, "")
      .replace("[page]", "receipt")
      .replace(/\[.+?\]/, "1"),
  );

for (const pathname of pages) {
  test(`${pathname || "/"} opens without an error`, async ({ context, page }) => {
    await context.addCookies([signedIn]);
    const errors: Error[] = [];
    page.on("pageerror", (error) => {
      // Chrome starts a video only after a click, and here nobody clicks.
      if (error.name !== "NotAllowedError") errors.push(error);
    });
    await page.goto(`${pathname}?id=1&urlRedirectExternalId=1&title=Moss&uri=%2Fmoss.pdf`, {
      waitUntil: "networkidle",
    });
    await expect(page.locator("#root > *").first()).toBeAttached();
    expect(errors).toEqual([]);
  });
}
