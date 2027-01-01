// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { LuluEdition, LuluEditionResponse, LuluFile } from "$app/data/lulu_edition";
import { cast } from "$app/utils/cast";
import { ResponseError } from "$app/utils/request";

import type { EvaporateUploader } from "$app/components/EvaporateUploader";
import {
  LuluEditionEditor,
  LuluEditionProvider,
  LuluUploadsProvider,
} from "$app/components/ProductEdit/ProductTab/LuluEditionEditor";
import type { Version } from "$app/components/ProductEdit/state";

const api = vi.hoisted(() => ({ getLuluEdition: vi.fn(), saveLuluEdition: vi.fn(), deleteLuluEdition: vi.fn() }));
vi.mock("$app/data/lulu_edition", () => api);
const showAlert = vi.hoisted(() => vi.fn());
vi.mock("$app/components/server-components/Alert", () => ({ showAlert }));

type UploadOptions = Parameters<EvaporateUploader["scheduleUpload"]>[0];
let scheduled: UploadOptions[] = [];
const cancelUpload = vi.fn<(key: string) => void>();
vi.mock("$app/components/useConfigureEvaporate", () => ({ useConfigureEvaporate: () => ({}) }));
vi.mock("$app/components/EvaporateUploader", () => ({
  EvaporateUploaderProvider: ({ children }: { children: React.ReactNode }) => children,
  useEvaporateUploader: () => ({ scheduleUpload: (options: UploadOptions) => scheduled.push(options), cancelUpload }),
}));
vi.mock("$app/components/S3UploadConfig", () => ({
  S3UploadConfigProvider: ({ children }: { children: React.ReactNode }) => children,
  useS3UploadConfig: () => ({
    generateS3KeyForUpload: (_guid: string, name: string) => ({ s3key: name, fileUrl: `https://s3.test/${name}` }),
  }),
}));

const setWebAppUploading = vi.fn<(uploading: boolean) => void>();
let product = { price_cents: 2000, customizable_price: false };
let currencyType = "usd";
let saving = false;
let currentSellerExternalId = "seller";
vi.mock("$app/components/ProductEdit/state", () => ({
  useProductEditContext: () => ({
    uniquePermalink: "book",
    product,
    currencyType,
    saving,
    setWebAppUploading,
    seller: { id: "seller" },
    currentSellerExternalId,
  }),
}));

const FORMAT = { size: "0600X0900", ink: "BW", binding: "PB" };
const options = {
  sizes: [
    { id: "0600X0900", label: "6 x 9 in" },
    { id: "0500X0800", label: "5 x 8 in" },
  ],
  inks: [{ id: "BW", label: "Black and white" }],
  bindings: [{ id: "PB", label: "Paperback" }],
};
const pdf = (name: string, status: LuluFile["status"], error: string | null = null): LuluFile => ({
  name,
  status,
  error,
});
const respond = (edition: Partial<LuluEdition> | null): LuluEditionResponse => ({
  options,
  is_printed_edition: true,
  stripe_account_connected: false,
  edition: edition && {
    ...FORMAT,
    page_count: null,
    interior: null,
    cover: null,
    cover_size: null,
    shipping_cents: null,
    lowest_price_cents: null,
    currency_type: "usd",
    ...edition,
  },
});
const PASSED = {
  page_count: 212,
  interior: pdf("pages.pdf", "passed"),
  cover_size: { width: 12.736, height: 9.25 },
  shipping_cents: { US: 629, US_REMOTE: 823, CA: 1302, GB: 522 },
  lowest_price_cents: 1234,
};

const version = (overrides: Partial<Version> = {}) =>
  cast<Version>({ id: "v1", price_difference_cents: 0, is_printed_edition: true, ...overrides });
const tree = (overrides: Partial<Version> = {}, open = true) => (
  <LuluUploadsProvider>
    <LuluEditionProvider version={version(overrides)}>{open ? <LuluEditionEditor /> : null}</LuluEditionProvider>
  </LuluUploadsProvider>
);
const flush = (ms = 0) => act(() => vi.advanceTimersByTimeAsync(ms));
const renderEditor = async (edition: Partial<LuluEdition> | null, overrides: Partial<Version> = {}) => {
  api.getLuluEdition.mockResolvedValue(respond(edition));
  const view = render(tree(overrides));
  await flush();
  return view;
};
const saveProduct = async (view: ReturnType<typeof render>) => {
  saving = true;
  view.rerender(tree());
  saving = false;
  view.rerender(tree());
  await flush();
};
const pick = (label: string, name: string) =>
  fireEvent.change(screen.getByLabelText(label), { target: { files: [new File(["%PDF"], name)] } });
const upload = (index: number) => {
  const options = scheduled[index];
  if (!options) throw new Error(`Upload ${index} did not start`);
  return options;
};
const toggle = () => screen.getByRole("switch", { name: "Set up printing with Lulu" });

describe("LuluEditionEditor", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    vi.resetAllMocks();
    scheduled = [];
    product = { price_cents: 2000, customizable_price: false };
    currencyType = "usd";
    saving = false;
    currentSellerExternalId = "seller";
  });
  afterEach(() => {
    cleanup();
    vi.useRealTimers();
    vi.unstubAllGlobals();
  });

  it("asks to save the product first when the version is new", () => {
    render(tree({ newlyAdded: true }));

    expect(screen.getByText("Save the product first, then set up printing with Lulu.")).toBeDefined();
    expect(api.getLuluEdition).not.toHaveBeenCalled();
  });

  it("waits for an existing version to save the printed edition switch", async () => {
    api.getLuluEdition.mockResolvedValueOnce({ ...respond(null), is_printed_edition: false });
    const view = render(tree());
    await flush();
    expect(screen.getByText("Save the product first, then set up printing with Lulu.")).toBeDefined();
    expect(screen.queryByRole("switch")).toBeNull();

    api.getLuluEdition.mockResolvedValueOnce(respond(null));
    await saveProduct(view);
    expect(toggle()).toHaveProperty("disabled", false);
  });

  it("waits for a fresh check after the seller switches the printed edition off and back on", async () => {
    const view = await renderEditor(PASSED);
    expect(screen.getByRole("button", { name: "Replace pages" })).toBeDefined();
    view.rerender(tree({ is_printed_edition: false }, false));
    saving = true;
    view.rerender(tree({ is_printed_edition: false }, false));
    saving = false;
    view.rerender(tree({ is_printed_edition: false }, false));

    api.getLuluEdition.mockReturnValueOnce(new Promise(() => {}));
    view.rerender(tree());
    await flush();
    expect(toggle()).toHaveProperty("disabled", true);
    expect(screen.queryByRole("button", { name: "Replace pages" })).toBeNull();
  });

  it("ignores an older response about the printed edition switch after a save", async () => {
    let finish = (_response: LuluEditionResponse) => {};
    api.getLuluEdition.mockReturnValueOnce(
      new Promise<LuluEditionResponse>((resolve) => {
        finish = resolve;
      }),
    );
    const view = render(tree());
    await flush();

    api.getLuluEdition.mockResolvedValueOnce(respond(null));
    await saveProduct(view);
    expect(toggle()).toHaveProperty("disabled", false);

    finish({ ...respond(null), is_printed_edition: false });
    await flush();
    expect(toggle()).toHaveProperty("disabled", false);
  });

  it("turns on with the default format", async () => {
    await renderEditor(null);
    expect(screen.queryByLabelText("Page size")).toBeNull();
    expect(screen.getByText(/buyers can't order this version until Lulu accepts its pages and cover/u)).toBeDefined();
    api.saveLuluEdition.mockResolvedValue(respond({}));

    fireEvent.click(toggle());
    await flush();

    expect(api.saveLuluEdition).toHaveBeenCalledWith("book", "v1", FORMAT);
    expect(toggle()).toHaveProperty("checked", true);
    expect(screen.getByLabelText("Page size")).toHaveProperty("value", "0600X0900");
    expect(screen.getByText(/^Upload the inside pages first\./u)).toBeDefined();
  });

  it("says what the seller agrees to before turning on", async () => {
    await renderEditor(null);

    expect(toggle()).toHaveProperty("disabled", false);
    expect(
      screen.getByText(/By turning this on, you agree that Lulu gets the name and shipping address on each order/u),
    ).toBeDefined();
    expect(screen.getByRole("link", { name: "Learn more" }).getAttribute("href")).toBe(
      "/help/article/110-gumroads-subprocessors#lulu",
    );
  });

  it("lets a collaborator change the setup, but only the seller turn it on", async () => {
    currentSellerExternalId = "collaborator";
    await renderEditor(null);
    expect(toggle()).toHaveProperty("disabled", true);
    expect(screen.getByText(/^Only the seller can turn this on\. Lulu prints and ships each copy/u)).toBeDefined();
    expect(screen.queryByText(/you agree/u)).toBeNull();
    cleanup();

    await renderEditor(PASSED);
    expect(toggle()).toHaveProperty("disabled", false);
    expect(
      screen.getByText(/^If you turn this off, only the seller can turn it back on\. Lulu prints and ships each copy/u),
    ).toBeDefined();
    expect(screen.getByRole("button", { name: "Replace pages" })).toHaveProperty("disabled", false);
  });

  it("goes back to off with the server's message when turning on fails", async () => {
    await renderEditor(null);
    api.saveLuluEdition.mockRejectedValue(
      new ResponseError("Lulu can't print these choices. Choose another binding, ink or page size."),
    );

    fireEvent.click(toggle());
    await flush();

    expect(toggle()).toHaveProperty("checked", false);
    expect(showAlert).toHaveBeenCalledWith(
      "Lulu can't print these choices. Choose another binding, ink or page size.",
      "error",
    );
  });

  it("waits for the server to save the setup before allowing uploads", async () => {
    await renderEditor(null);
    let fail = (_reason: unknown) => {};
    api.saveLuluEdition.mockReturnValueOnce(
      new Promise<LuluEditionResponse>((_, reject) => {
        fail = reject;
      }),
    );
    fireEvent.click(toggle());
    await flush();
    expect(screen.getByRole("button", { name: "Upload pages" })).toHaveProperty("disabled", true);
    expect(screen.getByRole("button", { name: "Upload cover" })).toHaveProperty("disabled", true);

    fail(new ResponseError("Failed to create this edition."));
    await flush();
    expect(toggle()).toHaveProperty("checked", false);
    expect(setWebAppUploading).not.toHaveBeenCalledWith(true);
  });

  it("releases the upload guard when another tab removes the setup during an upload", async () => {
    await renderEditor({ interior: pdf("pages.pdf", "checking") });
    pick("Cover PDF", "cover.pdf");
    await flush();
    expect(setWebAppUploading).toHaveBeenLastCalledWith(true);

    api.getLuluEdition.mockResolvedValueOnce(respond(null));
    await flush(5000);
    expect(toggle()).toHaveProperty("checked", false);
    act(() => upload(0).onComplete());
    await flush();
    expect(api.saveLuluEdition).not.toHaveBeenCalled();
    expect(setWebAppUploading).toHaveBeenLastCalledWith(false);
  });

  it("asks before turning off removes the files", async () => {
    await renderEditor(PASSED);
    api.deleteLuluEdition.mockResolvedValue(respond(null));

    fireEvent.click(toggle());
    expect(api.deleteLuluEdition).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Yes, turn off" }));
    await flush();

    expect(api.deleteLuluEdition).toHaveBeenCalledWith("book", "v1");
    expect(toggle()).toHaveProperty("checked", false);
  });

  it("turns off at once when there are no files", async () => {
    await renderEditor({});
    api.deleteLuluEdition.mockResolvedValue(respond(null));

    fireEvent.click(toggle());
    await flush();

    expect(toggle()).toHaveProperty("checked", false);
  });

  it("saves the whole format when one choice changes", async () => {
    await renderEditor(PASSED);
    api.saveLuluEdition.mockResolvedValue(respond({ size: "0500X0800" }));

    fireEvent.change(screen.getByLabelText("Page size"), { target: { value: "0500X0800" } });
    await flush();

    expect(api.saveLuluEdition).toHaveBeenCalledWith("book", "v1", { ...FORMAT, size: "0500X0800" });
  });

  it("uploads both files at once and sends each in its own field", async () => {
    await renderEditor({});
    pick("Inside pages PDF", "pages.pdf");
    pick("Cover PDF", "cover.pdf");
    act(() => upload(0).onProgress({ percent: 0.4, bitrate: 0 }));
    expect(screen.getByText("40%")).toBeDefined();
    expect(setWebAppUploading).toHaveBeenLastCalledWith(true);

    let answerPages = (_response: LuluEditionResponse) => {};
    api.saveLuluEdition.mockReturnValueOnce(
      new Promise<LuluEditionResponse>((resolve) => {
        answerPages = resolve;
      }),
    );
    api.saveLuluEdition.mockResolvedValueOnce(
      respond({ interior: pdf("pages.pdf", "checking"), cover: pdf("cover.pdf", "waiting") }),
    );
    act(() => {
      upload(0).onComplete();
      upload(1).onComplete();
    });
    await flush();
    // The cover waits for the answer about the pages, so the older answer cannot come last.
    expect(api.saveLuluEdition.mock.calls).toEqual([
      ["book", "v1", { ...FORMAT, interior_url: "https://s3.test/pages.pdf" }],
    ]);

    answerPages(respond({ interior: pdf("pages.pdf", "checking") }));
    await flush();

    expect(api.saveLuluEdition).toHaveBeenLastCalledWith("book", "v1", {
      ...FORMAT,
      cover_url: "https://s3.test/cover.pdf",
    });
    expect(screen.getByText("Checking")).toBeDefined();
    expect(screen.getByText("Waiting")).toBeDefined();
    expect(setWebAppUploading).toHaveBeenLastCalledWith(false);
  });

  it("cancels an upload and ignores what still arrives from it", async () => {
    await renderEditor({});
    pick("Inside pages PDF", "pages.pdf");
    fireEvent.click(screen.getByRole("button", { name: "Cancel upload" }));
    act(() => upload(0).onComplete());
    await flush();

    expect(cancelUpload).toHaveBeenCalledWith(upload(0).cancellationKey);
    expect(api.saveLuluEdition).not.toHaveBeenCalled();
    expect(screen.getByRole("button", { name: "Upload pages" })).toBeDefined();
  });

  it("keeps an upload while the drawer is closed, and cancels it with the version", async () => {
    const view = await renderEditor({});
    pick("Inside pages PDF", "pages.pdf");

    view.rerender(tree({}, false));
    expect(cancelUpload).not.toHaveBeenCalled();
    view.rerender(tree());
    expect(screen.getByText("pages.pdf")).toBeDefined();

    view.unmount();
    expect(cancelUpload).toHaveBeenCalledOnce();
  });

  it("refuses a file that is not a PDF, and says when an upload fails", async () => {
    await renderEditor({});
    pick("Cover PDF", "cover.png");
    expect(showAlert).toHaveBeenLastCalledWith("Choose a PDF file.", "error");
    expect(scheduled).toHaveLength(0);

    pick("Cover PDF", "cover.pdf");
    act(() => upload(0).onError?.());
    expect(showAlert).toHaveBeenLastCalledWith("Sorry, the upload failed. Please try again.", "error");
    expect(screen.getByRole("button", { name: "Upload cover" })).toBeDefined();
  });

  it("polls through a failed request until both files are done", async () => {
    await renderEditor({ interior: pdf("pages.pdf", "checking"), cover: pdf("cover.pdf", "waiting") });

    api.getLuluEdition.mockRejectedValueOnce(new Error("offline"));
    await flush(5000);
    expect(showAlert).not.toHaveBeenCalled();

    api.getLuluEdition.mockResolvedValueOnce(respond({ ...PASSED, cover: pdf("cover.pdf", "checking") }));
    await flush(5000);
    expect(screen.getByText("212 pages")).toBeDefined();
    expect(screen.getByText("12.736 x 9.25 in")).toBeDefined();

    api.getLuluEdition.mockResolvedValueOnce(respond({ ...PASSED, cover: pdf("cover.pdf", "passed") }));
    await flush(5000);
    expect(screen.getAllByText("Passed")).toHaveLength(2);

    await flush(60_000);
    expect(api.getLuluEdition).toHaveBeenCalledTimes(4);
  });

  it("stops polling when it unmounts", async () => {
    const view = await renderEditor({ interior: pdf("pages.pdf", "checking") });
    view.unmount();
    await flush(60_000);

    expect(api.getLuluEdition).toHaveBeenCalledOnce();
  });

  it("drops a poll that was sent before a newer change", async () => {
    await renderEditor({ interior: pdf("old.pdf", "checking") });
    let answerPoll = (_response: LuluEditionResponse) => {};
    api.getLuluEdition.mockReturnValueOnce(
      new Promise<LuluEditionResponse>((resolve) => {
        answerPoll = resolve;
      }),
    );
    await flush(5000);

    api.saveLuluEdition.mockResolvedValue(respond({ interior: pdf("new.pdf", "checking") }));
    pick("Inside pages PDF", "new.pdf");
    act(() => upload(0).onComplete());
    await flush();
    answerPoll(respond({ interior: pdf("old.pdf", "failed", "Old error") }));
    await flush();

    expect(screen.getByText("new.pdf")).toBeDefined();
    expect(screen.queryByText("Old error")).toBeNull();
  });

  it("ties Lulu's error to the file", async () => {
    await renderEditor({ interior: pdf("pages.pdf", "failed", "The fonts are not embedded.") });

    const input = screen.getByLabelText("Inside pages PDF");
    expect(input.getAttribute("aria-invalid")).toBe("true");
    const statusId = input.getAttribute("aria-describedby")?.split(" ")[1] ?? "";
    expect(document.getElementById(statusId)?.textContent).toContain("The fonts are not embedded.");
    expect(screen.getByRole("button", { name: "Replace pages" })).toBeDefined();
    expect(screen.getByText("Once Lulu accepts the inside pages, the exact cover size appears here.")).toBeDefined();
  });

  it("offers to load again when loading fails", async () => {
    api.getLuluEdition.mockRejectedValueOnce(new Error("offline"));
    render(tree());
    await flush();
    api.getLuluEdition.mockResolvedValue(respond({}));

    fireEvent.click(screen.getByRole("button", { name: "Try again" }));
    await flush();

    expect(toggle()).toHaveProperty("checked", true);
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("warns when no price can cover fees and printing", async () => {
    await renderEditor({ ...PASSED, lowest_price_cents: null });
    expect(screen.getByText("Your fees leave no money for printing at any price.")).toBeDefined();
  });

  it("shows what buyers pay for shipping once Lulu gave its rates", async () => {
    const view = await renderEditor({ interior: pdf("pages.pdf", "checking") });
    expect(screen.queryByRole("region", { name: "Shipping" })).toBeNull();
    view.unmount();

    await renderEditor(PASSED);
    const rates = screen.getByRole("region", { name: "Shipping" });
    expect(rates.textContent).toContain("United States$6.29");
    expect(rates.textContent).toContain("Alaska, Hawaii and US military addresses$8.23");
    expect(rates.textContent).toContain("Canada$13.02");
    expect(rates.textContent).toContain("United Kingdom$5.22");
  });

  it("marks a destination as unavailable when Lulu withdraws its rate", async () => {
    await renderEditor({ ...PASSED, shipping_cents: { US: 629, US_REMOTE: 823, GB: 522 } });
    const rates = screen.getByRole("region", { name: "Shipping" });
    expect(rates.textContent).toContain("CanadaUnavailable");
    expect(rates.textContent).toContain("United States$6.29");
  });

  it("warns only when the price of the version is below the lowest price", async () => {
    product.price_cents = 1000;
    const view = await renderEditor(PASSED, { price_difference_cents: 234 });
    expect(screen.getByText("$12.34")).toBeDefined();
    expect(screen.queryByText(/Raise this version's price/u)).toBeNull();

    view.rerender(tree({ price_difference_cents: null }));
    expect(screen.getByText("Raise this version's price from $10 to at least $12.34.")).toBeDefined();
  });

  it("hides the lowest price after the currency changed", async () => {
    const view = await renderEditor(PASSED);
    currencyType = "jpy";
    view.rerender(tree());

    expect(screen.queryByText(/Charge at least/u)).toBeNull();

    view.rerender(tree({}, false));
    view.rerender(tree());
    expect(screen.queryByText(/Charge at least/u)).toBeNull();

    api.getLuluEdition.mockResolvedValueOnce(respond({ ...PASSED, currency_type: "jpy", lowest_price_cents: 1851 }));
    await saveProduct(view);
    expect(screen.getByText("¥1,851")).toBeDefined();
  });

  describe("when the seller's own Stripe account is connected", () => {
    const connected = (edition: Partial<LuluEdition> | null) => ({
      ...respond(edition),
      stripe_account_connected: true,
    });
    const renderConnected = async (edition: Partial<LuluEdition> | null) => {
      api.getLuluEdition.mockResolvedValue(connected(edition));
      render(tree());
      await flush();
    };
    beforeEach(() => vi.stubGlobal("Routes", { settings_payments_path: () => "/settings/payments" }));

    it("says why Lulu can't print, in place of the switch", async () => {
      await renderConnected(null);

      expect(screen.getByRole("status").textContent).toContain(
        "Lulu can't print this version while your own Stripe account is connected.",
      );
      expect(screen.queryByRole("switch")).toBeNull();
      const link = screen.getByRole("link", { name: "disconnect the account in your payment settings" });
      expect(link.getAttribute("href")).toBe("/settings/payments");
      // The product can have changes that are not saved.
      expect(link.getAttribute("target")).toBe("_blank");
    });

    it("says that buyers can't order, and leaves only the switch to turn Lulu off", async () => {
      await renderConnected(PASSED);

      const notice = screen.getByRole("status").textContent;
      expect(notice).toContain("Buyers can't order this version while your own Stripe account is connected.");
      expect(notice).toContain("To take orders again, disconnect the account in your payment settings.");
      expect(screen.getByText(/^If you turn this off, buyers can order again/u)).toBeDefined();
      expect(screen.queryByText(/until Lulu accepts its pages and cover/u)).toBeNull();
      expect(screen.queryByLabelText("Page size")).toBeNull();
      expect(screen.queryByRole("button", { name: "Replace pages" })).toBeNull();

      api.deleteLuluEdition.mockResolvedValue(connected(null));
      fireEvent.click(toggle());
      fireEvent.click(screen.getByRole("button", { name: "Yes, turn off" }));
      await flush();

      expect(api.deleteLuluEdition).toHaveBeenCalledWith("book", "v1");
      expect(screen.queryByRole("switch")).toBeNull();
      expect(screen.getByRole("status").textContent).toContain("Lulu can't print this version");
    });

    it("sends a collaborator to the seller, who alone can disconnect the account", async () => {
      currentSellerExternalId = "collaborator";
      await renderConnected(PASSED);

      const notice = screen.getByRole("status").textContent;
      expect(notice).toContain("while the seller's own Stripe account is connected.");
      expect(notice).toContain(
        "To print with Lulu, ask the seller to disconnect the account in their payment settings.",
      );
      expect(screen.queryByRole("link")).toBeNull();
    });
  });
});
