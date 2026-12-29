import { Link as LinkIcon } from "@boxicons/react";
import { Link, usePage } from "@inertiajs/react";
import * as React from "react";

import { getAccessibleAccent, getContrastColor, hexToRgb } from "$app/utils/color";

import { Button } from "$app/components/Button";
import { CopyToClipboard } from "$app/components/CopyToClipboard";
import { useCurrentSeller } from "$app/components/CurrentSeller";
import { useDomains } from "$app/components/DomainSettings";
import { Preview } from "$app/components/Preview";
import { PreviewChrome, PreviewSidebar, WithPreviewSidebar } from "$app/components/PreviewSidebar";
import { PublicFileWithStatus } from "$app/components/ProductEdit/state";
import { PublishSchedule, PublishScheduleCard } from "$app/components/PublishScheduleCard";
import { showAlert } from "$app/components/server-components/Alert";
import { PageHeader } from "$app/components/ui/PageHeader";
import { Tab, Tabs } from "$app/components/ui/Tabs";
import { usePageHeaderOffset } from "$app/components/ui/usePageHeaderOffset";
import { useIsAboveBreakpoint } from "$app/components/useIsAboveBreakpoint";
import { WithTooltip } from "$app/components/WithTooltip";

export const useProductUrl = (uniquePermalink: string, customPermalink?: string | null) => {
  const currentSeller = useCurrentSeller();
  const { appDomain, scheme } = useDomains();
  return Routes.short_link_url(customPermalink ?? uniquePermalink, {
    host: currentSeller?.subdomain ?? appDomain,
    protocol: scheme,
  });
};

type BundleEditTab = "product" | "content" | "receipt" | "share";

const useCurrentTab = (): BundleEditTab => {
  const componentToTab: Record<string, BundleEditTab> = {
    "Bundles/Product/Edit": "product",
    "Bundles/Content/Edit": "content",
    "Bundles/Receipt/Edit": "receipt",
    "Bundles/Share/Edit": "share",
  };
  return componentToTab[usePage().component] ?? "product";
};

type BundleEditLayoutProps = {
  children: React.ReactNode;
  id: string;
  name?: string;
  customPermalink?: string | null;
  uniquePermalink?: string;
  isPublished: boolean;
  publishSchedule?: PublishSchedule | null;
  canCreatePublishSchedule?: boolean;
  publicFiles?: PublicFileWithStatus[];
  preview?: React.ReactNode;
  receiptTabEnabled?: boolean;
  // Email headers for the Receipt tab, whose preview is an email and not the product page.
  receiptEmail?: { from: string; subject: string | null };
  isLoading?: boolean;
  isProcessing?: boolean;
  onSave?: () => void;
  onPublish?: () => void;
  onUnpublish?: () => void;
  onSaveAndContinue?: () => void;
  onPreview?: () => void;
  onBeforeNavigate?: (targetPath: string) => boolean;
};

export const BundleEditLayout = ({
  children,
  id,
  name = "Untitled",
  customPermalink,
  uniquePermalink = "",
  isPublished,
  publishSchedule = null,
  canCreatePublishSchedule = false,
  publicFiles = [],
  preview,
  receiptTabEnabled = false,
  receiptEmail,
  isLoading = false,
  isProcessing = false,
  onSave,
  onPublish,
  onUnpublish,
  onSaveAndContinue,
  onPreview,
  onBeforeNavigate,
}: BundleEditLayoutProps) => {
  const tab = useCurrentTab();
  const currentSeller = useCurrentSeller();
  const headerRef = usePageHeaderOffset();

  const url = useProductUrl(uniquePermalink, customPermalink);

  // Every Inertia visit brings the server's schedule, e.g. none after a publish or unpublish.
  const [schedule, setSchedule] = React.useState(publishSchedule);
  React.useEffect(() => setSchedule(publishSchedule), [publishSchedule]);

  const isDesktop = useIsAboveBreakpoint("lg");

  const isUploadingFiles = publicFiles.some(
    (f) => f.status?.type === "unsaved" && f.status.uploadStatus.type === "uploading",
  );
  const isUploadingFilesOrImages = isLoading || isUploadingFiles;
  const isBusy = isUploadingFilesOrImages || isProcessing;
  const saveButtonTooltip = isUploadingFiles
    ? "Files are still uploading..."
    : isUploadingFilesOrImages
      ? "Images are still uploading..."
      : isBusy
        ? "Please wait..."
        : undefined;

  // The pay-button/offer-banner accent may be a slightly brightness-adjusted version of the saved
  // colour so its text clears 4.5:1. Every other accent use keeps the saved colour.
  const accentColors = getAccessibleAccent(currentSeller?.profileHighlightColor ?? "#000000");

  const profileColors = currentSeller
    ? {
        "--accent": hexToRgb(currentSeller.profileHighlightColor),
        "--accent-with-text": hexToRgb(accentColors.accent),
        "--contrast-accent": hexToRgb(accentColors.text),
        "--filled": hexToRgb(currentSeller.profileBackgroundColor),
        "--color": hexToRgb(getContrastColor(currentSeller.profileBackgroundColor)),
      }
    : {};

  const fontUrl =
    currentSeller?.profileFont && currentSeller.profileFont !== "ABC Favorit"
      ? `https://fonts.googleapis.com/css2?family=${currentSeller.profileFont}:wght@400;600&display=swap`
      : null;

  const saveButton = onSave ? (
    <WithTooltip tip={saveButtonTooltip}>
      <Button color="primary" disabled={isBusy} onClick={onSave}>
        {isProcessing ? "Saving changes..." : "Save changes"}
      </Button>
    </WithTooltip>
  ) : null;

  const handleTabClick = (e: React.MouseEvent, targetPath: string) => {
    const message = isUploadingFiles
      ? "Some files are still uploading, please wait..."
      : isUploadingFilesOrImages
        ? "Some images are still uploading, please wait..."
        : undefined;

    if (message) {
      e.preventDefault();
      showAlert(message, "warning");
      return;
    }

    if (onBeforeNavigate?.(targetPath)) {
      e.preventDefault();
    }
  };

  return (
    <>
      {uniquePermalink ? (
        <PublishScheduleCard
          permalink={uniquePermalink}
          schedule={schedule}
          onChange={setSchedule}
          canCreate={canCreatePublishSchedule}
          isPublished={isPublished}
        />
      ) : null}
      <PageHeader
        ref={headerRef}
        className="sticky top-0 z-10 bg-body"
        title={name || "Untitled"}
        actions={
          isPublished ? (
            <>
              {onUnpublish ? (
                <Button disabled={isBusy} onClick={onUnpublish}>
                  {isProcessing ? "Unpublishing..." : "Unpublish"}
                </Button>
              ) : null}
              {saveButton}
              <CopyToClipboard
                text={url}
                copyTooltip="Copy product URL"
                tooltipPosition={isDesktop ? "left" : "bottom"}
              >
                <Button size="icon">
                  <LinkIcon className="size-5" />
                </Button>
              </CopyToClipboard>
            </>
          ) : tab === "product" ? (
            onSaveAndContinue ? (
              <Button color="primary" disabled={isBusy} onClick={onSaveAndContinue}>
                {isProcessing ? "Saving changes..." : "Save and continue"}
              </Button>
            ) : null
          ) : (
            <>
              {saveButton}
              {onPublish ? (
                <WithTooltip tip={saveButtonTooltip}>
                  <Button color="accent" disabled={isBusy} onClick={onPublish}>
                    {isProcessing ? "Publishing..." : "Publish and continue"}
                  </Button>
                </WithTooltip>
              ) : null}
            </>
          )
        }
      >
        <Tabs style={{ gridColumn: 1 }}>
          <Tab asChild isSelected={tab === "product"}>
            <Link
              href={Routes.edit_bundle_product_path(id)}
              onClick={(e) => handleTabClick(e, Routes.edit_bundle_product_path(id))}
            >
              Product
            </Link>
          </Tab>
          <Tab asChild isSelected={tab === "content"}>
            <Link
              href={Routes.edit_bundle_content_path(id)}
              onClick={(e) => handleTabClick(e, Routes.edit_bundle_content_path(id))}
            >
              Content
            </Link>
          </Tab>
          {receiptTabEnabled ? (
            <Tab asChild isSelected={tab === "receipt"}>
              <Link
                href={Routes.edit_bundle_receipt_path(id)}
                onClick={(e) => handleTabClick(e, Routes.edit_bundle_receipt_path(id))}
              >
                Receipt
              </Link>
            </Tab>
          ) : null}
          <Tab asChild isSelected={tab === "share"}>
            <Link
              href={Routes.edit_bundle_share_path(id)}
              onClick={(e) => handleTabClick(e, Routes.edit_bundle_share_path(id))}
            >
              Share
            </Link>
          </Tab>
        </Tabs>
      </PageHeader>
      {preview ? (
        <WithPreviewSidebar className="flex-1">
          {children}
          <PreviewSidebar>
            {receiptEmail ? (
              <PreviewChrome variant="email" from={receiptEmail.from} subject={receiptEmail.subject ?? undefined}>
                {preview}
              </PreviewChrome>
            ) : (
              <PreviewChrome
                title={name}
                url={url}
                link={(props) => <Button {...props} onClick={onPreview} disabled={isBusy} />}
              >
                <Preview
                  scaleFactor={0.4}
                  style={{
                    fontFamily: currentSeller?.profileFont === "ABC Favorit" ? undefined : currentSeller?.profileFont,
                    ...profileColors,
                    "--primary": "var(--color)",
                    "--body-bg": "rgb(var(--filled))",
                    "--contrast-primary": "var(--filled)",
                    "--contrast-filled": "var(--color)",
                    "--color-body": "var(--body-bg)",
                    "--color-background": "rgb(var(--filled))",
                    "--color-foreground": "rgb(var(--color))",
                    "--color-border": "rgb(var(--color) / var(--border-alpha))",
                    "--color-accent": "rgb(var(--accent))",
                    "--color-accent-foreground": "rgb(var(--contrast-accent))",
                    "--color-accent-with-text": "rgb(var(--accent-with-text))",
                    "--color-primary": "rgb(var(--primary))",
                    "--color-primary-foreground": "rgb(var(--contrast-primary))",
                    "--color-active-bg": "rgb(var(--color) / var(--gray-1))",
                    "--color-muted": "rgb(var(--color) / var(--gray-3))",
                    backgroundColor: "rgb(var(--filled))",
                    color: "rgb(var(--color))",
                  }}
                >
                  {fontUrl ? (
                    <>
                      <link rel="preconnect" href="https://fonts.googleapis.com" crossOrigin="anonymous" />
                      <link rel="preconnect" href="https://fonts.gstatic.com" crossOrigin="anonymous" />
                      <link rel="stylesheet" href={fontUrl} />
                    </>
                  ) : null}
                  {preview}
                </Preview>
              </PreviewChrome>
            )}
          </PreviewSidebar>
        </WithPreviewSidebar>
      ) : (
        <div className="flex-1">{children}</div>
      )}
    </>
  );
};
