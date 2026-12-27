import { DotsHorizontalRounded } from "@boxicons/react";
import cx from "classnames";
import * as React from "react";
import {
  Link,
  NavigationType,
  useBlocker,
  useLocation,
  useMatches,
  useNavigate,
  useNavigationType,
} from "react-router-dom";

import { setProductPublished } from "$app/data/publish_product";
import { getAccessibleAccent, getContrastColor, hexToRgb } from "$app/utils/color";
import { ResponseError } from "$app/utils/request";

import { Button, NavigationButton } from "$app/components/Button";
import { useCurrentSeller } from "$app/components/CurrentSeller";
import { useDomains } from "$app/components/DomainSettings";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { Popover, PopoverClose, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { Preview } from "$app/components/Preview";
import { PreviewChrome, PreviewSidebar, WithPreviewSidebar } from "$app/components/PreviewSidebar";
import { PublishScheduleCard } from "$app/components/PublishScheduleCard";
import { useImageUploadSettings } from "$app/components/RichTextEditor";
import { showAlert } from "$app/components/server-components/Alert";
import { Alert } from "$app/components/ui/Alert";
import { Select } from "$app/components/ui/Select";
import { Tab, Tabs } from "$app/components/ui/Tabs";
import { usePageHeaderOffset } from "$app/components/ui/usePageHeaderOffset";
import { useRefToLatest } from "$app/components/useRefToLatest";
import { WithTooltip } from "$app/components/WithTooltip";

import { EditorHeader } from "./EditorHeader";
import { filesAreUploading, useProductEditContext } from "./state";

export const useProductUrl = (params = {}) => {
  const { product, uniquePermalink } = useProductEditContext();
  const currentSeller = useCurrentSeller();
  const { appDomain } = useDomains();
  return product.native_type === "coffee" && currentSeller
    ? Routes.custom_domain_coffee_url({ host: currentSeller.subdomain, ...params })
    : Routes.short_link_url(product.custom_permalink ?? uniquePermalink, {
        host: currentSeller?.subdomain ?? appDomain,
        ...params,
      });
};

const NotifyAboutProductUpdatesAlert = () => {
  const { uniquePermalink, contentUpdates, setContentUpdates } = useProductEditContext();
  const timerRef = React.useRef<number | null>(null);
  const isVisible = !!contentUpdates;

  const clearTimer = () => {
    if (timerRef.current !== null) {
      clearTimeout(timerRef.current);
      timerRef.current = null;
    }
  };

  const startTimer = () => {
    clearTimer();
    timerRef.current = window.setTimeout(() => {
      close();
    }, 10_000);
  };

  const close = () => {
    clearTimer();
    setContentUpdates(null);
  };

  React.useEffect(() => {
    if (isVisible) {
      startTimer();
    }

    return clearTimer;
  }, [isVisible]);

  const handleMouseEnter = () => {
    clearTimer();
  };

  const handleMouseLeave = () => {
    startTimer();
  };

  return (
    <div
      className={cx("fixed top-4 right-1/2", isVisible ? "visible" : "invisible")}
      style={{
        transform: `translateX(50%) translateY(${isVisible ? 0 : "calc(-100% - var(--spacer-4))"})`,
        transition: "all 0.3s ease-out 0.5s",
        zIndex: "var(--z-index-tooltip)",
        backgroundColor: "var(--body-bg)",
      }}
      onMouseEnter={handleMouseEnter}
      onMouseLeave={handleMouseLeave}
    >
      <Alert variant="info">
        <div className="flex flex-col gap-4">
          Changes saved! Would you like to notify your customers about those changes?
          <div className="flex gap-2">
            <Button color="primary" outline onClick={() => close()}>
              Skip for now
            </Button>
            <NavigationButton
              color="primary"
              href={Routes.new_email_path({
                template: "content_updates",
                product: uniquePermalink,
                bought: contentUpdates?.uniquePermalinkOrVariantIds ?? [],
              })}
              onClick={() => {
                // NOTE: this is a workaround to make sure the alert closes after the tab is opened
                // with correct URL params. Otherwise `bought` won't be set correctly.
                setTimeout(() => close(), 100);
              }}
              target="_blank"
              rel="noreferrer"
            >
              Send notification
            </NavigationButton>
          </div>
        </div>
      </Alert>
    </div>
  );
};

export const Layout = ({
  children,
  preview,
  isLoading = false,
  versionPicker,
  previewScaleFactor = 0.4,
  showBorder = true,
  showNavigationButton = true,
  receiptSubject = null,
}: {
  children: React.ReactNode;
  preview?: React.ReactNode;
  isLoading?: boolean;
  versionPicker?: React.ReactNode;
  previewScaleFactor?: number;
  showBorder?: boolean;
  showNavigationButton?: boolean;
  // The receipt's subject as rendered by the server preview endpoint (same response as the
  // preview body), shown in the Receipt tab's email chrome. Null while the preview is loading.
  receiptSubject?: string | null;
}) => {
  const {
    product,
    updateProduct,
    uniquePermalink,
    saving,
    saveBlocked,
    save,
    receiptEmailFrom,
    webAppUploading,
    setDiscoverEligibility,
  } = useProductEditContext();
  const currentSeller = useCurrentSeller();
  const rootPath = Routes.edit_link_path(uniquePermalink);

  const url = useProductUrl();

  const [match] = useMatches();
  const tab = typeof match?.handle === "string" ? match.handle : "product";

  const navigate = useRefToLatest(useNavigate());

  // The pay-button/offer-banner accent may be a slightly brightness-adjusted version of the saved
  // colour so its text clears 4.5:1. Every other accent use keeps the saved colour.
  const accentColors = getAccessibleAccent(currentSeller?.profileHighlightColor ?? "#000000");

  const profileColors =
    currentSeller && showBorder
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

  const measureHeader = usePageHeaderOffset();
  const navigationState: unknown = useLocation().state;
  const navigationType = useNavigationType();
  const focusHeader = navigationType === NavigationType.Push && navigationState === "focus-editor-header";
  const headerRef = React.useCallback(
    (header: HTMLDivElement | null) => {
      measureHeader(header);
      if (focusHeader) header?.focus();
    },
    [focusHeader, measureHeader],
  );
  const moreActionsRef = React.useRef<HTMLButtonElement>(null);
  const [isPublishing, setIsPublishing] = React.useState(false);
  const setPublished = async (published: boolean) => {
    try {
      setIsPublishing(true);
      // Publishing (and unpublishing) saves first, and must do so through the
      // shared save() so the save-time deletion summary appears here too — a
      // publish must not be a side door around the final "this will delete
      // content" confirmation. save() surfaces its own error alerts and
      // resolves false when it failed or the seller cancelled; stay put then.
      const saved = await save();
      if (!saved) return;
      // The publish request is what records the date, so take it from the response — otherwise
      // the editor keeps showing the listing as never published until a full reload.
      const { first_published_at, is_listed_on_discover, discover_reasons } = await setProductPublished(
        uniquePermalink,
        published,
      );
      // `alive` is a Discover gate, so publishing (or unpublishing) makes the page-load gates wrong:
      // left alone, the Share tab told a seller the product they had just published "is deleted".
      // Take the gates the response computed over the publish instead.
      if (is_listed_on_discover !== undefined)
        setDiscoverEligibility?.({ isListedOnDiscover: is_listed_on_discover, discoverReasons: discover_reasons });
      if (!published && tab !== "share" && moreActionsRef.current?.matches(":focus")) {
        moreActionsRef.current.closest<HTMLElement>('[role="region"]')?.focus();
      }
      updateProduct({
        is_published: published,
        ...(first_published_at ? { first_published_at } : {}),
        // Publishing deletes a pending schedule on the server, and a product that has been live can't be scheduled.
        ...(published ? { publish_schedule: null, can_create_publish_schedule: false } : {}),
      });
      showAlert(published ? "Published!" : "Unpublished!", "success");
      if (tab === "share") {
        if (!published) {
          navigate.current(product.native_type === "coffee" ? rootPath : `${rootPath}/content`, {
            state: "focus-editor-header",
          });
        }
      } else if (published) {
        navigate.current(`${rootPath}/share`);
      }
    } catch (e) {
      if (e instanceof ResponseError) showAlert(e.message, "error", { html: true });
      else {
        // Release Save and Publish for any other error too, or they stay disabled with no message.
        if (typeof reportError === "function") reportError(e);
        showAlert("Something went wrong. Please try again.", "error");
      }
    } finally {
      setIsPublishing(false);
    }
  };

  const isUploadingFiles = filesAreUploading(product);
  const imageSettings = useImageUploadSettings();
  const isUploadingFilesOrImages = isLoading || isUploadingFiles || !!imageSettings?.isUploading;
  const isBusy = isUploadingFilesOrImages || saving || saveBlocked || isPublishing;
  const saveButtonTooltip = isUploadingFiles
    ? "Files are still uploading..."
    : isUploadingFilesOrImages
      ? "Images are still uploading..."
      : saveBlocked
        ? "Reload the page to save again."
        : isBusy
          ? "Please wait..."
          : undefined;

  React.useEffect(() => {
    if (!isUploadingFilesOrImages && !webAppUploading) return;

    const beforeUnload = (e: BeforeUnloadEvent) => e.preventDefault();

    window.addEventListener("beforeunload", beforeUnload);

    return () => window.removeEventListener("beforeunload", beforeUnload);
  }, [isUploadingFilesOrImages || webAppUploading]);

  const saveButton = (
    <WithTooltip tip={saveButtonTooltip}>
      <Button color="primary" className="min-h-11 py-2" disabled={isBusy} onClick={() => void save()}>
        <span>
          {saving ? "Saving" : "Save"}
          <span className={product.is_published ? "@max-xs:sr-only" : "@max-4xl:sr-only"}> changes</span>
          {saving ? "..." : null}
        </span>
      </Button>
    </WithTooltip>
  );

  const uploadingMessage = isUploadingFiles
    ? "Some files are still uploading, please wait..."
    : webAppUploading
      ? "Your web app is still uploading, please wait..."
      : isUploadingFilesOrImages
        ? "Some images are still uploading, please wait..."
        : undefined;

  // Back and Forward between tabs get the same guard as a tab click.
  const blocker = useBlocker(({ historyAction }) => historyAction === NavigationType.Pop && !!uploadingMessage);
  React.useEffect(() => {
    if (blocker.state !== "blocked") return;
    if (uploadingMessage) showAlert(uploadingMessage, "warning");
    blocker.reset();
  }, [blocker, uploadingMessage]);

  const canChangeSection = () => {
    if (uploadingMessage) showAlert(uploadingMessage, "warning");
    return !uploadingMessage;
  };

  const isCoffee = product.native_type === "coffee";
  const sections = [
    { id: "product", label: "Product", path: rootPath },
    ...(!isCoffee ? [{ id: "content", label: "Content", path: `${rootPath}/content` }] : []),
    { id: "receipt", label: "Receipt", path: `${rootPath}/receipt` },
    { id: "share", label: "Share", path: `${rootPath}/share` },
  ];

  return (
    <>
      <NotifyAboutProductUpdatesAlert />
      <PublishScheduleCard
        permalink={uniquePermalink}
        schedule={product.publish_schedule ?? null}
        onChange={(publish_schedule) => updateProduct({ publish_schedule })}
        canCreate={product.can_create_publish_schedule ?? false}
        isPublished={product.is_published}
      />
      {!currentSeller?.isBuyer && currentSeller && !currentSeller.can_publish_products && !product.is_published ? (
        <div className="p-4 pb-0 md:p-8 md:pb-0">
          <Alert variant="warning">
            {currentSeller.publishBlockedReason === "payout_setup_rejected" ? (
              <>
                Your payout setup needs another look before you can publish this product for sale.{" "}
                <a href={Routes.settings_payments_path()}>Review your payout setup</a>
              </>
            ) : (
              <>
                <a href={Routes.settings_payments_path()}>Connect a payout method</a> to publish this product. Until
                then, you can still build, save, and preview it.
              </>
            )}
          </Alert>
        </div>
      ) : null}
      {!currentSeller?.isBuyer &&
      currentSeller &&
      currentSeller.can_publish_products &&
      !currentSeller.legalGuardianRequirementMet &&
      !product.is_published ? (
        <div className="p-4 pb-0 md:p-8 md:pb-0">
          <Alert variant="warning">
            {currentSeller.legalGuardianUnsupported ? (
              <>
                You can get paid after you turn 18 and our payment partner verifies you. It cannot verify sellers under
                18 in your country, even with a legal guardian. If it has paused card payments on your account,
                customers cannot pay by card until you are verified.{" "}
                <a href={Routes.settings_payments_path()}>Review your payout setup</a>
              </>
            ) : (
              <>
                You're under 18, so a parent or guardian needs to be added to your account before you can get paid out
                for this product. <a href={Routes.settings_payments_path()}>Add a guardian</a> — you can still publish
                and take orders, but payouts won't go through until that's done.
              </>
            )}
          </Alert>
        </div>
      ) : null}
      {/* TODO: remove this legacy uploader stuff */}
      <form className="hidden" data-id={uniquePermalink} id="edit-link-basic-form" />
      <EditorHeader
        headerRef={headerRef}
        versionPicker={versionPicker}
        sections={
          <Tabs className="gap-0.5">
            {sections.map(({ id, label, path }) => (
              <Tab key={id} asChild isSelected={tab === id} className="dark:aria-selected:border-foreground/50">
                <Link
                  to={path}
                  onClick={(event) => {
                    if (!canChangeSection()) event.preventDefault();
                  }}
                >
                  {label}
                </Link>
              </Tab>
            ))}
          </Tabs>
        }
        sectionPicker={
          <Select
            aria-label="Editor section"
            className="min-h-11 py-2"
            wrapperClassName="max-w-full"
            value={tab}
            onChange={(event) => {
              const section = sections.find(({ id }) => id === event.target.value);
              if (section && canChangeSection()) navigate.current(section.path);
            }}
          >
            {sections.map(({ id, label }) => (
              <option key={id} value={id}>
                {label}
              </option>
            ))}
          </Select>
        }
        title={product.name || "Untitled"}
        actions={
          product.is_published ? (
            <>
              {saveButton}
              <Popover>
                <PopoverTrigger
                  asChild
                  className="focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-current focus-visible:outline-solid"
                >
                  <Button ref={moreActionsRef} size="icon" className="size-11" aria-label="More product actions">
                    {isPublishing ? (
                      <LoadingSpinner className="size-5" aria-hidden="true" />
                    ) : (
                      <DotsHorizontalRounded className="size-5" />
                    )}
                  </Button>
                </PopoverTrigger>
                <PopoverContent align="end" className="p-1" aria-label="More product actions">
                  <PopoverClose asChild>
                    <Button className="border-0" disabled={isBusy} onClick={() => void setPublished(false)}>
                      Unpublish
                    </Button>
                  </PopoverClose>
                </PopoverContent>
              </Popover>
              <span className="sr-only" role="status">
                {isPublishing ? "Unpublishing…" : null}
              </span>
            </>
          ) : tab === "product" && !isCoffee ? (
            <Button
              color="primary"
              className="min-h-11 py-2"
              disabled={isBusy}
              onClick={() =>
                void save().then((saved) => {
                  if (saved) navigate.current(`${rootPath}/content`);
                })
              }
            >
              {saving ? "Saving changes..." : "Save and continue"}
            </Button>
          ) : (
            <>
              {saveButton}
              <WithTooltip tip={saveButtonTooltip}>
                <Button
                  color="accent"
                  className="min-h-11 py-2"
                  disabled={isBusy}
                  onClick={() => void setPublished(true)}
                >
                  {/* Share is the last tab and publishing from it stays there, so there is nothing to continue to. */}
                  {isPublishing ? (
                    "Publishing..."
                  ) : (
                    <span>Publish{tab !== "share" && <span className="@max-4xl:sr-only"> and continue</span>}</span>
                  )}
                </Button>
              </WithTooltip>
            </>
          )
        }
      />
      {preview ? (
        <WithPreviewSidebar className="flex-1">
          {children}
          <PreviewSidebar>
            <PreviewChrome
              {...(tab === "receipt"
                ? {
                    // The Receipt tab previews an EMAIL, so the chrome shows email-client
                    // headers instead of browser chrome. Both values are honest: the From
                    // line comes from the server's mailer config (CustomerMailer#receipt),
                    // and the subject comes from the SAME preview response as the rendered
                    // body (ReceiptPresenter#mail_subject), so the two can never disagree.
                    variant: "email" as const,
                    from: receiptEmailFrom,
                    subject: receiptSubject ?? undefined,
                  }
                : {
                    title: product.name || "Untitled",
                    // Tabs without a live page to open (showNavigationButton=false) show the
                    // title alone, with no address line or arrow.
                    url: showNavigationButton ? url : undefined,
                    link: showNavigationButton
                      ? (props) => (
                          <NavigationButton
                            {...props}
                            disabled={isBusy}
                            href={url}
                            onClick={(evt) => {
                              evt.preventDefault();
                              // Open the tab NOW, while we still have the user's click activation, then
                              // point it at the product page once the save finishes. Calling window.open
                              // after the await instead gets popup-blocked on iOS Safari (the async gap
                              // consumes the transient activation), which matters because the mobile
                              // preview pane is this button's main audience.
                              const previewWindow = window.open("about:blank", "_blank");
                              void save().then((saved) => {
                                // A false result means the seller cancelled the deletion
                                // confirmation or the save request failed — opening the preview
                                // then would show stale saved content that doesn't match what's
                                // on screen. Close the placeholder tab and stay in the editor.
                                if (!saved) {
                                  previewWindow?.close();
                                  return;
                                }
                                if (previewWindow) previewWindow.location.href = url;
                                else window.open(url, "_blank");
                              });
                            }}
                          />
                        )
                      : undefined,
                  })}
            >
              <Preview
                scaleFactor={previewScaleFactor}
                style={
                  showBorder
                    ? {
                        fontFamily:
                          currentSeller?.profileFont === "ABC Favorit" ? undefined : currentSeller?.profileFont,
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
                      }
                    : {}
                }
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
          </PreviewSidebar>
        </WithPreviewSidebar>
      ) : (
        <div className="flex-1">{children}</div>
      )}
    </>
  );
};
