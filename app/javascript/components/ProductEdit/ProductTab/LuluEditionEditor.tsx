import * as React from "react";

import {
  deleteLuluEdition,
  getLuluEdition,
  LuluEdition,
  LuluEditionResponse,
  LuluFile,
  LuluFormat,
  saveLuluEdition,
} from "$app/data/lulu_edition";
import { assertDefined } from "$app/utils/assert";
import { formatPriceCentsWithCurrencySymbol } from "$app/utils/currency";
import GuidGenerator from "$app/utils/guid_generator";
import { ResponseError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { EvaporateUploaderProvider, useEvaporateUploader } from "$app/components/EvaporateUploader";
import { Modal } from "$app/components/Modal";
import { useProductEditContext, Version } from "$app/components/ProductEdit/state";
import { S3UploadConfigProvider, useS3UploadConfig } from "$app/components/S3UploadConfig";
import { showAlert } from "$app/components/server-components/Alert";
import { Alert } from "$app/components/ui/Alert";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { LinkButton } from "$app/components/ui/LinkButton";
import { Pill } from "$app/components/ui/Pill";
import { Select } from "$app/components/ui/Select";
import { Switch } from "$app/components/ui/Switch";
import { useConfigureEvaporate } from "$app/components/useConfigureEvaporate";
import { useRefToLatest } from "$app/components/useRefToLatest";

const DEFAULT_FORMAT: LuluFormat = { size: "0600X0900", ink: "BW", binding: "PB" };
// Lulu::CheckEditionService::MAX_FILE_SIZE; the server checks it too, this only saves a doomed upload.
const MAX_PDF_BYTES = 1024 * 1024 * 1024;
const POLL_INTERVAL_MS = 5000;
const FILE_KINDS = ["interior", "cover"] as const;

type FileKind = (typeof FILE_KINDS)[number];
// percent is null once the upload is done and the server records the file.
type Upload = { name: string; percent: number | null };

const SetUploadingVersionsContext = React.createContext<React.Dispatch<React.SetStateAction<number>>>(() => {});

export const LuluUploadsProvider = ({ children }: { children: React.ReactNode }) => {
  const { awsKey, s3Url, currentSellerExternalId, setWebAppUploading } = useProductEditContext();
  const { evaporateUploader, s3UploadConfig } = useConfigureEvaporate({
    aws_access_key_id: awsKey,
    s3_url: s3Url,
    user_id: currentSellerExternalId,
  });
  // Counted over all versions, so the layout guards the page until the last upload ends.
  const [uploadingVersions, setUploadingVersions] = React.useState(0);
  const uploading = uploadingVersions > 0;
  React.useEffect(() => {
    if (!uploading) return;
    setWebAppUploading(true);
    return () => setWebAppUploading(false);
  }, [uploading]);

  return (
    <SetUploadingVersionsContext.Provider value={setUploadingVersions}>
      <EvaporateUploaderProvider value={evaporateUploader}>
        <S3UploadConfigProvider value={s3UploadConfig}>{children}</S3UploadConfigProvider>
      </EvaporateUploaderProvider>
    </SetUploadingVersionsContext.Provider>
  );
};

const useLuluEditionState = (version: Version) => {
  const { uniquePermalink, saving } = useProductEditContext();
  const uploader = useEvaporateUploader();
  const s3UploadConfig = useS3UploadConfig();
  const setUploadingVersions = React.useContext(SetUploadingVersionsContext);
  const active = version.is_printed_edition === true && !version.newlyAdded;

  const [response, setResponse] = React.useState<LuluEditionResponse | null>(null);
  const [loadFailed, setLoadFailed] = React.useState(false);
  // What the seller chose, until the server answered every write.
  const [pendingFormat, setPendingFormat] = React.useState<LuluFormat | null>(null);
  const [uploads, setUploads] = React.useState<Record<FileKind, Upload | null>>({ interior: null, cover: null });
  const uploadKeys = React.useRef<Record<FileKind, string | null>>({ interior: null, cover: null });

  const edition = response?.edition ?? null;
  const format = pendingFormat ?? edition;
  const formatRef = useRefToLatest(format);

  // Writes go out one at a time, so the last answer is the newest. A read that overlaps a write is dropped.
  const writes = React.useRef({ queue: Promise.resolve(), pending: 0, stamp: 0 });
  const write = (send: () => Promise<LuluEditionResponse>, failure: string) => {
    const state = writes.current;
    state.pending++;
    state.stamp++;
    state.queue = state.queue
      .then(send)
      .then(
        (saved) => setResponse((current) => current && saved),
        (error: unknown) => showAlert(error instanceof ResponseError ? error.message : failure, "error"),
      )
      .then(() => {
        state.pending--;
        state.stamp++;
        if (state.pending === 0) setPendingFormat(null);
      });
    return state.queue;
  };

  const refresh = async (onError?: () => void) => {
    const stamp = ++writes.current.stamp;
    try {
      const loaded = await getLuluEdition(uniquePermalink, version.id);
      if (stamp === writes.current.stamp) setResponse(loaded);
    } catch {
      if (stamp === writes.current.stamp) onError?.();
    }
  };
  const load = () => {
    setLoadFailed(false);
    void writes.current.queue.then(() => refresh(() => setLoadFailed(true)));
  };

  const endUpload = (kind: FileKind) => {
    uploadKeys.current[kind] = null;
    setUploads((current) => ({ ...current, [kind]: null }));
  };
  const cancelUpload = (kind: FileKind) => {
    const key = uploadKeys.current[kind];
    if (!key) return;
    uploader?.cancelUpload(key);
    endUpload(kind);
  };

  // The product save can change the printed switch or the currency without changing the Lulu setup.
  React.useEffect(() => {
    if (active && !saving) load();
  }, [active, saving]);

  React.useEffect(() => {
    if (!active) {
      writes.current.stamp++;
      setResponse(null);
      setPendingFormat(null);
      return;
    }
    return () => FILE_KINDS.forEach(cancelUpload);
  }, [active]);

  const checking = active && FILE_KINDS.some((kind) => edition?.[kind]?.status === "checking");
  React.useEffect(() => {
    if (!checking) return;
    let timer = setTimeout(poll, POLL_INTERVAL_MS);
    let stopped = false;
    function poll() {
      const next = () => {
        if (!stopped) timer = setTimeout(poll, POLL_INTERVAL_MS);
      };
      void refresh().then(next);
    }
    return () => {
      stopped = true;
      clearTimeout(timer);
    };
  }, [checking]);

  const uploading = FILE_KINDS.some((kind) => uploads[kind]);
  React.useEffect(() => {
    if (!uploading) return;
    setUploadingVersions((count) => count + 1);
    return () => setUploadingVersions((count) => count - 1);
  }, [uploading]);

  const saveFormat = (newFormat: LuluFormat) => {
    setPendingFormat(newFormat);
    void write(
      () => saveLuluEdition(uniquePermalink, version.id, newFormat),
      "Sorry, your change could not be saved. Please try again.",
    );
  };

  const canUpload = !!uploader && !!edition;
  const upload = (kind: FileKind, file: File) => {
    if (!canUpload) return;
    if (!file.name.toLowerCase().endsWith(".pdf")) {
      showAlert("Choose a PDF file.", "error");
      return;
    }
    if (file.size > MAX_PDF_BYTES) {
      showAlert("This file is larger than 1 GB. Upload a smaller one.", "error");
      return;
    }
    const key = `lulu_${kind}_${GuidGenerator.generate()}`;
    const { s3key, fileUrl } = s3UploadConfig.generateS3KeyForUpload(key, file.name);
    const isCurrent = () => uploadKeys.current[kind] === key;
    const setPercent = (percent: number | null) =>
      setUploads((current) => ({ ...current, [kind]: { name: file.name, percent } }));
    uploadKeys.current[kind] = key;
    setPercent(0);
    uploader.scheduleUpload({
      cancellationKey: key,
      name: s3key,
      file,
      mimeType: "application/pdf",
      onProgress: ({ percent }) => {
        if (isCurrent()) setPercent(percent);
      },
      onComplete: () => {
        if (!isCurrent()) return;
        if (!formatRef.current) return endUpload(kind);
        setPercent(null);
        const { size, ink, binding } = formatRef.current;
        void write(
          () =>
            saveLuluEdition(uniquePermalink, version.id, {
              size,
              ink,
              binding,
              ...(kind === "interior" ? { interior_url: fileUrl } : { cover_url: fileUrl }),
            }),
          "Sorry, the file could not be added. Please try again.",
        ).then(() => {
          if (isCurrent()) endUpload(kind);
        });
      },
      onError: () => {
        if (!isCurrent()) return;
        endUpload(kind);
        showAlert("Sorry, the upload failed. Please try again.", "error");
      },
    });
  };

  const turnOff = () => {
    FILE_KINDS.forEach(cancelUpload);
    return write(
      () => deleteLuluEdition(uniquePermalink, version.id),
      "Sorry, Lulu could not be turned off. Please try again.",
    );
  };

  return {
    version,
    needsSave: version.newlyAdded || response?.is_printed_edition === false,
    stripeAccountConnected: response?.stripe_account_connected ?? false,
    options: loadFailed ? null : (response?.options ?? null),
    edition,
    format,
    uploads,
    uploading,
    canUpload,
    loadFailed,
    load,
    saveFormat,
    upload,
    cancelUpload,
    turnOff,
  };
};

const LuluEditionContext = React.createContext<ReturnType<typeof useLuluEditionState> | null>(null);

// Goes around the whole version row: closing or dragging the row unmounts its drawer, and an upload has to survive that.
export const LuluEditionProvider = ({ version, children }: { version: Version; children: React.ReactNode }) => (
  <LuluEditionContext.Provider value={useLuluEditionState(version)}>{children}</LuluEditionContext.Provider>
);

export const LuluEditionEditor = () => {
  const {
    version,
    stripeAccountConnected,
    options,
    edition,
    format,
    uploads,
    uploading,
    loadFailed,
    load,
    saveFormat,
    upload,
    ...actions
  } = assertDefined(React.useContext(LuluEditionContext));
  const isCollaborator = useIsCollaborator();
  const uid = React.useId();
  const [confirmingOff, setConfirmingOff] = React.useState(false);
  const [turningOff, setTurningOff] = React.useState(false);

  if (stripeAccountConnected && !edition) return <StripeAccountNotice hasEdition={false} />;

  if (actions.needsSave && !loadFailed) {
    return <small className="text-muted">Save the product first, then set up printing with Lulu.</small>;
  }

  const turnOff = async () => {
    setTurningOff(true);
    await actions.turnOff();
    setTurningOff(false);
    setConfirmingOff(false);
  };

  const fileProps = (kind: FileKind) => ({
    file: edition?.[kind] ?? null,
    upload: uploads[kind],
    canUpload: actions.canUpload,
    onPick: (file: File) => upload(kind, file),
    onCancel: () => actions.cancelUpload(kind),
  });
  const coverSize = edition?.cover_size;

  return (
    <>
      {stripeAccountConnected ? <StripeAccountNotice hasEdition /> : null}
      <Switch
        checked={format !== null}
        disabled={!options || turningOff || (isCollaborator && !format)}
        onChange={(e) => {
          if (e.target.checked) saveFormat(DEFAULT_FORMAT);
          else if (edition?.interior || edition?.cover || uploading) setConfirmingOff(true);
          else void turnOff();
        }}
        label="Set up printing with Lulu"
      />
      {stripeAccountConnected ? (
        <small className="text-muted">
          If you turn this off, buyers can order again, but Lulu won't print and mail the copies.
        </small>
      ) : (
        <>
          <p>
            {isCollaborator ? (
              <>
                {format
                  ? "If you turn this off, only the seller can turn it back on."
                  : "Only the seller can turn this on."}{" "}
                Lulu prints and ships each copy, so it gets the name and shipping address on each order.
              </>
            ) : (
              "Lulu prints and ships each copy. By turning this on, you agree that Lulu gets the name and shipping address on each order."
            )}{" "}
            <a href="/help/article/110-gumroads-subprocessors#lulu" target="_blank" rel="noreferrer">
              Learn more
            </a>
          </p>
          <small className="text-muted">
            With this on, buyers can't order this version until Lulu accepts its pages and cover. Orders stop again each
            time you change the files, binding, ink or page size.
          </small>
        </>
      )}
      {loadFailed ? (
        <p role="alert">
          The Lulu setup could not be loaded. <LinkButton onClick={load}>Try again</LinkButton>
        </p>
      ) : null}
      {options && format && !stripeAccountConnected ? (
        <>
          <div className="flex flex-wrap gap-4">
            {[
              { key: "binding" as const, label: "Binding", choices: options.bindings },
              { key: "ink" as const, label: "Ink", choices: options.inks },
              { key: "size" as const, label: "Page size", choices: options.sizes },
            ].map(({ key, label, choices }) => (
              <Fieldset key={key} className="grow">
                <Label htmlFor={`${uid}-${key}`}>{label}</Label>
                <Select
                  id={`${uid}-${key}`}
                  value={format[key]}
                  onChange={(e) => {
                    const { size, ink, binding } = format;
                    saveFormat({ size, ink, binding, [key]: e.target.value });
                  }}
                >
                  {choices.map((choice) => (
                    <option key={choice.id} value={choice.id}>
                      {choice.label}
                    </option>
                  ))}
                </Select>
              </Fieldset>
            ))}
          </div>
          <PdfField
            title="Inside pages"
            noun="pages"
            hint="One PDF of all the pages, without the cover. Up to 1 GB."
            detail={edition?.page_count ? `${edition.page_count.toLocaleString()} pages` : null}
            {...fileProps("interior")}
          />
          <PdfField
            title="Cover"
            noun="cover"
            hint={
              coverSize ? (
                <>
                  One PDF with the back, spine and front side by side, bleed included. Make it exactly{" "}
                  <strong className="whitespace-nowrap text-foreground">
                    {coverSize.width} x {coverSize.height} in
                  </strong>{" "}
                  (width x height).
                </>
              ) : edition?.interior ? (
                "Once Lulu accepts the inside pages, the exact cover size appears here."
              ) : (
                "Upload the inside pages first. Once Lulu accepts them, the exact cover size appears here."
              )
            }
            {...fileProps("cover")}
          />
          {edition?.shipping_cents ? <ShippingRates cents={edition.shipping_cents} /> : null}
          {edition ? <LowestPrice version={version} edition={edition} /> : null}
        </>
      ) : null}
      {confirmingOff ? (
        <Modal
          open
          onClose={() => setConfirmingOff(false)}
          allowClose={!turningOff}
          title="Turn off printing with Lulu?"
          footer={
            <>
              <Button disabled={turningOff} onClick={() => setConfirmingOff(false)}>
                No, cancel
              </Button>
              <Button color="accent" disabled={turningOff} onClick={() => void turnOff()}>
                {turningOff ? "Turning off..." : "Yes, turn off"}
              </Button>
            </>
          }
        >
          This removes this version's PDFs right away. To print with Lulu later, you'll need to upload them again.
        </Modal>
      ) : null}
    </>
  );
};

const useIsCollaborator = () => {
  const { seller, currentSellerExternalId } = useProductEditContext();
  return seller.id !== currentSellerExternalId;
};

// Its link opens a new tab, so the seller keeps the unsaved changes of the product.
const StripeAccountNotice = ({ hasEdition }: { hasEdition: boolean }) => {
  const isCollaborator = useIsCollaborator();

  return (
    <Alert variant={hasEdition ? "warning" : "info"} role="status">
      <p>
        {hasEdition ? "Buyers can't order" : "Lulu can't print"} this version while{" "}
        {isCollaborator ? "the seller's" : "your"} own Stripe account is connected. Card payments go straight to that
        account, so Gumroad can't pay Lulu from the sale.
        {isCollaborator
          ? " To print with Lulu, ask the seller to disconnect the account in their payment settings."
          : null}
      </p>
      {isCollaborator ? null : (
        <p className="mt-2">
          {hasEdition ? "To take orders again, " : "To print with Lulu, "}
          <a href={Routes.settings_payments_path()} target="_blank" rel="noreferrer">
            disconnect the account in your payment settings
          </a>
          . Gumroad will then collect card payments for all your products and pay them out to you.
        </p>
      )}
    </Alert>
  );
};

const STATUS_PILLS = {
  waiting: { label: "Waiting", color: undefined },
  checking: { label: "Checking", color: undefined },
  passed: { label: "Passed", color: "success" },
  failed: { label: "Failed", color: "danger" },
} as const;

const PdfField = ({
  title,
  noun,
  hint,
  detail,
  file,
  upload,
  canUpload,
  onPick,
  onCancel,
}: {
  title: string;
  noun: string;
  hint: React.ReactNode;
  detail?: string | null;
  file: LuluFile | null;
  upload: Upload | null;
  canUpload: boolean;
  onPick: (file: File) => void;
  onCancel: () => void;
}) => {
  const uid = React.useId();
  const inputRef = React.useRef<HTMLInputElement>(null);
  const describedBy = `${uid}-hint ${uid}-status`;
  const pill = file && STATUS_PILLS[file.status];

  const pick = () => {
    if (!inputRef.current) return;
    // Only now, not when the upload starts: Chromium can drop a file's data once its input is reset.
    // Without it, picking the same file again does nothing.
    inputRef.current.value = "";
    inputRef.current.click();
  };

  return (
    <Fieldset>
      <FieldsetTitle>{title}</FieldsetTitle>
      <FieldsetDescription id={`${uid}-hint`}>{hint}</FieldsetDescription>
      <div className="flex flex-wrap items-center gap-x-4 gap-y-2">
        {upload || file ? <span className="max-w-full min-w-0 truncate">{upload?.name ?? file?.name}</span> : null}
        {upload && upload.percent !== null ? (
          <span className="text-muted tabular-nums">{Math.round(upload.percent * 100)}%</span>
        ) : null}
        <div id={`${uid}-status`} role="status" className="contents">
          {upload ? (
            <span className="text-muted">{upload.percent === null ? "Saving..." : "Uploading..."}</span>
          ) : file && pill ? (
            <>
              <Pill size="small" color={pill.color}>
                {pill.label}
              </Pill>
              {file.status === "passed" && detail ? <span>{detail}</span> : null}
              {file.status === "waiting" ? (
                <small className="text-muted">Lulu checks the cover once it accepts the inside pages.</small>
              ) : null}
              {file.status === "failed" ? (
                <p className="w-full wrap-anywhere text-danger-text">
                  {file.error ?? "Lulu did not accept this file. Upload another one."}
                </p>
              ) : null}
            </>
          ) : null}
        </div>
      </div>
      <div>
        {/* One button for all states, so keyboard focus stays on it when the upload starts or ends. */}
        <Button
          size="sm"
          aria-describedby={describedBy}
          disabled={!canUpload || upload?.percent === null}
          onClick={upload ? onCancel : pick}
        >
          {upload ? "Cancel upload" : file ? `Replace ${noun}` : `Upload ${noun}`}
        </Button>
      </div>
      <Input
        ref={inputRef}
        type="file"
        disabled={!canUpload}
        accept=".pdf,application/pdf"
        // Important: Input's padding and width would otherwise win over sr-only.
        className="sr-only!"
        tabIndex={-1}
        aria-label={`${title} PDF`}
        aria-describedby={describedBy}
        aria-invalid={!upload && file?.status === "failed"}
        onChange={(e) => {
          const picked = e.target.files?.[0];
          if (picked) onPick(picked);
        }}
      />
    </Fieldset>
  );
};

const ShippingRates = ({ cents }: { cents: NonNullable<LuluEdition["shipping_cents"]> }) => {
  const uid = React.useId();
  const rates = [
    ["United States", cents.US],
    ["Alaska, Hawaii and US military addresses", cents.US_REMOTE],
    ["Canada", cents.CA],
    ["United Kingdom", cents.GB],
  ] as const;

  return (
    <section aria-labelledby={uid} className="grid gap-2">
      <h4 id={uid} className="font-bold">
        Shipping
      </h4>
      <p>Buyers pay these rates, set by Lulu. In your shipping destinations, add each country you want to ship to.</p>
      <dl className="grid gap-1">
        {rates.map(([place, amount]) => (
          <div key={place} className="flex justify-between gap-4">
            <dt>{place}</dt>
            <dd className="shrink-0 tabular-nums">
              {amount === undefined
                ? "Unavailable"
                : formatPriceCentsWithCurrencySymbol("usd", amount, { symbolFormat: "long" })}
            </dd>
          </div>
        ))}
      </dl>
      <p className="text-muted">These rates are for one copy. Each extra copy in the same order costs less to ship.</p>
    </section>
  );
};

const LowestPrice = ({ version, edition }: { version: Version; edition: LuluEdition }) => {
  const { product, currencyType } = useProductEditContext();
  const cents = edition.lowest_price_cents;
  if (cents === null) {
    return edition.page_count === null ? null : (
      <Alert variant="warning" role="status">
        Your fees leave no money for printing at any price.
      </Alert>
    );
  }
  if (currencyType !== edition.currency_type) return null;

  const priceCents = product.price_cents + (version.price_difference_cents ?? 0);
  const formatPrice = (amount: number) =>
    formatPriceCentsWithCurrencySymbol(currencyType, amount, { symbolFormat: "long" });

  return (
    <div className="grid gap-2">
      <p>
        Charge at least <strong>{formatPrice(cents)}</strong> to cover printing and fees. Below that, some orders won't
        go through. Charge more if you offer discounts or pay affiliates or collaborators.
      </p>
      {priceCents < cents ? (
        <Alert variant="warning" role="status">
          Raise this version's {product.customizable_price ? "minimum price" : "price"} from {formatPrice(priceCents)}{" "}
          to at least {formatPrice(cents)}.
        </Alert>
      ) : null}
    </div>
  );
};
