import { Editor, findChildren } from "@tiptap/core";
import { type Mark, type Node as ProseMirrorNode } from "@tiptap/pm/model";
import { EditorState, Transaction } from "@tiptap/pm/state";

import { buildDeletionOperations } from "$app/data/product_save_contract";
import { cast } from "$app/utils/cast";
import { CurrencyCode } from "$app/utils/currency";
import { isBoolean, isRecord as isPlainObject, isRecordOf, isString } from "$app/utils/guards";
import { ResponseError, request } from "$app/utils/request";

import { extensions } from "$app/components/ProductEdit/ContentTab";
import { FileEmbed } from "$app/components/ProductEdit/ContentTab/FileEmbed";
import { Product, Variant, hasPaidVariantPricing } from "$app/components/ProductEdit/state";
import { baseEditorOptions } from "$app/components/RichTextEditor";

export type SaveProductResponse = {
  warning_message?: string;
  // Client-generated id → canonical server id for variants/pages/files this save
  // created. The editor swaps its ids for these so the next save updates the
  // created records instead of re-creating them (re-creation trips the
  // server's content deletion guard, duplicates variants, or re-attaches files).
  variant_id_mappings?: Record<string, string>;
  rich_content_id_mappings?: Record<string, string>;
  rich_content_id_mappings_by_scope?: Record<string, Record<string, string>>;
  file_id_mappings?: Record<string, string>;
  // Canonical page id → file external ids removed while repairing legacy
  // content. The editor removes the same invisible nodes from its live state,
  // otherwise its next save would resubmit them as newly introduced embeds.
  rich_content_removed_file_embed_ids?: Record<string, string[]>;
  // Canonical external id → fresh post-save snapshot timestamp for every
  // alive page/variant. The editor adopts these so its next save echoes the
  // timestamps this save produced — otherwise the second save of a session
  // would echo pre-save timestamps and be rejected as stale.
  rich_content_updated_at?: Record<string, string>;
  kept_newer_content?: boolean;
  variant_updated_at?: Record<string, string>;
  // The revision token for the state this save committed. Every successful
  // save moves the product's fingerprint, so the token the editor loaded with
  // is stale as soon as the first save returns; the editor adopts this one so a
  // deletion later in the same session isn't refused as stale.
  editor_revision?: string | null;
  // Which integrations are connected as of the state this save committed. The
  // editor adopts this as its new baseline so a disconnect later in the same
  // session is recognised as a removal — see applyCanonicalIds.
  loaded_integrations?: Record<string, boolean>;
  // The same baseline, per version, keyed by variant external id.
  variant_loaded_integrations?: Record<string, Record<string, boolean>>;
  // Set when the save could not apply file deletions, so the removals it carried are still pending.
  file_deletions_skipped?: boolean;
};

const optional = (value: unknown, check: (item: unknown) => boolean) => value === undefined || check(value);
const isStringMap = (value: unknown): value is Record<string, string> => isRecordOf(value, isString);
const isStringList = (value: unknown): value is string[] => Array.isArray(value) && value.every(isString);
const isBooleanMap = (value: unknown): value is Record<string, boolean> => isRecordOf(value, isBoolean);

// The ids in a save response decide which records the next save updates instead of re-creating,
// so a response of the wrong shape is treated like an unreadable one: the seller reloads.
const isSaveProductResponse = (value: unknown): value is SaveProductResponse =>
  isPlainObject(value) &&
  optional(value.warning_message, isString) &&
  optional(value.variant_id_mappings, isStringMap) &&
  optional(value.rich_content_id_mappings, isStringMap) &&
  optional(value.rich_content_id_mappings_by_scope, (scopes) => isRecordOf(scopes, isStringMap)) &&
  optional(value.file_id_mappings, isStringMap) &&
  optional(value.rich_content_removed_file_embed_ids, (pages) => isRecordOf(pages, isStringList)) &&
  optional(value.rich_content_updated_at, isStringMap) &&
  optional(value.kept_newer_content, isBoolean) &&
  optional(value.variant_updated_at, isStringMap) &&
  optional(value.editor_revision, (revision) => revision === null || isString(revision)) &&
  optional(value.loaded_integrations, isBooleanMap) &&
  optional(value.variant_loaded_integrations, (variants) => isRecordOf(variants, isBooleanMap)) &&
  optional(value.file_deletions_skipped, isBoolean);

// The server's fail-closed answer when a save would delete version-level pages
// that are hidden by the "use the same content for all versions" flag while
// real product-level content also exists: neither side can be picked
// automatically, so the seller must make an explicit choice. Carries the
// hidden pages so the editor can present that choice.
export class HiddenVariantContentConflictError extends Error {
  constructor(
    message: string,
    public hiddenPages: { id: string; title: string | null; variant_name: string | null }[],
  ) {
    super(message);
  }
}

// The server's rejection of a save built from a stale snapshot: pages or
// variants in the payload echoed snapshot timestamps older than the stored
// rows, meaning another session saved after this session loaded. Saving would
// silently overwrite that newer content, so the server refuses before any
// mutation (see the server's Product::StaleContentWriteGuard). Carries the
// conflicting records so the editor can show the seller what changed and
// offer a reload.
export class StaleContentConflictError extends Error {
  constructor(
    message: string,
    public staleRecords: { type: "page" | "variant"; id: string; name: string | null }[],
  ) {
    super(message);
  }
}

// The save contract's refusal of a deletion authorised by a token that no
// longer describes the stored state (see Product::SaveContract). Raised before
// any mutation, so nothing was written and the removals are still pending in
// this editor session.
//
// The 409 carries NO fresh `editor_revision`, and must not: adopting one would
// authorise the session's next save — still the full stale snapshot — to delete,
// so the deletion would go through while every field another session changed in
// the meantime got reverted to this session's values. The seller confirmed a
// deletion, not an overwrite. Retrying safely means reconciling against current
// stored state, or a payload that can only delete; neither exists yet
// (gumroad-private#1532), so the recovery here is a reload — which issues a
// current token of its own.
export class StaleDeletionConflictError extends Error {}

// The server refused an ambiguous unmarked clear before writing any edits.
export class UnmarkedInstallmentPlanClearConflictError extends Error {}

// The server's error payload for a rejected save. Every conflict the editor can
// act on is discriminated by `error_code`, never by HTTP status: stale-content
// and stale-deletion both answer 409 but demand opposite handling (reload vs.
// retry), so status alone cannot tell them apart.
export type SaveProductErrorPayload = {
  error_message: string;
  error_code?: string;
  // Seconds to wait before this save is worth retrying, sent by
  // `product_save_busy` responses (the server's row lock on the product was
  // held by another save, so nothing was written).
  retry_after?: number;
  hidden_variant_pages?: { id: string; title: string | null; variant_name: string | null }[];
  stale_records?: { type: "page" | "variant"; id: string; name: string | null }[];
};

export const saveProductError = (error: SaveProductErrorPayload): Error => {
  switch (error.error_code) {
    case "hidden_variant_content_conflict":
      return new HiddenVariantContentConflictError(error.error_message, error.hidden_variant_pages ?? []);
    case "stale_content_conflict":
      return new StaleContentConflictError(error.error_message, error.stale_records ?? []);
    case "stale_deletion_conflict":
      return new StaleDeletionConflictError(error.error_message);
    case "unmarked_installment_plan_clear_conflict":
      return new UnmarkedInstallmentPlanClearConflictError(error.error_message);
    default:
      return new ResponseError(error.error_message);
  }
};

// A failed upload has no object in S3, so a saved row would point at nothing. The editor keeps the
// row on screen to be removed, but no save may carry it — the keep-all retry included.
const isFailedUpload = (file: { status?: { type?: string; uploadStatus?: { type?: string } } | null }) =>
  file.status?.type === "unsaved" && file.status.uploadStatus?.type === "failed";

export const failedUploadFileIds = (
  files: { id: string; status?: { type?: string; uploadStatus?: { type?: string } } | null }[],
) => new Set(files.filter(isFailedUpload).map((file) => file.id));

// Its embed goes with it: the node would save as content that renders nothing.
export const withoutFailedFileEmbeds = <T extends { description: object }>(
  pages: T[],
  failedFileIds: Set<string>,
): T[] =>
  failedFileIds.size === 0
    ? pages
    : pages.map((page) => ({ ...page, description: removeFileEmbedsFromRichContent(page.description, failedFileIds) }));

export const filesForSave = <
  T extends { id: string; status?: { type?: string; uploadStatus?: { type?: string } } | null },
>(
  files: T[],
  embeddedFileIds: Set<unknown>,
  keepAllFiles: boolean,
) => {
  const savable = files.filter((file) => !isFailedUpload(file) && file.status?.type !== "removed");
  return keepAllFiles ? savable : savable.filter((file) => embeddedFileIds.has(file.id));
};

const isRecord = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null;

const stripUpsellIds = (value: unknown): unknown => {
  if (Array.isArray(value)) return value.map(stripUpsellIds);
  if (!isRecord(value)) return value;

  const cloned = { ...value };
  if (cloned.type === "upsellCard" && isRecord(cloned.attrs)) {
    cloned.attrs = { ...cloned.attrs, id: null };
  }
  if ("content" in cloned) cloned.content = stripUpsellIds(cloned.content);
  return cloned;
};

export const copyRichContentPages = (
  pages: Product["rich_content"],
  generateId: () => string,
  updatedAt = new Date().toISOString(),
): Product["rich_content"] =>
  pages.map((page) => {
    const stripped = stripUpsellIds(page.description);
    const sourceId = page.source_id ?? (page.newlyAdded ? undefined : page.id);
    return {
      id: generateId(),
      newlyAdded: true,
      ...(sourceId ? { source_id: sourceId } : {}),
      ...(page.newlyAdded ? { copy_parent_id: page.id } : {}),
      title: page.title,
      ...(page.layout ? { layout: page.layout } : {}),
      description: stripped !== null && typeof stripped === "object" ? stripped : page.description,
      updated_at: updatedAt,
    };
  });

export const hasMoveSourceScope = (page: Product["rich_content"][number]) =>
  Object.prototype.hasOwnProperty.call(page, "move_source_scope");

// Moves pages between the shared scope (null) and a version scope (its id).
// The marker records explicit user intent without authorising a deletion yet:
// reversing the toggle cancels it, while a save turns move_source_id into the
// exact source-row deletion. A page that has never been saved has no source
// row, so it records the scope transition but not a deletion id.
export const prepareRichContentPagesForMove = (
  pages: Product["rich_content"],
  sourceScope: string | null,
  destinationScope: string | null,
): Product["rich_content"] =>
  pages.map((page) => {
    const moved = { ...page };
    if (hasMoveSourceScope(page) && page.move_source_scope === destinationScope) {
      const moveSourceId = moved.move_source_id;
      delete moved.move_source_scope;
      delete moved.move_source_id;
      if (moveSourceId && moved.source_id === moveSourceId) delete moved.source_id;
      return moved;
    }

    if (!hasMoveSourceScope(page)) {
      moved.move_source_scope = sourceScope;
      if (!moved.newlyAdded) {
        moved.move_source_id = moved.id;
        moved.source_id = moved.id;
      }
    }
    return moved;
  });

export const richContentMoveSourceIds = (product: Pick<Product, "rich_content" | "variants">): string[] => [
  ...new Set(
    [...product.rich_content, ...product.variants.flatMap((variant) => variant.rich_content)].flatMap((page) =>
      page.move_source_id ? [page.move_source_id] : [],
    ),
  ),
];

export const removedFileEmbedIdsForPage = (
  page: Product["rich_content"][number] | undefined,
  removedIdsByPage: Record<string, string[]>,
): string[] | undefined =>
  page ? (removedIdsByPage[page.id] ?? (page.source_id ? removedIdsByPage[page.source_id] : undefined)) : undefined;

export const reconcileConfirmedRemovalIds = (
  currentIds: string[],
  sentIds: ReadonlySet<string>,
  idMappings: Record<string, string> | undefined,
): string[] => [...new Set(currentIds.filter((id) => !sentIds.has(id)).map((id) => idMappings?.[id] ?? id))];

export const resolveServerIdMapping = (id: string, idMappings: Record<string, string>): string => {
  let resolved = id;
  const seen = new Set<string>();
  while (!seen.has(resolved)) {
    const next = idMappings[resolved];
    if (!next) break;
    seen.add(resolved);
    resolved = next;
  }
  return resolved;
};

export const canonicalRichContentScope = (
  scope: string | null | undefined,
  variantIdMappings: Record<string, string>,
): string | null | undefined => (typeof scope === "string" ? (variantIdMappings[scope] ?? scope) : scope);

export const scopedRichContentPageKey = (scope: string | null, id: string) => `${scope ?? ""}\u0000${id}`;

export const applyRichContentPageSaveResponse = (
  page: Product["rich_content"][number],
  response: SaveProductResponse,
  sentPage: Product["rich_content"][number] = page,
  currentScope?: string | null,
  sentScope?: string | null,
  mappingScope: string | null | undefined = sentScope,
): void => {
  const originalId = page.id;
  const wasNewlyAdded = page.newlyAdded;
  const currentMoveWasSent =
    hasMoveSourceScope(page) &&
    hasMoveSourceScope(sentPage) &&
    page.move_source_scope === sentPage.move_source_scope &&
    page.move_source_id === sentPage.move_source_id;
  const hasScopeContext = currentScope !== undefined && sentScope !== undefined;
  const movedAfterRequest = hasScopeContext && currentScope !== sentScope;
  const mappedSourceId = page.source_id ? response.rich_content_id_mappings?.[page.source_id] : undefined;
  if (mappedSourceId) page.source_id = mappedSourceId;
  const mappedCopyParentId = page.copy_parent_id ? response.rich_content_id_mappings?.[page.copy_parent_id] : undefined;
  if (mappedCopyParentId) {
    page.source_id = mappedCopyParentId;
    delete page.copy_parent_id;
  }
  const mappedMoveSourceId = page.move_source_id ? response.rich_content_id_mappings?.[page.move_source_id] : undefined;
  if (mappedMoveSourceId) page.move_source_id = mappedMoveSourceId;
  const mappedMoveSourceScope =
    typeof page.move_source_scope === "string" ? response.variant_id_mappings?.[page.move_source_scope] : undefined;
  if (mappedMoveSourceScope) page.move_source_scope = mappedMoveSourceScope;
  const canonicalId =
    (mappingScope !== undefined
      ? response.rich_content_id_mappings_by_scope?.[mappingScope ?? ""]?.[originalId]
      : undefined) ?? response.rich_content_id_mappings?.[originalId];
  if (canonicalId) {
    page.id = canonicalId;
    delete page.newlyAdded;
    if (movedAfterRequest) {
      // This response committed the page in sentScope, but the seller moved it
      // again while the request was running. The row just created is now the
      // exact source the next save must remove.
      page.move_source_scope = sentScope;
      page.move_source_id = canonicalId;
      page.source_id = canonicalId;
      delete page.copy_parent_id;
    } else if (hasScopeContext || currentMoveWasSent) {
      // This response committed the destination and deleted its source.
      // Matching owner scopes also cover a toggle away and back while the save
      // ran: the canonical row already exists in the final scope, so no
      // follow-up move remains.
      delete page.move_source_scope;
      delete page.move_source_id;
      delete page.source_id;
      delete page.copy_parent_id;
    } else if (hasMoveSourceScope(page) && wasNewlyAdded) {
      // The page was created in its original scope by this request, then moved
      // while the request was in flight. Its canonical id is now the source
      // the next save must delete.
      page.move_source_id = canonicalId;
      page.source_id = canonicalId;
      delete page.copy_parent_id;
    } else if (page.source_id === sentPage.source_id) {
      // A copied page's source id is temporary proof for this creation. Clear
      // it only when the completed request carried the same proof; an in-flight
      // copy or move must keep its own provenance for the next save.
      delete page.source_id;
      delete page.copy_parent_id;
    }
  }

  if (response.file_id_mappings && Object.keys(response.file_id_mappings).length > 0) {
    page.description = applyFileIdMappingsToRichContent(page.description, response.file_id_mappings);
  }
  const removedIds = removedFileEmbedIdsForPage(page, response.rich_content_removed_file_embed_ids ?? {});
  if (removedIds?.length) {
    page.description = removeFileEmbedsFromRichContent(page.description, new Set(removedIds));
  }
  const timestamp = response.rich_content_updated_at?.[page.id];
  if (timestamp) page.updated_at = timestamp;
};

const applyFileIdMappings = (value: unknown, fileIdMappings: Record<string, string>): unknown => {
  if (Array.isArray(value)) return value.map((child) => applyFileIdMappings(child, fileIdMappings));
  if (!isRecord(value)) return value;

  const mapped = { ...value };
  if (
    mapped.type === "fileEmbed" &&
    isRecord(mapped.attrs) &&
    typeof mapped.attrs.id === "string" &&
    fileIdMappings[mapped.attrs.id]
  ) {
    mapped.attrs = { ...mapped.attrs, id: fileIdMappings[mapped.attrs.id] };
  }
  if ("content" in mapped) mapped.content = applyFileIdMappings(mapped.content, fileIdMappings);
  return mapped;
};

export const applyFileIdMappingsToRichContent = (
  description: object,
  fileIdMappings: Record<string, string>,
): object => {
  const mapped = applyFileIdMappings(description, fileIdMappings);
  return isRecord(mapped) ? mapped : description;
};

const removeFileEmbeds = (value: unknown, fileIds: Set<string>): unknown => {
  if (Array.isArray(value)) {
    return value.map((child) => removeFileEmbeds(child, fileIds)).filter((child) => child !== null);
  }
  if (!isRecord(value)) return value;

  if (
    value.type === "fileEmbed" &&
    isRecord(value.attrs) &&
    typeof value.attrs.id === "string" &&
    fileIds.has(value.attrs.id)
  ) {
    return null;
  }

  if (!Array.isArray(value.content)) return value;

  const content = value.content.map((child) => removeFileEmbeds(child, fileIds)).filter((child) => child !== null);
  if (value.type === "fileEmbedGroup" && content.length === 0) return null;

  return { ...value, content };
};

const collectFileEmbedIds = (value: unknown, ids: Set<string>) => {
  if (Array.isArray(value)) value.forEach((child) => collectFileEmbedIds(child, ids));
  else if (isRecord(value)) {
    if (value.type === "fileEmbed" && isRecord(value.attrs) && typeof value.attrs.id === "string")
      ids.add(value.attrs.id);
    collectFileEmbedIds(value.content, ids);
  }
};

// Only these are left out of a save. A failed entry whose embed the seller deleted is already
// gone from their content, so it is not worth a warning.
export const embeddedFailedUploadIds = (
  files: { id: string; status?: { type?: string; uploadStatus?: { type?: string } } | null }[],
  pages: { description: object }[],
) => {
  const embedded = embeddedFileIds(pages);
  return new Set([...failedUploadFileIds(files)].filter((id) => embedded.has(id)));
};

// A finished upload whose block is missing from the pages this save submits never reaches the
// server: the seller saw a complete row, so leaving it out has to be reported rather than dropped
// without a word (gp#2502).
export const unsentUploadFileIds = (product: Product) => {
  const embedded = embeddedFileIds(submittedRichContent(product));
  return new Set(
    product.files
      .filter((file) => file.status.type === "unsaved" && file.status.uploadStatus.type === "uploaded")
      .filter((file) => !embedded.has(file.id))
      .map((file) => file.id),
  );
};

export const removeFileEmbedsFromRichContent = (description: object, fileIds: Set<string>): object => {
  const cleaned = removeFileEmbeds(description, fileIds);
  return isRecord(cleaned) ? cleaned : description;
};

// The save contract derives deleted_ids.files from this status, not from missing embeds.
export const markFileRemoved = (files: Product["files"], fileId: string): Product["files"] =>
  files.map((file) =>
    file.id === fileId && file.status.type !== "removed"
      ? { ...file, status: { type: "removed", previousStatus: file.status } }
      : file,
  );

// The file's embeds go with it: one left in the submitted content would name the id in the `files`
// payload again, and the page would keep a block whose file no longer exists.
export const withoutFileEmbeds = <T extends { description: object }>(pages: T[], fileId: string): T[] =>
  pages.map((page) => ({
    ...page,
    description: removeFileEmbedsFromRichContent(page.description, new Set([fileId])),
  }));

// A variant's pages are submitted as their own rich content, so the file's embeds have to leave
// those too.
export const withoutFileEmbedsFromVariants = (variants: Variant[], fileId: string): void => {
  variants.forEach((variant) => {
    variant.rich_content = withoutFileEmbeds(variant.rich_content, fileId);
  });
};

const embeddedFileIds = (pages: { description: object }[]) => {
  const ids = new Set<string>();
  pages.forEach((page) => collectFileEmbedIds(page.description, ids));
  return ids;
};

const embeddedFileIdsInProduct = (product: Pick<Product, "rich_content" | "variants">) =>
  embeddedFileIds([...product.rich_content, ...product.variants.flatMap((variant) => variant.rich_content)]);

// A file embed is a block, so the walk never needs to enter a paragraph.
const fileEmbedIdsInDoc = (doc: ProseMirrorNode): Set<string> => {
  const ids = new Set<string>();
  doc.descendants((node) => {
    if (node.type.name === FileEmbed.name && typeof node.attrs.id === "string") ids.add(node.attrs.id);
    return !node.isTextblock;
  });
  return ids;
};

export const fileEmbedChanges = (before: ProseMirrorNode, after: ProseMirrorNode) => {
  const idsBefore = fileEmbedIdsInDoc(before);
  const idsAfter = fileEmbedIdsInDoc(after);
  return {
    deleted: new Set([...idsBefore].filter((id) => !idsAfter.has(id))),
    inserted: new Set([...idsAfter].filter((id) => !idsBefore.has(id))),
  };
};

// Deleting a file's last block removes the file; an embed that comes back (undo, paste) cancels the
// removal. Only editor edits feed this, so content lost any other way never becomes a deletion.
// An upload keeps its "unsaved" status after the save that stores it; only its id changes, to the
// canonical one the save maps it to.
const isSavedFile = (file: Product["files"][number], savedThisSessionIds: ReadonlySet<string>) =>
  file.status.type === "saved" || (file.status.type !== "removed" && savedThisSessionIds.has(file.id));

export const reconcileFileRemovalsWithEmbeds = (
  product: Pick<Product, "files" | "rich_content" | "variants">,
  { deleted, inserted }: { deleted: Set<string>; inserted: Set<string> },
  savedThisSessionIds: ReadonlySet<string>,
): Product["files"] => {
  const embedded = embeddedFileIdsInProduct(product);
  let files = product.files.map((file) =>
    file.status.type === "removed" && inserted.has(file.id) ? { ...file, status: file.status.previousStatus } : file,
  );
  for (const file of files)
    if (isSavedFile(file, savedThisSessionIds) && deleted.has(file.id) && !embedded.has(file.id))
      files = markFileRemoved(files, file.id);
  return files;
};

// Pages the shared-content setting hides are not loaded, so a file only they embed is listed too.
export const filesOnNoPage = (
  product: Pick<Product, "files" | "rich_content" | "variants">,
  savedThisSessionIds: ReadonlySet<string>,
): Product["files"] => {
  const embedded = embeddedFileIdsInProduct(product);
  return product.files.filter((file) => isSavedFile(file, savedThisSessionIds) && !embedded.has(file.id));
};

// "Keep version content" reloads the editor as soon as it saves, so removals that save skipped
// (`file_deletions_skipped`) cross the reload here, with the revision that save left behind.
export type SkippedFileRemovals = { fileIds: string[]; editorRevision: string | null };
const skippedFileRemovalsKey = (productId: string) => `product-edit:skipped-file-removals:${productId}`;

export const storeSkippedFileRemovals = (productId: string, removals: SkippedFileRemovals) => {
  try {
    window.sessionStorage.setItem(skippedFileRemovalsKey(productId), JSON.stringify(removals));
  } catch {
    // Without storage the reloaded editor shows the file as still attached, as it did before.
  }
};

export const readSkippedFileRemovals = (productId: string): SkippedFileRemovals | null => {
  try {
    const value: unknown = JSON.parse(window.sessionStorage.getItem(skippedFileRemovalsKey(productId)) ?? "null");
    return isPlainObject(value) &&
      isStringList(value.fileIds) &&
      (value.editorRevision === null || isString(value.editorRevision))
      ? { fileIds: value.fileIds, editorRevision: value.editorRevision }
      : null;
  } catch {
    return null;
  }
};

export const clearSkippedFileRemovals = (productId: string) => {
  try {
    window.sessionStorage.removeItem(skippedFileRemovalsKey(productId));
  } catch {
    // Nothing was stored.
  }
};

// Removes the files again on the reloaded product, embeds included. Only safe when the product is
// still exactly as the skipping save left it, which the matching editor revision proves; otherwise
// the removal is decided against content the seller has not seen.
export const withSkippedFileRemovals = (product: Product, removals: SkippedFileRemovals | null): Product => {
  if (!removals?.editorRevision || removals.editorRevision !== product.editor_revision) return product;
  const fileIds = removals.fileIds.filter((id) => product.files.some((file) => file.id === id));
  if (fileIds.length === 0) return product;
  const updated = structuredClone(product);
  for (const id of fileIds) {
    updated.files = markFileRemoved(updated.files, id);
    updated.rich_content = withoutFileEmbeds(updated.rich_content, id);
    withoutFileEmbedsFromVariants(updated.variants, id);
  }
  return updated;
};

export const buildRichContentReconciliationTransaction = (
  state: EditorState,
  removedFileIds: Set<string>,
): Transaction => {
  const deletions: { from: number; to: number }[] = [];
  state.doc.descendants((node, pos) => {
    if (node.type.name === "fileEmbedGroup") {
      const removeWholeGroup =
        node.childCount > 0 &&
        Array.from({ length: node.childCount }, (_, index) => node.child(index)).every(
          (child) => child.type.name === FileEmbed.name && removedFileIds.has(String(child.attrs.id)),
        );
      if (removeWholeGroup) {
        deletions.push({ from: pos, to: pos + node.nodeSize });
        return false;
      }
    }

    if (node.type.name === FileEmbed.name && removedFileIds.has(String(node.attrs.id))) {
      deletions.push({ from: pos, to: pos + node.nodeSize });
      return false;
    }

    return true;
  });

  const transaction = state.tr;
  for (const deletion of deletions.sort((left, right) => right.from - left.from)) {
    transaction.delete(deletion.from, deletion.to);
  }
  transaction.setMeta("addToHistory", false);
  transaction.setMeta("preventUpdate", true);
  return transaction;
};

export const buildRichContentFileIdMappingTransaction = (
  state: EditorState,
  fileIdMappings: Record<string, string>,
): Transaction => {
  const updates: { pos: number; attrs: Record<string, unknown>; marks: readonly Mark[] }[] = [];
  state.doc.descendants((node, pos) => {
    if (node.type.name === FileEmbed.name && typeof node.attrs.id === "string") {
      const canonicalId = fileIdMappings[node.attrs.id];
      if (canonicalId) updates.push({ pos, attrs: { ...node.attrs, id: canonicalId }, marks: node.marks });
    }
    return true;
  });

  const transaction = state.tr;
  for (const update of updates) {
    transaction.setNodeMarkup(update.pos, undefined, update.attrs, update.marks);
  }
  transaction.setMeta("addToHistory", false);
  transaction.setMeta("preventUpdate", true);
  return transaction;
};

export const reconcileMountedEditorFileEmbeds = (editor: Editor, removedFileIds: string[]): void => {
  const transaction = buildRichContentReconciliationTransaction(editor.state, new Set(removedFileIds));
  if (transaction.docChanged) editor.view.dispatch(transaction);
};

export const reconcileMountedEditorFileEmbedIds = (editor: Editor, fileIdMappings: Record<string, string>): void => {
  const transaction = buildRichContentFileIdMappingTransaction(editor.state, fileIdMappings);
  if (transaction.docChanged) editor.view.dispatch(transaction);
};

// An emptied rich-text field is markup, not "": the editor writes an empty
// paragraph as `<p><br></p>`, and block wrappers keep their own styling. Only
// strip text-bearing blocks (attributes and all) and truly bare wrappers —
// an element that could carry the payload, like the media node's
// `<div class="tiptap__raw" data-url=…></div>`, has to read as content.
// Over-retaining markup only ever means "not blank", which cannot drop copy.
const EMPTY_RICH_TEXT_MARKUP =
  /<\/?(?:p|br|h[1-6]|ul|ol|li|blockquote|code|pre)\b[^>]*>|<\/?(?:div|span|a|strong|em|b|i|u|s)>/giu;

export const isBlankDescription = (description: string | null | undefined) => {
  if (!description) return true;
  return (
    description
      .replace(EMPTY_RICH_TEXT_MARKUP, "")
      .replace(/&nbsp;|&#160;/gu, " ")
      .trim() === ""
  );
};

// The refund policy fields a save compares and sends. The approval switch is optional
// so a caller that does not track it compares as "off" on both sides.
type RefundPolicyForSave = {
  title: string;
  max_refund_period_in_days: number;
  fine_print: string | null;
  refund_approval_required?: boolean;
};

// Only send a scalar when this session changed it or changed the input that
// drives it. A blank custom URL is "not specified" unless the session is
// clearing one it knows about; an unchanged blank can be a stale tab snapshot
// from before another tab set the slug. `customizable_price` is DERIVED — the
// $0 base + paid-variant force (and the editor's reconcileCustomizablePrice)
// recompute it from price/variants, so a save that changes those MUST send the
// recomputed flag even when it numerically matches the last-saved value. Only
// a save where price, variant structure, and the flag are all unchanged omits
// it (the stale-tab case). A null customizable_price baseline means the caller
// does not track the last-saved value, so send it through unchanged (the
// pre-#2348 always-submit behavior).
export const scalarSettingsForSave = (
  product: {
    custom_permalink: string | null;
    description?: string;
    description_changed?: boolean | undefined;
    customizable_price: boolean;
    price_cents: number;
    hasPaidVariantPricing: boolean;
    installment_plan: { number_of_installments: number } | null;
    allow_installment_plan: boolean;
    free_trial_enabled: boolean;
    free_trial_duration_amount: Product["free_trial_duration_amount"];
    free_trial_duration_unit: Product["free_trial_duration_unit"];
    product_refund_policy_enabled: boolean;
    refund_policy: RefundPolicyForSave;
  },
  lastSaved: {
    custom_permalink: string | null;
    description?: string | null | undefined;
    currencyChanged?: boolean;
    customizable_price: boolean | null;
    price_cents: number | null;
    hasPaidVariantPricing: boolean;
    installment_plan: { number_of_installments: number } | null;
    allow_installment_plan: boolean | null;
    free_trial_enabled: boolean | null;
    free_trial_duration_amount: Product["free_trial_duration_amount"];
    free_trial_duration_unit: Product["free_trial_duration_unit"];
    product_refund_policy_enabled: boolean | null;
    refund_policy: RefundPolicyForSave | null;
  },
) => {
  const settings: Record<string, unknown> = {};
  // An unedited price is omitted; an edited one is checked server-side against the
  // baseline saveProduct sends beside it.
  if (lastSaved.price_cents === null || product.price_cents !== lastSaved.price_cents || lastSaved.currencyChanged) {
    settings.price_cents = product.price_cents;
  }
  if (product.custom_permalink) {
    settings.custom_permalink = product.custom_permalink;
  } else if (lastSaved.custom_permalink) {
    settings.custom_permalink = null;
    settings.custom_permalink_changed = true;
  }
  // Blank description is unspecified unless this session edited the field: the
  // editor's empty document is markup (`<p><br></p>`), not "". A non-blank one
  // is this session's to write only when it differs from the copy last saved
  // here — an identical one is a stale snapshot from another editor.
  if (!isBlankDescription(product.description)) {
    if (lastSaved.description === undefined || product.description !== lastSaved.description) {
      settings.description = product.description;
    }
  } else if (product.description_changed) {
    settings.description = null;
    settings.description_changed = true;
  }
  const flagIsDerivedFromUnchangedInputs =
    lastSaved.customizable_price !== null &&
    lastSaved.price_cents !== null &&
    product.price_cents === lastSaved.price_cents &&
    product.hasPaidVariantPricing === lastSaved.hasPaidVariantPricing;
  if (!flagIsDerivedFromUnchangedInputs || product.customizable_price !== lastSaved.customizable_price) {
    settings.customizable_price = product.customizable_price;
  }
  // A null plan hard-deletes the seller's plan server-side, so a stale snapshot
  // must omit it; a deliberate clear is marked `installment_plan_changed`.
  const installmentBaselineKnown = lastSaved.allow_installment_plan !== null;
  const installmentToggled = product.allow_installment_plan !== lastSaved.allow_installment_plan;
  const installmentCountChanged =
    (product.installment_plan?.number_of_installments ?? null) !==
    (lastSaved.installment_plan?.number_of_installments ?? null);
  if (product.allow_installment_plan) {
    if (!installmentBaselineKnown || installmentToggled || installmentCountChanged) {
      settings.installment_plan = product.installment_plan;
    }
  } else if (!installmentBaselineKnown || installmentToggled) {
    settings.installment_plan = null;
    settings.installment_plan_changed = true;
  }
  // `false` clears a live trial and a null amount/unit clears its duration, so a
  // stale snapshot must omit the trio. A null baseline means the caller does not
  // track it: send through unchanged.
  const trialBaselineKnown = lastSaved.free_trial_enabled !== null;
  const trialTouched =
    product.free_trial_enabled !== lastSaved.free_trial_enabled ||
    (product.free_trial_enabled &&
      (product.free_trial_duration_amount !== lastSaved.free_trial_duration_amount ||
        product.free_trial_duration_unit !== lastSaved.free_trial_duration_unit));
  if (!trialBaselineKnown || trialTouched) {
    settings.free_trial_enabled = product.free_trial_enabled;
    settings.free_trial_duration_amount = product.free_trial_enabled ? product.free_trial_duration_amount : null;
    settings.free_trial_duration_unit = product.free_trial_enabled ? product.free_trial_duration_unit : null;
  }
  // The server writes the policy row from the terms only while the policy is on, so
  // an enable has to carry them. A save that touched neither half omits both, so a
  // stale tab cannot turn the policy off or restore older terms.
  const refundPolicyBaselineKnown = lastSaved.product_refund_policy_enabled !== null;
  const refundPolicyToggled = product.product_refund_policy_enabled !== lastSaved.product_refund_policy_enabled;
  const refundPolicyTermsChanged =
    product.refund_policy.title !== lastSaved.refund_policy?.title ||
    product.refund_policy.max_refund_period_in_days !== lastSaved.refund_policy?.max_refund_period_in_days ||
    product.refund_policy.fine_print !== lastSaved.refund_policy?.fine_print ||
    // "Ask me before support refunds a sale" lives on the same policy row: a save that
    // flips only this switch must still send the row, or the server never writes it.
    (product.refund_policy.refund_approval_required ?? false) !==
      (lastSaved.refund_policy?.refund_approval_required ?? false);
  if (!refundPolicyBaselineKnown || refundPolicyToggled) {
    settings.product_refund_policy_enabled = product.product_refund_policy_enabled;
  }
  // Terms edited under a policy that stays off are never written by the server, so
  // sending them alone would report "Changes saved!" for a save that kept nothing.
  if (
    !refundPolicyBaselineKnown ||
    refundPolicyToggled ||
    (refundPolicyTermsChanged && product.product_refund_policy_enabled)
  ) {
    settings.refund_policy = product.refund_policy;
  }
  return settings;
};

const submittedRichContent = (product: Product) =>
  product.has_same_rich_content_for_all_variants || !product.variants.length
    ? product.rich_content
    : product.variants.flatMap((variant) => variant.rich_content);

// The files a save sends: those its submitted pages embed. "Keep version content" sends every file,
// but its save reloads the page instead of reading this.
export const filesSentBySave = (product: Product) =>
  filesForSave(product.files, embeddedFileIds(submittedRichContent(product)), false);

export const saveProduct = async (
  permalink: string,
  id: string,
  product: Product,
  currencyType: CurrencyCode,
  // The "keep version content" conflict resolution submits NO rich content
  // (the kept pages were never loaded into this session), so filtering files
  // by the file-embeds found in the submitted content would wrongly delete
  // every file — including the ones the kept pages embed. Skip the filter.
  options: {
    keepAllFiles?: boolean;
    storedFileIds?: ReadonlySet<string>;
    lastSavedCustomPermalink?: string | null;
    lastSavedCustomizablePrice?: boolean | null;
    lastSavedPriceCents?: number | null;
    lastSavedCurrencyType?: CurrencyCode;
    lastSavedHasPaidVariantPricing?: boolean | null;
    lastSavedInstallmentPlan?: { number_of_installments: number } | null;
    lastSavedAllowInstallmentPlan?: boolean | null;
    lastSavedDescription?: string | null;
    lastSavedFreeTrialEnabled?: boolean | null;
    lastSavedFreeTrialDurationAmount?: Product["free_trial_duration_amount"];
    lastSavedFreeTrialDurationUnit?: Product["free_trial_duration_unit"];
    lastSavedProductRefundPolicyEnabled?: boolean | null;
    lastSavedRefundPolicy?: RefundPolicyForSave | null;
  } = {},
): Promise<SaveProductResponse> => {
  // TODO remove this once we have a better content uploader
  const editor = new Editor(baseEditorOptions(extensions(id)));
  const failedFileIds = failedUploadFileIds(product.files);
  const richContents = withoutFailedFileEmbeds(submittedRichContent(product), failedFileIds);
  const fileIds = new Set(
    richContents.flatMap((content) =>
      findChildren(
        editor.schema.nodeFromJSON(content.description),
        (node) => node.type.name === FileEmbed.name,
      ).map<unknown>((child) => child.node.attrs.id),
    ),
  );
  editor.destroy();
  // Do not mutate the editor state here. If this request returns a hidden
  // content conflict, the seller's choice retries the save with the same
  // in-memory product. Removing files from it on the failed first attempt
  // would make "Keep version content" delete files embedded in the hidden
  // pages even though that retry asks us to preserve every file.
  // An open editor can predate the seller turning on stamping from the Products page.
  const files = filesForSave(product.files, fileIds, options.keepAllFiles ?? false).map(
    ({ pdf_stamp_changed, pdf_stamp_enabled, ...file }) =>
      !pdf_stamp_changed && options.storedFileIds?.has(file.id) ? file : { ...file, pdf_stamp_enabled },
  );
  const {
    custom_html: _customHtml,
    custom_permalink,
    customizable_price,
    description,
    description_changed,
    installment_plan,
    allow_installment_plan,
    free_trial_enabled,
    free_trial_duration_amount,
    free_trial_duration_unit,
    product_refund_policy_enabled,
    refund_policy,
    price_cents: _priceCents,
    ...productParams
  } = product;
  const response = await request({
    method: "POST",
    accept: "json",
    url: Routes.link_path(permalink),
    data: {
      ...productParams,
      rich_content: withoutFailedFileEmbeds(product.rich_content, failedFileIds),
      expected_price_cents: options.lastSavedPriceCents ?? undefined,
      expected_price_currency_type: options.lastSavedCurrencyType,
      expected_product_refund_policy_enabled: options.lastSavedProductRefundPolicyEnabled ?? undefined,
      ...scalarSettingsForSave(
        {
          custom_permalink,
          description,
          description_changed,
          customizable_price,
          price_cents: product.price_cents,
          hasPaidVariantPricing: hasPaidVariantPricing(product),
          installment_plan,
          allow_installment_plan,
          free_trial_enabled,
          free_trial_duration_amount,
          free_trial_duration_unit,
          product_refund_policy_enabled,
          refund_policy,
        },
        {
          custom_permalink: options.lastSavedCustomPermalink ?? null,
          description: options.lastSavedDescription,
          customizable_price: options.lastSavedCustomizablePrice ?? null,
          price_cents: options.lastSavedPriceCents ?? null,
          currencyChanged:
            options.lastSavedCurrencyType !== undefined && options.lastSavedCurrencyType !== currencyType,
          hasPaidVariantPricing: options.lastSavedHasPaidVariantPricing ?? hasPaidVariantPricing(product),
          installment_plan: options.lastSavedInstallmentPlan ?? null,
          allow_installment_plan: options.lastSavedAllowInstallmentPlan ?? null,
          free_trial_enabled: options.lastSavedFreeTrialEnabled ?? null,
          free_trial_duration_amount: options.lastSavedFreeTrialDurationAmount ?? null,
          free_trial_duration_unit: options.lastSavedFreeTrialDurationUnit ?? null,
          product_refund_policy_enabled: options.lastSavedProductRefundPolicyEnabled ?? null,
          refund_policy: options.lastSavedRefundPolicy ?? null,
        },
      ),
      files,
      price_currency_type: currencyType,
      covers: product.covers.map(({ id }) => id),
      // Variants created in this session are sent with id: null (the server
      // assigns the canonical id) plus the client's own id as client_id so
      // the response can map one to the other.
      variants: product.variants.map(({ newlyAdded, ...variant }) => {
        const pruned = { ...variant, rich_content: withoutFailedFileEmbeds(variant.rich_content, failedFileIds) };
        return newlyAdded ? { ...pruned, id: null, client_id: variant.id } : pruned;
      }),
      confirmed_removed_variant_ids: product.confirmed_removed_variant_ids ?? [],
      confirmed_removed_rich_content_ids: product.confirmed_removed_rich_content_ids ?? [],
      preserved_rich_content_ids: product.preserved_rich_content_ids ?? [],
      // Lets the server distinguish this provenance-aware payload from a save
      // sent by an editor tab that was already open when provenance shipped.
      // The compatibility path for those older tabs can then stay narrow and
      // disappear once no such sessions remain.
      rich_content_provenance_version: 2,
      // The save contract (gumroad-private#1379). Sent on every save; the
      // server ignores both unless the :product_editor_save_contract flag is on
      // for this seller, so this is inert until the rollout enables it.
      //
      // `editor_revision` is echoed back exactly as the server issued it. It
      // gates deletions only — a save carrying no deletions is accepted from a
      // stale tab, which is why an open second tab can still fix a typo.
      editor_revision: product.editor_revision ?? null,
      // Always derived, never taken from product state. The seller's confirmed
      // removals are the single source of truth; an override here would let a
      // stale or partially-built operations block outrank them and produce a
      // save that reports success and deletes nothing (gumroad-private#1508).
      deletion_operations: buildDeletionOperations(product),
      availabilities: product.availabilities.map(({ newlyAdded, ...availability }) =>
        newlyAdded ? { ...availability, id: null } : availability,
      ),
    },
  });
  if (!response.ok) throw saveProductError(cast<SaveProductErrorPayload>(await readFailureJson(response)));
  if (response.status === 204) return {};
  let body: unknown;
  try {
    body = await response.json();
  } catch (cause) {
    throw new UnconfirmedSaveError(cause);
  }
  if (!isSaveProductResponse(body))
    throw new UnconfirmedSaveError(new Error("The save response has an unexpected shape"));
  return body;
};

// A 2xx the editor cannot read: the server may already have kept the save, so a blind retry could
// resend stale ids and duplicate records. The editor keeps Save disabled until the seller reloads.
export class UnconfirmedSaveError extends ResponseError {
  constructor(public originalError: unknown) {
    super("We could not confirm that your changes saved. Reload the page to check before saving again.");
  }
}

// A proxy error page or a truncated body is not JSON. Answer it with a ResponseError the editor
// reports, not a SyntaxError it does not expect.
const readFailureJson = async (response: Response): Promise<unknown> => {
  try {
    return await response.json();
  } catch {
    throw new ResponseError();
  }
};
