import { useForm, usePage } from "@inertiajs/react";
import * as React from "react";

import { OtherRefundPolicy } from "$app/data/products/other_refund_policies";
import { Thumbnail } from "$app/data/thumbnails";
import {
  AssetPreview,
  CustomButtonTextOption,
  CUSTOM_BUTTON_TEXT_OPTIONS,
  ProductLayoutName,
  RatingsWithPercentages,
} from "$app/parsers/product";
import { cast } from "$app/utils/cast";
import { CurrencyCode, currencyCodeList, formatPriceCentsWithCurrencySymbol } from "$app/utils/currency";

import { BundleEditLayout, useProductUrl } from "$app/components/BundleEdit/Layout";
import { ProductPreview } from "$app/components/BundleEdit/ProductPreview";
import { RetainedFile, RetainedFilesEditor } from "$app/components/BundleEdit/RetainedFilesEditor";
import { BundleProduct } from "$app/components/BundleEdit/types";
import {
  computeDiscountedPriceCents,
  computeStandaloneTotalCents,
  transitionCustomizablePrice,
} from "$app/components/BundleEdit/utils";
import { useCurrentSeller } from "$app/components/CurrentSeller";
import { NumberInput } from "$app/components/NumberInput";
import { Seller } from "$app/components/Product";
import { Attribute, AttributesEditor } from "$app/components/ProductEdit/ProductTab/AttributesEditor";
import { CoverEditor } from "$app/components/ProductEdit/ProductTab/CoverEditor";
import { CustomButtonTextOptionInput } from "$app/components/ProductEdit/ProductTab/CustomButtonTextOptionInput";
import { CustomPermalinkInput } from "$app/components/ProductEdit/ProductTab/CustomPermalinkInput";
import { CustomSummaryInput } from "$app/components/ProductEdit/ProductTab/CustomSummaryInput";
import { DescriptionEditor, useImageUpload } from "$app/components/ProductEdit/ProductTab/DescriptionEditor";
import { LayoutEditor } from "$app/components/ProductEdit/ProductTab/LayoutEditor";
import { MaxPurchaseCountToggle } from "$app/components/ProductEdit/ProductTab/MaxPurchaseCountToggle";
import { PriceEditor } from "$app/components/ProductEdit/ProductTab/PriceEditor";
import { ThumbnailEditor } from "$app/components/ProductEdit/ProductTab/ThumbnailEditor";
import { RefundPolicy, RefundPolicySelector } from "$app/components/ProductEdit/RefundPolicy";
import { OfferCode, PublicFileWithStatus } from "$app/components/ProductEdit/state";
import { PublishSchedule } from "$app/components/PublishScheduleCard";
import { Fieldset, FieldsetDescription } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { InputGroup } from "$app/components/ui/InputGroup";
import { Label } from "$app/components/ui/Label";
import { Pill } from "$app/components/ui/Pill";
import { Switch } from "$app/components/ui/Switch";

type ProductPageProps = {
  bundle: {
    receipt_tab_enabled?: boolean;
    name: string;
    description: string;
    custom_permalink: string | null;
    covers: AssetPreview[];
    collaborating_user: Seller | null;
    customizable_price: boolean;
    price_cents: number;
    suggested_price_cents: number | null;
    eligible_for_installment_plans: boolean;
    allow_installment_plan: boolean;
    installment_plan: { number_of_installments: number } | null;
    max_purchase_count: number | null;
    quantity_enabled: boolean;
    should_show_sales_count: boolean;
    // Absent when the seller cannot choose a layout.
    product_layout?: ProductLayoutName;
    is_epublication: boolean;
    product_refund_policy_enabled: boolean;
    custom_button_text_option: CustomButtonTextOption | null;
    custom_summary: string | null;
    custom_attributes: Attribute[];
    refund_policy: RefundPolicy;
    display_product_reviews: boolean;
    hide_bundle_product_reviews: boolean;
    public_files: PublicFileWithStatus[];
    retained_files: RetainedFile[];
    // Set when the Content tab has the files instead.
    page_enabled?: boolean;
    is_published: boolean;
    publish_schedule?: PublishSchedule | null;
    can_create_publish_schedule?: boolean;
    products: BundleProduct[];
    default_offer_code: OfferCode | null;
  };
  id: string;
  unique_permalink: string;
  currency_type: CurrencyCode;
  thumbnail: Thumbnail | null;
  sales_count_for_inventory: number;
  ratings: RatingsWithPercentages;
  refund_policies: OtherRefundPolicy[];
  seller_refund_policy_enabled: boolean;
  hide_wishlist_button?: boolean;
  description_image_gallery_enabled?: boolean;
  seller_refund_policy: Pick<RefundPolicy, "title" | "fine_print">;
};

type ProductFormData = {
  name: string;
  description: string;
  custom_permalink: string | null;
  price_cents: number;
  customizable_price: boolean;
  suggested_price_cents: number | null;
  max_purchase_count: number | null;
  quantity_enabled: boolean;
  should_show_sales_count: boolean;
  product_layout: ProductLayoutName | null;
  is_epublication: boolean;
  product_refund_policy_enabled: boolean;
  custom_button_text_option: CustomButtonTextOption | null;
  custom_summary: string | null;
  custom_attributes: Attribute[];
  covers: AssetPreview[];
  refund_policy: RefundPolicy;
  allow_installment_plan: boolean;
  installment_plan: { number_of_installments: number } | null;
  default_offer_code_id: string | null;
  default_offer_code: OfferCode | null;
  price_currency_type: CurrencyCode;
  unpublish?: boolean;
  redirect_to?: string;
};

export default function BundlesProductEdit() {
  const page = usePage();
  const props = cast<ProductPageProps>(page.props);
  const {
    bundle,
    id,
    unique_permalink,
    currency_type,
    thumbnail: initialThumbnail,
    sales_count_for_inventory,
    ratings,
    refund_policies,
    seller_refund_policy_enabled,
    description_image_gallery_enabled,
    hide_wishlist_button,
    seller_refund_policy,
  } = props;

  const uid = React.useId();
  const currentSeller = useCurrentSeller();
  const url = useProductUrl(unique_permalink, bundle.custom_permalink);

  const [thumbnail, setThumbnail] = React.useState(initialThumbnail ?? null);
  const [initialBundle] = React.useState(bundle);
  const [showRefundPolicyPreview, setShowRefundPolicyPreview] = React.useState(false);
  const [publicFiles, setPublicFiles] = React.useState(bundle.public_files);
  const [retainedFiles, setRetainedFiles] = React.useState(bundle.retained_files);
  // Not persisted: applying a discount just computes and sets price_cents, so it does not
  // survive re-opening the editor.
  const [discountPercent, setDiscountPercent] = React.useState<number | null>(null);

  const standaloneTotalCents = computeStandaloneTotalCents(bundle.products);

  const discountPercentError = discountPercent !== null && (discountPercent < 0 || discountPercent > 100);

  const applyDiscountPercent = (value: number | null) => {
    setDiscountPercent(value);
    if (value === null || value < 0 || value > 100) return;
    form.setData((data) => {
      const priceCents = computeDiscountedPriceCents(standaloneTotalCents, value);
      return {
        ...data,
        price_cents: priceCents,
        customizable_price: transitionCustomizablePrice(
          data.price_cents,
          priceCents,
          data.customizable_price,
          priorCustomizablePriceRef.current,
        ),
      };
    });
  };

  const { isUploading, setImagesUploading } = useImageUpload();

  const updatePublicFiles = React.useCallback((updater: (prev: typeof publicFiles) => void) => {
    setPublicFiles((prev) => {
      const next = [...prev];
      updater(next);
      return next;
    });
  }, []);

  const form = useForm<ProductFormData>({
    name: bundle.name,
    description: bundle.description,
    custom_permalink: bundle.custom_permalink,
    price_cents: bundle.price_cents,
    customizable_price: bundle.customizable_price,
    suggested_price_cents: bundle.suggested_price_cents,
    max_purchase_count: bundle.max_purchase_count,
    quantity_enabled: bundle.quantity_enabled,
    should_show_sales_count: bundle.should_show_sales_count,
    product_layout: bundle.product_layout ?? null,
    is_epublication: bundle.is_epublication,
    product_refund_policy_enabled: bundle.product_refund_policy_enabled,
    custom_button_text_option: bundle.custom_button_text_option,
    custom_summary: bundle.custom_summary,
    custom_attributes: bundle.custom_attributes,
    covers: bundle.covers,
    refund_policy: bundle.refund_policy,
    allow_installment_plan: bundle.allow_installment_plan,
    installment_plan: bundle.installment_plan,
    default_offer_code_id: bundle.default_offer_code?.id ?? null,
    default_offer_code: bundle.default_offer_code,
    price_currency_type: currency_type,
  });

  // Tracks customizable_price from the last time price_cents was nonzero, so a temporary $0 dip
  // (which forces PWYW on) doesn't erase a seller's deliberate PWYW choice once the price returns.
  // Seed false when the initial price is already 0: that PWYW is forced by the price, not chosen.
  const priorCustomizablePriceRef = React.useRef(form.data.price_cents === 0 ? false : form.data.customizable_price);
  React.useEffect(() => {
    if (form.data.price_cents !== 0) priorCustomizablePriceRef.current = form.data.customizable_price;
  }, [form.data.price_cents, form.data.customizable_price]);

  // Products keep their own currency, and the total sums raw minor units — summing across
  // currencies would state a total that is simply wrong, and converting is the server's job.
  const canTotalStandalonePrices =
    bundle.products.length > 0 &&
    bundle.products.every(({ currency_code }) => currency_code === form.data.price_currency_type);

  if (!currentSeller) return null;

  const transformProductData = () => ({
    name: form.data.name,
    description: form.data.description,
    custom_permalink: form.data.custom_permalink,
    price_cents: form.data.price_cents,
    customizable_price: form.data.customizable_price,
    suggested_price_cents: form.data.suggested_price_cents,
    max_purchase_count: form.data.max_purchase_count,
    quantity_enabled: form.data.quantity_enabled,
    should_show_sales_count: form.data.should_show_sales_count,
    ...(form.data.product_layout ? { product_layout: form.data.product_layout } : {}),
    is_epublication: form.data.is_epublication,
    product_refund_policy_enabled: form.data.product_refund_policy_enabled,
    seller_refund_policy_enabled,
    custom_button_text_option: form.data.custom_button_text_option,
    custom_summary: form.data.custom_summary,
    custom_attributes: form.data.custom_attributes,
    covers: form.data.covers.map(({ id }) => id),
    refund_policy: form.data.refund_policy,
    installment_plan: form.data.allow_installment_plan ? form.data.installment_plan : undefined,
    default_offer_code_id: form.data.default_offer_code_id,
    price_currency_type: form.data.price_currency_type,
  });

  const submitForm = (additionalData: Record<string, unknown> = {}, options?: { onSuccess?: () => void }) => {
    if (form.processing) return;
    form.transform(() => ({ ...transformProductData(), ...additionalData }));
    form.put(Routes.bundle_product_path(id), {
      preserveScroll: true,
      ...(options?.onSuccess && { onSuccess: options.onSuccess }),
    });
  };

  const handleSave = () => submitForm();
  const handleSaveAndContinue = () => submitForm();
  const handleUnpublish = () => submitForm({ unpublish: true });
  const handlePreview = () => {
    form.transform(() => transformProductData());
    form.put(Routes.bundle_product_path(id), {
      preserveScroll: true,
      onSuccess: () => window.open(url),
    });
  };
  const saveBeforeNavigate = (targetPath: string) => {
    if (!form.isDirty) return false;
    submitForm({ redirect_to: targetPath });
    return true;
  };

  // Build preview bundle from form data
  const previewBundle = {
    ...bundle,
    name: form.data.name,
    description: form.data.description,
    covers: form.data.covers,
    customizable_price: form.data.customizable_price,
    price_cents: form.data.price_cents,
    suggested_price_cents: form.data.suggested_price_cents,
    max_purchase_count: form.data.max_purchase_count,
    quantity_enabled: form.data.quantity_enabled,
    should_show_sales_count: form.data.should_show_sales_count,
    ...(form.data.product_layout ? { product_layout: form.data.product_layout } : {}),
    custom_button_text_option: form.data.custom_button_text_option,
    custom_summary: form.data.custom_summary,
    custom_attributes: form.data.custom_attributes,
    refund_policy: form.data.refund_policy,
    product_refund_policy_enabled: form.data.product_refund_policy_enabled,
    public_files: publicFiles,
  };

  return (
    <BundleEditLayout
      id={id}
      name={form.data.name}
      customPermalink={form.data.custom_permalink}
      uniquePermalink={unique_permalink}
      isPublished={bundle.is_published}
      publishSchedule={bundle.publish_schedule ?? null}
      canCreatePublishSchedule={bundle.can_create_publish_schedule ?? false}
      receiptTabEnabled={bundle.receipt_tab_enabled ?? false}
      publicFiles={publicFiles}
      preview={
        <ProductPreview
          bundle={previewBundle}
          id={id}
          uniquePermalink={unique_permalink}
          currencyType={form.data.price_currency_type}
          salesCountForInventory={sales_count_for_inventory}
          ratings={ratings}
          sellerRefundPolicyEnabled={seller_refund_policy_enabled}
          sellerRefundPolicy={seller_refund_policy}
          hideWishlistButton={hide_wishlist_button ?? false}
          showRefundPolicyModal={showRefundPolicyPreview}
        />
      }
      isLoading={isUploading}
      isProcessing={form.processing}
      {...(bundle.is_published && { onSave: handleSave })}
      {...(bundle.is_published && { onUnpublish: handleUnpublish })}
      {...(!bundle.is_published && { onSaveAndContinue: handleSaveAndContinue })}
      onPreview={handlePreview}
      onBeforeNavigate={saveBeforeNavigate}
    >
      <form>
        <section className="grid gap-8 p-4! md:p-8!">
          <Fieldset>
            <Label htmlFor={`${uid}-name`}>Name</Label>
            <Input
              id={`${uid}-name`}
              type="text"
              value={form.data.name}
              onChange={(evt) => form.setData("name", evt.target.value)}
            />
          </Fieldset>
          <DescriptionEditor
            id={id}
            initialDescription={initialBundle.description}
            onChange={(description) => form.setData("description", description)}
            setImagesUploading={setImagesUploading}
            publicFiles={publicFiles}
            updatePublicFiles={updatePublicFiles}
            imageGalleryEnabled={description_image_gallery_enabled ?? false}
          />
          <CustomPermalinkInput
            value={form.data.custom_permalink}
            onChange={(value) => form.setData("custom_permalink", value)}
            uniquePermalink={unique_permalink}
            url={url}
          />
        </section>
        <section className="grid gap-8 border-t border-border p-4 md:p-8">
          <h2>Pricing</h2>
          {canTotalStandalonePrices ? (
            <Fieldset state={discountPercentError ? "danger" : undefined}>
              <Label htmlFor={`${uid}-discount-percent`}>Discount off standalone prices</Label>
              <InputGroup>
                <NumberInput value={discountPercent} onChange={applyDiscountPercent}>
                  {(inputProps) => (
                    <Input
                      id={`${uid}-discount-percent`}
                      type="text"
                      aria-describedby={`${uid}-discount-percent-description`}
                      aria-invalid={discountPercentError}
                      {...inputProps}
                    />
                  )}
                </NumberInput>
                <Pill className="-mr-2 shrink-0">%</Pill>
              </InputGroup>
              {/* Referenced via aria-describedby, and edits to an already-referenced description
                  are not announced — aria-live carries the recomputed amount to screen readers. */}
              <FieldsetDescription id={`${uid}-discount-percent-description`} aria-live="polite">
                {discountPercentError ? (
                  <>Enter a discount between 0% and 100%. The amount below is unchanged.</>
                ) : discountPercent !== null ? (
                  <>
                    Amount becomes{" "}
                    {formatPriceCentsWithCurrencySymbol(
                      form.data.price_currency_type,
                      computeDiscountedPriceCents(standaloneTotalCents, discountPercent),
                      { symbolFormat: "long" },
                    )}
                    : {discountPercent}% off the{" "}
                    {formatPriceCentsWithCurrencySymbol(form.data.price_currency_type, standaloneTotalCents, {
                      symbolFormat: "long",
                    })}{" "}
                    standalone total. Editing the amount removes the discount.
                  </>
                ) : (
                  <>
                    Your products total{" "}
                    {formatPriceCentsWithCurrencySymbol(form.data.price_currency_type, standaloneTotalCents, {
                      symbolFormat: "long",
                    })}{" "}
                    when sold separately.
                  </>
                )}
              </FieldsetDescription>
            </Fieldset>
          ) : null}
          <PriceEditor
            priceCents={form.data.price_cents}
            suggestedPriceCents={form.data.suggested_price_cents}
            isPWYW={form.data.customizable_price}
            setPriceCents={(priceCents) => {
              setDiscountPercent(null);
              form.setData((data) => ({
                ...data,
                price_cents: priceCents,
                customizable_price: transitionCustomizablePrice(
                  data.price_cents,
                  priceCents,
                  data.customizable_price,
                  priorCustomizablePriceRef.current,
                ),
              }));
            }}
            setSuggestedPriceCents={(suggestedPriceCents) => form.setData("suggested_price_cents", suggestedPriceCents)}
            setIsPWYW={(isPWYW) => form.setData("customizable_price", isPWYW)}
            currencyType={form.data.price_currency_type}
            currencyCodeSelector={{
              options: currencyCodeList,
              onChange: (currencyCode) => {
                // The discount was computed from totals in the previous currency.
                setDiscountPercent(null);
                form.setData("price_currency_type", currencyCode);
              },
            }}
            eligibleForInstallmentPlans={bundle.eligible_for_installment_plans}
            allowInstallmentPlan={form.data.allow_installment_plan}
            numberOfInstallments={form.data.installment_plan?.number_of_installments ?? null}
            onAllowInstallmentPlanChange={(allowed) => form.setData("allow_installment_plan", allowed)}
            onNumberOfInstallmentsChange={(value) =>
              form.setData("installment_plan", { ...form.data.installment_plan, number_of_installments: value })
            }
            defaultOfferCode={{
              uniquePermalink: unique_permalink,
              selected: form.data.default_offer_code,
              onChange: (offerCode) =>
                form.setData((data) => ({
                  ...data,
                  default_offer_code_id: offerCode ? offerCode.id : null,
                  default_offer_code: offerCode,
                })),
            }}
          />
        </section>
        <ThumbnailEditor
          covers={form.data.covers}
          thumbnail={thumbnail}
          setThumbnail={setThumbnail}
          permalink={unique_permalink}
          nativeType="bundle"
        />
        <CoverEditor
          covers={form.data.covers}
          setCovers={(covers) => form.setData("covers", covers)}
          permalink={unique_permalink}
        />
        {form.data.product_layout ? (
          <LayoutEditor
            value={form.data.product_layout}
            onChange={(value) => form.setData("product_layout", value)}
            hasCovers={form.data.covers.length > 0}
          />
        ) : null}
        <section className="grid gap-8 border-t border-border p-4 md:p-8">
          <h2>Product info</h2>
          <CustomButtonTextOptionInput
            value={form.data.custom_button_text_option}
            onChange={(value) => form.setData("custom_button_text_option", value)}
            options={CUSTOM_BUTTON_TEXT_OPTIONS}
          />
          <CustomSummaryInput
            value={form.data.custom_summary}
            onChange={(value) => form.setData("custom_summary", value)}
          />
          <AttributesEditor
            customAttributes={form.data.custom_attributes}
            setCustomAttributes={(custom_attributes) => form.setData("custom_attributes", custom_attributes)}
          />
        </section>
        {bundle.page_enabled ? null : (
          <RetainedFilesEditor
            bundleId={id}
            files={retainedFiles}
            onRemoved={(fileId) => setRetainedFiles((files) => files.filter((file) => file.id !== fileId))}
          />
        )}
        <section className="grid gap-8 border-t border-border p-4 md:p-8">
          <h2>Settings</h2>
          <Fieldset>
            <MaxPurchaseCountToggle
              maxPurchaseCount={form.data.max_purchase_count}
              setMaxPurchaseCount={(value) => form.setData("max_purchase_count", value)}
            />
            <Switch
              checked={form.data.quantity_enabled}
              onChange={(e) => form.setData("quantity_enabled", e.target.checked)}
              label="Allow customers to choose a quantity"
            />
            <Switch
              checked={form.data.should_show_sales_count}
              onChange={(e) => form.setData("should_show_sales_count", e.target.checked)}
              label="Publicly show the number of sales on your product page"
            />
            <Switch
              checked={form.data.is_epublication}
              onChange={(e) => form.setData("is_epublication", e.target.checked)}
              label={
                <>
                  Mark product as e-publication for VAT purposes{" "}
                  <a href="/help/article/10-dealing-with-vat" target="_blank" rel="noreferrer">
                    Learn more
                  </a>
                </>
              }
            />
            {!seller_refund_policy_enabled ? (
              <RefundPolicySelector
                refundPolicy={form.data.refund_policy}
                setRefundPolicy={(newValue) => form.setData("refund_policy", newValue)}
                refundPolicies={refund_policies}
                isEnabled={form.data.product_refund_policy_enabled}
                setIsEnabled={(newValue) => form.setData("product_refund_policy_enabled", newValue)}
                setShowPreview={setShowRefundPolicyPreview}
              />
            ) : null}
          </Fieldset>
        </section>
      </form>
    </BundleEditLayout>
  );
}
