import { Plus, Trash } from "@boxicons/react";
import { useForm } from "@inertiajs/react";
import * as React from "react";

import { RecommendationType } from "$app/data/recommended_products";
import { CardProduct } from "$app/parsers/product";
import { assertDefined } from "$app/utils/assert";
import { PLACEHOLDER_CARD_PRODUCT, PLACEHOLDER_CART_ITEM } from "$app/utils/cart";

import { Button } from "$app/components/Button";
import { CartItem } from "$app/components/Checkout/cartState";
import {
  type CheckoutDesign,
  type CheckoutDesignOptions,
  checkoutDesignPreview,
} from "$app/components/CheckoutDashboard/checkoutDesign";
import { CheckoutDesignSection } from "$app/components/CheckoutDashboard/CheckoutDesignSection";
import { CheckoutPreview } from "$app/components/CheckoutDashboard/CheckoutPreview";
import { Layout, Page } from "$app/components/CheckoutDashboard/Layout";
import PayPalConnectSection, { PayPalConnect } from "$app/components/CheckoutDashboard/PayPalConnectSection";
import { type FeeInfo } from "$app/components/FeeInfo";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { WithPreviewSidebar } from "$app/components/PreviewSidebar";
import { Select } from "$app/components/Select";
import { showAlert } from "$app/components/server-components/Alert";
import { TypeSafeOptionSelect } from "$app/components/TypeSafeOptionSelect";
import { Card, CardContent } from "$app/components/ui/Card";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { Radio } from "$app/components/ui/Radio";
import { Switch } from "$app/components/ui/Switch";

export type SimpleProduct = { id: string; name: string; archived: boolean };

type CustomField = {
  id: string | null;
  type: "text" | "checkbox" | "terms";
  name: string;
  required: boolean;
  global: boolean;
  collect_per_product: boolean;
  products: string[];
};

type CustomFieldWithKey = CustomField & { key: string };

type FormData = {
  user: {
    display_offer_code_field: boolean;
    recommendation_type: RecommendationType;
    recommend_free_products: boolean | null;
    tipping_enabled: boolean;
    tax_inclusive_pricing_enabled: boolean | null;
    ach_payments_enabled: boolean;
    gifting_disabled: boolean;
    link_disabled: boolean;
    paypal_card_funding_disabled: boolean;
    checkout_design: CheckoutDesign | null;
  };
  custom_fields: CustomFieldWithKey[];
};

let lastKey = 0;

export type FormPageProps = {
  pages: Page[];
  user: {
    display_offer_code_field: boolean;
    recommendation_type: RecommendationType;
    recommend_free_products: boolean | null;
    tipping_enabled: boolean;
    tax_inclusive_pricing_enabled: boolean | null;
    ach_payments_enabled: boolean;
    gifting_disabled: boolean;
    link_disabled: boolean;
    paypal_card_funding_disabled: boolean;
    checkout_design: CheckoutDesign | null;
  };
  checkout_design_options: CheckoutDesignOptions | null;
  cart_item: CartItem | null;
  card_product: CardProduct | null;
  custom_fields: CustomField[];
  products: SimpleProduct[];
  paypal_connect: PayPalConnect;
  connect_account_fee_info: FeeInfo;
};

const FormPage = ({
  pages,
  user: {
    display_offer_code_field,
    recommendation_type,
    recommend_free_products,
    tipping_enabled,
    tax_inclusive_pricing_enabled,
    ach_payments_enabled,
    gifting_disabled,
    link_disabled,
    paypal_card_funding_disabled,
    checkout_design,
  },
  checkout_design_options,
  cart_item,
  card_product,
  custom_fields,
  products,
  paypal_connect,
  connect_account_fee_info,
}: FormPageProps) => {
  const loggedInUser = useLoggedInUser();

  const cartItem = cart_item ?? PLACEHOLDER_CART_ITEM;
  const cardProduct = card_product ?? PLACEHOLDER_CARD_PRODUCT;

  const key = () => (--lastKey).toString();
  const addKey = (field: CustomField): CustomFieldWithKey => ({ ...field, key: field.id ? field.id : key() });
  const uid = React.useId();
  const [invalidFields, setInvalidFields] = React.useState<Set<string>>(() => new Set());

  const form = useForm<FormData>({
    user: {
      display_offer_code_field,
      recommendation_type,
      recommend_free_products,
      tipping_enabled,
      tax_inclusive_pricing_enabled,
      ach_payments_enabled,
      gifting_disabled,
      link_disabled,
      paypal_card_funding_disabled,
      checkout_design,
    },
    custom_fields: custom_fields.map(addKey),
  });

  const customFields = form.data.custom_fields;

  const setCustomFields = (fields: CustomFieldWithKey[]) => form.setData("custom_fields", fields);

  const updateCustomField = (index: number, value: Partial<CustomField>) => {
    const fieldKey = customFields[index]?.key;
    setInvalidFields((prev) => {
      const next = new Set(prev);
      if (fieldKey) {
        if ("name" in value) next.delete(`custom_fields.${fieldKey}.name`);
        if ("products" in value || "global" in value) next.delete(`custom_fields.${fieldKey}.products`);
      }
      return next;
    });

    const newValue = [...customFields];
    newValue[index] = { ...assertDefined(customFields[index], "Invalid index"), ...value };
    setCustomFields(newValue);
  };

  const updateUserData = (update: Partial<FormData["user"]>) => form.setData("user", { ...form.data.user, ...update });

  const submitForm = () => {
    const newInvalidFields = new Set<string>();

    customFields.forEach((field) => {
      if (!field.name) {
        newInvalidFields.add(`custom_fields.${field.key}.name`);
      }
      if (field.type === "terms") {
        try {
          new URL(field.name);
        } catch {
          newInvalidFields.add(`custom_fields.${field.key}.name`);
        }
      }
      if (!field.global && !field.products.length) {
        newInvalidFields.add(`custom_fields.${field.key}.products`);
      }
    });

    setInvalidFields(newInvalidFields);

    if (newInvalidFields.size > 0) {
      showAlert("Please complete all required fields.", "error");
      return;
    }

    form.transform((data) => ({
      user: data.user,
      custom_fields: data.custom_fields.map(({ key, ...field }) => field),
    }));

    form.put(Routes.checkout_form_path(), {
      preserveScroll: true,
      onError: (errors: Record<string, string | string[]>) => {
        const baseError = errors.base;
        const message = (Array.isArray(baseError) ? baseError[0] : baseError) ?? "Failed to save changes";
        showAlert(message, "error");
      },
    });
  };

  const displayOfferCodeField = form.data.user.display_offer_code_field;
  const recommendationType = form.data.user.recommendation_type;
  const recommendFreeProducts = form.data.user.recommend_free_products;
  const tippingEnabled = form.data.user.tipping_enabled;
  const taxInclusivePricingEnabled = form.data.user.tax_inclusive_pricing_enabled;
  const achPaymentsEnabled = form.data.user.ach_payments_enabled;
  const giftingDisabled = form.data.user.gifting_disabled;
  const linkDisabled = form.data.user.link_disabled;
  const paypalCardFundingDisabled = form.data.user.paypal_card_funding_disabled;

  const checkoutDesign = form.data.user.checkout_design;

  const productOptions = React.useMemo(
    () => products.filter((product) => !product.archived).map((product) => ({ id: product.id, label: product.name })),
    [products],
  );

  return (
    <Layout
      currentPage="form"
      pages={pages}
      actions={
        <Button
          color="accent"
          onClick={submitForm}
          disabled={!loggedInUser?.policies.checkout_form.update || form.processing}
        >
          {form.processing ? "Saving changes..." : "Save changes"}
        </Button>
      }
    >
      <WithPreviewSidebar className="flex-1">
        <div>
          {checkoutDesign && checkout_design_options ? (
            <CheckoutDesignSection
              design={checkoutDesign}
              options={checkout_design_options}
              onChange={(checkout_design) => updateUserData({ checkout_design })}
              disabled={!loggedInUser?.policies.checkout_form.update}
            />
          ) : null}
          <section className="space-y-4 border-b border-border p-4 md:p-8">
            <header className="flex items-center justify-between">
              <h2>Custom fields</h2>
              <a href="/help/article/101-designing-your-product-page" target="_blank" rel="noreferrer">
                Learn more
              </a>
            </header>
            <div>Ask your customers for more information at checkout, such as their name or specific instructions.</div>
            {customFields.length > 0 ? (
              <Card>
                {customFields.map((field, i) => (
                  <CardContent key={field.key}>
                    <div className="flex grow flex-col gap-4">
                      <Fieldset>
                        <FieldsetTitle>
                          <Label htmlFor={`${uid}-${field.key}-type`}>Type of field</Label>
                        </FieldsetTitle>
                        <div className="flex gap-2">
                          <TypeSafeOptionSelect
                            id={`${uid}-${field.key}-type`}
                            wrapperClassName="flex-1"
                            value={field.type}
                            onChange={(type) => updateCustomField(i, { type })}
                            options={[
                              { id: "text", label: "Text" },
                              { id: "checkbox", label: "Checkbox" },
                              { id: "terms", label: "Terms" },
                            ]}
                          />
                          <Button
                            size="icon"
                            onClick={() => setCustomFields(customFields.filter((_, index) => index !== i))}
                            color="danger"
                            outline
                            aria-label="Remove"
                          >
                            <Trash className="size-5" />
                          </Button>
                        </div>
                        {field.type !== "terms" ? (
                          <Switch
                            checked={field.required}
                            onChange={(e) => updateCustomField(i, { required: e.target.checked })}
                            label="Required"
                          />
                        ) : null}
                      </Fieldset>
                      <Fieldset state={invalidFields.has(`custom_fields.${field.key}.name`) ? "danger" : undefined}>
                        <FieldsetTitle>
                          <Label htmlFor={`${uid}-${field.key}-name`}>
                            {field.type === "terms" ? "Terms URL" : "Label"}
                          </Label>
                        </FieldsetTitle>
                        <Input
                          id={`${uid}-${field.key}-name`}
                          value={field.name}
                          aria-invalid={invalidFields.has(`custom_fields.${field.key}.name`)}
                          onChange={(e) => updateCustomField(i, { name: e.target.value })}
                        />
                      </Fieldset>
                      <Fieldset state={invalidFields.has(`custom_fields.${field.key}.products`) ? "danger" : undefined}>
                        <FieldsetTitle>
                          <Label htmlFor={`${uid}-${field.key}-products`}>Products</Label>
                        </FieldsetTitle>
                        <Select
                          inputId={`${uid}-${field.key}-products`}
                          instanceId={`${uid}-${field.key}-products`}
                          options={productOptions}
                          value={products
                            .filter((product) => field.global || field.products.includes(product.id))
                            .map((product) => ({ id: product.id, label: product.name }))}
                          aria-invalid={invalidFields.has(`custom_fields.${field.key}.products`)}
                          isMulti
                          isClearable
                          onChange={(items) =>
                            updateCustomField(i, { global: false, products: items.map(({ id }) => id) })
                          }
                        />
                        <Label>
                          <Checkbox
                            checked={field.global}
                            onChange={(e) =>
                              updateCustomField(
                                i,
                                e.target.checked
                                  ? { global: true, products: products.map(({ id }) => id) }
                                  : { global: false },
                              )
                            }
                          />{" "}
                          All products
                        </Label>
                        {field.global || field.products.length > 1 ? (
                          <Label>
                            <Checkbox
                              checked={field.collect_per_product}
                              onChange={(e) => updateCustomField(i, { collect_per_product: e.target.checked })}
                            />{" "}
                            Collect separately for each product on checkout
                          </Label>
                        ) : null}
                      </Fieldset>
                    </div>
                  </CardContent>
                ))}
              </Card>
            ) : null}
            <div>
              <Button
                color="primary"
                onClick={() =>
                  setCustomFields([
                    ...customFields,
                    {
                      id: null,
                      products: [],
                      name: "",
                      required: false,
                      type: "text",
                      global: false,
                      collect_per_product: false,
                      key: key(),
                    },
                  ])
                }
              >
                <Plus className="size-5" />
                Add custom field
              </Button>
            </div>
          </section>
          <section className="space-y-4 border-b border-border p-4 md:p-8">
            <header className="flex items-center justify-between">
              <h2>Discounts</h2>
              <a href="/help/article/128-discount-codes" target="_blank" rel="noreferrer">
                Learn more
              </a>
            </header>
            <Fieldset>
              <FieldsetTitle>Add discount code field to purchase form</FieldsetTitle>
              <Label>
                <Radio
                  checked={displayOfferCodeField}
                  name={`${uid}-display_offer_code_field`}
                  onChange={(evt) => updateUserData({ display_offer_code_field: evt.target.checked })}
                  disabled={!loggedInUser?.policies.checkout_form.update}
                />
                Only if a discount is available
              </Label>
              <Label>
                <Radio
                  checked={!displayOfferCodeField}
                  name={`${uid}-display_offer_code_field`}
                  onChange={(evt) => updateUserData({ display_offer_code_field: !evt.target.checked })}
                  disabled={!loggedInUser?.policies.checkout_form.update}
                />
                Never
              </Label>
            </Fieldset>
          </section>
          <section className="space-y-4 border-b border-border p-4 md:p-8">
            <header className="flex items-center justify-between">
              <h2>More like this recommendations</h2>
              <a href="/help/article/334-more-like-this" target="_blank" rel="noreferrer">
                Learn more
              </a>
            </header>
            <Fieldset>
              <FieldsetTitle>Product recommendations during checkout</FieldsetTitle>
              <Label>
                <Radio
                  checked={recommendationType === "no_recommendations"}
                  name={`${uid}-recommendation_type`}
                  onChange={(evt) => {
                    if (evt.target.checked) updateUserData({ recommendation_type: "no_recommendations" });
                  }}
                />
                Don't recommend any products
              </Label>
              <Label>
                <Radio
                  checked={recommendationType === "own_products"}
                  name={`${uid}-recommendation_type`}
                  onChange={(evt) => {
                    if (evt.target.checked) updateUserData({ recommendation_type: "own_products" });
                  }}
                />
                Recommend my products
              </Label>
              <Label>
                <Radio
                  checked={recommendationType === "directly_affiliated_products"}
                  name={`${uid}-recommendation_type`}
                  onChange={(evt) => {
                    if (evt.target.checked) updateUserData({ recommendation_type: "directly_affiliated_products" });
                  }}
                />
                <span>Recommend my products and products I'm an affiliate of</span>
              </Label>
              <Label>
                <Radio
                  checked={recommendationType === "gumroad_affiliates_products"}
                  name={`${uid}-recommendation_type`}
                  onChange={(evt) => {
                    if (evt.target.checked) updateUserData({ recommendation_type: "gumroad_affiliates_products" });
                  }}
                />
                <span>
                  Recommend all products and earn a commission with{" "}
                  <a href="/help/article/249-affiliate-faq" target="_blank" rel="noreferrer">
                    Gumroad Affiliates
                  </a>
                </span>
              </Label>
            </Fieldset>
            {recommendFreeProducts !== null && recommendationType !== "no_recommendations" ? (
              <div className="space-y-2">
                <Switch
                  checked={recommendFreeProducts}
                  onChange={(e) => updateUserData({ recommend_free_products: e.target.checked })}
                  label="Rank my free products alongside paid ones"
                />
                <p className="text-muted">
                  When off, your free products, including those discounted to $0, only fill spots that paid products
                  leave empty.
                </p>
              </div>
            ) : null}
          </section>
          <section className="space-y-4 border-b border-border p-4 md:p-8">
            <header className="flex items-center justify-between">
              <h2>Tipping</h2>
              <a href="/help/article/345-tipping" target="_blank" rel="noreferrer">
                Learn more
              </a>
            </header>
            <Switch
              checked={tippingEnabled}
              onChange={(e) => updateUserData({ tipping_enabled: e.target.checked })}
              label="Allow customers to add tips to their orders"
            />
          </section>
          <section className="space-y-4 border-b border-border p-4 md:p-8">
            <header>
              <h2>Gifting</h2>
            </header>
            <Switch
              checked={!giftingDisabled}
              onChange={(e) => updateUserData({ gifting_disabled: !e.target.checked })}
              label="Allow customers to purchase your products as gifts"
            />
          </section>
          {taxInclusivePricingEnabled !== null ? (
            <section className="space-y-4 border-b border-border p-4 md:p-8">
              <header className="flex items-center justify-between">
                <h2>Taxes</h2>
                <a
                  href="/help/article/121-sales-tax-on-gumroad#include-tax-in-your-prices"
                  target="_blank"
                  rel="noreferrer"
                >
                  Learn more
                </a>
              </header>
              <div className="space-y-2">
                <Switch
                  checked={taxInclusivePricingEnabled}
                  onChange={(e) => updateUserData({ tax_inclusive_pricing_enabled: e.target.checked })}
                  label="Include tax in my prices"
                />
                <p className="text-muted">
                  When this is on, customers outside the US and Canada pay exactly the price you set. VAT or GST comes
                  out of that price, so you earn less on those sales.
                </p>
              </div>
            </section>
          ) : null}
          <section className="space-y-4 border-b border-border p-4 md:p-8">
            <header>
              <h2>Payment methods</h2>
            </header>
            <div className="space-y-6">
              <div className="space-y-2">
                <Switch
                  checked={achPaymentsEnabled}
                  onChange={(e) => updateUserData({ ach_payments_enabled: e.target.checked })}
                  label="Allow customers to pay by bank account (ACH Direct Debit)"
                />
                <p className="text-muted">
                  Bank account payments take about 4 business days to clear, and customers only receive their purchase
                  once the payment settles. Available to customers in the United States.
                </p>
              </div>
              <div className="space-y-2">
                <Switch
                  checked={!linkDisabled}
                  onChange={(e) => updateUserData({ link_disabled: !e.target.checked })}
                  label="Offer Stripe Link at checkout"
                />
                <p className="text-muted">
                  Link lets customers save their payment details and pay with one click. Turning it off also removes the
                  optional "save my information" section Link renders under the card fields.
                </p>
              </div>
              <div className="space-y-2">
                <Switch
                  checked={!paypalCardFundingDisabled}
                  onChange={(e) => updateUserData({ paypal_card_funding_disabled: !e.target.checked })}
                  label="Show PayPal's debit or credit card button"
                />
                <p className="text-muted">
                  PayPal adds this button next to the PayPal button for customers who would rather pay with a card.
                </p>
              </div>
            </div>
          </section>
          {paypal_connect.show_paypal_connect ? (
            <PayPalConnectSection paypalConnect={paypal_connect} connectAccountFeeInfo={connect_account_fee_info} />
          ) : null}
        </div>
        <CheckoutPreview
          cartItem={{
            ...cartItem,
            product: {
              ...cartItem.product,
              has_offer_codes: displayOfferCodeField,
              custom_fields: customFields.map(({ key, ...field }) => ({ ...field, id: key })),
              has_tipping_enabled: tippingEnabled,
              can_gift: !giftingDisabled,
            },
          }}
          recommendedProduct={
            recommendationType !== "no_recommendations" ? { ...cardProduct, co_purchase: true } : undefined
          }
          stripeLinkEnabled={!linkDisabled}
          design={
            checkoutDesign && checkout_design_options
              ? checkoutDesignPreview(checkoutDesign, checkout_design_options)
              : undefined
          }
        />
      </WithPreviewSidebar>
    </Layout>
  );
};

export default FormPage;
