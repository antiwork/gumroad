import { history, undo } from "@tiptap/pm/history";
import { Schema } from "@tiptap/pm/model";
import { EditorState, TextSelection } from "@tiptap/pm/state";
import { describe, expect, it, vi } from "vitest";

import {
  applyFileIdMappingsToRichContent,
  applyRichContentPageSaveResponse,
  buildRichContentFileIdMappingTransaction,
  buildRichContentReconciliationTransaction,
  HiddenVariantContentConflictError,
  canonicalRichContentScope,
  copyRichContentPages,
  filesForSave,
  filesOnNoPage,
  markFileRemoved,
  prepareRichContentPagesForMove,
  reconcileConfirmedRemovalIds,
  reconcileFileRemovalsWithEmbeds,
  removeFileEmbedsFromRichContent,
  unsentUploadFileIds,
  removedFileEmbedIdsForPage,
  resolveServerIdMapping,
  richContentMoveSourceIds,
  saveProduct,
  saveProductError,
  scalarSettingsForSave,
  StaleContentConflictError,
  StaleDeletionConflictError,
  UnconfirmedSaveError,
  UnmarkedInstallmentPlanClearConflictError,
  withoutFileEmbeds,
  withoutFileEmbedsFromVariants,
} from "$app/data/product_edit";
import { buildDeletionOperations } from "$app/data/product_save_contract";
import { cast } from "$app/utils/cast";
import { ResponseError } from "$app/utils/request";

import type { Product } from "$app/components/ProductEdit/state";

vi.mock("$app/components/ProductEdit/ContentTab/FileEmbed", () => ({ FileEmbed: { name: "fileEmbed" } }));

describe("filesForSave", () => {
  it("does not remove files from editor state before a hidden-content conflict retry", () => {
    const file = { id: "file-id" };
    const editorFiles = [file];

    expect(filesForSave(editorFiles, new Set(), false)).toEqual([]);
    expect(editorFiles).toEqual([file]);
    expect(filesForSave(editorFiles, new Set(), true)).toEqual([file]);
  });

  it("drops a file whose upload failed, on both the embedded-only and keep-all paths", () => {
    const uploaded = { id: "uploaded-id" };
    const failed = { id: "failed-id", status: { type: "unsaved", uploadStatus: { type: "failed" } } };
    const editorFiles = [uploaded, failed];

    expect(filesForSave(editorFiles, new Set(["uploaded-id", "failed-id"]), false)).toEqual([uploaded]);
    expect(filesForSave(editorFiles, new Set(), true)).toEqual([uploaded]);
  });

  it("keeps a file the seller removed out of the keep-all retry", () => {
    const kept = { id: "kept-id", status: { type: "saved" } };
    const removed = { id: "removed-id", status: { type: "removed", previousStatus: { type: "saved" } } };

    // The legacy save deletes a file missing from the payload; sending this one would keep it attached.
    expect(filesForSave([kept, removed], new Set(), true)).toEqual([kept]);
  });
});

describe("unsentUploadFileIds", () => {
  const uploaded = { id: "uploaded", status: { type: "unsaved", uploadStatus: { type: "uploaded" }, url: "blob:x" } };
  const inFlight = {
    id: "in-flight",
    status: {
      type: "unsaved",
      uploadStatus: { type: "uploading", progress: { percent: 10, bitrate: 0 } },
      url: "blob:y",
    },
  };
  const stored = { id: "stored", status: { type: "saved" } };
  const embed = (id: string) => ({ description: { type: "doc", content: [{ type: "fileEmbed", attrs: { id } }] } });

  it("names a finished upload that none of the submitted pages embed", () => {
    expect([
      ...unsentUploadFileIds(cast<Product>({ files: [uploaded, stored], rich_content: [], variants: [] })),
    ]).toEqual(["uploaded"]);
  });

  it("leaves out an upload that is embedded, still uploading, or already stored", () => {
    expect([
      ...unsentUploadFileIds(
        cast<Product>({ files: [uploaded, inFlight, stored], rich_content: [embed("uploaded")], variants: [] }),
      ),
    ]).toEqual([]);
  });

  it("reads the pages a save actually submits when a product has per-version content", () => {
    const product = {
      files: [uploaded, { ...uploaded, id: "variant-only" }],
      rich_content: [],
      variants: [{ rich_content: [embed("uploaded"), embed("variant-only")] }],
      has_same_rich_content_for_all_variants: false,
    };
    expect([...unsentUploadFileIds(cast<Product>(product))]).toEqual([]);
    // A per-version product submits its variant pages, not the shared ones, so a variant page that
    // lost the blocks leaves both files unsent.
    expect([...unsentUploadFileIds(cast<Product>({ ...product, variants: [{ rich_content: [] }] }))]).toEqual([
      "uploaded",
      "variant-only",
    ]);
  });
});

describe("markFileRemoved and withoutFileEmbeds", () => {
  const embedGroup = (uid: string, ids: string[]) => ({
    type: "fileEmbedGroup",
    attrs: { uid },
    content: ids.map((id) => ({ type: "fileEmbed", attrs: { id, uid: `${id}-uid` } })),
  });
  const savedFiles = (ids: string[]) =>
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- fixture only needs id and status
    ids.map((id) => ({ id, status: { type: "saved" } })) as unknown as Parameters<typeof markFileRemoved>[0];
  const variantWithPages = (rich_content: { id: string; description: object }[]) =>
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- fixture only needs id and rich_content
    [{ id: "variant-a", rich_content }] as unknown as Parameters<typeof withoutFileEmbedsFromVariants>[0];

  it("states the removal in the save and strips the file's embeds from the content", () => {
    const files = savedFiles(["keep-me", "detach-me"]);
    const pages = [
      { id: "page-1", description: { type: "doc", content: [embedGroup("group-1", ["detach-me", "keep-me"])] } },
      { id: "page-2", description: { type: "doc", content: [embedGroup("group-2", ["detach-me"])] } },
    ];

    const removed = markFileRemoved(files, "detach-me");

    expect(removed).toEqual([
      { id: "keep-me", status: { type: "saved" } },
      { id: "detach-me", status: { type: "removed", previousStatus: { type: "saved" } } },
    ]);
    // The status is the contract's only client-side way to state a deletion.
    expect(buildDeletionOperations({ files: removed }).deleted_ids.files).toEqual(["detach-me"]);

    const stripped = withoutFileEmbeds(pages, "detach-me");
    expect(stripped[0]?.description).toEqual({ type: "doc", content: [embedGroup("group-1", ["keep-me"])] });
    // A group the removal emptied goes with it.
    expect(stripped[1]?.description).toEqual({ type: "doc", content: [] });
    // Nothing embeds the file any more, so the payload cannot re-create it.
    expect(filesForSave(removed, new Set(["keep-me"]), false)).toEqual([{ id: "keep-me", status: { type: "saved" } }]);
  });

  it("leaves an already-removed file alone", () => {
    const file = { id: "gone", status: { type: "removed", previousStatus: { type: "saved" } } };
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- fixture only needs id and status
    const files = [file] as unknown as Parameters<typeof markFileRemoved>[0];

    expect(markFileRemoved(files, "gone")).toEqual([file]);
  });

  it("strips the file's embeds from each variant's own pages", () => {
    const variants = variantWithPages([
      { id: "page", description: { type: "doc", content: [embedGroup("group", ["detach-me"])] } },
    ]);

    withoutFileEmbedsFromVariants(variants, "detach-me");

    expect(variants[0]?.rich_content[0]?.description).toEqual({ type: "doc", content: [] });
  });
});

const requestMock = vi.hoisted(() => vi.fn());
vi.mock("$app/utils/request", async (importOriginal) => ({
  ...(await importOriginal<typeof import("$app/utils/request")>()),
  request: requestMock,
}));

describe("removing a file by deleting its blocks", () => {
  const embedPage = (id: string, fileIds: string[]) => ({
    id,
    description: { type: "doc", content: fileIds.map((fileId) => ({ type: "fileEmbed", attrs: { id: fileId } })) },
  });
  const product = (
    files: { id: string; status: object }[],
    rich_content: ReturnType<typeof embedPage>[],
    variantPages: ReturnType<typeof embedPage>[] = [],
  ) =>
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- fixture only needs files and pages
    ({ files, rich_content, variants: [{ id: "variant-a", rich_content: variantPages }] }) as unknown as Parameters<
      typeof reconcileFileRemovalsWithEmbeds
    >[0];
  const saved = (id: string) => ({ id, status: { type: "saved" } });
  const removed = (id: string) => ({ id, status: { type: "removed", previousStatus: { type: "saved" } } });
  const uploading = { id: "uploading", status: { type: "unsaved", uploadStatus: { type: "uploaded" }, url: "blob:x" } };

  it("removes a file once its last block is gone, and keeps one another page still embeds", () => {
    const files = reconcileFileRemovalsWithEmbeds(
      product([saved("gone"), saved("elsewhere")], [embedPage("page-1", [])], [embedPage("page-2", ["elsewhere"])]),
      { deleted: new Set(["gone", "elsewhere"]), inserted: new Set() },
      new Set(),
    );

    expect(files).toEqual([removed("gone"), saved("elsewhere")]);
    expect(buildDeletionOperations({ files }).deleted_ids.files).toEqual(["gone"]);
  });

  it("cancels the removal when the block comes back", () => {
    const files = reconcileFileRemovalsWithEmbeds(
      product([removed("back")], [embedPage("page-1", ["back"])]),
      { deleted: new Set(), inserted: new Set(["back"]) },
      new Set(),
    );

    expect(files).toEqual([saved("back")]);
  });

  it("leaves an upload that has not saved to its own controls", () => {
    expect(
      reconcileFileRemovalsWithEmbeds(
        product([uploading], [embedPage("page-1", [])]),
        { deleted: new Set(["uploading"]), inserted: new Set() },
        new Set(),
      ),
    ).toEqual([uploading]);
  });

  it("lists the saved files no page embeds", () => {
    expect(
      filesOnNoPage(
        product(
          [saved("on-page"), saved("on-version-page"), saved("on-no-page"), removed("removed"), uploading],
          [embedPage("page-1", ["on-page"])],
          [embedPage("page-2", ["on-version-page"])],
        ),
        new Set(),
      ),
    ).toEqual([saved("on-no-page")]);
  });

  it("treats an upload a save stored this session as saved", () => {
    const stored = { ...uploading, id: "canonical-upload" };

    const files = reconcileFileRemovalsWithEmbeds(
      product([stored], [embedPage("page-1", [])]),
      { deleted: new Set(["canonical-upload"]), inserted: new Set() },
      new Set(["canonical-upload"]),
    );

    expect(buildDeletionOperations({ files }).deleted_ids.files).toEqual(["canonical-upload"]);
    expect(filesOnNoPage(product([stored], []), new Set(["canonical-upload"]))).toEqual([stored]);
  });
});

describe("saveProduct with files", () => {
  const failedId = "failed-file";
  const productWithFailedEmbed = () => ({
    files: [
      { id: "saved-file", status: { type: "saved" } },
      { id: failedId, status: { type: "unsaved", uploadStatus: { type: "failed" } } },
    ],
    public_files: [],
    rich_content: [
      {
        id: "page-1",
        title: "Page",
        description: {
          type: "doc",
          content: [
            { type: "fileEmbed", attrs: { id: failedId, uid: "uid-1" } },
            { type: "fileEmbed", attrs: { id: "saved-file", uid: "uid-2" } },
          ],
        },
      },
    ],
    variants: [],
    has_same_rich_content_for_all_variants: true,
    covers: [],
    availabilities: [],
    confirmed_removed_variant_ids: [],
    confirmed_removed_rich_content_ids: [],
    preserved_rich_content_ids: [],
    editor_revision: null,
    allow_installment_plan: false,
    product_refund_policy_enabled: false,
    refund_policy: { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: null },
  });

  it("leaves stamping alone on an unrelated edit but sends explicit changes and new files", async () => {
    Object.assign(globalThis, { Routes: { link_path: () => "/p/demo" } });
    requestMock.mockReset().mockResolvedValue({ ok: true, status: 204 });
    const existing = { id: "saved-file", status: { type: "saved" }, display_name: "New name" };
    const upload = { id: "new", status: { type: "unsaved" }, pdf_stamp_enabled: true };
    const storedUpload = { ...upload, id: "stored" };
    const changed = { ...existing, id: "edited", pdf_stamp_enabled: false };
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- fixture only carries the fields the save reads
    const product = productWithFailedEmbed() as unknown as Parameters<typeof saveProduct>[1];
    Object.assign(product, {
      files: [{ ...existing, pdf_stamp_enabled: false }, { ...changed, pdf_stamp_changed: true }, upload, storedUpload],
    });

    await saveProduct("demo", product, "usd", {
      keepAllFiles: true,
      storedFileIds: new Set(["saved-file", "edited", "stored"]),
    });

    expect(requestMock).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({
          files: [existing, changed, upload, { id: "stored", status: storedUpload.status }],
        }),
      }),
    );
    expect(product.files[0]?.pdf_stamp_enabled).toBe(false);
  });

  it("saves neither the failed file nor the embed it left in the content", async () => {
    // Rails injects this global; the save URL goes through it.
    Object.assign(globalThis, { Routes: { link_path: () => "/p/demo" } });
    requestMock.mockReset().mockResolvedValue({ ok: true, status: 204 });
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- fixture only carries the fields the save reads
    const product = productWithFailedEmbed() as unknown as Parameters<typeof saveProduct>[1];

    await saveProduct("demo", product, "usd", { keepAllFiles: true });

    expect(requestMock).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({
          files: [{ id: "saved-file", status: { type: "saved" } }],
          rich_content: [
            {
              id: "page-1",
              title: "Page",
              description: { type: "doc", content: [{ type: "fileEmbed", attrs: { id: "saved-file", uid: "uid-2" } }] },
            },
          ],
        }),
      }),
    );
  });

  it("sends only the files its pages embed, also those inside a folder", async () => {
    Object.assign(globalThis, { Routes: { link_path: () => "/p/demo" } });
    requestMock.mockReset().mockResolvedValue({ ok: true, status: 204 });
    const savedFile = (id: string) => ({ id, status: { type: "saved" } });
    const embed = (id: string) => ({ type: "fileEmbed", attrs: { id } });
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- fixture only carries the fields the save reads
    const product = productWithFailedEmbed() as unknown as Parameters<typeof saveProduct>[1];
    Object.assign(product, {
      files: [savedFile("on-page"), savedFile("in-folder"), savedFile("on-no-page")],
      rich_content: [
        {
          id: "page-1",
          title: "Page",
          description: {
            type: "doc",
            content: [embed("on-page"), { type: "fileEmbedGroup", content: [embed("in-folder")] }],
          },
        },
      ],
    });

    await saveProduct("demo", product, "usd");

    expect(requestMock).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({ files: [savedFile("on-page"), savedFile("in-folder")] }),
      }),
    );
  });
});

describe("saveProduct with an unreadable response", () => {
  const minimalProduct = () =>
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- fixture only carries the fields the save reads
    ({
      files: [],
      public_files: [],
      rich_content: [],
      variants: [],
      has_same_rich_content_for_all_variants: true,
      covers: [],
      availabilities: [],
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      preserved_rich_content_ids: [],
      editor_revision: null,
      allow_installment_plan: false,
      product_refund_policy_enabled: false,
      refund_policy: { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: null },
    }) as unknown as Parameters<typeof saveProduct>[1];
  const respond = (response: object) => {
    Object.assign(globalThis, { Routes: { link_path: () => "/p/demo" } });
    requestMock.mockReset().mockResolvedValue(response);
  };
  const notJson = () => Promise.reject(new SyntaxError("Unexpected end of JSON input"));

  it("answers a failed response that is not JSON with a plain ResponseError", async () => {
    respond({ ok: false, status: 400, json: notJson });

    const error = await saveProduct("demo", minimalProduct(), "usd").catch((e: unknown) => e);

    expect(error).toBeInstanceOf(ResponseError);
    expect(error).not.toBeInstanceOf(UnconfirmedSaveError);
  });

  it.each([
    ["is not JSON", notJson],
    ["has the wrong shape", () => Promise.resolve({ variant_id_mappings: "nope" })],
  ])("tells the seller to reload when a successful response %s", async (_label, json) => {
    respond({ ok: true, status: 200, json });

    const error = await saveProduct("demo", minimalProduct(), "usd").catch((e: unknown) => e);

    expect(error).toBeInstanceOf(UnconfirmedSaveError);
    expect(error).toHaveProperty(
      "message",
      "We could not confirm that your changes saved. Reload the page to check before saving again.",
    );
    expect(error).toHaveProperty("originalError");
  });
});

describe("saveProduct with membership tiers", () => {
  it("sends an explicit close setting and leaves an unserved one out", async () => {
    Object.assign(globalThis, { Routes: { link_path: () => "/p/demo" } });
    requestMock.mockReset().mockResolvedValue({ ok: true, status: 204 });
    const tier = { id: "tier", name: "Tier", rich_content: [] };
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- fixture only carries the fields the save reads
    const product = {
      files: [],
      public_files: [],
      rich_content: [],
      variants: [
        { ...tier, closed_to_new_purchases: false },
        { ...tier, id: "legacy-tier" },
      ],
      has_same_rich_content_for_all_variants: false,
      covers: [],
      availabilities: [],
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      preserved_rich_content_ids: [],
      editor_revision: null,
      allow_installment_plan: false,
      product_refund_policy_enabled: false,
      refund_policy: { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: null },
    } as unknown as Parameters<typeof saveProduct>[1];

    await saveProduct("demo", product, "usd");

    expect(requestMock).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({
          variants: [
            { ...tier, closed_to_new_purchases: false },
            { ...tier, id: "legacy-tier" },
          ],
        }),
      }),
    );
  });
});

describe("saveProduct with shipping exclusions", () => {
  const save = async (exclusions: Record<string, string[]>) => {
    Object.assign(globalThis, { Routes: { link_path: () => "/p/demo" } });
    requestMock.mockReset().mockResolvedValue({ ok: true, status: 204 });
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- fixture only carries the fields the save reads
    const product = {
      files: [],
      public_files: [],
      rich_content: [],
      variants: [],
      has_same_rich_content_for_all_variants: true,
      covers: [],
      availabilities: [],
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      preserved_rich_content_ids: [],
      editor_revision: null,
      allow_installment_plan: false,
      product_refund_policy_enabled: false,
      refund_policy: { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: null },
      ...exclusions,
    } as unknown as Parameters<typeof saveProduct>[1];

    await saveProduct("demo", product, "usd");

    const [[{ data }]] = cast<[[{ data: Record<string, unknown> }]]>(requestMock.mock.calls);
    return data;
  };

  it("leaves the list out when the loaded product never had one, so the server keeps its own", async () => {
    expect(await save({})).not.toHaveProperty("shipping_excluded_country_codes");
  });

  it("sends an emptied list so the server clears it", async () => {
    expect(await save({ shipping_excluded_country_codes: [] })).toHaveProperty("shipping_excluded_country_codes", []);
  });
});

describe("saveProduct with a free trial", () => {
  const save = async (overrides: Record<string, unknown>, options = {}) => {
    Object.assign(globalThis, { Routes: { link_path: () => "/p/demo" } });
    requestMock.mockReset().mockResolvedValue({ ok: true, status: 204 });
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- fixture only carries the fields the save reads
    const product = {
      files: [],
      public_files: [],
      rich_content: [],
      variants: [],
      has_same_rich_content_for_all_variants: true,
      covers: [],
      availabilities: [],
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      preserved_rich_content_ids: [],
      editor_revision: null,
      allow_installment_plan: false,
      custom_permalink: null,
      description: "",
      customizable_price: false,
      price_cents: 100,
      installment_plan: null,
      free_trial_enabled: false,
      free_trial_duration_amount: null,
      free_trial_duration_unit: null,
      product_refund_policy_enabled: false,
      refund_policy: { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: null },
      ...overrides,
    } as unknown as Parameters<typeof saveProduct>[1];

    await saveProduct("demo", product, "usd", options);

    const [[{ data }]] = cast<[[{ data: Record<string, unknown> }]]>(requestMock.mock.calls);
    return data;
  };

  it("leaves an untouched trial out of the payload", async () => {
    const data = await save({}, { lastSavedFreeTrialEnabled: false });
    expect(data).not.toHaveProperty("free_trial_enabled");
    expect(data).not.toHaveProperty("free_trial_duration_amount");
    expect(data).not.toHaveProperty("free_trial_duration_unit");
  });

  it("leaves an untouched enabled trial out of the payload", async () => {
    const trial = { free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: "month" };
    const data = await save(trial, {
      lastSavedFreeTrialEnabled: true,
      lastSavedFreeTrialDurationAmount: 1,
      lastSavedFreeTrialDurationUnit: "month",
    });
    expect(data).not.toHaveProperty("free_trial_enabled");
    expect(data).not.toHaveProperty("free_trial_duration_amount");
    expect(data).not.toHaveProperty("free_trial_duration_unit");
  });

  it("sends a disabled trial with a cleared duration when the caller has no baseline", async () => {
    expect(
      await save({ free_trial_enabled: false, free_trial_duration_amount: 1, free_trial_duration_unit: "month" }),
    ).toMatchObject({ free_trial_enabled: false, free_trial_duration_amount: null, free_trial_duration_unit: null });
  });
});

describe("saveProduct with a refund policy", () => {
  const save = async (overrides: Record<string, unknown>, options = {}) => {
    Object.assign(globalThis, { Routes: { link_path: () => "/p/demo" } });
    requestMock.mockReset().mockResolvedValue({ ok: true, status: 204 });
    // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- fixture only carries the fields the save reads
    const product = {
      files: [],
      public_files: [],
      rich_content: [],
      variants: [],
      has_same_rich_content_for_all_variants: true,
      covers: [],
      availabilities: [],
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      preserved_rich_content_ids: [],
      editor_revision: null,
      allow_installment_plan: false,
      custom_permalink: null,
      description: "",
      customizable_price: false,
      price_cents: 100,
      installment_plan: null,
      free_trial_enabled: false,
      free_trial_duration_amount: null,
      free_trial_duration_unit: null,
      product_refund_policy_enabled: false,
      refund_policy: { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: null },
      ...overrides,
    } as unknown as Parameters<typeof saveProduct>[1];

    await saveProduct("demo", product, "usd", options);

    const [[{ data }]] = cast<[[{ data: Record<string, unknown> }]]>(requestMock.mock.calls);
    return data;
  };

  it("leaves an untouched policy out of the payload", async () => {
    const data = await save(
      { product_refund_policy_enabled: true },
      {
        lastSavedProductRefundPolicyEnabled: true,
        lastSavedRefundPolicy: { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: null },
      },
    );
    expect(data).not.toHaveProperty("product_refund_policy_enabled");
    expect(data).not.toHaveProperty("refund_policy");
  });

  it("sends an enable with the terms behind it", async () => {
    const data = await save({ product_refund_policy_enabled: true }, { lastSavedProductRefundPolicyEnabled: false });
    expect(data).toMatchObject({
      product_refund_policy_enabled: true,
      refund_policy: { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: null },
    });
  });

  it("sends an approval switch flipped on its own", async () => {
    const saved = {
      title: "No refunds allowed",
      max_refund_period_in_days: 0,
      fine_print: null,
      refund_approval_required: false,
    };
    const data = await save(
      { product_refund_policy_enabled: true, refund_policy: { ...saved, refund_approval_required: true } },
      { lastSavedProductRefundPolicyEnabled: true, lastSavedRefundPolicy: saved },
    );
    expect(data).not.toHaveProperty("product_refund_policy_enabled");
    expect(data).toMatchObject({ refund_policy: { refund_approval_required: true } });
  });

  it("leaves out terms changed under a policy that stays off, since the server never writes them", async () => {
    const saved = { title: "14-day money back guarantee", max_refund_period_in_days: 14, fine_print: null };
    const data = await save(
      {
        product_refund_policy_enabled: false,
        refund_policy: { ...saved, title: "30-day money back guarantee", max_refund_period_in_days: 30 },
      },
      { lastSavedProductRefundPolicyEnabled: false, lastSavedRefundPolicy: saved },
    );
    expect(data).not.toHaveProperty("product_refund_policy_enabled");
    expect(data).not.toHaveProperty("refund_policy");
  });

  it("sends the price baseline as an amount and a currency, and the amount on a currency switch", async () => {
    const data = await save({}, { lastSavedPriceCents: 100, lastSavedCurrencyType: "eur" });
    expect(data).toMatchObject({ expected_price_cents: 100, expected_price_currency_type: "eur", price_cents: 100 });
  });
});

describe("scalarSettingsForSave", () => {
  const product = (overrides = {}) => ({
    custom_permalink: null,
    description: "",
    customizable_price: false,
    price_cents: 100,
    hasPaidVariantPricing: false,
    installment_plan: null,
    allow_installment_plan: false,
    free_trial_enabled: false,
    free_trial_duration_amount: null,
    free_trial_duration_unit: null,
    product_refund_policy_enabled: false,
    refund_policy: { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: null },
    ...overrides,
  });
  const lastSaved = (overrides = {}) => ({
    custom_permalink: null,
    description: null,
    customizable_price: false,
    price_cents: 100,
    hasPaidVariantPricing: false,
    installment_plan: null,
    allow_installment_plan: false,
    free_trial_enabled: false,
    free_trial_duration_amount: null,
    free_trial_duration_unit: null,
    product_refund_policy_enabled: false,
    refund_policy: { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: null },
    ...overrides,
  });

  it("omits an unchanged price so a stale tab cannot rewrite it", () => {
    expect(scalarSettingsForSave(product(), lastSaved())).not.toHaveProperty("price_cents");
  });

  it("sends the unchanged price when only the currency changed", () => {
    expect(scalarSettingsForSave(product(), lastSaved({ currencyChanged: true }))).toMatchObject({ price_cents: 100 });
  });

  it("sends a price this session changed", () => {
    expect(scalarSettingsForSave(product({ price_cents: 599 }), lastSaved())).toMatchObject({ price_cents: 599 });
  });

  it("sends the price when the caller has no baseline", () => {
    expect(scalarSettingsForSave(product(), lastSaved({ price_cents: null }))).toMatchObject({ price_cents: 100 });
  });

  it("omits an unchanged blank custom permalink so a stale tab cannot clear it", () => {
    expect(scalarSettingsForSave(product(), lastSaved())).toEqual({});
    expect(scalarSettingsForSave(product({ custom_permalink: "" }), lastSaved())).toEqual({});
  });

  it("sends a marker when this session clears an existing custom permalink", () => {
    expect(scalarSettingsForSave(product(), lastSaved({ custom_permalink: "kept-slug" }))).toEqual({
      custom_permalink: null,
      custom_permalink_changed: true,
    });
  });

  it("sends a non-empty custom permalink", () => {
    expect(scalarSettingsForSave(product({ custom_permalink: "my-custom-url" }), lastSaved())).toEqual({
      custom_permalink: "my-custom-url",
    });
  });

  it("omits an unchanged customizable_price when every driving input is unchanged", () => {
    // A stale tab whose price, variant structure, and PWYW flag all match the
    // last-saved state must not turn PWYW off on an unrelated section save.
    expect(
      scalarSettingsForSave(product({ customizable_price: true }), lastSaved({ customizable_price: true })),
    ).toEqual({});
  });

  it("sends the recomputed customizable_price when the price changed, even if the flag looks unchanged", () => {
    // The $0-base + paid-variant force re-derives the flag from price/variants.
    // A save that sets Amount to 0 MUST send the recomputed false, not omit it
    // (this is the failing edit_spec force case).
    expect(
      scalarSettingsForSave(
        product({ customizable_price: false, price_cents: 0, hasPaidVariantPricing: true }),
        lastSaved({ customizable_price: false, hasPaidVariantPricing: true }),
      ),
    ).toEqual({ price_cents: 0, customizable_price: false });
  });

  it("sends a customizable_price change this session made, in both directions", () => {
    expect(scalarSettingsForSave(product({ customizable_price: true }), lastSaved())).toEqual({
      customizable_price: true,
    });
    // Deliberate disabling must still send false — a truthiness-based refactor
    // that drops `false` would silently leave PWYW enabled.
    expect(
      scalarSettingsForSave(product({ customizable_price: false }), lastSaved({ customizable_price: true })),
    ).toEqual({ customizable_price: false });
  });

  it("omits a blank description unless this session edited the field", () => {
    expect(scalarSettingsForSave(product({ description: "" }), lastSaved())).toEqual({});
    expect(scalarSettingsForSave(product({ description: "", description_changed: true }), lastSaved())).toEqual({
      description: null,
      description_changed: true,
    });
    expect(scalarSettingsForSave(product({ description: "", description_changed: false }), lastSaved())).toEqual({});
  });

  it("sends a non-empty description", () => {
    expect(scalarSettingsForSave(product({ description: "<p>Hi</p>" }), lastSaved())).toEqual({
      description: "<p>Hi</p>",
    });
  });

  it("omits a description unchanged from the last-saved one", () => {
    // Two editor instances can hold divergent copies of this field. The one
    // whose copy still matches what it last saved must not re-post it, or an
    // unrelated save reverts the copy the other instance already stored.
    expect(
      scalarSettingsForSave(product({ description: "<p>Hi</p>" }), lastSaved({ description: "<p>Hi</p>" })),
    ).toEqual({});
    expect(
      scalarSettingsForSave(
        product({ description: "<p>Hi</p>", description_changed: true }),
        lastSaved({ description: "<p>Hi</p>" }),
      ),
    ).toEqual({});
  });

  it("sends a description that differs from the last-saved one", () => {
    expect(
      scalarSettingsForSave(product({ description: "<p>New</p>" }), lastSaved({ description: "<p>Old</p>" })),
    ).toEqual({ description: "<p>New</p>" });
    // A seller who empties the field and retypes is a change in both directions.
    expect(
      scalarSettingsForSave(product({ description: "<p>Old</p>" }), lastSaved({ description: "<p>New</p>" })),
    ).toEqual({ description: "<p>Old</p>" });
    // A caller that does not track a baseline keeps the always-submit behavior.
    expect(scalarSettingsForSave(product({ description: "<p>Hi</p>" }), lastSaved({ description: undefined }))).toEqual(
      { description: "<p>Hi</p>" },
    );
  });

  it("treats the editor's empty document as blank", () => {
    // An emptied rich-text editor serializes to markup, so truthiness alone
    // would let an unmarked stale snapshot overwrite newer copy with it.
    expect(scalarSettingsForSave(product({ description: "<p><br></p>" }), lastSaved())).toEqual({});
    expect(scalarSettingsForSave(product({ description: "<p>&nbsp;</p>" }), lastSaved())).toEqual({});
    expect(scalarSettingsForSave(product({ description: "<ul><li><p><br></p></li></ul>" }), lastSaved())).toEqual({});
    expect(scalarSettingsForSave(product({ description: "<h2></h2>" }), lastSaved())).toEqual({});
  });

  it("still sends a description that renders something, embed-only included", () => {
    expect(scalarSettingsForSave(product({ description: "<img src='x.png'>" }), lastSaved())).toEqual({
      description: "<img src='x.png'>",
    });
    expect(scalarSettingsForSave(product({ description: "<figure><audio></audio></figure>" }), lastSaved())).toEqual({
      description: "<figure><audio></audio></figure>",
    });
    expect(scalarSettingsForSave(product({ description: "<p> <br> hi </p>" }), lastSaved())).toEqual({
      description: "<p> <br> hi </p>",
    });
    // The media node serializes as an attribute-only wrapper — the payload is in
    // the attributes, so it is content even with nothing between the tags. A
    // session that edited the field would otherwise send a clear and drop it.
    const mediaEmbed =
      '<div class="tiptap__raw" data-url="https://example.com/x.mp4" data-thumbnail="https://example.com/x.png"></div>';
    expect(scalarSettingsForSave(product({ description: mediaEmbed }), lastSaved())).toEqual({
      description: mediaEmbed,
    });
    expect(scalarSettingsForSave(product({ description: mediaEmbed, description_changed: true }), lastSaved())).toEqual(
      { description: mediaEmbed },
    );
  });

  it("clears when the session emptied the editor", () => {
    expect(
      scalarSettingsForSave(product({ description: "<p><br></p>", description_changed: true }), lastSaved()),
    ).toEqual({ description: null, description_changed: true });
  });

  it("always sends customizable_price when the caller has no baseline", () => {
    // A caller that does not track the last-saved value (null baseline) must
    // keep the pre-fix always-submit behavior, so disabling PWYW still lands.
    expect(
      scalarSettingsForSave(product({ customizable_price: false }), { ...lastSaved(), customizable_price: null }),
    ).toEqual({ customizable_price: false });
  });

  it("omits an unchanged installment plan so a stale tab cannot delete the seller's plan", () => {
    expect(scalarSettingsForSave(product(), lastSaved())).toEqual({});
  });

  it("sends the plan when this session turned the toggle on", () => {
    expect(
      scalarSettingsForSave(
        product({ allow_installment_plan: true, installment_plan: { number_of_installments: 2 } }),
        lastSaved(),
      ),
    ).toEqual({ installment_plan: { number_of_installments: 2 } });
  });

  it("sends the plan when this session changed the installment count", () => {
    expect(
      scalarSettingsForSave(
        product({ allow_installment_plan: true, installment_plan: { number_of_installments: 4 } }),
        lastSaved({ allow_installment_plan: true, installment_plan: { number_of_installments: 2 } }),
      ),
    ).toEqual({ installment_plan: { number_of_installments: 4 } });
  });

  it("marks a deliberate toggle-off as a clear so the server can tell it from a stale tab", () => {
    expect(
      scalarSettingsForSave(
        product({ allow_installment_plan: false, installment_plan: null }),
        lastSaved({ allow_installment_plan: true, installment_plan: { number_of_installments: 2 } }),
      ),
    ).toEqual({ installment_plan: null, installment_plan_changed: true });
  });

  it("always sends installment_plan when the caller has no baseline", () => {
    expect(
      scalarSettingsForSave(
        product({ allow_installment_plan: true, installment_plan: { number_of_installments: 2 } }),
        { ...lastSaved(), allow_installment_plan: null },
      ),
    ).toEqual({ installment_plan: { number_of_installments: 2 } });
    expect(
      scalarSettingsForSave(product({ allow_installment_plan: false }), {
        ...lastSaved(),
        allow_installment_plan: null,
      }),
    ).toEqual({ installment_plan: null, installment_plan_changed: true });
  });

  it("sends the trial this session enabled", () => {
    expect(
      scalarSettingsForSave(
        product({ free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: "week" }),
        lastSaved(),
      ),
    ).toEqual({ free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: "week" });
  });

  it("sends the trial this session turned off, clearing its duration", () => {
    expect(
      scalarSettingsForSave(
        product(),
        lastSaved({ free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: "month" }),
      ),
    ).toEqual({ free_trial_enabled: false, free_trial_duration_amount: null, free_trial_duration_unit: null });
  });

  it("sends a duration change made while the trial stayed on", () => {
    expect(
      scalarSettingsForSave(
        product({ free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: "month" }),
        lastSaved({ free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: "week" }),
      ),
    ).toEqual({ free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: "month" });
  });

  it("sends an unchanged free trial when the caller has no baseline", () => {
    expect(
      scalarSettingsForSave(
        product({ free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: "week" }),
        lastSaved({ free_trial_enabled: null }),
      ),
    ).toEqual({ free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: "week" });
  });

  it("omits an untouched refund policy, on or off, so a stale tab cannot change it", () => {
    // Both halves unchanged: the enable must stay out (the flags writer turns any
    // non-true value off) and the terms must not restore older ones.
    expect(scalarSettingsForSave(product(), lastSaved())).toEqual({});
    const policy = { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: "Final sale." };
    expect(
      scalarSettingsForSave(
        product({ product_refund_policy_enabled: true, refund_policy: policy }),
        lastSaved({ product_refund_policy_enabled: true, refund_policy: policy }),
      ),
    ).toEqual({});
  });

  it("carries the terms when this session turns the refund policy on", () => {
    // The server writes the ProductRefundPolicy row from the terms only while the
    // policy is on, so an enable that left the terms alone still has to send them.
    const policy = { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: "Final sale." };
    expect(
      scalarSettingsForSave(product({ product_refund_policy_enabled: true, refund_policy: policy }), lastSaved()),
    ).toEqual({ product_refund_policy_enabled: true, refund_policy: policy });
  });

  it("sends the terms this session edited while the enable stood", () => {
    const saved = { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: null };
    const edited = { ...saved, fine_print: "Final sale." };
    expect(
      scalarSettingsForSave(
        product({ product_refund_policy_enabled: true, refund_policy: edited }),
        lastSaved({ product_refund_policy_enabled: true, refund_policy: saved }),
      ),
    ).toEqual({ refund_policy: edited });
  });

  it("sends the policy when this session flipped only the approval switch", () => {
    // The terms are unchanged, so without the switch in the check the save omitted
    // the policy and the server never wrote the switch.
    const saved = {
      title: "7-day money back guarantee",
      max_refund_period_in_days: 7,
      fine_print: null,
      refund_approval_required: false,
    };
    const flipped = { ...saved, refund_approval_required: true };
    expect(
      scalarSettingsForSave(
        product({ product_refund_policy_enabled: true, refund_policy: flipped }),
        lastSaved({ product_refund_policy_enabled: true, refund_policy: saved }),
      ),
    ).toEqual({ refund_policy: flipped });
    expect(
      scalarSettingsForSave(
        product({ product_refund_policy_enabled: true, refund_policy: saved }),
        lastSaved({ product_refund_policy_enabled: true, refund_policy: flipped }),
      ),
    ).toEqual({ refund_policy: saved });
  });

  it("omits the policy when the approval switch is unchanged", () => {
    const policy = {
      title: "7-day money back guarantee",
      max_refund_period_in_days: 7,
      fine_print: null,
      refund_approval_required: true,
    };
    expect(
      scalarSettingsForSave(
        product({ product_refund_policy_enabled: true, refund_policy: policy }),
        lastSaved({ product_refund_policy_enabled: true, refund_policy: { ...policy } }),
      ),
    ).toEqual({});
  });

  it("sends the toggle-off this session made", () => {
    expect(
      scalarSettingsForSave(
        product({ product_refund_policy_enabled: false }),
        lastSaved({ product_refund_policy_enabled: true }),
      ),
    ).toMatchObject({ product_refund_policy_enabled: false });
  });

  it("sends both halves of the refund policy when the caller has no baseline", () => {
    const policy = { title: "No refunds allowed", max_refund_period_in_days: 0, fine_print: null };
    expect(
      scalarSettingsForSave(product({ refund_policy: policy }), lastSaved({ product_refund_policy_enabled: null })),
    ).toEqual({ product_refund_policy_enabled: false, refund_policy: policy });
  });
});

describe("copyRichContentPages", () => {
  it("copies a grid page as a grid page and leaves a list page without the key", () => {
    const page = { id: "page", title: null, updated_at: "2026-07-28T00:00:00.000Z", description: { type: "doc" } };

    const [grid, list] = copyRichContentPages([{ ...page, layout: "grid" }, page], () => "copy");

    expect(grid?.layout).toBe("grid");
    expect(list).not.toHaveProperty("layout");
  });

  it("keeps stored source ids while assigning new page ids and clearing copied upsell ids", () => {
    const sourcePage = {
      id: "source-page",
      title: "Source",
      updated_at: "2026-07-28T00:00:00.000Z",
      description: {
        type: "doc",
        content: [
          { type: "upsellCard", attrs: { id: "stored-upsell" } },
          { type: "paragraph", content: [{ type: "text", text: "Keep me" }] },
        ],
      },
    };
    const pages = [sourcePage];

    expect(copyRichContentPages(pages, () => "new-page", "2026-07-28T01:00:00.000Z")).toEqual([
      {
        id: "new-page",
        newlyAdded: true,
        source_id: "source-page",
        title: "Source",
        updated_at: "2026-07-28T01:00:00.000Z",
        description: {
          type: "doc",
          content: [
            { type: "upsellCard", attrs: { id: null } },
            { type: "paragraph", content: [{ type: "text", text: "Keep me" }] },
          ],
        },
      },
    ]);

    const firstCopy = copyRichContentPages(pages, () => "first-copy")[0];
    if (!firstCopy) throw new Error("Expected the first copy");
    const secondCopy = copyRichContentPages([firstCopy], () => "second-copy")[0];
    if (!secondCopy) throw new Error("Expected the chained copy");
    expect(secondCopy.source_id).toBe("source-page");
    expect(secondCopy.copy_parent_id).toBe("first-copy");

    const unsavedCopy = copyRichContentPages([{ ...sourcePage, id: "unsaved", newlyAdded: true }], () => "copy");
    expect(unsavedCopy[0]?.source_id).toBeUndefined();
    expect(unsavedCopy[0]?.copy_parent_id).toBe("unsaved");
  });

  it("clears saved provenance and reconciles an in-flight copy through its source", () => {
    const savedCopy = {
      id: "sent-client-id",
      newlyAdded: true,
      source_id: "source-page",
      title: "Saved",
      updated_at: "before",
      description: { type: "doc", content: [{ type: "fileEmbed", attrs: { id: "remove" } }] },
    };
    const inFlightCopy = {
      id: "later-client-id",
      source_id: "source-page",
      title: "Not sent",
      updated_at: "before",
      description: { type: "doc", content: [{ type: "fileEmbed", attrs: { id: "remove" } }] },
    };
    const response = {
      rich_content_id_mappings: { "sent-client-id": "canonical-id" },
      rich_content_removed_file_embed_ids: { "canonical-id": ["remove"], "source-page": ["remove"] },
      rich_content_updated_at: { "canonical-id": "after" },
    };

    applyRichContentPageSaveResponse(savedCopy, response);
    applyRichContentPageSaveResponse(inFlightCopy, response);

    expect(savedCopy).toEqual({
      id: "canonical-id",
      title: "Saved",
      updated_at: "after",
      description: { type: "doc", content: [] },
    });
    expect(inFlightCopy).toEqual({
      id: "later-client-id",
      source_id: "source-page",
      title: "Not sent",
      updated_at: "before",
      description: { type: "doc", content: [] },
    });
  });

  it("rebases an in-flight chained copy to the parent row the response just created", () => {
    const sentParent = {
      id: "parent-client-id",
      newlyAdded: true,
      source_id: "original-source",
      title: "Parent copy",
      updated_at: "before",
      description: { type: "doc", content: [{ type: "fileEmbed", attrs: { id: "remove" } }] },
    };
    const descendant = copyRichContentPages([sentParent], () => "descendant-client-id")[0];
    if (!descendant) throw new Error("Expected the descendant copy");
    const response = {
      rich_content_id_mappings: { "parent-client-id": "canonical-parent" },
      rich_content_removed_file_embed_ids: { "canonical-parent": ["remove"] },
    };

    applyRichContentPageSaveResponse(sentParent, response);
    applyRichContentPageSaveResponse(descendant, response);

    expect(descendant).toMatchObject({
      id: "descendant-client-id",
      newlyAdded: true,
      source_id: "canonical-parent",
      description: { type: "doc", content: [] },
    });
    expect(descendant.copy_parent_id).toBeUndefined();
  });
});

describe("prepareRichContentPagesForMove", () => {
  const storedPage = {
    id: "stored-page",
    title: "Stored",
    updated_at: "2026-07-28T00:00:00.000Z",
    description: { type: "doc", content: [{ type: "paragraph" }] },
  };

  it("cancels a move when the page returns to its original scope before save", () => {
    const movedToVersion = prepareRichContentPagesForMove([storedPage], null, "version-1");
    expect(movedToVersion[0]).toMatchObject({
      source_id: "stored-page",
      move_source_id: "stored-page",
      move_source_scope: null,
    });
    expect(richContentMoveSourceIds({ rich_content: movedToVersion, variants: [] })).toEqual(["stored-page"]);

    const restoredToShared = prepareRichContentPagesForMove(movedToVersion, "version-1", null);
    expect(restoredToShared).toEqual([storedPage]);
    expect(richContentMoveSourceIds({ rich_content: restoredToShared, variants: [] })).toEqual([]);
  });

  it("keeps the original source when repeated toggles end in a different version", () => {
    const movedToShared = prepareRichContentPagesForMove([storedPage], "version-2", null);
    const movedToFirstVersion = prepareRichContentPagesForMove(movedToShared, null, "version-1");

    expect(movedToFirstVersion[0]).toMatchObject({
      source_id: "stored-page",
      move_source_id: "stored-page",
      move_source_scope: "version-2",
    });
  });

  it("does not delete a source row for a page that has never been saved", () => {
    const newPage = { ...storedPage, id: "client-id", newlyAdded: true };
    const moved = prepareRichContentPagesForMove([newPage], null, "version-1");

    expect(moved[0]).toMatchObject({ newlyAdded: true, move_source_scope: null });
    expect(moved[0]?.move_source_id).toBeUndefined();
    expect(richContentMoveSourceIds({ rich_content: moved, variants: [] })).toEqual([]);
  });

  it("adopts a canonical source for a move made while the page-creation save was in flight", () => {
    const sentPage = { ...storedPage, id: "client-id", newlyAdded: true };
    const currentPage = prepareRichContentPagesForMove([sentPage], null, "version-1")[0];
    if (!currentPage) throw new Error("Expected the moved page");

    applyRichContentPageSaveResponse(
      currentPage,
      { rich_content_id_mappings: { "client-id": "canonical-source" } },
      sentPage,
    );

    expect(currentPage).toMatchObject({
      id: "canonical-source",
      source_id: "canonical-source",
      move_source_id: "canonical-source",
      move_source_scope: null,
    });
    expect(currentPage.newlyAdded).toBeUndefined();
    expect(richContentMoveSourceIds({ rich_content: [currentPage], variants: [] })).toEqual(["canonical-source"]);

    const sentMove = { ...currentPage };
    applyRichContentPageSaveResponse(
      currentPage,
      { rich_content_id_mappings: { "canonical-source": "canonical-destination" } },
      sentMove,
    );
    expect(currentPage).toEqual({ ...storedPage, id: "canonical-destination" });
  });

  it("keeps a follow-up move made while the first move save was in flight", () => {
    const sentMove = prepareRichContentPagesForMove([storedPage], null, "version-1")[0];
    if (!sentMove) throw new Error("Expected the sent move");
    const currentPage = prepareRichContentPagesForMove([sentMove], "version-1", null)[0];
    if (!currentPage) throw new Error("Expected the follow-up move");

    applyRichContentPageSaveResponse(
      currentPage,
      { rich_content_id_mappings: { "stored-page": "version-row" } },
      sentMove,
      null,
      "version-1",
    );
    expect(currentPage).toMatchObject({
      id: "version-row",
      source_id: "version-row",
      move_source_id: "version-row",
      move_source_scope: "version-1",
    });

    const sentFollowUp = { ...currentPage };
    applyRichContentPageSaveResponse(
      currentPage,
      { rich_content_id_mappings: { "version-row": "shared-row" } },
      sentFollowUp,
      null,
      null,
    );
    expect(currentPage).toEqual({ ...storedPage, id: "shared-row" });
  });
});

describe("overlapping save reconciliation", () => {
  it("follows canonical ID chains after repeated saved moves", () => {
    expect(resolveServerIdMapping("first", { first: "second", second: "third" })).toBe("third");
    expect(resolveServerIdMapping("first", { first: "second", second: "first" })).toBe("first");

    const variantMappings = { "client-variant": "colliding-external-id" };
    const pageMappings = { "colliding-external-id": "moved-page-id" };
    expect(resolveServerIdMapping("client-variant", variantMappings)).toBe("colliding-external-id");
    expect(resolveServerIdMapping("colliding-external-id", pageMappings)).toBe("moved-page-id");
  });

  it("canonicalizes a sent variant scope even when the current page is shared", () => {
    expect(canonicalRichContentScope("client-variant", { "client-variant": "canonical-variant" })).toBe(
      "canonical-variant",
    );
    expect(canonicalRichContentScope(null, { "client-variant": "canonical-variant" })).toBeNull();
  });

  it("remaps a pending deletion recorded after the request began", () => {
    expect(reconcileConfirmedRemovalIds(["client-id"], new Set(), { "client-id": "canonical-id" })).toEqual([
      "canonical-id",
    ]);
    expect(reconcileConfirmedRemovalIds(["sent-id", "later-id"], new Set(["sent-id"]), undefined)).toEqual([
      "later-id",
    ]);
  });

  it("remaps and reconciles a copy whose source moved while the save was in flight", () => {
    const page = {
      id: "later-copy",
      newlyAdded: true,
      source_id: "stored-source",
      title: "Copy",
      updated_at: "before",
      description: { type: "doc", content: [{ type: "fileEmbed", attrs: { id: "dead-file" } }] },
    };

    applyRichContentPageSaveResponse(page, {
      rich_content_id_mappings: { "stored-source": "moved-source" },
      rich_content_removed_file_embed_ids: { "moved-source": ["dead-file"] },
    });
    expect(page.source_id).toBe("moved-source");
    expect(page.description).toEqual({ type: "doc", content: [] });
    expect(removedFileEmbedIdsForPage(page, { "moved-source": ["dead-file"] })).toEqual(["dead-file"]);
  });
});

describe("removeFileEmbedsFromRichContent", () => {
  it("rewrites mapped file embed ids throughout rich content", () => {
    const page = {
      id: "page",
      title: "Files",
      updated_at: "before",
      description: {
        type: "doc",
        content: [
          { type: "fileEmbed", attrs: { id: "temporary-file", uid: "file-uid" } },
          {
            type: "fileEmbedGroup",
            attrs: { uid: "group-uid" },
            content: [
              { type: "fileEmbed", attrs: { id: "temporary-file", uid: "group-file-uid" } },
              { type: "fileEmbed", attrs: { id: "keep-file", uid: "keep-uid" } },
            ],
          },
        ],
      },
    };

    applyRichContentPageSaveResponse(page, { file_id_mappings: { "temporary-file": "canonical-file" } });
    expect(page.description).toEqual({
      type: "doc",
      content: [
        { type: "fileEmbed", attrs: { id: "canonical-file", uid: "file-uid" } },
        {
          type: "fileEmbedGroup",
          attrs: { uid: "group-uid" },
          content: [
            { type: "fileEmbed", attrs: { id: "canonical-file", uid: "group-file-uid" } },
            { type: "fileEmbed", attrs: { id: "keep-file", uid: "keep-uid" } },
          ],
        },
      ],
    });

    expect(applyFileIdMappingsToRichContent(page.description, { missing: "unused" })).toEqual(page.description);
  });

  it("removes reported embeds, prunes empty groups, and preserves other content", () => {
    const description = {
      type: "doc",
      content: [
        { type: "fileEmbed", attrs: { id: "keep", uid: "keep-uid" } },
        {
          type: "fileEmbedGroup",
          attrs: { uid: "mixed-group" },
          content: [
            { type: "fileEmbed", attrs: { id: "remove", uid: "remove-uid" } },
            { type: "fileEmbed", attrs: { id: "keep", uid: "keep-group-uid" } },
          ],
        },
        {
          type: "fileEmbedGroup",
          attrs: { uid: "empty-group" },
          content: [{ type: "fileEmbed", attrs: { id: "remove", uid: "remove-group-uid" } }],
        },
        { type: "paragraph", content: [{ type: "text", text: "Keep this edit" }] },
      ],
    };

    expect(removeFileEmbedsFromRichContent(description, new Set(["remove"]))).toEqual({
      type: "doc",
      content: [
        { type: "fileEmbed", attrs: { id: "keep", uid: "keep-uid" } },
        {
          type: "fileEmbedGroup",
          attrs: { uid: "mixed-group" },
          content: [{ type: "fileEmbed", attrs: { id: "keep", uid: "keep-group-uid" } }],
        },
        { type: "paragraph", content: [{ type: "text", text: "Keep this edit" }] },
      ],
    });
  });

  it("keeps the mounted-editor cleanup out of undo history", () => {
    const schema = new Schema({
      nodes: {
        doc: { content: "block+" },
        paragraph: { group: "block", content: "text*" },
        text: {},
        fileEmbedGroup: {
          group: "block",
          content: "fileEmbed+",
          attrs: { uid: {} },
        },
        fileEmbed: {
          atom: true,
          attrs: { id: { default: null }, uid: { default: null } },
        },
      },
    });
    const originalDocument = schema.nodeFromJSON({
      type: "doc",
      content: [
        {
          type: "fileEmbedGroup",
          attrs: { uid: "stale-group" },
          content: [{ type: "fileEmbed", attrs: { id: "remove", uid: "stale-uid" } }],
        },
        { type: "paragraph", content: [{ type: "text", text: "First edit" }] },
      ],
    });
    let state = EditorState.create({
      doc: originalDocument,
      plugins: [history()],
    });
    const removedGroupSize = originalDocument.child(0).nodeSize;
    const textStart = removedGroupSize + 1;
    const typedText = " pending";
    const caretBeforeCleanup = textStart + "First".length + typedText.length;
    const editTransaction = state.tr.insertText(typedText, textStart + "First".length);
    editTransaction.setSelection(TextSelection.create(editTransaction.doc, caretBeforeCleanup));
    state = state.apply(editTransaction);
    const cleanedDocument = schema.nodeFromJSON({
      type: "doc",
      content: [{ type: "paragraph", content: [{ type: "text", text: "First pending edit" }] }],
    });
    const transaction = buildRichContentReconciliationTransaction(state, new Set(["remove"]));

    expect(transaction.getMeta("addToHistory")).toBe(false);
    expect(transaction.getMeta("preventUpdate")).toBe(true);

    const reconciledState = state.apply(transaction);
    expect(reconciledState.doc.toJSON()).toEqual(cleanedDocument.toJSON());
    expect(reconciledState.selection.from).toBe(caretBeforeCleanup - removedGroupSize);

    let undoneState = reconciledState;
    expect(
      undo(reconciledState, (undoTransaction) => {
        undoneState = reconciledState.apply(undoTransaction);
      }),
    ).toBe(true);
    expect(undoneState.doc.toJSON()).toEqual({
      type: "doc",
      content: [{ type: "paragraph", content: [{ type: "text", text: "First edit" }] }],
    });
  });

  it("keeps mounted-editor file id remapping out of undo history", () => {
    const schema = new Schema({
      nodes: {
        doc: { content: "block+" },
        paragraph: { group: "block", content: "text*" },
        text: {},
        fileEmbed: {
          group: "block",
          atom: true,
          attrs: { id: { default: null }, uid: { default: null } },
        },
      },
    });
    const originalDocument = schema.nodeFromJSON({
      type: "doc",
      content: [
        { type: "fileEmbed", attrs: { id: "temporary-file", uid: "file-uid" } },
        { type: "paragraph", content: [{ type: "text", text: "Saved text" }] },
      ],
    });
    let state = EditorState.create({
      doc: originalDocument,
      plugins: [history()],
    });
    const editTransaction = state.tr.insertText(
      " still editing",
      originalDocument.child(0).nodeSize + "Saved".length + 1,
    );
    state = state.apply(editTransaction);
    const transaction = buildRichContentFileIdMappingTransaction(state, { "temporary-file": "canonical-file" });

    expect(transaction.getMeta("addToHistory")).toBe(false);
    expect(transaction.getMeta("preventUpdate")).toBe(true);

    const reconciledState = state.apply(transaction);
    expect(reconciledState.doc.toJSON()).toEqual({
      type: "doc",
      content: [
        { type: "fileEmbed", attrs: { id: "canonical-file", uid: "file-uid" } },
        { type: "paragraph", content: [{ type: "text", text: "Saved still editing text" }] },
      ],
    });

    let undoneState = reconciledState;
    expect(
      undo(reconciledState, (undoTransaction) => {
        undoneState = reconciledState.apply(undoTransaction);
      }),
    ).toBe(true);
    expect(undoneState.doc.toJSON()).toEqual({
      type: "doc",
      content: [
        { type: "fileEmbed", attrs: { id: "canonical-file", uid: "file-uid" } },
        { type: "paragraph", content: [{ type: "text", text: "Saved text" }] },
      ],
    });
  });
});

describe("save contract conflict responses", () => {
  // The seller-visible bug (gumroad-private#1508): the server answers a
  // stale-token deletion with 409 + error_code, but the mapping only recognised
  // the two content-conflict codes, so this one fell through to a bare
  // ResponseError and the page turned it into a generic red toast that never
  // said the deletion had not happened.
  it("maps stale_deletion_conflict to its own typed error", () => {
    const error = saveProductError({
      error_message: "This product changed since you opened it.",
      error_code: "stale_deletion_conflict",
    });

    expect(error).toBeInstanceOf(StaleDeletionConflictError);
    expect(error).not.toBeInstanceOf(StaleContentConflictError);
    expect(error.message).toBe("This product changed since you opened it.");
  });

  // A fresh token must never reach the editor: adopting it would let the
  // session's next save — still the full stale snapshot — delete AND revert
  // every field another session changed in between (gumroad-private#1532).
  // The server no longer sends one, and the payload type no longer has a field
  // to receive it, so this pins the defence in depth: even a server that
  // regressed and emitted the token could not get it onto the error.
  it("does not carry a fresh revision onto the error", () => {
    const error = saveProductError({
      error_message: "Stale.",
      error_code: "stale_deletion_conflict",
      // @ts-expect-error -- not part of SaveProductErrorPayload; a server that
      // regressed and sent it anyway must still not have it reach the editor.
      editor_revision: "revision-issued-with-the-409",
    });

    expect(error).toBeInstanceOf(StaleDeletionConflictError);
    expect(JSON.stringify({ ...error, message: error.message })).not.toContain("revision-issued-with-the-409");
  });

  // Pins the discrimination to error_code, not to HTTP status. stale-content and
  // stale-deletion are both 409 and describe different things: a write that
  // would clobber newer content vs. a deletion that did not happen.
  it("keeps the two 409 conflicts distinct", () => {
    const contentConflict = saveProductError({
      error_message: "Someone else saved.",
      error_code: "stale_content_conflict",
      stale_records: [{ type: "variant", id: "8056662", name: "ADManager-Portable" }],
    });
    expect(contentConflict).toBeInstanceOf(StaleContentConflictError);
    expect(contentConflict).not.toBeInstanceOf(StaleDeletionConflictError);

    const hiddenConflict = saveProductError({
      error_message: "Choose which content to keep.",
      error_code: "hidden_variant_content_conflict",
      hidden_variant_pages: [{ id: "p1", title: null, variant_name: null }],
    });
    expect(hiddenConflict).toBeInstanceOf(HiddenVariantContentConflictError);

    // An unrecognised code stays a plain ResponseError, so new server codes
    // degrade to the generic toast instead of being silently mis-handled.
    const unknown = saveProductError({ error_message: "Nope.", error_code: "some_future_code" });
    expect(unknown).toBeInstanceOf(ResponseError);
    expect(unknown).not.toBeInstanceOf(StaleDeletionConflictError);
  });

  it("maps unmarked_installment_plan_clear_conflict to its own typed error", () => {
    const error = saveProductError({
      error_message: "This page is out of date.",
      error_code: "unmarked_installment_plan_clear_conflict",
    });

    expect(error).toBeInstanceOf(UnmarkedInstallmentPlanClearConflictError);
    expect(error).not.toBeInstanceOf(ResponseError);
    expect(error).not.toBeInstanceOf(StaleDeletionConflictError);
    expect(error.message).toBe("This page is out of date.");
  });
});
