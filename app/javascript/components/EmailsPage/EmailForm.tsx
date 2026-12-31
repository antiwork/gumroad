import { ChevronDown, Envelope, Eye, FileDetail, X } from "@boxicons/react";
import { Link, router, useForm, usePage } from "@inertiajs/react";
import { Editor, JSONContent } from "@tiptap/core";
import { addHours, format, startOfDay, startOfHour } from "date-fns";
import React from "react";

import { sendSingleCustomerEmail } from "$app/data/customers";
import {
  AudienceType,
  getRecipientCount,
  InstallmentFormContext,
  Installment,
  WITHHELD_COUNT_TEXT,
} from "$app/data/installments";
import { type EmailTab, type LargeEmailLimit, TYPE_TO_TAB } from "$app/data/installments";
import { assertDefined } from "$app/utils/assert";
import Countdown from "$app/utils/countdown";
import { asyncVoid } from "$app/utils/promise";
import { AbortError, assertResponseError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { useCurrentSeller } from "$app/components/CurrentSeller";
import { DateInput } from "$app/components/DateInput";
import { useDomains } from "$app/components/DomainSettings";
import {
  EmailAttachments,
  FilesDispatchProvider,
  FilesProvider,
  filesReducer,
  isFileUploading,
  mapEmailFilesToFileState,
} from "$app/components/EmailAttachments";
import { largeEmailLimitWarning } from "$app/components/EmailsPage/largeEmailLimit";
import { EvaporateUploaderProvider } from "$app/components/EvaporateUploader";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { Popover, PopoverAnchor, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { PriceInput } from "$app/components/PriceInput";
import { useSectionImageUploadSettings } from "$app/components/Profile/EditSections";
import {
  hasEditsSinceContentLoaded,
  ImageUploadSettingsContext,
  RichTextEditor,
  serializeEditorContentToHTML,
} from "$app/components/RichTextEditor";
import { S3UploadConfigProvider } from "$app/components/S3UploadConfig";
import { Separator } from "$app/components/Separator";
import { showAlert } from "$app/components/server-components/Alert";
import { InvalidNameForEmailDeliveryWarning } from "$app/components/server-components/InvalidNameForEmailDeliveryWarning";
import { TagInput } from "$app/components/TagInput";
import { UpsellCard } from "$app/components/TiptapExtensions/UpsellCard";
import { Alert } from "$app/components/ui/Alert";
import { Card, CardContent } from "$app/components/ui/Card";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { PageHeader } from "$app/components/ui/PageHeader";
import { Radio } from "$app/components/ui/Radio";
import { Select } from "$app/components/ui/Select";
import { Switch } from "$app/components/ui/Switch";
import { useConfigureEvaporate } from "$app/components/useConfigureEvaporate";
import { useDebouncedCallback } from "$app/components/useDebouncedCallback";
import { useRunOnce } from "$app/components/useRunOnce";
import { WithTooltip } from "$app/components/WithTooltip";

type ProductOrVariantOption = {
  id: string;
  productPermalink: string;
  label: string;
  archived: boolean;
  type: "product" | "variant";
};

type InvalidFieldName =
  | "channel"
  | "paidMoreThan"
  | "paidLessThan"
  | "afterDate"
  | "beforeDate"
  | "title"
  | "scheduleDate"
  | "publishDate";
type SaveAction =
  | "save"
  | "save_and_preview_email"
  | "save_and_preview_post"
  | "save_and_schedule"
  | "save_and_publish";

// A rejected save redirects back with an `alert` flash, which Inertia reports as a successful
// visit, so the flash is the only signal that nothing was persisted.
const saveRejected = (page: { props: Record<string, unknown> }) => {
  const flash = page.props.flash;
  if (typeof flash !== "object" || flash === null || !("status" in flash)) return false;
  return flash.status === "danger";
};

const hasMessageContent = (message: string) => {
  const document = new DOMParser().parseFromString(message, "text/html");
  return (
    (document.body.textContent ?? "").trim().length > 0 ||
    document.body.querySelector("img, video, audio, iframe, figure") !== null
  );
};

const getRecipientType = (audienceType: AudienceType, boughtItems: ProductOrVariantOption[]) => {
  if (audienceType === "everyone") return "audience";
  if (audienceType === "followers") return "follower";
  if (audienceType === "affiliates") return "affiliate";
  if (boughtItems.length === 1) return boughtItems[0]?.type === "variant" ? "variant" : "product";
  return "seller";
};

const selectableProductOptions = (options: ProductOrVariantOption[], alwaysIncludeIds: string[]) =>
  options.filter((option) => alwaysIncludeIds.includes(option.id) || !option.archived);

// How buyers get a bundle's new files. It doesn't mention the receipt: one sent before the bundle had files of its own
// links only to its products.
const getBundleUpdateDirections = (bundleName: string): JSONContent[] => [
  {
    type: "paragraph",
    content: [
      { type: "text", text: "To get it, go to your " },
      { type: "text", text: "Gumroad Library", marks: [{ type: "link", attrs: { href: Routes.library_url() } }] },
      { type: "text", text: ` and open ${bundleName}.` },
    ],
  },
  {
    type: "paragraph",
    content: [
      {
        type: "text",
        text: "No Gumroad account? Sign up with the email address you used to buy the bundle, and it will be in your Library.",
      },
    ],
  },
];

const getBundleMarketingMessage = (searchParams: URLSearchParams, host: string, protocol: string) => {
  const bundleName = searchParams.get("bundle_name");
  const bundlePermalink = searchParams.get("bundle_permalink");
  if (!bundleName || !bundlePermalink) return [];

  const messageContent: JSONContent[] = [];
  for (const text of `Hey there,
I've put together a bundle of my products that I think you'll love.`.split("\n")) {
    messageContent.push({ type: "paragraph", content: [{ type: "text", text }] });
  }
  messageContent.push({ type: "horizontalRule" });
  messageContent.push({
    type: "paragraph",
    content: [{ type: "text", text: bundleName, marks: [{ type: "bold" }] }],
  });
  messageContent.push({
    type: "paragraph",
    content: [
      { type: "text", text: searchParams.get("standalone_price") ?? "", marks: [{ type: "strike" }] },
      { type: "text", text: ` ${searchParams.get("bundle_price") ?? ""}` },
    ],
  });
  messageContent.push({
    type: "paragraph",
    content: [{ type: "text", text: "Included in this bundle" }],
  });
  const productNames = searchParams.getAll("bundle_product_names[]");
  const permalinks = searchParams.getAll("bundle_product_permalinks[]");
  const hasLinks = productNames.length === permalinks.length;
  messageContent.push({
    type: "bulletList",
    content: productNames.map((productName, index) => ({
      type: "listItem",
      content: [
        {
          type: "paragraph",
          content: [
            {
              type: "text",
              text: productName,
              marks:
                hasLinks && permalinks[index]
                  ? [
                      {
                        type: "link",
                        attrs: {
                          href: Routes.short_link_url(assertDefined(permalinks[index]), { host, protocol }),
                          rel: "noopener noreferrer nofollow",
                          target: "_blank",
                        },
                      },
                    ]
                  : [],
            },
          ],
        },
      ],
    })),
  });

  messageContent.push({
    type: "button",
    attrs: {
      href: Routes.short_link_url(bundlePermalink, { host, protocol }),
      rel: "noopener noreferrer nofollow",
      target: "_blank",
    },
    content: [{ type: "text", text: "Get your bundle" }],
  });
  messageContent.push({ type: "horizontalRule" });
  messageContent.push({
    type: "paragraph",
    content: [{ type: "text", text: "Thanks for your support!" }],
  });

  return messageContent;
};

const getAudienceType = (installmentType: string): AudienceType => {
  if (installmentType === "affiliate") return "affiliates";
  if (installmentType === "follower") return "followers";
  if (["seller", "product", "variant"].includes(installmentType)) return "customers";
  return "everyone";
};

const toISODateString = (date: Date | string | undefined | null) => (date ? format(date, "yyyy-MM-dd") : "");

const DEFAULT_SECONDS_LEFT_TO_PUBLISH = 5;

type EmailFormProps = {
  context: InstallmentFormContext;
  installment: Installment | null;
  singleCustomerRecipient?: { purchase_id: string; email: string } | null;
};

const isJSONContent = (value: unknown): value is JSONContent =>
  value !== null && typeof value === "object" && "type" in value;

const parseInitialValue = (value: string): string | JSONContent => {
  try {
    let parsed: unknown = JSON.parse(value);
    if (typeof parsed === "string" && (parsed.trim().startsWith("{") || parsed.trim().startsWith("["))) {
      try {
        parsed = JSON.parse(parsed);
      } catch {}
    }
    if (isJSONContent(parsed)) {
      return parsed;
    }
  } catch {}
  return value;
};

const TAB_TO_PATH: Record<EmailTab, string> = {
  published: Routes.published_emails_path(),
  scheduled: Routes.scheduled_emails_path(),
  drafts: Routes.drafts_emails_path(),
  subscribers: Routes.followers_path(),
};

export const EmailForm = ({ context, installment, singleCustomerRecipient = null }: EmailFormProps) => {
  const uid = React.useId();
  const currentSeller = assertDefined(useCurrentSeller());
  const hasAudience = context.audience_types.length > 0;
  const [audienceType, setAudienceType] = React.useState<AudienceType>(
    installment ? getAudienceType(installment.installment_type) : "everyone",
  );
  const [channel, setChannel] = React.useState<{ email: boolean; profile: boolean }>({
    email: installment?.send_emails ?? hasAudience,
    profile: installment?.shown_on_profile ?? true,
  });
  // "Post to profile" is only offered to the Everyone audience, so the profile channel is off for
  // every other audience however the seller last left that checkbox — otherwise a hidden true keeps
  // driving the primary button, the preview action and the submitted shown_on_profile.
  const profileChannel = audienceType === "everyone" && channel.profile;
  // A new post starts in the sections that take new posts by default; the seller can untick them.
  const [shownInProfileSections, setShownInProfileSections] = React.useState(
    installment?.shown_in_profile_sections ??
      context.profile_sections.filter((section) => section.add_new_posts).map((section) => section.id),
  );
  const [affiliatedProducts, setAffiliatedProducts] = React.useState<string[]>(installment?.affiliate_products ?? []);
  const [waitlisted, setWaitlisted] = React.useState<string[]>(installment?.waitlisted_products ?? []);
  const [recipientCount, setRecipientCount] = React.useState<{
    count: number | null;
    total: number;
    loading: boolean;
    largeEmailLimit?: LargeEmailLimit | null;
  }>({ count: 0, total: 0, loading: false });
  const [singleRecipient, setSingleRecipient] = React.useState<{ purchaseId: string; email: string } | null>(null);
  const activeRecipientCountRequest = React.useRef<{ cancel: () => void } | null>(null);
  // Use browser APIs for URL params
  const searchParams = new URLSearchParams(window.location.search);
  const currentPathname = window.location.pathname;
  const pageUrl = usePage().url;

  React.useEffect(() => {
    const urlParams = new URLSearchParams(window.location.search);
    const fullUrl = installment?.full_url;
    if (urlParams.get("preview_post") === "true" && fullUrl) {
      window.open(fullUrl, "_blank");
      urlParams.delete("preview_post");
      const newUrl = window.location.pathname + (urlParams.toString() ? `?${urlParams.toString()}` : "");
      router.replace({ url: newUrl, preserveState: true, preserveScroll: true });
    }
  }, [pageUrl, installment?.full_url]);
  const [bought, setBought] = React.useState<string[]>(() => {
    if (!installment) return [];
    return installment.installment_type === "variant" && installment.variant_external_id
      ? [installment.variant_external_id]
      : installment.installment_type === "product" && installment.unique_permalink
        ? [installment.unique_permalink]
        : [...(installment.bought_products ?? []), ...(installment.bought_variants ?? [])];
  });
  const [notBought, setNotBought] = React.useState<string[]>([
    ...(installment?.not_bought_products ?? []),
    ...(installment?.not_bought_variants ?? []),
  ]);
  const [notClickedPostId, setNotClickedPostId] = React.useState(installment?.not_clicked_post_id ?? "");
  const [openedPostId, setOpenedPostId] = React.useState(installment?.opened_post_id ?? "");
  const selectedEmailedPost = context.emailed_posts.find((post) => post.external_id === notClickedPostId);
  const selectedOpenedPost = context.emailed_posts.find((post) => post.external_id === openedPostId);
  const [paidMoreThanCents, setPaidMoreThanCents] = React.useState<number | null>(
    installment?.paid_more_than_cents ?? null,
  );
  const [paidLessThanCents, setPaidLessThanCents] = React.useState<number | null>(
    installment?.paid_less_than_cents ?? null,
  );
  const [afterDate, setAfterDate] = React.useState(installment?.created_after ?? "");
  const [beforeDate, setBeforeDate] = React.useState(installment?.created_before ?? "");
  const [notPurchasedSince, setNotPurchasedSince] = React.useState(installment?.not_purchased_since ?? "");
  const [fromCountry, setFromCountry] = React.useState(installment?.bought_from ?? "");
  const [activeCustomersOnly, setActiveCustomersOnly] = React.useState(installment?.active_customers_only ?? false);
  const [minimumLicenseUses, setMinimumLicenseUses] = React.useState<number | null>(
    installment?.minimum_license_uses ?? null,
  );
  const [allowComments, setAllowComments] = React.useState(
    installment?.allow_comments ?? context.allow_comments_by_default,
  );
  const [publishDate, setPublishDate] = React.useState(toISODateString(installment?.published_at));
  React.useEffect(() => setPublishDate(toISODateString(installment?.published_at)), [installment]);

  const form = useForm({
    installment: {
      name: installment?.name ?? "",
      message: installment?.message ?? "",
    },
  });

  const handleMessageChange = useDebouncedCallback((newMessage: string) => {
    form.setData("installment.message", newMessage);
  }, 500);

  const initialMessageValue = React.useMemo(
    () => parseInitialValue(installment?.message ?? ""),
    [installment?.message],
  );

  const [messageEditor, setMessageEditor] = React.useState<Editor | null>(null);
  const getCurrentMessage = () => {
    if (!messageEditor) return form.data.installment.message;
    // An email created through the API can hold HTML the editor has no node for (tables, inline
    // styles, bare images). Saving other fields must not strip it from a message nobody edited.
    if (installment?.message && typeof initialMessageValue === "string" && !hasEditsSinceContentLoaded(messageEditor))
      return installment.message;
    return serializeEditorContentToHTML(messageEditor);
  };
  React.useEffect(() => {
    if (form.data.installment.message !== "" && messageEditor?.isEmpty) {
      queueMicrotask(() => {
        const parsed = parseInitialValue(form.data.installment.message);
        messageEditor.commands.setContent(parsed, true);
      });
    }
  }, [messageEditor]);
  const [scheduleDate, setScheduleDate] = React.useState<Date | null>(startOfHour(addHours(new Date(), 1)));
  const [secondsLeftToPublish, setSecondsLeftToPublish] = React.useState(0);
  const publishCountdownRef = React.useRef<Countdown | null>(null);
  const titleRef = React.useRef<HTMLInputElement>(null);
  const sendEmailRef = React.useRef<HTMLInputElement>(null);
  const paidMoreThanRef = React.useRef<HTMLInputElement>(null);
  const afterDateRef = React.useRef<HTMLInputElement>(null);
  const publishDateRef = React.useRef<HTMLInputElement>(null);
  const [invalidFields, setInvalidFields] = React.useState(new Set<InvalidFieldName>());
  const { appDomain } = useDomains();
  const imageSettings = useSectionImageUploadSettings();
  // The publish countdown calls `save` from a closure captured when it started, so it reads the
  // upload state through a ref rather than the render it was created in.
  const imagesUploadingRef = React.useRef(false);
  imagesUploadingRef.current = imageSettings.isUploading;
  const { evaporateUploader, s3UploadConfig } = useConfigureEvaporate({
    aws_access_key_id: context.aws_access_key_id,
    s3_url: context.s3_url,
    user_id: context.user_id,
  });
  const [files, filesDispatch] = React.useReducer(
    filesReducer,
    installment?.external_id ? mapEmailFilesToFileState(installment.files, uid) : [],
  );
  const [isStreamOnly, setIsStreamOnly] = React.useState(installment?.stream_only ?? false);
  const productOptions = React.useMemo(
    () =>
      context.products.flatMap((product) => [
        {
          id: product.permalink,
          productPermalink: product.permalink,
          label: product.name,
          archived: product.archived,
          type: "product" as const,
        },
        ...product.variants.map((variant) => ({
          id: variant.id,
          productPermalink: product.permalink,
          label: `${product.name} - ${variant.name}`,
          archived: product.archived,
          type: "variant" as const,
        })),
      ]),
    [context.products],
  );

  useRunOnce(() => {
    if (currentPathname !== Routes.new_email_path() || searchParams.size === 0) return;

    const tier = searchParams.get("tier");
    const permalink = searchParams.get("product");
    const productName = productOptions.find((option) => option.id === permalink)?.label;
    const canSendToCustomers = context.audience_types.includes("customers");
    const template = searchParams.get("template");
    const isBundleMarketing = template === "bundle_marketing";

    if (template === "single_customer") {
      const singlePurchaseId = searchParams.get("purchase_id");
      if (singlePurchaseId && canSendToCustomers) {
        setSingleRecipient({ purchaseId: singlePurchaseId, email: singleCustomerRecipient?.email ?? "" });
        setAudienceType("customers");
        setChannel({ profile: false, email: true });
      }
      return;
    }

    if (template === "filtered_customers") {
      if (canSendToCustomers) {
        setAudienceType("customers");
        const boughtIds = searchParams
          .getAll("bought[]")
          .filter((id) => productOptions.findIndex((option) => option.id === id) !== -1);
        const notBoughtIds = searchParams
          .getAll("not_bought[]")
          .filter((id) => productOptions.findIndex((option) => option.id === id) !== -1);
        if (boughtIds.length > 0) setBought(boughtIds);
        if (notBoughtIds.length > 0) setNotBought(notBoughtIds);

        const paidMoreThan = searchParams.get("paid_more_than");
        const paidLessThan = searchParams.get("paid_less_than");
        if (paidMoreThan !== null && paidMoreThan !== "") {
          const parsed = Number.parseInt(paidMoreThan, 10);
          if (!Number.isNaN(parsed) && parsed >= 0) setPaidMoreThanCents(parsed);
        }
        if (paidLessThan !== null && paidLessThan !== "") {
          const parsed = Number.parseInt(paidLessThan, 10);
          if (!Number.isNaN(parsed) && parsed >= 0) setPaidLessThanCents(parsed);
        }

        const isValidDate = (value: string) => /^\d{4}-\d{2}-\d{2}$/u.test(value);
        const createdAfter = searchParams.get("created_after");
        const createdBefore = searchParams.get("created_before");
        if (createdAfter && isValidDate(createdAfter)) setAfterDate(createdAfter);
        if (createdBefore && isValidDate(createdBefore)) setBeforeDate(createdBefore);

        const fromCountry = searchParams.get("from_country");
        if (fromCountry && context.countries.includes(fromCountry)) setFromCountry(fromCountry);

        setActiveCustomersOnly(searchParams.get("active_customers_only") === "true");
        const minimumLicenseUses = searchParams.get("minimum_license_uses");
        if (minimumLicenseUses !== null && minimumLicenseUses !== "") {
          const parsed = Number.parseInt(minimumLicenseUses, 10);
          if (!Number.isNaN(parsed) && parsed > 0) setMinimumLicenseUses(parsed);
        }

        setChannel({ profile: false, email: true });
      }
      return;
    }

    const isBundleUpdate = template === "bundle_content_updates";
    if ((template === "content_updates" || isBundleUpdate) && permalink) {
      const bought = searchParams.getAll("bought[]");
      form.setData("installment.name", `New content added to ${productName}`);
      setBought(bought);
      setAudienceType("customers");
      setChannel({ profile: false, email: true });
      form.setData(
        "installment.message",
        JSON.stringify({
          type: "doc",
          content: [
            {
              type: "paragraph",
              content: [
                {
                  type: "text",
                  text: "New content has been added to ",
                },
                {
                  type: "text",
                  marks: [
                    {
                      type: "link",
                      attrs: {
                        href: Routes.short_link_url(permalink, {
                          host: currentSeller.subdomain || appDomain,
                          protocol: window.location.protocol.replace(":", ""),
                        }),
                      },
                    },
                  ],
                  text: productName ?? "your product",
                },
                {
                  type: "text",
                  text: ".",
                },
              ],
            },
            ...(isBundleUpdate
              ? getBundleUpdateDirections(productName ?? "the bundle")
              : [
                  {
                    type: "paragraph",
                    content: [
                      {
                        type: "text",
                        text: "You can access it by visiting your Gumroad Library or through the link in your email receipt.",
                      },
                    ],
                  },
                ]),
          ],
        }),
      );

      return;
    }

    if (tier !== null && productOptions.findIndex((option) => option.id === tier) !== -1 && canSendToCustomers) {
      setAudienceType("customers");
      setBought([tier]);
    } else if (permalink !== null && productName) {
      if (canSendToCustomers) {
        setAudienceType("customers");
        setBought([permalink]);
      }
      form.setData("installment.name", `${productName} - updated!`);
      form.setData(
        "installment.message",
        JSON.stringify({
          type: "doc",
          content: [
            {
              type: "paragraph",
              content: [
                {
                  type: "text",
                  text: `I have recently updated some files associated with ${productName}. They're yours for free.`,
                },
              ],
            },
          ],
        }),
      );
    } else if (isBundleMarketing) {
      if (canSendToCustomers) {
        const permalinks = searchParams
          .getAll("bundle_product_permalinks[]")
          .filter((permalink) => productOptions.findIndex((option) => option.id === permalink) !== -1);
        setAudienceType("customers");
        setBought(permalinks);
      }
      setChannel((prev) => ({ ...prev, profile: false }));
      const bundleName = searchParams.get("bundle_name");
      const bundlePermalink = searchParams.get("bundle_permalink");
      if (bundleName && bundlePermalink) {
        form.setData("installment.name", `Introducing ${bundleName}`);
        form.setData(
          "installment.message",
          JSON.stringify({
            type: "doc",
            content: getBundleMarketingMessage(
              searchParams,
              window.location.host,
              window.location.protocol.replace(":", ""),
            ),
          }),
        );
      }
    }
  });

  const affiliateProductOptions = React.useMemo(
    () =>
      context.affiliate_products.map((product) => ({
        id: product.permalink,
        productPermalink: product.permalink,
        label: product.name,
        archived: product.archived,
        type: "product" as const,
      })),
    [context.affiliate_products],
  );
  const waitlistProductOptions = React.useMemo(
    () => context.waitlist_products.map((product) => ({ id: product.permalink, label: product.name })),
    [context.waitlist_products],
  );

  const filterByType = (type: ProductOrVariantOption["type"], ids: string[]) =>
    productOptions.filter((option) => option.type === type && ids.includes(option.id));
  const boughtProducts =
    audienceType === "customers" || audienceType === "followers" ? filterByType("product", bought) : [];
  const boughtVariants =
    audienceType === "customers" || audienceType === "followers" ? filterByType("variant", bought) : [];
  const notBoughtProducts = audienceType === "affiliates" ? [] : filterByType("product", notBought);
  const notBoughtVariants = audienceType === "affiliates" ? [] : filterByType("variant", notBought);
  const boughtItems = [...boughtProducts, ...boughtVariants];
  const recipientType = getRecipientType(audienceType, boughtItems);
  const productId =
    recipientType === "product" || recipientType === "variant" ? (boughtItems[0]?.productPermalink ?? null) : null;
  const variantId = recipientType === "variant" ? (boughtVariants[0]?.id ?? null) : null;
  const filtersPayload = {
    paid_more_than_cents: audienceType === "customers" ? paidMoreThanCents : null,
    paid_less_than_cents: audienceType === "customers" ? paidLessThanCents : null,
    bought_from: audienceType === "customers" ? fromCountry : null,
    active_customers_only: audienceType === "customers" ? activeCustomersOnly : false,
    minimum_license_uses: audienceType === "customers" ? minimumLicenseUses : null,
    installment_type: recipientType,
    created_after: afterDate,
    created_before: beforeDate,
    not_purchased_since: audienceType === "everyone" || audienceType === "followers" ? notPurchasedSince : "",
    bought_products:
      audienceType === "customers" || audienceType === "followers" ? boughtProducts.map(({ id }) => id) : null,
    bought_variants:
      audienceType === "customers" || audienceType === "followers" ? boughtVariants.map(({ id }) => id) : null,
    not_bought_products: audienceType === "affiliates" ? null : notBoughtProducts.map(({ id }) => id),
    not_bought_variants: audienceType === "affiliates" ? null : notBoughtVariants.map(({ id }) => id),
    affiliate_products: audienceType === "affiliates" ? affiliatedProducts : null,
    waitlisted_products: audienceType === "followers" ? waitlisted : null,
    not_clicked_post_id: audienceType === "customers" ? notClickedPostId || null : null,
    opened_post_id: audienceType === "customers" ? openedPostId || null : null,
    send_emails: channel.email,
    shown_on_profile: profileChannel,
    allow_comments: allowComments,
  };
  React.useEffect(() => {
    if (singleRecipient) {
      activeRecipientCountRequest.current?.cancel();
      activeRecipientCountRequest.current = null;
      setRecipientCount({ count: 1, total: 1, loading: false });
      return;
    }

    setRecipientCount((prev) => ({ ...prev, loading: true }));

    asyncVoid(async () => {
      try {
        activeRecipientCountRequest.current?.cancel();
        const request = getRecipientCount(filtersPayload);
        activeRecipientCountRequest.current = request;
        const response = await request.response;
        setRecipientCount({
          count: response.recipient_count,
          total: response.audience_count,
          loading: false,
          largeEmailLimit: response.large_email_limit ?? null,
        });
        activeRecipientCountRequest.current = null;
      } catch (error) {
        if (error instanceof AbortError) return;
        setRecipientCount((prev) => ({ ...prev, loading: false }));
        assertResponseError(error);
      }
    })();
  }, [JSON.stringify(filtersPayload), singleRecipient?.purchaseId]);
  const isPublished = !!(installment?.external_id && installment.published_at);
  const largeEmailWarning = (sendAt: Date) =>
    singleRecipient || !channel.email
      ? null
      : largeEmailLimitWarning({
          limit: recipientCount.largeEmailLimit ?? null,
          recipients: recipientCount.count,
          sendAt,
          timeZone: currentSeller.timeZone.name,
        });
  const sendNowWarning = largeEmailWarning(new Date());
  const scheduleWarning = scheduleDate ? largeEmailWarning(scheduleDate) : null;

  const validate = (action: SaveAction) => {
    const invalidFieldRefsAndErrors: [React.RefObject<HTMLElement> | null, string][] = [];
    const invalidFieldNames = new Set<InvalidFieldName>();

    if (form.data.installment.name.trim() === "") {
      invalidFieldNames.add("title");
      invalidFieldRefsAndErrors.push([titleRef, "Please set a title."]);
    }

    if (!channel.email && !profileChannel) {
      invalidFieldNames.add("channel");
      invalidFieldRefsAndErrors.push([sendEmailRef, "Please set at least one channel for your update."]);
    }

    if (
      audienceType === "customers" &&
      !isPublished &&
      paidMoreThanCents &&
      paidLessThanCents &&
      paidMoreThanCents > paidLessThanCents
    ) {
      invalidFieldNames.add("paidMoreThan");
      invalidFieldNames.add("paidLessThan");
      invalidFieldRefsAndErrors.push([paidMoreThanRef, "Please enter valid paid more than and paid less than values."]);
    }

    if (hasAudience && !isPublished && afterDate && beforeDate && new Date(afterDate) > new Date(beforeDate)) {
      invalidFieldNames.add("afterDate");
      invalidFieldNames.add("beforeDate");
      invalidFieldRefsAndErrors.push([afterDateRef, "Please enter valid before and after dates."]);
    }

    if (action === "save_and_schedule" && (!scheduleDate || new Date(scheduleDate) < new Date())) {
      invalidFieldNames.add("scheduleDate");
      invalidFieldRefsAndErrors.push([null, "Please select a date and time in the future."]);
    }

    if (
      action !== "save_and_publish" &&
      action !== "save_and_schedule" &&
      isPublished &&
      publishDate &&
      startOfDay(publishDate) > new Date()
    ) {
      invalidFieldNames.add("publishDate");
      invalidFieldRefsAndErrors.push([publishDateRef, "Please enter a publish date in the past."]);
    }

    setInvalidFields(invalidFieldNames);
    const invalidFieldRefAndError = invalidFieldRefsAndErrors[0];
    if (invalidFieldRefAndError) {
      invalidFieldRefAndError[0]?.current?.focus();
      showAlert(invalidFieldRefAndError[1], "error");
    }

    return invalidFieldNames.size === 0;
  };
  const markFieldAsValid = (fieldName: InvalidFieldName) => {
    if (invalidFields.has(fieldName)) {
      setInvalidFields((prev) => {
        const updated = new Set(prev);
        updated.delete(fieldName);
        return updated;
      });
    }
  };

  const [isPublishing, setIsPublishing] = React.useState(false);

  const finishPublishing = React.useCallback(() => {
    setIsPublishing(false);
    setSecondsLeftToPublish(0);
  }, []);

  const buildPayload = (
    action: SaveAction,
    installmentFiltersPayload = filtersPayload,
    selectedProductId = productId,
    selectedVariantId = variantId,
  ) => ({
    installment: {
      name: form.data.installment.name,
      // Read the editor directly: form.data gets the message through a 500ms debounce,
      // so a save right after typing would send an older (or empty) message.
      message: getCurrentMessage(),
      files: files.map((file, position) => ({
        external_id: file.id,
        position,
        url: file.url,
        stream_only: file.is_streamable && isStreamOnly,
        subtitle_files: file.subtitle_files,
      })),
      link_id: selectedProductId,
      published_at:
        isPublished &&
        publishDate !== toISODateString(installment.published_at) &&
        action !== "save_and_schedule" &&
        action !== "save_and_publish"
          ? publishDate
          : null,
      shown_in_profile_sections: profileChannel ? [...shownInProfileSections] : [],
      ...installmentFiltersPayload,
    },
    variant_external_id: selectedVariantId,
    send_preview_email: action === "save_and_preview_email",
    to_be_published_at: action === "save_and_schedule" ? scheduleDate : null,
    publish: action === "save_and_publish",
    save_action_name: action,
  });

  const save = asyncVoid(async (action: SaveAction = "save") => {
    await Promise.resolve();
    // Every save path funnels through here, including the countdown, which bypasses the disabled
    // buttons; a save while an image still has a blob: src would persist the email without it.
    if (imagesUploadingRef.current) {
      finishPublishing();
      showAlert("Please wait for your images to finish uploading.", "error");
      return;
    }
    if (!validate(action)) return;

    form.transform(() => buildPayload(action));
    // The baseline has to be what this request sent: every field stays editable while it is in
    // flight, so the form's values when the response lands may already be newer.
    const submitted = snapshot();

    const options = {
      // Before the saved props land, while an edit typed during the request is still distinguishable.
      onBeforeUpdate: (page: { props: Record<string, unknown> }) => {
        if (saveRejected(page)) return;
        if (snapshotRef.current() === submitted) rebaselinePendingRef.current = true;
        else markClean(submitted);
      },
      onFinish: () => finishPublishing(),
    };
    if (installment?.external_id) {
      form.put(Routes.email_path(installment.external_id), options);
    } else {
      form.post(Routes.emails_path(), options);
    }
  });

  // Same guard as the Pages editor. The baseline is taken once the editor has mounted and the
  // template prefill has run, so only seller edits count as unsaved.
  // Snapshots the whole payload, so a change a save does not carry (the Schedule date) still counts.
  // The payload's published_at is relative to the saved date, so it would flip to null once a save lands.
  const snapshot = () => {
    const payload = buildPayload("save");
    const fields = { ...payload.installment, published_at: publishDate };
    return JSON.stringify({ ...payload, installment: fields, to_be_published_at: scheduleDate });
  };
  // Save callbacks and timeouts outlive their render, so they read the latest one's state through this.
  const snapshotRef = React.useRef(snapshot);
  snapshotRef.current = snapshot;
  const baselineRef = React.useRef<string | null>(null);
  const isDirtyRef = React.useRef<() => boolean>(() => false);
  isDirtyRef.current = () => baselineRef.current !== null && snapshot() !== baselineRef.current;
  const markClean = (value = snapshotRef.current()) => {
    baselineRef.current = value;
  };
  React.useEffect(() => {
    if (!messageEditor) return;
    const timeout = setTimeout(markClean, 0);
    return () => clearTimeout(timeout);
  }, [messageEditor]);
  // A save with no edits in flight is re-baselined from the saved record, which can differ from what
  // was sent (ids the server gives new upsell cards).
  const rebaselinePendingRef = React.useRef(false);
  const [savedRecordsSettled, setSavedRecordsSettled] = React.useState(0);
  React.useEffect(() => {
    if (!rebaselinePendingRef.current) return;
    rebaselinePendingRef.current = false;
    setSavedRecordsSettled((count) => count + 1);
  }, [installment]);
  React.useEffect(() => {
    if (!savedRecordsSettled) return;
    // One render after the publish date reset; the timeout also waits out the editor's content reset.
    const timeout = setTimeout(markClean, 0);
    return () => clearTimeout(timeout);
  }, [savedRecordsSettled]);
  React.useEffect(() => {
    const beforeUnload = (e: BeforeUnloadEvent) => {
      if (isDirtyRef.current()) e.preventDefault();
    };
    window.addEventListener("beforeunload", beforeUnload);

    const removeInertiaListener = router.on("before", (event) => {
      const visit = event.detail.visit;
      if (!isDirtyRef.current() || visit.method !== "get") return;
      if (visit.prefetch || visit.async || visit.preserveState === true) return;
      // eslint-disable-next-line no-alert
      if (!window.confirm("You have unsaved changes. Discard them and leave this page?")) event.preventDefault();
    });

    return () => {
      window.removeEventListener("beforeunload", beforeUnload);
      removeInertiaListener();
    };
  }, []);
  const confirmCancel = (e: React.MouseEvent) => {
    // Inertia leaves these to the browser, which opens the list in a new tab and keeps this one open.
    if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || e.button !== 0) return;
    // eslint-disable-next-line no-alert
    if (isDirtyRef.current() && !window.confirm("You have unsaved changes. Discard them and leave this page?")) {
      e.preventDefault();
      return;
    }
    // Confirmed: clear the dirty flag so the router listener doesn't prompt a second time.
    markClean();
  };

  const [isSendingSingleRecipient, setIsSendingSingleRecipient] = React.useState(false);
  const validateSingleRecipientEmail = (message: string) => {
    const invalidFieldNames = new Set<InvalidFieldName>();
    const hasMessage = hasMessageContent(message);

    if (form.data.installment.name.trim() === "") {
      invalidFieldNames.add("title");
      titleRef.current?.focus();
      showAlert("Please set a title.", "error");
    } else if (!hasMessage) {
      showAlert("Please include a message as part of the update.", "error");
    }

    setInvalidFields(invalidFieldNames);
    return invalidFieldNames.size === 0 && hasMessage;
  };

  const sendToSingleCustomer = asyncVoid(async () => {
    if (!singleRecipient) return;

    await Promise.resolve();
    const message = getCurrentMessage();
    if (!validateSingleRecipientEmail(message)) return;
    form.setData("installment.message", message);

    setIsSendingSingleRecipient(true);
    try {
      await sendSingleCustomerEmail(singleRecipient.purchaseId, {
        name: form.data.installment.name,
        message,
        files: files.map((file, position) => ({
          external_id: file.id,
          position,
          url: file.url,
          stream_only: file.is_streamable && isStreamOnly,
          subtitle_files: file.subtitle_files,
        })),
      });
      showAlert("Email sent", "success");
      // Sent: the redirect must not ask about discarding what it just delivered.
      markClean();
      router.visit(Routes.customer_sale_path(singleRecipient.purchaseId));
    } catch (error) {
      assertResponseError(error);
      showAlert(error.message, "error");
    } finally {
      setIsSendingSingleRecipient(false);
    }
  });

  const isBusy =
    form.processing ||
    isPublishing ||
    isSendingSingleRecipient ||
    imageSettings.isUploading ||
    files.some((file) => isFileUploading(file) || file.subtitle_files.some(isFileUploading));

  const getCancelPath = () => {
    const tab = TYPE_TO_TAB[installment?.display_type ?? ""] ?? context.from_tab ?? "drafts";
    return TAB_TO_PATH[tab];
  };

  return (
    <div>
      <PageHeader
        title={installment?.external_id ? "Edit email" : "New email"}
        actions={
          singleRecipient ? (
            <>
              <Button asChild>
                <Link
                  href={Routes.customer_sale_path(singleRecipient.purchaseId)}
                  onClick={confirmCancel}
                  inert={isBusy ? true : undefined}
                  className={isBusy ? "opacity-30" : undefined}
                >
                  Cancel
                </Link>
              </Button>
              <Button color="accent" disabled={isBusy} onClick={sendToSingleCustomer}>
                Send now
              </Button>
            </>
          ) : (
            <>
              {channel.email && profileChannel ? (
                <Popover>
                  <PopoverAnchor>
                    <PopoverTrigger disabled={isBusy} asChild>
                      <Button>
                        <Eye pack="filled" className="size-5" />
                        Preview
                        <ChevronDown className="size-5" />
                      </Button>
                    </PopoverTrigger>
                  </PopoverAnchor>
                  <PopoverContent sideOffset={4}>
                    <div className="grid gap-3">
                      <Button disabled={isBusy} onClick={() => save("save_and_preview_post")}>
                        <FileDetail pack="filled" className="size-5" />
                        Preview Post
                      </Button>
                      <Button disabled={isBusy} onClick={() => save("save_and_preview_email")}>
                        <Envelope pack="filled" className="size-5" />
                        Preview Email
                      </Button>
                    </div>
                  </PopoverContent>
                </Popover>
              ) : (
                <Button
                  disabled={isBusy}
                  onClick={() => save(profileChannel ? "save_and_preview_post" : "save_and_preview_email")}
                >
                  <Eye pack="filled" className="size-5" />
                  Preview
                </Button>
              )}
              <Button asChild>
                <Link
                  href={getCancelPath()}
                  onClick={confirmCancel}
                  inert={isBusy ? true : undefined}
                  className={isBusy ? "opacity-30" : undefined}
                >
                  Cancel
                </Link>
              </Button>
              <Popover>
                <PopoverAnchor>
                  <PopoverTrigger disabled={isBusy} asChild>
                    <Button>
                      {profileChannel ? "Publish" : "Send"}
                      <ChevronDown className="size-5" />
                    </Button>
                  </PopoverTrigger>
                </PopoverAnchor>
                <PopoverContent>
                  <div className="grid gap-3">
                    {sendNowWarning ? <Alert variant="warning">{sendNowWarning}</Alert> : null}
                    <div style={{ display: "grid", gridTemplateColumns: "1fr max-content" }}>
                      {isPublishing && secondsLeftToPublish > 0 ? (
                        <>
                          <Button color="accent" disabled>
                            {profileChannel ? "Publishing" : "Sending"} in {secondsLeftToPublish}...
                          </Button>
                          <Button
                            style={{ marginLeft: "var(--spacer-2)" }}
                            onClick={() => {
                              if (publishCountdownRef.current) {
                                publishCountdownRef.current.abort();
                                publishCountdownRef.current = null;
                              }
                              finishPublishing();
                            }}
                          >
                            <X className="size-5" />
                          </Button>
                        </>
                      ) : (
                        <Button
                          color="accent"
                          onClick={() => {
                            if (!validate("save_and_publish")) return;

                            setIsPublishing(true);
                            publishCountdownRef.current = new Countdown(
                              DEFAULT_SECONDS_LEFT_TO_PUBLISH,
                              (secondsLeft) => {
                                setSecondsLeftToPublish(secondsLeft);
                              },
                              () => {
                                publishCountdownRef.current = null;
                                save("save_and_publish");
                              },
                            );
                          }}
                        >
                          {profileChannel ? "Publish now" : "Send now"}
                        </Button>
                      )}
                    </div>
                    <Separator>OR</Separator>
                    <Fieldset state={invalidFields.has("scheduleDate") ? "danger" : undefined}>
                      <DateInput
                        withTime
                        aria-label="Schedule date"
                        value={scheduleDate}
                        min={new Date()}
                        disabled={isPublished}
                        onChange={(date) => {
                          if (date) setScheduleDate(date);
                          markFieldAsValid("scheduleDate");
                        }}
                      />
                    </Fieldset>
                    {scheduleWarning && !isPublished ? <Alert variant="warning">{scheduleWarning}</Alert> : null}
                    <Button disabled={isPublished || isBusy} onClick={() => save("save_and_schedule")}>
                      Schedule
                    </Button>
                  </div>
                </PopoverContent>
              </Popover>
              <Button color="accent" disabled={isBusy} onClick={() => save()}>
                Save
              </Button>
            </>
          )
        }
      />
      <section className="space-y-4 p-4 md:p-8">
        {currentSeller.isNameInvalidForEmailDelivery && channel.email ? <InvalidNameForEmailDeliveryWarning /> : null}

        <div className="grid grid-cols-1 items-start gap-x-16 gap-y-8 lg:grid-cols-[var(--grid-cols-sidebar)]">
          <Card>
            {singleRecipient ? (
              <CardContent>
                <Fieldset className="grow basis-0">
                  <FieldsetTitle>Recipient</FieldsetTitle>
                  <div className="text-sm break-all">{singleRecipient.email}</div>
                </Fieldset>
              </CardContent>
            ) : (
              <>
                <CardContent>
                  <Fieldset className="grow basis-0" role="group">
                    <FieldsetTitle>
                      <div>Audience</div>
                      {hasAudience ? (
                        recipientCount.loading ? (
                          <div>
                            <LoadingSpinner className="size-5" />
                          </div>
                        ) : (
                          <div aria-label="Recipient count">{`${recipientCount.count === null ? WITHHELD_COUNT_TEXT : recipientCount.count.toLocaleString()} / ${recipientCount.total.toLocaleString()}`}</div>
                        )
                      ) : null}
                    </FieldsetTitle>
                    <Label htmlFor={`${uid}-recipient_everyone`} className="w-full">
                      Everyone
                      <Radio
                        wrapperClassName="ml-auto"
                        id={`${uid}-recipient_everyone`}
                        name={`${uid}-recipient_audience`}
                        checked={audienceType === "everyone"}
                        disabled={isPublished}
                        onChange={() => setAudienceType("everyone")}
                      />
                    </Label>
                    {context.audience_types.includes("followers") ? (
                      <Label htmlFor={`${uid}-recipient_followers_only`} className="w-full">
                        Followers only
                        <Radio
                          wrapperClassName="ml-auto"
                          id={`${uid}-recipient_followers_only`}
                          name={`${uid}-recipient_audience`}
                          checked={audienceType === "followers"}
                          disabled={isPublished}
                          onChange={() => setAudienceType("followers")}
                        />
                      </Label>
                    ) : null}
                    {context.audience_types.includes("customers") ? (
                      <Label htmlFor={`${uid}-recipient_customers_only`} className="w-full">
                        Customers only
                        <Radio
                          wrapperClassName="ml-auto"
                          id={`${uid}-recipient_customers_only`}
                          name={`${uid}-recipient_audience`}
                          checked={audienceType === "customers"}
                          disabled={isPublished}
                          onChange={() => setAudienceType("customers")}
                        />
                      </Label>
                    ) : null}
                    {context.audience_types.includes("affiliates") ? (
                      <Label htmlFor={`${uid}-recipient_affiliates_only`} className="w-full">
                        Affiliates only
                        <Radio
                          wrapperClassName="ml-auto"
                          id={`${uid}-recipient_affiliates_only`}
                          name={`${uid}-recipient_audience`}
                          checked={audienceType === "affiliates"}
                          disabled={isPublished}
                          onChange={() => setAudienceType("affiliates")}
                        />
                      </Label>
                    ) : null}
                  </Fieldset>
                </CardContent>
                <CardContent>
                  <Fieldset
                    className="grow basis-0"
                    role="group"
                    state={invalidFields.has("channel") ? "danger" : undefined}
                  >
                    <FieldsetTitle>Channel</FieldsetTitle>
                    {hasAudience ? (
                      <Label htmlFor={`${uid}-channel_email`} className="w-full">
                        Send email
                        <Checkbox
                          wrapperClassName="ml-auto"
                          id={`${uid}-channel_email`}
                          ref={sendEmailRef}
                          checked={channel.email}
                          disabled={!!(installment?.external_id && installment.has_been_blasted)}
                          onChange={(event) => {
                            setChannel((prev) => ({ ...prev, email: event.target.checked }));
                            markFieldAsValid("channel");
                          }}
                        />
                      </Label>
                    ) : null}
                    {audienceType === "everyone" ? (
                      <Label htmlFor={`${uid}-channel_profile`} className="w-full">
                        Post to profile
                        <WithTooltip tip="This post will be visible to anyone who visits your profile." position="top">
                          (?)
                        </WithTooltip>
                        <Checkbox
                          wrapperClassName="ml-auto"
                          id={`${uid}-channel_profile`}
                          checked={channel.profile}
                          onChange={(event) => {
                            setChannel((prev) => ({ ...prev, profile: event.target.checked }));
                            markFieldAsValid("channel");
                          }}
                        />
                      </Label>
                    ) : null}
                    {profileChannel ? (
                      context.profile_sections.length > 0 ? (
                        <>
                          {context.profile_sections.map((section) => (
                            <Switch
                              key={section.id}
                              className="ml-auto"
                              checked={shownInProfileSections.includes(section.id)}
                              onChange={() => {
                                setShownInProfileSections((prevSections) =>
                                  prevSections.includes(section.id)
                                    ? prevSections.filter((id) => id !== section.id)
                                    : [...prevSections, section.id],
                                );
                              }}
                              label={section.name || "Unnamed section"}
                            />
                          ))}
                          {installment?.published_at ? null : (
                            <Alert role="status" variant="info">
                              The post will be shown in the selected profile sections once it is published.
                            </Alert>
                          )}
                        </>
                      ) : (
                        <Alert role="status" variant="info">
                          You currently have no sections in your profile to display this,{" "}
                          <a href={Routes.root_url({ host: currentSeller.subdomain })}>create one here</a>
                        </Alert>
                      )
                    ) : null}
                  </Fieldset>
                </CardContent>
                {audienceType === "affiliates" ? (
                  <CardContent>
                    <Fieldset className="grow basis-0" role="group">
                      <FieldsetTitle>Affiliated products</FieldsetTitle>
                      <Label htmlFor={`${uid}-all_affiliated_products`} className="w-full">
                        All products
                        <Checkbox
                          wrapperClassName="ml-auto"
                          id={`${uid}-all_affiliated_products`}
                          checked={affiliatedProducts.length === affiliateProductOptions.length}
                          disabled={isPublished}
                          onChange={(event) =>
                            setAffiliatedProducts(
                              event.target.checked ? affiliateProductOptions.map(({ id }) => id) : [],
                            )
                          }
                        />
                      </Label>
                      <TagInput
                        inputId={`${uid}-affiliated_products_dropdown`}
                        tagIds={affiliatedProducts}
                        tagList={selectableProductOptions(affiliateProductOptions, affiliatedProducts)}
                        onChangeTagIds={setAffiliatedProducts}
                        isDisabled={isPublished}
                      />
                    </Fieldset>
                  </CardContent>
                ) : null}
                {audienceType === "customers" || audienceType === "followers" ? (
                  <CardContent>
                    <Fieldset className="grow basis-0">
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-bought`}>Bought</Label>
                      </FieldsetTitle>
                      <TagInput
                        inputId={`${uid}-bought`}
                        tagIds={bought}
                        tagList={selectableProductOptions(productOptions, bought)}
                        onChangeTagIds={setBought}
                        isDisabled={isPublished}
                      />
                    </Fieldset>
                  </CardContent>
                ) : null}
                {audienceType === "followers" && (waitlistProductOptions.length > 0 || waitlisted.length > 0) ? (
                  <CardContent>
                    <Fieldset className="grow basis-0">
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-waitlisted`}>Joined the waitlist for</Label>
                      </FieldsetTitle>
                      <TagInput
                        inputId={`${uid}-waitlisted`}
                        tagIds={waitlisted}
                        tagList={waitlistProductOptions}
                        onChangeTagIds={setWaitlisted}
                        isDisabled={isPublished}
                      />
                    </Fieldset>
                  </CardContent>
                ) : null}
                {hasAudience && audienceType !== "affiliates" ? (
                  <CardContent>
                    <Fieldset className="grow basis-0">
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-not_bought`}>Has not yet bought</Label>
                      </FieldsetTitle>
                      <TagInput
                        inputId={`${uid}-not_bought`}
                        tagIds={notBought}
                        tagList={selectableProductOptions(productOptions, notBought)}
                        onChangeTagIds={setNotBought}
                        isDisabled={isPublished}
                      />
                      <FieldsetDescription>Customers who bought any of these won't get this email</FieldsetDescription>
                    </Fieldset>
                  </CardContent>
                ) : null}
                {audienceType === "customers" && context.emailed_posts.length > 0 ? (
                  <CardContent>
                    <Fieldset className="grow basis-0">
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-opened`}>Has opened (approximate)</Label>
                      </FieldsetTitle>
                      <Select
                        id={`${uid}-opened`}
                        value={openedPostId}
                        disabled={isPublished}
                        onChange={(event) => setOpenedPostId(event.target.value)}
                        style={openedPostId ? undefined : { color: "var(--color-muted)" }}
                      >
                        <option value="">Select…</option>
                        {context.emailed_posts.map((post) => (
                          <option key={post.external_id} value={post.external_id}>
                            {post.name}
                          </option>
                        ))}
                      </Select>
                      {selectedOpenedPost ? (
                        // Same lg-only caption as "Has not clicked" below, where the sidebar clips the select.
                        <p className="mt-2 hidden text-sm break-words text-muted lg:block">{selectedOpenedPost.name}</p>
                      ) : null}
                    </Fieldset>
                  </CardContent>
                ) : null}
                {audienceType === "customers" && context.emailed_posts.length > 0 ? (
                  <CardContent>
                    <Fieldset className="grow basis-0">
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-not_clicked`}>Has not clicked</Label>
                      </FieldsetTitle>
                      <Select
                        id={`${uid}-not_clicked`}
                        value={notClickedPostId}
                        disabled={isPublished}
                        onChange={(event) => setNotClickedPostId(event.target.value)}
                        // A native select has no placeholder, so the unset option is coloured like the
                        // one the filters above show rather than like a chosen value.
                        style={notClickedPostId ? undefined : { color: "var(--color-muted)" }}
                      >
                        <option value="">Select…</option>
                        {context.emailed_posts.map((post) => (
                          <option key={post.external_id} value={post.external_id}>
                            {post.name}
                          </option>
                        ))}
                      </Select>
                      {selectedEmailedPost ? (
                        // Only where the composer's sidebar is narrow enough to clip the select: at that
                        // width the value cannot be read in full, and the caption is the only place the
                        // seller can confirm which email they are excluding clickers of.
                        <p className="mt-2 hidden text-sm break-words text-muted lg:block">
                          {selectedEmailedPost.name}
                        </p>
                      ) : null}
                    </Fieldset>
                  </CardContent>
                ) : null}
                {audienceType === "customers" ? (
                  <CardContent>
                    <div
                      style={{
                        display: "grid",
                        gap: "var(--spacer-4)",
                        gridTemplateColumns: "repeat(auto-fit, minmax(var(--dynamic-grid), 1fr))",
                      }}
                      className="grow"
                    >
                      <Fieldset state={invalidFields.has("paidMoreThan") ? "danger" : undefined}>
                        <FieldsetTitle>
                          <Label htmlFor={`${uid}-paid_more_than`}>Paid more than</Label>
                        </FieldsetTitle>
                        <PriceInput
                          id={`${uid}-paid_more_than`}
                          ref={paidMoreThanRef}
                          currencyCode={context.currency_type}
                          cents={paidMoreThanCents}
                          disabled={isPublished}
                          onChange={(cents) => {
                            setPaidMoreThanCents(cents);
                            markFieldAsValid("paidMoreThan");
                            markFieldAsValid("paidLessThan");
                          }}
                          placeholder="0"
                        />
                      </Fieldset>
                      <Fieldset state={invalidFields.has("paidLessThan") ? "danger" : undefined}>
                        <FieldsetTitle>
                          <Label htmlFor={`${uid}-paid_less_than`}>Paid less than</Label>
                        </FieldsetTitle>
                        <PriceInput
                          id={`${uid}-paid_less_than`}
                          currencyCode={context.currency_type}
                          cents={paidLessThanCents}
                          disabled={isPublished}
                          onChange={(cents) => {
                            setPaidLessThanCents(cents);
                            markFieldAsValid("paidMoreThan");
                            markFieldAsValid("paidLessThan");
                          }}
                          placeholder="∞"
                        />
                      </Fieldset>
                    </div>
                  </CardContent>
                ) : null}
                {hasAudience ? (
                  <CardContent>
                    <div
                      style={{
                        display: "grid",
                        gap: "var(--spacer-4)",
                        gridTemplateColumns: "repeat(auto-fit, minmax(var(--dynamic-grid), 1fr))",
                      }}
                      className="grow"
                    >
                      <Fieldset state={invalidFields.has("afterDate") ? "danger" : undefined}>
                        <FieldsetTitle>
                          <Label htmlFor={`${uid}-after_date`}>After</Label>
                        </FieldsetTitle>
                        <Input
                          type="date"
                          id={`${uid}-after_date`}
                          ref={afterDateRef}
                          value={afterDate}
                          disabled={isPublished}
                          onChange={(event) => {
                            setAfterDate(event.target.value);
                            markFieldAsValid("afterDate");
                            markFieldAsValid("beforeDate");
                          }}
                        />
                        <FieldsetDescription>00:00 {context.timezone}</FieldsetDescription>
                      </Fieldset>
                      <Fieldset state={invalidFields.has("beforeDate") ? "danger" : undefined}>
                        <FieldsetTitle>
                          <Label htmlFor={`${uid}-before_date`}>Before</Label>
                        </FieldsetTitle>
                        <Input
                          type="date"
                          id={`${uid}-before_date`}
                          value={beforeDate}
                          disabled={isPublished}
                          onChange={(event) => {
                            setBeforeDate(event.target.value);
                            markFieldAsValid("beforeDate");
                            markFieldAsValid("afterDate");
                          }}
                        />
                        <FieldsetDescription>11:59 {context.timezone}</FieldsetDescription>
                      </Fieldset>
                    </div>
                  </CardContent>
                ) : null}
                {audienceType === "everyone" || audienceType === "followers" ? (
                  <CardContent>
                    <Fieldset>
                      <FieldsetTitle>
                        <Label htmlFor={`${uid}-not_purchased_since`}>Exclude customers who purchased since</Label>
                      </FieldsetTitle>
                      <Input
                        type="date"
                        id={`${uid}-not_purchased_since`}
                        value={notPurchasedSince}
                        disabled={isPublished}
                        onChange={(event) => setNotPurchasedSince(event.target.value)}
                      />
                      <FieldsetDescription>00:00 {context.timezone}</FieldsetDescription>
                    </Fieldset>
                  </CardContent>
                ) : null}
                {audienceType === "customers" ? (
                  <CardContent>
                    <div
                      style={{
                        display: "grid",
                        gap: "var(--spacer-4)",
                        gridTemplateColumns: "repeat(auto-fit, minmax(var(--dynamic-grid), 1fr))",
                      }}
                      className="grow"
                    >
                      <Fieldset>
                        <FieldsetTitle>
                          <Label htmlFor={`${uid}-from_country`}>From</Label>
                        </FieldsetTitle>
                        <Select
                          id={`${uid}-from_country`}
                          value={fromCountry}
                          disabled={isPublished}
                          onChange={(event) => setFromCountry(event.target.value)}
                        >
                          <option value="">Anywhere</option>
                          {context.countries.map((country) => (
                            <option key={country} value={country}>
                              {country}
                            </option>
                          ))}
                        </Select>
                      </Fieldset>
                      <Fieldset>
                        <FieldsetTitle>
                          <Label htmlFor={`${uid}-minimum_license_uses`}>Minimum license uses</Label>
                        </FieldsetTitle>
                        <Input
                          id={`${uid}-minimum_license_uses`}
                          type="number"
                          min={1}
                          step={1}
                          value={minimumLicenseUses ?? ""}
                          disabled={isPublished}
                          onChange={(event) => {
                            const parsed = Number.parseInt(event.target.value, 10);
                            setMinimumLicenseUses(Number.isNaN(parsed) || parsed <= 0 ? null : parsed);
                          }}
                          placeholder="1"
                        />
                      </Fieldset>
                    </div>
                  </CardContent>
                ) : null}
                {audienceType === "customers" ? (
                  <CardContent>
                    <Fieldset className="grow basis-0" role="group">
                      <Label htmlFor={`${uid}-active_customers_only`} className="w-full">
                        Active customers only
                        <Checkbox
                          wrapperClassName="ml-auto"
                          id={`${uid}-active_customers_only`}
                          checked={activeCustomersOnly}
                          disabled={isPublished}
                          onChange={(event) => setActiveCustomersOnly(event.target.checked)}
                        />
                      </Label>
                    </Fieldset>
                  </CardContent>
                ) : null}
                <CardContent>
                  <Fieldset className="grow basis-0" role="group">
                    <FieldsetTitle>Engagement</FieldsetTitle>
                    <Label htmlFor={`${uid}-allow_comments`} className="w-full">
                      Allow comments
                      <Checkbox
                        wrapperClassName="ml-auto"
                        id={`${uid}-allow_comments`}
                        checked={allowComments}
                        onChange={(event) => setAllowComments(event.target.checked)}
                      />
                    </Label>
                  </Fieldset>
                </CardContent>
              </>
            )}
          </Card>
          <S3UploadConfigProvider value={s3UploadConfig}>
            <EvaporateUploaderProvider value={evaporateUploader}>
              <div className="grid gap-6">
                <Fieldset state={invalidFields.has("title") ? "danger" : undefined}>
                  <Input
                    ref={titleRef}
                    type="text"
                    placeholder="Title"
                    maxLength={255}
                    value={form.data.installment.name}
                    onChange={(e) => {
                      form.setData("installment.name", e.target.value);
                      markFieldAsValid("title");
                    }}
                  />
                </Fieldset>
                {isPublished ? (
                  <Fieldset state={invalidFields.has("publishDate") ? "danger" : undefined}>
                    <Input
                      ref={publishDateRef}
                      type="date"
                      placeholder="Publish date"
                      id={`${uid}-publish_date`}
                      value={publishDate}
                      onChange={(event) => {
                        setPublishDate(event.target.value);
                        markFieldAsValid("publishDate");
                      }}
                      max={toISODateString(new Date())}
                    />
                  </Fieldset>
                ) : null}
                <ImageUploadSettingsContext.Provider value={imageSettings}>
                  <RichTextEditor
                    className="textarea block w-full rounded border border-border bg-background px-4 py-3 text-foreground placeholder:text-muted focus-within:outline-2 focus-within:outline-offset-0 focus-within:outline-accent"
                    ariaLabel="Email message"
                    placeholder="Write a personalized message..."
                    initialValue={initialMessageValue}
                    onChange={handleMessageChange}
                    onCreate={setMessageEditor}
                    extensions={[UpsellCard]}
                  />
                </ImageUploadSettingsContext.Provider>
                <FilesProvider value={files}>
                  <FilesDispatchProvider value={filesDispatch}>
                    <EmailAttachments emailId={uid} isStreamOnly={isStreamOnly} setIsStreamOnly={setIsStreamOnly} />
                  </FilesDispatchProvider>
                </FilesProvider>
              </div>
            </EvaporateUploaderProvider>
          </S3UploadConfigProvider>
        </div>
      </section>
    </div>
  );
};
