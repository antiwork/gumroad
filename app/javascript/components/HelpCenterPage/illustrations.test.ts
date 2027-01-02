import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

import { articleBanner, categorySticker, helpCenterHero } from "./illustrations";

// The categories and articles live in YAML on the Rails side. Reading the slugs from there keeps
// the pictures in step with them: a new category without a sticker fails here, and so does a
// banner left behind by an article whose slug changed.
const helpCenterModels = resolve(dirname(fileURLToPath(import.meta.url)), "../../../models/help_center");
const slugsIn = (file: string) =>
  [...readFileSync(resolve(helpCenterModels, file), "utf8").matchAll(/^\s+slug: "([^"]+)"$/gmu)].flatMap((match) =>
    match[1] ? [match[1]] : [],
  );

const BANNER_ARTICLES = ["13-getting-paid", "66-gumroads-fees", "149-adding-a-product"];

describe("help center illustrations", () => {
  it("has a sticker for every category", () => {
    const categorySlugs = slugsIn("categories.yml");

    expect(categorySlugs.length).toBeGreaterThan(0);
    for (const slug of categorySlugs) expect(categorySticker(slug), slug).toMatch(/\.svg|^data:image\/svg/u);
  });

  it("has no sticker for a category it does not know", () => {
    expect(categorySticker("999-not-a-category")).toBeUndefined();
  });

  it("only has banners for articles that exist, each with alt text", () => {
    const articleSlugs = slugsIn("articles.yml");

    for (const slug of BANNER_ARTICLES) {
      expect(articleSlugs, slug).toContain(slug);
      expect(articleBanner(slug)?.alt, slug).toMatch(/\S/u);
    }
    expect(articleBanner("198-your-gumroad-library")).toBeUndefined();
  });

  it("describes the hero picture", () => {
    expect(helpCenterHero.alt).toContain("How?");
  });
});
