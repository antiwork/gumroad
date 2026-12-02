import { readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import ts from "typescript";
import { describe, expect, it } from "vitest";

import {
  codeSplittingGroups,
  COMMON_MAX_SOURCE_BYTES,
  manualChunks,
  SHELL_ENTRY,
} from "../../../config/vite/manual-chunks";

type FakeModule = { imports?: string[]; lazy?: string[]; bytes?: number };
const SMALL_MODULE_BYTES = 100;
const contextFor = (graph: Record<string, FakeModule>) => ({
  getModuleInfo: (id: string) => {
    const module = graph[id];
    if (!module) return null;
    return {
      importedIds: module.imports ?? [],
      dynamicallyImportedIds: module.lazy ?? [],
      code: "x".repeat(module.bytes ?? SMALL_MODULE_BYTES),
    };
  },
});

// The shell imports React, the Inertia bootstrap and a tracking helper, and lazy-loads two pages.
// The custom HTML analytics entry also imports the tracking helper. The product page lazy-loads
// the review editor, which the checkout page imports statically.
const ENTRYPOINTS = dirname(SHELL_ENTRY);
const INERTIA = join(ENTRYPOINTS, "inertia.js");
const ANALYTICS_ENTRY = join(ENTRYPOINTS, "custom_html_analytics.ts");
const CHECKOUT = "/repo/app/javascript/pages/Checkout/Show.tsx";
const PRODUCT = "/repo/app/javascript/pages/Products/Show.tsx";
const REACT = "/repo/node_modules/react/index.js";
const PHONE = "/repo/node_modules/libphonenumber-js/index.js";
const DATE_FNS = "/repo/node_modules/date-fns/format.js";
const TRACKING = "/repo/app/javascript/utils/third_party_tracking.ts";
const LAYOUT = "/repo/app/javascript/inertia/layout.tsx";
const PRICE_TAG = "/repo/app/javascript/components/Product/PriceTag.tsx";
const FORMATTER = "/repo/app/javascript/utils/currency.ts";
const REVIEWS = "/repo/app/javascript/components/Product/Reviews.tsx";
const DATED = "/repo/app/javascript/components/Product/Dated.tsx";
const VIEW_EVENT = "/repo/app/javascript/utils/view_event.ts";
const ADDRESS = "/repo/app/javascript/components/Checkout/AddressFields.tsx";
const REVIEW_EDITOR = "/repo/app/javascript/components/ReviewEditor.tsx";
const REVIEW_PROMPT = "/repo/app/javascript/components/ReviewPrompt.tsx";
const LODASH_MAP = "/repo/node_modules/lodash/map.js";
const context = contextFor({
  [SHELL_ENTRY]: { imports: [INERTIA, TRACKING] },
  [INERTIA]: { imports: [REACT, LAYOUT], lazy: [CHECKOUT, PRODUCT] },
  [ANALYTICS_ENTRY]: { imports: [TRACKING, VIEW_EVENT] },
  [REACT]: {},
  // Big, but already loaded with the shell, so it doesn't count against `common`.
  [LAYOUT]: { imports: [REACT], bytes: COMMON_MAX_SOURCE_BYTES },
  [TRACKING]: {},
  [CHECKOUT]: { imports: [REACT, PHONE, PRICE_TAG, REVIEWS, DATED, VIEW_EVENT, ADDRESS, REVIEW_PROMPT] },
  [PRODUCT]: { imports: [REACT, PRICE_TAG, REVIEWS, DATED, VIEW_EVENT, REVIEW_PROMPT], lazy: [REVIEW_EDITOR] },
  [PHONE]: {},
  [PRICE_TAG]: { imports: [REACT, LAYOUT, FORMATTER] },
  [FORMATTER]: {},
  [REVIEWS]: { bytes: COMMON_MAX_SOURCE_BYTES },
  [DATED]: { imports: [DATE_FNS] },
  [DATE_FNS]: {},
  [VIEW_EVENT]: {},
  [ADDRESS]: {},
  [REVIEW_EDITOR]: {},
  [REVIEW_PROMPT]: { imports: [REVIEW_EDITOR] },
});

const SOURCE_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const REPO_ROOT = resolve(SOURCE_ROOT, "../..");
const MODULE_FILE = /\.(?:[cm]?js|jsx|tsx?)$/u;
const { options: COMPILER_OPTIONS } = ts.parseJsonConfigFileContent(
  ts.readConfigFile(join(REPO_ROOT, "tsconfig.json"), (path) => ts.sys.readFile(path)).config,
  ts.sys,
  REPO_ROOT,
);
const STATIC_IMPORT = /^(?:import|export)\s(?:[^"';]*?\sfrom\s)?["'](?<specifier>[^"']+)["']/gmu;

// Transpiling drops imports whose names are only used as types, as the bundler does, so the walk
// follows exactly the imports that ship. Cached because the pages share most of their modules.
const importsByFile = new Map<string, string[]>();
const staticImports = (file: string) => {
  let imports = importsByFile.get(file);
  if (!imports) {
    const { outputText } = ts.transpileModule(readFileSync(file, "utf8"), {
      fileName: file,
      compilerOptions: {
        module: ts.ModuleKind.ESNext,
        target: ts.ScriptTarget.ESNext,
        jsx: ts.JsxEmit.Preserve,
        verbatimModuleSyntax: false,
      },
    });
    imports = [...outputText.matchAll(STATIC_IMPORT)].map(({ groups }) => groups?.specifier ?? "");
    importsByFile.set(file, imports);
  }
  return imports;
};

// Every source file and npm package a page reaches through static imports: what loads before it mounts.
const staticClosure = (page: string) => {
  const files = new Set<string>();
  const packages = new Set<string>();
  const pending = [join(SOURCE_ROOT, page)];
  for (let file = pending.pop(); file !== undefined; file = pending.pop()) {
    if (files.has(file)) continue;
    files.add(file);
    for (const specifier of staticImports(file)) {
      const resolved = ts.resolveModuleName(specifier, file, COMPILER_OPTIONS, ts.sys).resolvedModule;
      // Unresolved local specifiers are assets (styles, `?url` images), which hold no imports.
      if (resolved?.isExternalLibraryImport || (!resolved && !/^[.$]/u.test(specifier))) packages.add(specifier);
      else if (resolved && MODULE_FILE.test(resolved.resolvedFileName)) pending.push(resolved.resolvedFileName);
    }
  }
  return { files: [...files].map((file) => file.slice(SOURCE_ROOT.length + 1)), packages: [...packages] };
};

const STOREFRONT_PAGES = [
  "pages/Products/Show.tsx",
  "pages/Products/Profile/Show.tsx",
  "pages/Products/Discover/Show.tsx",
  "pages/Users/Show.tsx",
];

// No visible failure if these regress — the app still works, just ships extra bytes.
describe("Inertia page bundle boundaries", () => {
  it("keeps colocated page tests out of the page glob", async () => {
    const source = (await import("$app/entrypoints/inertia.js?raw")).default.replace(/\/\/[^\n]*/gu, "");
    const globs = [...source.matchAll(/import\.meta\.glob\(\[([^\]]+)\]\)/gu)].map(([, args = ""]) => args);
    expect(globs).not.toHaveLength(0);
    for (const args of globs) expect(args).toMatch(/!\.\.\/pages\/\*\*\/\*\.test\./u);

    const included = Object.keys(import.meta.glob(["../pages/**/*.tsx", "!../pages/**/*.test.tsx"])).map(String);
    const unfiltered = Object.keys(import.meta.glob("../pages/**/*.tsx")).map(String);
    expect(unfiltered.some((key) => key.endsWith(".test.tsx"))).toBe(true);
    expect(included.some((key) => key.includes(".test."))).toBe(false);
  });

  it("pins Vite's dynamic-import helper to the vendor chunk", async () => {
    const configSource = (await import("../../../vite.config.ts?raw")).default.replace(/\/\/[^\n]*/gu, "");
    expect(configSource).toMatch(/from\s+["']\.\/config\/vite\/manual-chunks\.ts["']/u);
    expect(configSource).toMatch(/groups:\s*codeSplittingGroups/u);

    expect(manualChunks("vite/preload-helper", context)).toBe("vendor");
    expect(manualChunks("\0vite/preload-helper.js", context)).toBe("vendor");
    expect(manualChunks("/node_modules/pdfjs-dist/build/pdf.js", context)).toBe("vendor-pdf");
  });

  it("keeps packages that only lazy-loaded pages import out of the vendor chunk", () => {
    expect(manualChunks(REACT, context)).toBe("vendor");
    expect(manualChunks(PHONE, context)).toBeUndefined();
    expect(manualChunks(CHECKOUT, context)).toBeUndefined();
  });

  it("puts the shell's own code in one chunk, apart from what standalone entries also load", () => {
    expect(manualChunks(SHELL_ENTRY, context)).toBe("app");
    expect(manualChunks(INERTIA, context)).toBe("app");
    expect(manualChunks(LAYOUT, context)).toBe("app");
    expect(manualChunks(TRACKING, context)).toBe("app-shared");
  });

  it("puts small modules that several lazy pages share in one chunk", () => {
    expect(manualChunks(PRICE_TAG, context)).toBe("common");
    expect(manualChunks(FORMATTER, context)).toBe("common");

    // Used by one page, so it ships inside that page's chunk.
    expect(manualChunks(ADDRESS, context)).toBeUndefined();
    // Too big to load on every page that uses `common`.
    expect(manualChunks(REVIEWS, context)).toBeUndefined();
    // `common` would pull in its imports, and with them date-fns.
    expect(manualChunks(DATED, context)).toBeUndefined();
    expect(manualChunks(DATE_FNS, context)).toBe("vendor-date");
    // The custom HTML analytics would start loading `common`.
    expect(manualChunks(VIEW_EVENT, context)).toBeUndefined();
    // The review editor is lazy-loaded, so neither it nor what imports it can load with every page.
    expect(manualChunks(REVIEW_EDITOR, context)).toBeUndefined();
    expect(manualChunks(REVIEW_PROMPT, context)).toBeUndefined();
  });

  it("fills lodash, then vendor, app-shared, app and common", () => {
    const fills = [LODASH_MAP, REACT, TRACKING, LAYOUT, PRICE_TAG].map((id) => {
      const groups = codeSplittingGroups.filter((group) => group.name(id, context) !== null);
      expect(groups).toHaveLength(1);
      return { chunk: groups[0]?.name(id, context), priority: groups[0]?.priority ?? -1 };
    });

    expect(fills.map(({ chunk }) => chunk)).toEqual(["vendor-lodash", "vendor", "app-shared", "app", "common"]);
    const priorities = fills.map(({ priority }) => priority);
    expect(priorities).toEqual([...priorities].sort((a, b) => b - a));
    expect(new Set(priorities).size).toBe(priorities.length);
  });

  it.each(STOREFRONT_PAGES)("keeps the rich text editor off the blocking path of %s", (page) => {
    const { files, packages } = staticClosure(page);
    // Guards against the walker silently resolving nothing.
    expect(files).toEqual(expect.arrayContaining(["components/Profile/Sections.tsx", "components/Product/index.tsx"]));

    expect(
      packages.filter((name) => /^(?:@tiptap\/|prosemirror-|lowlight|highlight\.js|react-sortablejs)/u.test(name)),
    ).toEqual([]);
    expect(
      files.filter((file) =>
        /^components\/(?:RichTextEditor|ProductEdit\/ProductTab\/DescriptionEditor|Profile\/EditSections|Product\/Description|Product\/SectionEditor|Profile\/RichTextSection)\.tsx$/u.test(
          file,
        ),
      ),
    ).toEqual([]);
  });

  // Checkout imports ConfigurationSelector for its pricing helpers.
  it.each([...STOREFRONT_PAGES, "pages/Checkout/Show.tsx"])(
    "keeps the call calendar off the blocking path of %s",
    (page) => {
      const { files, packages } = staticClosure(page);
      expect(files).toContain("components/Product/ConfigurationSelector.tsx");

      expect(packages).not.toContain("react-day-picker");
      expect(files).not.toContain("components/ui/Calendar.tsx");
    },
  );
});
