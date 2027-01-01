import { useForm, usePage } from "@inertiajs/react";
import * as React from "react";

import { SettingPage } from "$app/parsers/settings";
import { cast } from "$app/utils/cast";
import { asyncVoid } from "$app/utils/promise";
import { request, assertResponseError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { useDomains } from "$app/components/DomainSettings";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { Modal } from "$app/components/Modal";
import { NumberInput } from "$app/components/NumberInput";
import { showAlert } from "$app/components/server-components/Alert";
import { ToggleSettingRow } from "$app/components/SettingRow";
import { ProductLevelSupportEmailsForm } from "$app/components/Settings/AdvancedPage/ProductLevelSupportEmailsForm";
import { Layout } from "$app/components/Settings/Layout";
import { TagInput } from "$app/components/TagInput";
import { Alert } from "$app/components/ui/Alert";
import { Checkbox } from "$app/components/ui/Checkbox";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { FormSection } from "$app/components/ui/FormSection";
import { Input } from "$app/components/ui/Input";
import { InputGroup } from "$app/components/ui/InputGroup";
import { Label } from "$app/components/ui/Label";
import { LinkButton } from "$app/components/ui/LinkButton";
import { Pill } from "$app/components/ui/Pill";
import { Select } from "$app/components/ui/Select";
import { Switch } from "$app/components/ui/Switch";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "$app/components/ui/Table";
import { Textarea } from "$app/components/ui/Textarea";

type ProductLevelSupportEmail = {
  email: string;
  product_ids: string[];
};

type MainPageProps = {
  is_mobile_app_web_view?: boolean;
  settings_pages: SettingPage[];
  is_form_disabled: boolean;
  invalidate_active_sessions: boolean;
  ios_app_store_url: string;
  android_app_store_url: string;
  timezones: { name: string; offset: string }[];
  currencies: { name: string; code: string }[];
  user: {
    email: string | null;
    username: string;
    support_email: string | null;
    locale: string;
    timezone: string;
    currency_type: string;
    has_unconfirmed_email: boolean;
    compliance_country: string | null;
    purchasing_power_parity_enabled: boolean;
    purchasing_power_parity_limit: number | null;
    purchasing_power_parity_payment_verification_disabled: boolean;
    products: { id: string; name: string }[];
    purchasing_power_parity_excluded_product_ids: string[];
    enable_payment_email: boolean;
    enable_payment_push_notification: boolean;
    enable_recurring_subscription_charge_email: boolean;
    enable_recurring_subscription_charge_push_notification: boolean;
    enable_free_downloads_email: boolean;
    enable_free_downloads_push_notification: boolean;
    announcement_notification_enabled: boolean;
    feature_announcements: { subscribed: boolean; version: number };
    disable_comments_email: boolean;
    disable_reviews_email: boolean;
    disable_review_reminders: boolean;
    review_reminder_message: string;
    disable_buyer_refund_requests: boolean;
    hide_gumroad_app_links: boolean;
    show_nsfw_products: boolean;
    disable_affiliate_requests: boolean;
    seller_refund_policy: {
      editable: boolean;
      refund_policy_enforced: boolean;
      allowed_refund_periods_in_days: { key: number; value: string }[];
      max_refund_period_in_days: number;
      fine_print_enabled: boolean;
      fine_print: string | null;
    };
    product_level_support_emails: ProductLevelSupportEmail[];
  };
};

export default function MainPage() {
  const props = cast<MainPageProps>(usePage().props);
  const isMobileAppWebView = Boolean(props.is_mobile_app_web_view);
  const uid = React.useId();
  const { rootDomain, scheme } = useDomains();
  const loggedInUser = useLoggedInUser();

  const form = useForm({
    user: {
      ...props.user,
      email: props.user.email ?? "",
      support_email: props.user.support_email ?? "",
      tax_id: null,
      purchasing_power_parity_excluded_product_ids: props.user.purchasing_power_parity_excluded_product_ids,
      product_level_support_emails: props.user.product_level_support_emails,
    },
  });

  // Kept outside the form so a save that finds a newer server version (an unsubscribe link used
  // after this page loaded) shows the server's value instead of resubmitting the stale one.
  const [featureAnnouncements, setFeatureAnnouncements] = React.useState(props.user.feature_announcements);
  if (featureAnnouncements.version !== props.user.feature_announcements.version) {
    setFeatureAnnouncements(props.user.feature_announcements);
  }

  const isFormDisabled = props.is_form_disabled || form.processing;
  const canUpdateUsername = Boolean(loggedInUser?.policies.settings_main_user.update_username) && !isFormDisabled;

  const updateUserSettings = (settings: Partial<typeof form.data.user>) =>
    form.setData("user", { ...form.data.user, ...settings });
  const handleProductLevelSupportEmailsChange = (emails: ProductLevelSupportEmail[]) =>
    updateUserSettings({ product_level_support_emails: emails });

  const [resentConfirmationEmail, setResentConfirmationEmail] = React.useState(false);
  const formRef = React.useRef<HTMLFormElement>(null);

  const resendConfirmationEmailForm = useForm({});

  const resendConfirmationEmail = () => {
    resendConfirmationEmailForm.post(Routes.resend_confirmation_email_settings_main_path(), {
      onSuccess: () => {
        setResentConfirmationEmail(true);
      },
    });
  };

  const onSave = () => {
    if (props.is_form_disabled) return;
    if (!formRef.current?.reportValidity()) return;

    form.transform(({ user: { feature_announcements: _, ...user } }) => ({
      user: {
        ...user,
        feature_announcements_subscribed: featureAnnouncements.subscribed,
        feature_announcements_version: featureAnnouncements.version,
      },
    }));
    form.put(Routes.settings_main_path(), {
      preserveScroll: true,
    });
  };
  const subdomain = `${form.data.user.username}.${rootDomain}`;

  return (
    <Layout currentPage="main" pages={props.settings_pages} onSave={onSave} canUpdate={!isFormDisabled}>
      <form ref={formRef}>
        <FormSection header={<h2>User details</h2>}>
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-email`}>Email</Label>
            </FieldsetTitle>
            <Input
              type="email"
              id={`${uid}-email`}
              value={form.data.user.email}
              disabled={isFormDisabled}
              required
              onChange={(e) => updateUserSettings({ email: e.target.value })}
            />
            {props.user.has_unconfirmed_email && !props.is_form_disabled ? (
              <FieldsetDescription>
                This email address has not been confirmed yet.{" "}
                {resentConfirmationEmail ? null : (
                  <LinkButton
                    onClick={(e) => {
                      e.preventDefault();
                      resendConfirmationEmail();
                    }}
                  >
                    {resendConfirmationEmailForm.processing ? "Resending..." : "Resend confirmation?"}
                  </LinkButton>
                )}
              </FieldsetDescription>
            ) : null}
          </Fieldset>
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-username`}>Username</Label>
            </FieldsetTitle>
            <Input
              id={`${uid}-username`}
              type="text"
              autoComplete="off"
              data-1p-ignore="true"
              data-lpignore="true"
              data-form-type="other"
              disabled={!canUpdateUsername}
              value={form.data.user.username}
              onChange={(evt) =>
                updateUserSettings({ username: evt.target.value.replace(/[^a-z0-9]/giu, "").toLowerCase() })
              }
            />
            <FieldsetDescription>
              View your profile at: <a href={`${scheme}://${subdomain}`}>{subdomain}</a>
            </FieldsetDescription>
          </Fieldset>
        </FormSection>
        <FormSection
          header={
            <>
              <h2>Notifications</h2>
              <div>
                Depending on your preferences, you can choose whether to receive mobile notifications or email
                notifications.
                {/* The stores do not want another store named in an app, and the reader has the app already. */}
                {isMobileAppWebView ? null : (
                  <>
                    {" "}
                    If you want to get notifications on a mobile device, install the Gumroad app over on the{" "}
                    <a href={props.ios_app_store_url} target="_blank" rel="noopener noreferrer">
                      App Store
                    </a>{" "}
                    or{" "}
                    <a href={props.android_app_store_url} target="_blank" rel="noopener noreferrer">
                      Play Store
                    </a>
                    .
                  </>
                )}
              </div>
            </>
          }
        >
          <Fieldset>
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Notifications</TableHead>
                  <TableHead>Email</TableHead>
                  <TableHead>Mobile</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                <TableRow>
                  <TableHead scope="row">Purchases</TableHead>
                  <TableCell>
                    <Switch
                      checked={form.data.user.enable_payment_email}
                      onChange={(e) => updateUserSettings({ enable_payment_email: e.target.checked })}
                      disabled={isFormDisabled}
                    />
                  </TableCell>
                  <TableCell>
                    <Switch
                      checked={form.data.user.enable_payment_push_notification}
                      onChange={(e) => updateUserSettings({ enable_payment_push_notification: e.target.checked })}
                      disabled={isFormDisabled}
                    />
                  </TableCell>
                </TableRow>
                <TableRow>
                  <TableHead scope="row">Recurring payments</TableHead>
                  <TableCell>
                    <Switch
                      checked={form.data.user.enable_recurring_subscription_charge_email}
                      onChange={(e) =>
                        updateUserSettings({ enable_recurring_subscription_charge_email: e.target.checked })
                      }
                      disabled={isFormDisabled}
                    />
                  </TableCell>
                  <TableCell>
                    <Switch
                      checked={form.data.user.enable_recurring_subscription_charge_push_notification}
                      onChange={(e) =>
                        updateUserSettings({
                          enable_recurring_subscription_charge_push_notification: e.target.checked,
                        })
                      }
                      disabled={isFormDisabled}
                    />
                  </TableCell>
                </TableRow>
                <TableRow>
                  <TableHead scope="row">Free downloads</TableHead>
                  <TableCell>
                    <Switch
                      checked={form.data.user.enable_free_downloads_email}
                      onChange={(e) => updateUserSettings({ enable_free_downloads_email: e.target.checked })}
                      disabled={isFormDisabled}
                    />
                  </TableCell>
                  <TableCell>
                    <Switch
                      checked={form.data.user.enable_free_downloads_push_notification}
                      onChange={(e) =>
                        updateUserSettings({ enable_free_downloads_push_notification: e.target.checked })
                      }
                      disabled={isFormDisabled}
                    />
                  </TableCell>
                </TableRow>
                <TableRow>
                  <TableHead scope="row">Personalized product announcements</TableHead>
                  <TableCell>
                    <Switch
                      checked={form.data.user.announcement_notification_enabled}
                      onChange={(e) => updateUserSettings({ announcement_notification_enabled: e.target.checked })}
                      disabled={isFormDisabled}
                    />
                  </TableCell>
                  <EmailOnlyCell />
                </TableRow>
                <TableRow>
                  <TableHead scope="row">Gumroad feature announcements</TableHead>
                  <TableCell>
                    <Switch
                      checked={featureAnnouncements.subscribed}
                      onChange={(e) =>
                        setFeatureAnnouncements({ ...featureAnnouncements, subscribed: e.target.checked })
                      }
                      disabled={isFormDisabled}
                      aria-label="Gumroad feature announcements"
                    />
                  </TableCell>
                  <EmailOnlyCell />
                </TableRow>
                <TableRow>
                  <TableHead scope="row">Comments</TableHead>
                  <TableCell>
                    <Switch
                      checked={!form.data.user.disable_comments_email}
                      onChange={(e) => updateUserSettings({ disable_comments_email: !e.target.checked })}
                      disabled={isFormDisabled}
                    />
                  </TableCell>
                  <EmailOnlyCell />
                </TableRow>
                <TableRow>
                  <TableHead scope="row">Reviews</TableHead>
                  <TableCell>
                    <Switch
                      checked={!form.data.user.disable_reviews_email}
                      onChange={(e) => updateUserSettings({ disable_reviews_email: !e.target.checked })}
                      disabled={isFormDisabled}
                      aria-label="Reviews"
                    />
                  </TableCell>
                  <EmailOnlyCell />
                </TableRow>
              </TableBody>
            </Table>
          </Fieldset>
        </FormSection>
        <FormSection header={<h2>Review reminders</h2>}>
          <Fieldset>
            <ToggleSettingRow
              value={!form.data.user.disable_review_reminders}
              onChange={(value) => updateUserSettings({ disable_review_reminders: !value })}
              disabled={isFormDisabled}
              label="Send review reminder emails to your customers"
              dropdown={
                <Fieldset>
                  <FieldsetTitle>
                    <Label htmlFor={`${uid}-review-reminder-message`}>Personal message</Label>
                  </FieldsetTitle>
                  <Textarea
                    id={`${uid}-review-reminder-message`}
                    maxLength={500}
                    rows={3}
                    value={form.data.user.review_reminder_message}
                    placeholder="Your review helps me a lot. Thank you!"
                    disabled={isFormDisabled}
                    onChange={(e) => updateUserSettings({ review_reminder_message: e.target.value })}
                  />
                  <FieldsetDescription>
                    Customers see this note above the review button in the reminder email. Leave it blank to send the
                    email without a note.
                  </FieldsetDescription>
                </Fieldset>
              }
            />
            <FieldsetDescription>
              Customers receive a one-time email reminder asking them to review their purchase. Turning this off stops
              these reminders for all of your products.
            </FieldsetDescription>
          </Fieldset>
        </FormSection>
        <FormSection header={<h2>Support</h2>}>
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-support-email`}>Email</Label>
            </FieldsetTitle>
            <Input
              type="email"
              id={`${uid}-support-email`}
              value={form.data.user.support_email}
              placeholder="you@example.com"
              disabled={isFormDisabled}
              onChange={(e) => updateUserSettings({ support_email: e.target.value })}
            />
            <FieldsetDescription>
              This email is listed on the receipt of every sale.
              {props.user.email ? ` Leave blank to use your account email (${props.user.email}).` : null}
            </FieldsetDescription>
          </Fieldset>
          <ProductLevelSupportEmailsForm
            productLevelSupportEmails={form.data.user.product_level_support_emails}
            products={props.user.products}
            isDisabled={isFormDisabled}
            onChange={handleProductLevelSupportEmailsChange}
          />
        </FormSection>
        <FormSection
          header={
            <>
              <h2>Refund policy</h2>
              <div>Choose how refunds will be handled for your products.</div>
            </>
          }
        >
          {props.user.seller_refund_policy.refund_policy_enforced ? (
            <Alert variant="info" role="status">
              Due to a high rate of chargebacks, a refund policy is currently enforced on your entire account and can't
              be edited here. To request a change, contact us with the specific steps you've taken to reduce disputes
              and we'll apply the update for you.
            </Alert>
          ) : !props.user.seller_refund_policy.editable ? (
            <Alert variant="info" role="status">
              Account-level refund policies are currently managed by Gumroad and can't be edited here. Refunds are
              handled per product instead — you can set a refund policy on each product in the product editor.
            </Alert>
          ) : null}
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor="max-refund-period-in-days">Refund period</Label>
            </FieldsetTitle>
            <Select
              id="max-refund-period-in-days"
              value={form.data.user.seller_refund_policy.max_refund_period_in_days}
              disabled={isFormDisabled || !props.user.seller_refund_policy.editable}
              onChange={(e) =>
                updateUserSettings({
                  seller_refund_policy: {
                    ...form.data.user.seller_refund_policy,
                    max_refund_period_in_days: Number(e.target.value),
                  },
                })
              }
            >
              {form.data.user.seller_refund_policy.allowed_refund_periods_in_days.map(({ key, value }) => (
                <option key={key} value={key}>
                  {value}
                </option>
              ))}
            </Select>
          </Fieldset>
          <Fieldset>
            <ToggleSettingRow
              value={
                form.data.user.seller_refund_policy.fine_print_enabled
                  ? form.data.user.seller_refund_policy.max_refund_period_in_days > 0
                  : false
              }
              onChange={(value) =>
                updateUserSettings({
                  seller_refund_policy: {
                    ...form.data.user.seller_refund_policy,
                    fine_print_enabled: value,
                  },
                })
              }
              disabled={
                isFormDisabled ||
                !props.user.seller_refund_policy.editable ||
                form.data.user.seller_refund_policy.max_refund_period_in_days === 0
              }
              label="Add a fine print to your refund policy"
              dropdown={
                <Fieldset>
                  <FieldsetTitle>
                    <Label htmlFor="seller-refund-policy-fine-print">Fine print</Label>
                  </FieldsetTitle>
                  <Textarea
                    id="seller-refund-policy-fine-print"
                    maxLength={3000}
                    rows={10}
                    value={form.data.user.seller_refund_policy.fine_print || ""}
                    disabled={isFormDisabled || !props.user.seller_refund_policy.editable}
                    onChange={(e) =>
                      updateUserSettings({
                        seller_refund_policy: {
                          ...form.data.user.seller_refund_policy,
                          fine_print: e.target.value,
                        },
                      })
                    }
                  />
                </Fieldset>
              }
            />
          </Fieldset>
        </FormSection>
        <FormSection header={<h2>Refund requests</h2>}>
          <Fieldset>
            <ToggleSettingRow
              value={
                props.user.seller_refund_policy.refund_policy_enforced || !form.data.user.disable_buyer_refund_requests
              }
              onChange={(value) => updateUserSettings({ disable_buyer_refund_requests: !value })}
              disabled={isFormDisabled || props.user.seller_refund_policy.refund_policy_enforced}
              label='Show a "Request a refund" link on receipts'
              describedById={`${uid}-refund-requests-description`}
            />
            <FieldsetDescription id={`${uid}-refund-requests-description`}>
              {props.user.seller_refund_policy.refund_policy_enforced
                ? "You can't turn this link off while Gumroad enforces a refund policy on your account because of a high rate of chargebacks."
                : "When this is off, customers can still reply to their receipt to reach you. This applies to all of your products and to receipts already sent."}
            </FieldsetDescription>
          </Fieldset>
        </FormSection>
        <FormSection header={<h2>Download pages</h2>}>
          <Fieldset>
            <ToggleSettingRow
              value={!form.data.user.hide_gumroad_app_links}
              onChange={(value) => updateUserSettings({ hide_gumroad_app_links: !value })}
              disabled={isFormDisabled}
              label="Show links to the Gumroad app on download pages"
              describedById={`${uid}-download-pages-description`}
            />
            <FieldsetDescription id={`${uid}-download-pages-description`}>
              When this is off, customers don't see the app button or the iPhone app banner. This applies to all of your
              products, bundles, and posts, including past purchases.
            </FieldsetDescription>
          </Fieldset>
        </FormSection>
        <FormSection header={<h2>Local</h2>}>
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-timezone`}>Time zone</Label>
            </FieldsetTitle>
            <Select
              id={`${uid}-timezone`}
              disabled={isFormDisabled}
              value={form.data.user.timezone}
              onChange={(e) => updateUserSettings({ timezone: e.target.value })}
            >
              {props.timezones.map((tz) => (
                <option key={tz.name} value={tz.name}>
                  {`${tz.offset} | ${tz.name}`}
                </option>
              ))}
            </Select>
          </Fieldset>
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-local-currency`}>Sell in...</Label>
            </FieldsetTitle>
            <Select
              id={`${uid}-local-currency`}
              disabled={isFormDisabled}
              value={form.data.user.currency_type}
              onChange={(e) => updateUserSettings({ currency_type: e.target.value })}
            >
              {props.currencies.map((currency) => (
                <option key={currency.code} value={currency.code}>
                  {currency.name}
                </option>
              ))}
            </Select>
            <FieldsetDescription>Applies only to new products.</FieldsetDescription>
            <FieldsetDescription>
              Charges will happen in USD, using an up-to-date exchange rate. Customers may incur an additional foreign
              transaction fee according to their cardmember agreement.
            </FieldsetDescription>
          </Fieldset>
          <Fieldset>
            <ToggleSettingRow
              value={form.data.user.purchasing_power_parity_enabled}
              onChange={(value) => updateUserSettings({ purchasing_power_parity_enabled: value })}
              disabled={isFormDisabled}
              label="Enable purchasing power parity"
              dropdown={
                <div className="flex flex-col gap-4">
                  <Fieldset>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-ppp-discount-percentage`}>Maximum PPP discount</Label>
                    </FieldsetTitle>
                    <InputGroup disabled={props.is_form_disabled}>
                      <NumberInput
                        value={form.data.user.purchasing_power_parity_limit}
                        onChange={(value) => {
                          if (value === null || (value > 0 && value <= 100)) {
                            updateUserSettings({ purchasing_power_parity_limit: value });
                          }
                        }}
                      >
                        {(inputProps) => (
                          <Input
                            id={`${uid}-ppp-discount-percentage`}
                            type="text"
                            placeholder="60"
                            disabled={isFormDisabled}
                            aria-label="Percentage"
                            {...inputProps}
                          />
                        )}
                      </NumberInput>
                      <Pill className="-mr-2 shrink-0">%</Pill>
                    </InputGroup>
                  </Fieldset>
                  <Switch
                    checked={!form.data.user.purchasing_power_parity_payment_verification_disabled}
                    disabled={isFormDisabled}
                    onChange={(e) =>
                      updateUserSettings({ purchasing_power_parity_payment_verification_disabled: !e.target.checked })
                    }
                    label="Apply only if the customer is currently located in the country of their payment method"
                  />
                  <Fieldset>
                    <FieldsetTitle>
                      <Label htmlFor={`${uid}-ppp-exclude-products`}>Products to exclude</Label>
                    </FieldsetTitle>

                    <TagInput
                      inputId={`${uid}-ppp-exclude-products`}
                      tagIds={form.data.user.purchasing_power_parity_excluded_product_ids}
                      tagList={props.user.products.map(({ id, name }) => ({ id, label: name }))}
                      isDisabled={isFormDisabled}
                      onChangeTagIds={(productIds) =>
                        updateUserSettings({ purchasing_power_parity_excluded_product_ids: productIds })
                      }
                    />

                    <Label>
                      <Checkbox
                        disabled={isFormDisabled}
                        checked={
                          form.data.user.purchasing_power_parity_excluded_product_ids.length ===
                          props.user.products.length
                        }
                        onChange={(evt) =>
                          updateUserSettings({
                            purchasing_power_parity_excluded_product_ids: evt.target.checked
                              ? props.user.products.map(({ id }) => id)
                              : [],
                          })
                        }
                      />
                      All products
                    </Label>
                  </Fieldset>
                </div>
              }
            />
            <FieldsetDescription>
              Charge customers different amounts depending on the cost of living in their country.{" "}
              <a href="/help/article/327-purchasing-power-parity" target="_blank" rel="noreferrer">
                Learn more
              </a>
            </FieldsetDescription>
          </Fieldset>
        </FormSection>
        <FormSection header={<h2>Adult content</h2>}>
          <Fieldset>
            <ToggleSettingRow
              value={form.data.user.show_nsfw_products}
              onChange={(value) => updateUserSettings({ show_nsfw_products: value })}
              disabled={isFormDisabled}
              label="Show adult content in recommendations and search results"
            />
          </Fieldset>
        </FormSection>
        <FormSection header={<h2>Affiliates</h2>}>
          <Fieldset>
            <ToggleSettingRow
              value={form.data.user.disable_affiliate_requests}
              onChange={(value) => updateUserSettings({ disable_affiliate_requests: value })}
              disabled={isFormDisabled}
              label="Prevent others from adding me as an affiliate"
            />
            <FieldsetDescription>
              When enabled, other users cannot add you as an affiliate or request to become your affiliate.
            </FieldsetDescription>
          </Fieldset>
        </FormSection>
        {props.invalidate_active_sessions ? <InvalidateActiveSessionsSection /> : null}
      </form>
    </Layout>
  );
}

// Keeps the Mobile column aligned on wide screens; a phone card drops it rather than show an empty Mobile section.
const EmailOnlyCell = () => <TableCell className="hidden lg:table-cell" />;

const InvalidateActiveSessionsSection = () => {
  const [isConfirmationDialogOpen, setIsConfirmationDialogOpen] = React.useState(false);
  const [isInvalidating, setIsInvalidating] = React.useState(false);

  const invalidateActiveSessions = asyncVoid(async () => {
    setIsInvalidating(true);

    try {
      await request({ url: Routes.user_invalidate_active_sessions_path(), method: "PUT", accept: "json" });

      location.reload();
    } catch (e) {
      assertResponseError(e);
      showAlert("Sorry, something went wrong. Please try again.", "error");
    }

    setIsConfirmationDialogOpen(false);
    setIsInvalidating(false);
  });

  return (
    <FormSection>
      <Fieldset>
        <LinkButton onClick={() => setIsConfirmationDialogOpen(true)}>Sign out from all active sessions</LinkButton>
        <FieldsetDescription>
          You will be signed out from all your active sessions including this session.
        </FieldsetDescription>
      </Fieldset>
      {isConfirmationDialogOpen ? (
        <Modal
          open
          title="Sign out from all active sessions"
          onClose={() => !isInvalidating && setIsConfirmationDialogOpen(false)}
          footer={
            <>
              <Button onClick={() => setIsConfirmationDialogOpen(false)} disabled={isInvalidating}>
                Cancel
              </Button>
              <Button color="accent" onClick={() => invalidateActiveSessions()} disabled={isInvalidating}>
                {isInvalidating ? "Signing out from all active sessions..." : "Yes, sign out"}
              </Button>
            </>
          }
        >
          Are you sure that you would like to sign out from all active sessions? You will be signed out from this
          session as well.
        </Modal>
      ) : null}
    </FormSection>
  );
};
