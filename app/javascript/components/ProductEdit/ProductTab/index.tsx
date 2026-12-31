import { Sparkle } from "@boxicons/react";
import { parseISO } from "date-fns";
import * as React from "react";

import { COFFEE_CUSTOM_BUTTON_TEXT_OPTIONS, CUSTOM_BUTTON_TEXT_OPTIONS } from "$app/parsers/product";
import { currencyCodeList } from "$app/utils/currency";
import { formatDate } from "$app/utils/date";
import { recurrenceIds, recurrenceLabels } from "$app/utils/recurringPricing";

import { CopyToClipboard } from "$app/components/CopyToClipboard";
import { useCurrentSeller } from "$app/components/CurrentSeller";
import CustomDomain from "$app/components/CustomDomain";
import { Layout, useProductUrl } from "$app/components/ProductEdit/Layout";
import { ProductPreview } from "$app/components/ProductEdit/ProductPreview";
import { AttributesEditor } from "$app/components/ProductEdit/ProductTab/AttributesEditor";
import { AvailabilityEditor } from "$app/components/ProductEdit/ProductTab/AvailabilityEditor";
import { BundleConversionNotice } from "$app/components/ProductEdit/ProductTab/BundleConversionNotice";
import { CallLimitationsEditor } from "$app/components/ProductEdit/ProductTab/CallLimitationsEditor";
import { CancellationDiscountSelector } from "$app/components/ProductEdit/ProductTab/CancellationDiscountSelector";
import { CircleIntegrationEditor } from "$app/components/ProductEdit/ProductTab/CircleIntegrationEditor";
import { CoverEditor } from "$app/components/ProductEdit/ProductTab/CoverEditor";
import { CustomButtonTextOptionInput } from "$app/components/ProductEdit/ProductTab/CustomButtonTextOptionInput";
import { CustomPermalinkInput } from "$app/components/ProductEdit/ProductTab/CustomPermalinkInput";
import { CustomSummaryInput } from "$app/components/ProductEdit/ProductTab/CustomSummaryInput";
import { DefaultDiscountCodeSelector } from "$app/components/ProductEdit/ProductTab/DefaultDiscountCodeSelector";
import { DescriptionEditor, useImageUpload } from "$app/components/ProductEdit/ProductTab/DescriptionEditor";
import { DiscordIntegrationEditor } from "$app/components/ProductEdit/ProductTab/DiscordIntegrationEditor";
import { DurationEditor } from "$app/components/ProductEdit/ProductTab/DurationEditor";
import { DurationsEditor } from "$app/components/ProductEdit/ProductTab/DurationsEditor";
import { EmptyVersionsNotice } from "$app/components/ProductEdit/ProductTab/EmptyVersionsNotice";
import { FreeTrialSelector } from "$app/components/ProductEdit/ProductTab/FreeTrialSelector";
import { GoogleCalendarIntegrationEditor } from "$app/components/ProductEdit/ProductTab/GoogleCalendarIntegrationEditor";
import { LayoutEditor } from "$app/components/ProductEdit/ProductTab/LayoutEditor";
import { MaxPurchaseCountToggle } from "$app/components/ProductEdit/ProductTab/MaxPurchaseCountToggle";
import { PriceCheckerCard } from "$app/components/ProductEdit/ProductTab/PriceChecker";
import { PriceEditor } from "$app/components/ProductEdit/ProductTab/PriceEditor";
import { ShippingDestinationsEditor } from "$app/components/ProductEdit/ProductTab/ShippingDestinationsEditor";
import { SoldWithToggle } from "$app/components/ProductEdit/ProductTab/SoldWithToggle";
import { SuggestedAmountsEditor } from "$app/components/ProductEdit/ProductTab/SuggestedAmountsEditor";
import { ThumbnailEditor } from "$app/components/ProductEdit/ProductTab/ThumbnailEditor";
import { TiersEditor } from "$app/components/ProductEdit/ProductTab/TiersEditor";
import { VersionsEditor } from "$app/components/ProductEdit/ProductTab/VersionsEditor";
import { WaitlistFormEmbed } from "$app/components/ProductEdit/ProductTab/WaitlistFormEmbed";
import { WeeklyAvailabilityEditor } from "$app/components/ProductEdit/ProductTab/WeeklyAvailabilityEditor";
import { RefundPolicySelector } from "$app/components/ProductEdit/RefundPolicy";
import { hasPaidVariantPricing, useProductEditContext } from "$app/components/ProductEdit/state";
import { ToggleSettingRow } from "$app/components/SettingRow";
import { TypeSafeOptionSelect } from "$app/components/TypeSafeOptionSelect";
import { Alert } from "$app/components/ui/Alert";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { LinkButton } from "$app/components/ui/LinkButton";
import { Switch } from "$app/components/ui/Switch";
import { Textarea } from "$app/components/ui/Textarea";

export const ProductTab = () => {
  const uid = React.useId();
  const currentSeller = useCurrentSeller();

  const {
    id,
    product,
    updateProduct,
    uniquePermalink,
    thumbnail,
    setThumbnail,
    refundPolicies,
    currencyType,
    setCurrencyType,
    isPhysical,
    customDomainVerificationStatus,
    seller_refund_policy_enabled,
    cancellationDiscountsEnabled,
    priceCheckerEnabled,
    descriptionImageGalleryEnabled,
    aiGenerated,
    customAttributeNameSuggestions,
    seller,
    savedWaitlistEnabled,
    customHtmlPagesEnabled,
    canSetPrintedEditions,
    soldWith,
  } = useProductEditContext();
  const hasPrintedEdition =
    canSetPrintedEditions === true &&
    product.variants.some((variant) => "is_printed_edition" in variant && variant.is_printed_edition);
  // A custom HTML page replaces the product page, so a layout would change nothing.
  const hasLandingPage = customHtmlPagesEnabled && !!product.custom_html?.trim();
  const [initialProduct] = React.useState(product);

  const [showAiNotification, setShowAiNotification] = React.useState(aiGenerated);

  const { isUploading, setImagesUploading } = useImageUpload();

  const [showRefundPolicyPreview, setShowRefundPolicyPreview] = React.useState(false);

  const isCoffee = product.native_type === "coffee";

  const url = useProductUrl();

  if (!currentSeller) return null;

  return (
    <Layout preview={<ProductPreview showRefundPolicyModal={showRefundPolicyPreview} />} isLoading={isUploading}>
      <div className="squished">
        <form>
          <section className="grid gap-8 p-4! md:p-8! mobile-app:gap-4">
            {showAiNotification ? (
              <Alert role="status" variant="accent">
                <div className="flex items-center gap-4">
                  <Sparkle className="size-5 text-lg" />
                  <div className="flex-1">
                    <strong>Your AI product is ready!</strong> Take a moment to check out the product and content tabs.
                    Tweak things and make it your own—this is your time to shine!
                  </div>
                  <LinkButton className="self-center" onClick={() => setShowAiNotification(false)}>
                    close
                  </LinkButton>
                </div>
              </Alert>
            ) : null}
            <BundleConversionNotice />
            <Fieldset>
              <Label htmlFor={`${uid}-name`}>{isCoffee ? "Header" : "Name"}</Label>
              <Input
                id={`${uid}-name`}
                type="text"
                dir="auto"
                value={product.name}
                aria-describedby={`${uid}-name-description`}
                onChange={(evt) => updateProduct({ name: evt.target.value })}
              />
              <FieldsetDescription id={`${uid}-name-description`}>
                Shown as the title at the top of your product page.
              </FieldsetDescription>
            </Fieldset>
            {isCoffee ? (
              <>
                <Fieldset>
                  <Label htmlFor={`${uid}-body`}>Body</Label>
                  <Textarea
                    id={`${uid}-body`}
                    value={product.description}
                    placeholder="Add a short inspiring message"
                    onChange={(evt) => updateProduct({ description: evt.target.value, description_changed: true })}
                  />
                </Fieldset>
                <Fieldset>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-url`}>URL</Label>
                    <CopyToClipboard text={url}>
                      <LinkButton className="font-normal">Copy URL</LinkButton>
                    </CopyToClipboard>
                  </FieldsetTitle>
                  <Input id={`${uid}-url`} type="text" value={url} disabled />
                </Fieldset>
              </>
            ) : (
              <>
                <DescriptionEditor
                  id={id}
                  initialDescription={initialProduct.description}
                  onChange={(description) => updateProduct({ description, description_changed: true })}
                  setImagesUploading={setImagesUploading}
                  publicFiles={product.public_files}
                  updatePublicFiles={(updater) => updateProduct((product) => updater(product.public_files))}
                  imageGalleryEnabled={descriptionImageGalleryEnabled ?? false}
                />
                <CustomPermalinkInput
                  value={product.custom_permalink}
                  onChange={(value) => updateProduct({ custom_permalink: value })}
                  uniquePermalink={uniquePermalink}
                  url={url}
                />
              </>
            )}
          </section>
          {isCoffee ? (
            <>
              <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
                <h2 className="mobile-app:-mb-2">Pricing</h2>
                <SuggestedAmountsEditor
                  versions={product.variants}
                  onChange={(variants) => updateProduct({ variants })}
                />
              </section>
              <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
                <h2 className="mobile-app:-mb-2">Settings</h2>
                <CustomButtonTextOptionInput
                  value={product.custom_button_text_option}
                  onChange={(value) => updateProduct({ custom_button_text_option: value })}
                  options={COFFEE_CUSTOM_BUTTON_TEXT_OPTIONS}
                />
              </section>
            </>
          ) : (
            <>
              <CoverEditor
                covers={product.covers}
                setCovers={(covers) => updateProduct({ covers })}
                permalink={uniquePermalink}
              />
              <ThumbnailEditor
                covers={product.covers}
                thumbnail={thumbnail}
                setThumbnail={setThumbnail}
                permalink={uniquePermalink}
                nativeType={product.native_type}
              />
              {product.product_layout && !hasLandingPage ? (
                <LayoutEditor
                  value={product.product_layout}
                  onChange={(product_layout) => updateProduct({ product_layout })}
                  hasCovers={product.covers.length > 0}
                />
              ) : null}
              <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
                <h2 className="mobile-app:-mb-2">Product info</h2>
                {product.native_type !== "membership" ? (
                  <CustomButtonTextOptionInput
                    value={product.custom_button_text_option}
                    onChange={(value) => updateProduct({ custom_button_text_option: value })}
                    options={CUSTOM_BUTTON_TEXT_OPTIONS}
                  />
                ) : null}
                <CustomSummaryInput
                  value={product.custom_summary}
                  onChange={(value) => updateProduct({ custom_summary: value })}
                />
                <AttributesEditor
                  customAttributes={product.custom_attributes}
                  setCustomAttributes={(custom_attributes) => updateProduct({ custom_attributes })}
                  fileAttributes={product.file_attributes}
                  setFileAttributes={(file_attributes) => updateProduct({ file_attributes })}
                  nameSuggestions={customAttributeNameSuggestions}
                />
                {/* Server-recorded on first publish; sellers cite this date in copyright filings. */}
                {product.first_published_at ? (
                  <p className="text-muted">
                    First published {formatDate(parseISO(product.first_published_at), { dateStyle: "long" })}
                  </p>
                ) : null}
              </section>
              <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
                <h2 className="mobile-app:-mb-2">Integrations</h2>
                <Fieldset className="mobile-app:gap-4">
                  <ToggleSettingRow
                    label="Invite your customers to your Gumroad community chat"
                    value={product.community_chat_enabled}
                    onChange={(newValue) => updateProduct({ community_chat_enabled: newValue })}
                    help={{
                      label: "Learn more",
                      url: "/help/article/347-gumroad-community",
                    }}
                  />
                  <CircleIntegrationEditor
                    integration={product.integrations.circle}
                    onChange={(newIntegration) =>
                      updateProduct({
                        integrations: {
                          ...product.integrations,
                          circle: newIntegration,
                        },
                      })
                    }
                  />
                  <DiscordIntegrationEditor
                    integration={product.integrations.discord}
                    onChange={(newIntegration) =>
                      updateProduct({
                        integrations: {
                          ...product.integrations,
                          discord: newIntegration,
                        },
                      })
                    }
                  />
                  {product.native_type === "call" ? (
                    <GoogleCalendarIntegrationEditor
                      integration={product.integrations.google_calendar}
                      onChange={(newIntegration) =>
                        updateProduct({
                          integrations: {
                            ...product.integrations,
                            google_calendar: newIntegration,
                          },
                        })
                      }
                    />
                  ) : null}
                </Fieldset>
              </section>
              {product.native_type === "membership" ? (
                <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
                  <h2 className="mobile-app:-mb-2">Tiers</h2>
                  <TiersEditor tiers={product.variants} onChange={(variants) => updateProduct({ variants })} />
                  <DefaultDiscountCodeSelector
                    uniquePermalink={uniquePermalink}
                    selectedOfferCode={product.default_offer_code}
                    onChange={(offerCode) =>
                      updateProduct({
                        default_offer_code_id: offerCode ? offerCode.id : null,
                        default_offer_code: offerCode,
                      })
                    }
                  />
                </section>
              ) : (
                <>
                  <section className="flex flex-col gap-8 border-t border-border p-4 md:p-8 xl:flex-row xl:items-start mobile-app:gap-y-4">
                    <div className="grid gap-4 xl:flex-1">
                      <h2 className="mobile-app:-mb-2">Pricing</h2>
                      <PriceEditor
                        priceCents={product.price_cents}
                        suggestedPriceCents={product.suggested_price_cents}
                        isPWYW={product.customizable_price}
                        setPriceCents={(priceCents) => updateProduct({ price_cents: priceCents })}
                        setSuggestedPriceCents={(suggestedPriceCents) =>
                          updateProduct({ suggested_price_cents: suggestedPriceCents })
                        }
                        currencyCodeSelector={{
                          options: currencyCodeList,
                          onChange: (currencyCode) => {
                            setCurrencyType(currencyCode);
                          },
                        }}
                        setIsPWYW={(isPWYW) => updateProduct({ customizable_price: isPWYW })}
                        currencyType={currencyType}
                        eligibleForInstallmentPlans={product.eligible_for_installment_plans}
                        allowInstallmentPlan={product.allow_installment_plan}
                        numberOfInstallments={product.installment_plan?.number_of_installments ?? null}
                        onAllowInstallmentPlanChange={(allowed) => updateProduct({ allow_installment_plan: allowed })}
                        onNumberOfInstallmentsChange={(value) =>
                          updateProduct({
                            installment_plan: { ...product.installment_plan, number_of_installments: value },
                          })
                        }
                        maxEffectivePriceCents={Math.max(
                          product.price_cents,
                          ...product.variants.map(
                            (v) =>
                              product.price_cents +
                              ("price_difference_cents" in v ? (v.price_difference_cents ?? 0) : 0),
                          ),
                        )}
                        hasPaidVariants={hasPaidVariantPricing(product)}
                      />
                      {product.native_type === "commission" ? (
                        <p
                          style={{
                            marginTop: "var(--spacer-2)",
                            fontSize: "var(--font-size-small)",
                            color: "var(--color-text-secondary)",
                          }}
                        >
                          Commission products use a 50% deposit upfront, 50% upon completion payment split.
                        </p>
                      ) : null}
                    </div>
                    {priceCheckerEnabled && !product.customizable_price && product.native_type !== "bundle" ? (
                      <div className="xl:flex-1">
                        <PriceCheckerCard />
                      </div>
                    ) : null}
                  </section>
                  {product.native_type === "call" ? (
                    <>
                      <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
                        <div className="mobile-app:-mb-2" style={{ display: "flex", justifyContent: "space-between" }}>
                          <h2>Durations</h2>
                          <a
                            href="https://gumroad.com/help/article/70-can-i-sell-services#call"
                            target="_blank"
                            rel="noreferrer"
                          >
                            Learn more
                          </a>
                        </div>
                        <DurationsEditor
                          durations={product.variants}
                          onChange={(variants) => updateProduct({ variants })}
                        />
                      </section>
                      <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
                        <h2 className="mobile-app:-mb-2">Available hours</h2>
                        <WeeklyAvailabilityEditor
                          rules={product.weekly_availability_rules ?? []}
                          closedDates={product.closed_weekly_dates ?? []}
                          onRulesChange={(weekly_availability_rules) => updateProduct({ weekly_availability_rules })}
                          onClosedDatesChange={(closed_weekly_dates) => updateProduct({ closed_weekly_dates })}
                        />
                        <h3>Specific dates</h3>
                        <AvailabilityEditor
                          availabilities={product.availabilities}
                          onChange={(availabilities) => updateProduct({ availabilities })}
                        />
                      </section>
                      {product.call_limitation_info ? (
                        <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
                          <h2 className="mobile-app:-mb-2">Call limitations</h2>
                          <CallLimitationsEditor
                            callLimitations={product.call_limitation_info}
                            onChange={(call_limitation_info) => updateProduct({ call_limitation_info })}
                          />
                        </section>
                      ) : null}
                    </>
                  ) : (
                    <section
                      aria-label="Version editor"
                      className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4"
                    >
                      <div className="mobile-app:-mb-2" style={{ display: "flex", justifyContent: "space-between" }}>
                        <h2>{product.native_type === "physical" ? "Variants" : "Versions"}</h2>
                        <a
                          href="/help/article/126-setting-up-versions-on-a-digital-product"
                          target="_blank"
                          rel="noreferrer"
                        >
                          Learn more
                        </a>
                      </div>
                      <VersionsEditor
                        versions={product.variants}
                        onChange={(variants) => updateProduct({ variants })}
                      />
                      <EmptyVersionsNotice />
                    </section>
                  )}
                </>
              )}
              {isPhysical || hasPrintedEdition ? (
                <ShippingDestinationsEditor
                  printedEdition={!isPhysical}
                  shippingDestinations={product.shipping_destinations}
                  onChange={(shipping_destinations) => updateProduct({ shipping_destinations })}
                  excludedCountryCodes={product.shipping_excluded_country_codes}
                  onExcludedCountryCodesChange={(shipping_excluded_country_codes) =>
                    updateProduct({ shipping_excluded_country_codes })
                  }
                />
              ) : null}
              <section className="grid gap-8 border-t border-border p-4 md:p-8 mobile-app:gap-4">
                <h2 className="mobile-app:-mb-2">Settings</h2>
                <Fieldset className="mobile-app:gap-4">
                  {product.native_type === "membership" ? (
                    <>
                      <FreeTrialSelector />
                      {cancellationDiscountsEnabled ? <CancellationDiscountSelector /> : null}
                      <Switch
                        checked={product.should_include_last_post}
                        onChange={(e) => updateProduct({ should_include_last_post: e.target.checked })}
                        label="New members will be emailed this product's last published post"
                      />
                      <Switch
                        checked={product.should_show_all_posts}
                        onChange={(e) => updateProduct({ should_show_all_posts: e.target.checked })}
                        label="New members will get access to all posts you have published"
                      />
                      <Switch
                        checked={product.block_access_after_membership_cancellation}
                        onChange={(e) =>
                          updateProduct({ block_access_after_membership_cancellation: e.target.checked })
                        }
                        label="Members will lose access when their memberships end"
                      />
                      <DurationEditor />
                    </>
                  ) : null}
                  {product.can_enable_quantity ? (
                    <>
                      <MaxPurchaseCountToggle
                        maxPurchaseCount={product.max_purchase_count}
                        setMaxPurchaseCount={(value) => updateProduct({ max_purchase_count: value })}
                      />
                      <Switch
                        checked={product.quantity_enabled}
                        onChange={(e) => updateProduct({ quantity_enabled: e.target.checked })}
                        label="Allow customers to choose a quantity"
                      />
                    </>
                  ) : null}
                  {product.variants.length > 0 ? (
                    <Switch
                      checked={product.hide_sold_out_variants}
                      onChange={(e) => updateProduct({ hide_sold_out_variants: e.target.checked })}
                      label="Hide sold out versions"
                    />
                  ) : null}
                  {soldWith ? (
                    <SoldWithToggle
                      enabled={product.add_on_only ?? false}
                      onChange={(add_on_only) => updateProduct({ add_on_only })}
                      soldWith={soldWith}
                    />
                  ) : null}
                  {/* A coffee page has no product controls to swap for the form. */}
                  {product.is_published || product.native_type === "coffee" ? null : (
                    <ToggleSettingRow
                      value={product.waitlist_enabled}
                      onChange={(waitlist_enabled) => updateProduct({ waitlist_enabled })}
                      label="Let people join a waitlist on your product page"
                      dropdown={
                        savedWaitlistEnabled ? (
                          <WaitlistFormEmbed sellerId={seller.id} productId={id} />
                        ) : (
                          <p>Save your changes to get a waitlist form for your website.</p>
                        )
                      }
                    />
                  )}
                  <Switch
                    checked={product.should_show_sales_count}
                    onChange={(e) => updateProduct({ should_show_sales_count: e.target.checked })}
                    label={
                      product.native_type === "membership"
                        ? "Publicly show the number of members on your product page"
                        : "Publicly show the number of sales on your product page"
                    }
                  />
                  {product.native_type !== "physical" ? (
                    <Switch
                      checked={product.is_epublication}
                      onChange={(e) => updateProduct({ is_epublication: e.target.checked })}
                      label={
                        <>
                          Mark product as e-publication for VAT purposes{" "}
                          <a href="/help/article/10-dealing-with-vat" target="_blank" rel="noreferrer">
                            Learn more
                          </a>
                        </>
                      }
                    />
                  ) : null}
                  {!seller_refund_policy_enabled ? (
                    <RefundPolicySelector
                      refundPolicy={product.refund_policy}
                      setRefundPolicy={(newValue) => updateProduct({ refund_policy: newValue })}
                      refundPolicies={refundPolicies}
                      isEnabled={product.product_refund_policy_enabled}
                      setIsEnabled={(newValue) => updateProduct({ product_refund_policy_enabled: newValue })}
                      setShowPreview={setShowRefundPolicyPreview}
                    />
                  ) : null}
                  {isPhysical || product.require_shipping ? (
                    <Switch
                      checked={product.require_shipping}
                      onChange={(e) => updateProduct({ require_shipping: e.target.checked })}
                      label="Require shipping information"
                    />
                  ) : null}
                </Fieldset>
                {product.native_type === "membership" ? (
                  <Fieldset>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-subscription-duration`}>Default payment frequency</Label>
                    </FieldsetTitle>
                    <TypeSafeOptionSelect
                      id={`${uid}-subscription-duration`}
                      value={product.subscription_duration || "monthly"}
                      onChange={(subscription_duration) => updateProduct({ subscription_duration })}
                      options={recurrenceIds.map((recurrenceId) => ({
                        id: recurrenceId,
                        label: recurrenceLabels[recurrenceId],
                      }))}
                    />
                  </Fieldset>
                ) : null}
                <CustomDomain
                  verificationStatus={customDomainVerificationStatus}
                  customDomain={product.custom_domain}
                  setCustomDomain={(custom_domain) => updateProduct({ custom_domain })}
                  label="Custom domain"
                  productId={id}
                  includeLearnMoreLink
                />
              </section>
            </>
          )}
        </form>
      </div>
    </Layout>
  );
};
