import { readdirSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import type { Rolldown } from "vite";

type ModuleInfo = Pick<Rolldown.ModuleInfo, "importedIds" | "dynamicallyImportedIds" | "code">;
type ChunkingContext = { getModuleInfo(id: string): ModuleInfo | null };
type ChunkName = "vendor" | `vendor-${string}` | "app-shared" | "app" | "common";

const ENTRYPOINTS_DIR = fileURLToPath(new URL("../../app/javascript/entrypoints/", import.meta.url));

// Every page's layout loads this entry; it imports `inertia.js`, which lazy-loads each page.
export const SHELL_ENTRY = join(ENTRYPOINTS_DIR, "base.ts");

// A module that two or more lazy chunks import goes in `common` when it and everything it imports
// outside the shell add up to less than this much source. Rolldown would otherwise give it its own
// file, usually a few hundred bytes. Raising it trades bytes on every page for fewer files.
export const COMMON_MAX_SOURCE_BYTES = 2 * 1024;

type ModuleGraph = { shell: Set<string>; standalone: Set<string>; common: Set<string> };

// Keyed by the entry's ModuleInfo, which rolldown reuses within one chunking pass, so a rebuild
// recomputes the sets instead of reading a stale graph.
const graphCache = new WeakMap<ModuleInfo, ModuleGraph>();

function closure(context: ChunkingContext, from: string, { exclude = new Set<string>(), dynamic = false } = {}) {
  const modules = new Set<string>();
  const pending = [from];
  for (let id = pending.pop(); id !== undefined; id = pending.pop()) {
    if (modules.has(id) || exclude.has(id)) continue;
    modules.add(id);
    const info = context.getModuleInfo(id);
    pending.push(...(info?.importedIds ?? []), ...((dynamic && info?.dynamicallyImportedIds) || []));
  }
  return modules;
}

function moduleGraph(context: ChunkingContext) {
  const entry = context.getModuleInfo(SHELL_ENTRY);
  // An empty set would silently put every package back on the lazy path, so fail the build.
  if (!entry) throw new Error(`Shell entry ${SHELL_ENTRY} is not in the module graph`);
  let graph = graphCache.get(entry);
  if (graph) return graph;

  const shell = closure(context, SHELL_ENTRY);

  // Entries loaded without the shell, such as the analytics on custom HTML pages. They import a few
  // shell modules, which go in `app-shared` so those pages don't download all of `app`.
  const standalone = new Set<string>();
  for (const file of readdirSync(ENTRYPOINTS_DIR, { recursive: true, encoding: "utf8" })) {
    const id = join(ENTRYPOINTS_DIR, file);
    if (shell.has(id) || !context.getModuleInfo(id)) continue;
    for (const module of closure(context, id)) standalone.add(module);
  }

  const lazyEntries = new Set(
    [...closure(context, SHELL_ENTRY, { dynamic: true })].flatMap(
      (id) => context.getModuleInfo(id)?.dynamicallyImportedIds ?? [],
    ),
  );

  const importerCount = new Map<string, number>();
  for (const lazy of lazyEntries) {
    for (const id of closure(context, lazy, { exclude: shell }))
      importerCount.set(id, (importerCount.get(id) ?? 0) + 1);
  }

  // `common` captures the static imports of its modules too, so the whole closure has to fit.
  const fitsInCommon = (from: string) => {
    let bytes = 0;
    const seen = new Set<string>();
    const queue = [from];
    for (let id = queue.pop(); id !== undefined; id = queue.pop()) {
      if (seen.has(id) || shell.has(id)) continue;
      seen.add(id);
      // A lazy entry or a named vendor chunk would then load with every page, and a standalone
      // entry would start loading `common`.
      if (lazyEntries.has(id) || standalone.has(id) || vendorChunk(id)) return false;
      const info = context.getModuleInfo(id);
      bytes += info?.code?.length ?? 0;
      if (bytes >= COMMON_MAX_SOURCE_BYTES) return false;
      queue.push(...(info?.importedIds ?? []));
    }
    return true;
  };

  const common = new Set<string>();
  for (const [id, count] of importerCount) {
    if (count >= 2 && fitsInCommon(id)) common.add(id);
  }

  graph = { shell, standalone, common };
  graphCache.set(entry, graph);
  return graph;
}

function vendorChunk(id: string): ChunkName | undefined {
  if (!id.includes("node_modules")) return;

  // Recharts and epubjs both use CommonJS lodash. A group also captures its dependencies, so without
  // its own, earlier-filled chunk lodash lands in vendor-charts and the EPUB reader downloads the charts.
  if (/node_modules[\\/]lodash[\\/]/u.test(id)) {
    return "vendor-lodash";
  }

  // Rich-text editor (Tiptap + ProseMirror) — self-contained, ~97KB gzip
  if (id.includes("/@tiptap/") || id.includes("/prosemirror-")) {
    return "vendor-editor";
  }

  // Charts (Recharts + D3) — self-contained, ~82KB gzip
  if (id.includes("/recharts/") || id.includes("/d3-") || id.includes("/recharts-scale/") || id.includes("/victory-")) {
    return "vendor-charts";
  }

  // Braintree / PayPal — self-contained, ~41KB gzip
  if (id.includes("/braintree-web/") || id.includes("/@paypal/")) {
    return "vendor-payments";
  }

  // EPUB reader — loaded only from the buyer's EPUB read page
  if (
    id.includes("/epubjs/") ||
    id.includes("/jszip/") ||
    id.includes("/localforage/") ||
    id.includes("/@xmldom/xmldom/") ||
    id.includes("/event-emitter/") ||
    id.includes("/marks-pane/") ||
    id.includes("/path-webpack/")
  ) {
    return "vendor-epub";
  }

  // date-fns — ~16KB gzip, in one file instead of one for each set of pages that imports a piece.
  if (id.includes("/date-fns/") || id.includes("/date-fns-tz/")) {
    return "vendor-date";
  }

  // PDF.js worker — huge (2.3MB), loaded lazily on demand
  if (id.includes("/pdfjs-dist/")) {
    return "vendor-pdf";
  }
}

export function manualChunks(id: string, context: ChunkingContext): ChunkName | undefined {
  // Before the node_modules check: this helper is not always under node_modules, and
  // leaving it unpinned lets rollup park it in a lazy chunk every page then statically imports.
  if (id.includes("vite/preload-helper")) return "vendor";

  const vendor = vendorChunk(id);
  if (vendor) return vendor;

  const { shell, standalone, common } = moduleGraph(context);

  // `vendor`, `app-shared` and `app` are on every page's blocking path, so they hold only what the
  // shell imports statically. The set is closed under static imports, so none imports a page chunk.
  if (shell.has(id)) {
    if (id.includes("node_modules")) return "vendor";
    return standalone.has(id) ? "app-shared" : "app";
  }

  if (common.has(id)) return "common";
}

// A group also captures the static imports of its modules, and rolldown fills higher-priority
// groups first. This order keeps `app` from taking React out of `vendor`, and `app` and `common`
// from taking the modules standalone entries need out of `app-shared`.
const FILL_ORDER = ["vendor-lodash", "vendor", "app-shared", "app", "common"] as const;

const fillStep = (chunk: ChunkName) => {
  if (chunk === "vendor-lodash" || !chunk.startsWith("vendor")) return chunk;
  return "vendor";
};

export const codeSplittingGroups = FILL_ORDER.map((step, index) => ({
  name: (id: string, context: ChunkingContext) => {
    const chunk = manualChunks(id, context);
    return chunk && fillStep(chunk) === step ? chunk : null;
  },
  priority: FILL_ORDER.length - index,
}));
