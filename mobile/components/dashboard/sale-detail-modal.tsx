import { RefundForm } from "@/components/dashboard/refund-form";
import {
  MissedPost,
  saleActions,
  useMissedPosts,
  useSaleAction,
  useSaleOptions,
} from "@/components/dashboard/use-sale-actions";
import {
  CustomerDetail,
  refundSale,
  SaleCharge,
  SaleDetail,
  SaleEmail,
  useSaleDetail,
} from "@/components/dashboard/use-sales-analytics";
import { LineIcon, type LineIconName } from "@/components/icon";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Group, GroupAction, groupedContentStyle, GroupRow } from "@/components/ui/group";
import { Input } from "@/components/ui/input";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { PressableRow } from "@/components/ui/pressable-row";
import { Sheet, SheetContent, SheetHeader, SheetTitle } from "@/components/ui/sheet";
import { Text } from "@/components/ui/text";
import { assertDefined } from "@/lib/assert";
import { safeOpenURL } from "@/lib/open-url";
import { useLargeText } from "@/lib/text-size";
import { useQueryClient } from "@tanstack/react-query";
import { Fragment, useCallback, useEffect, useState } from "react";
import {
  Alert,
  KeyboardAvoidingView,
  KeyboardTypeOptions,
  Modal,
  Platform,
  Pressable,
  ScrollView,
  Switch,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

const MEMBERSHIP_STATUS_LABELS: Record<string, string> = {
  alive: "Active",
  cancelled: "Cancelled",
  failed_payment: "Failed payment",
  fixed_subscription_period_ended: "Ended",
  pending_cancellation: "Cancellation pending",
  pending_failure: "Failure pending",
};

const INSTALLMENT_PLAN_STATUS_LABELS: Record<string, string> = {
  alive: "In progress",
  cancelled: "Cancelled",
  failed_payment: "Payment failed",
  fixed_subscription_period_ended: "Paid in full",
  pending_cancellation: "Cancellation pending",
  pending_failure: "Failure pending",
};

type SaleAction = ReturnType<typeof useSaleAction>;

const formatDate = (iso: string) =>
  new Date(iso).toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric" });

const formatDiscount = (discount: NonNullable<CustomerDetail["discount"]>, currencySymbol: string) =>
  discount.type === "fixed" ? `${currencySymbol}${(discount.cents / 100).toFixed(2)}` : `${discount.percents}%`;

type PromptConfig = {
  title: string;
  message: string;
  defaultValue: string;
  keyboardType?: KeyboardTypeOptions;
  onSubmit: (value: string) => void;
};

type PromptFn = (config: PromptConfig) => void;

const usePrompt = () => {
  const [config, setConfig] = useState<PromptConfig | null>(null);
  const prompt = useCallback<PromptFn>((next) => setConfig(next), []);
  const close = useCallback(() => setConfig(null), []);
  return { prompt, config, close };
};

const PromptModal = ({ config, onClose }: { config: PromptConfig | null; onClose: () => void }) => {
  const [value, setValue] = useState("");

  useEffect(() => {
    if (config) setValue(config.defaultValue);
  }, [config]);

  const save = () => {
    config?.onSubmit(value);
    onClose();
  };

  return (
    <Modal visible={!!config} transparent animationType="fade" onRequestClose={onClose}>
      <KeyboardAvoidingView
        behavior={Platform.OS === "ios" ? "padding" : undefined}
        className="flex-1 items-center justify-center p-6"
      >
        {/* A sibling of the dialog, not its parent: as a parent it swallows the buttons for a screen reader. */}
        <Pressable
          accessible={false}
          importantForAccessibility="no"
          className="absolute inset-0 bg-scrim"
          onPress={onClose}
        />
        <View accessibilityViewIsModal className="w-full max-w-md gap-4 rounded-surface bg-card p-4">
          <View className="gap-0.5">
            <Text accessibilityRole="header" className="text-lg font-bold">
              {config?.title}
            </Text>
            <Text className="text-sm text-muted">{config?.message}</Text>
          </View>
          <Input
            accessibilityLabel={config?.message}
            keyboardType={config?.keyboardType ?? "default"}
            value={value}
            onChangeText={setValue}
            returnKeyType="done"
            onSubmitEditing={save}
            autoFocus
          />
          <View className="flex-row gap-2">
            <Button className="flex-1" onPress={onClose}>
              <Text>Cancel</Text>
            </Button>
            <Button variant="primary" className="flex-1" onPress={save}>
              <Text>Save</Text>
            </Button>
          </View>
        </View>
      </KeyboardAvoidingView>
    </Modal>
  );
};

const ROW_ICON_SIZE = 20;

const InfoRow = ({
  label,
  value,
  icon = "chevron-right",
  isExpanded,
  onPress,
}: {
  label: string;
  value: string;
  icon?: LineIconName;
  isExpanded?: boolean;
  onPress?: () => void;
}) => {
  const isLargeText = useLargeText();
  const content = isLargeText ? (
    <View className="flex-1 gap-0.5">
      <Text className="text-muted">{label}</Text>
      <Text>{value}</Text>
    </View>
  ) : (
    <>
      <Text className="max-w-1/2 text-muted">{label}</Text>
      <Text className="flex-1 text-right" numberOfLines={3}>
        {value}
      </Text>
    </>
  );

  return onPress ? (
    <PressableRow
      accessibilityRole={icon === "arrow-up-right" ? "link" : "button"}
      accessibilityState={isExpanded === undefined ? undefined : { expanded: isExpanded }}
      className="gap-3 px-4 py-4"
      onPress={onPress}
    >
      {content}
      <LineIcon name={icon} size={ROW_ICON_SIZE} className="text-muted" />
    </PressableRow>
  ) : (
    <GroupRow>{content}</GroupRow>
  );
};

const LinkRow = ({ label, onPress }: { label: string; onPress: () => void }) => (
  <PressableRow accessibilityRole="link" className="gap-3 px-4 py-4" onPress={onPress}>
    <Text className="flex-1" numberOfLines={2}>
      {label}
    </Text>
    <LineIcon name="arrow-up-right" size={ROW_ICON_SIZE} className="text-muted" />
  </PressableRow>
);

const StatusBadges = ({ sale, customer }: { sale: SaleDetail; customer?: CustomerDetail }) => {
  const badges: { label: string; destructive?: boolean }[] = [];
  if (sale.chargedback) badges.push({ label: "Chargedback", destructive: true });
  else if (sale.refunded) badges.push({ label: "Refunded" });
  else if (sale.partially_refunded) badges.push({ label: "Partially refunded" });
  if (customer?.is_access_revoked === true) badges.push({ label: "Access revoked", destructive: true });
  if (customer?.is_preorder) badges.push({ label: "Preorder" });
  if (customer?.is_additional_contribution) badges.push({ label: "Additional contribution" });
  if (customer?.giftee_email) badges.push({ label: "Gift" });
  if (badges.length === 0) return null;
  return (
    <View className="flex-row flex-wrap gap-2 px-4">
      {badges.map((badge) => (
        <Badge key={badge.label} destructive={badge.destructive}>
          <Text>{badge.label}</Text>
        </Badge>
      ))}
    </View>
  );
};

const EmailCard = ({
  sale,
  customer,
  action,
  prompt,
}: {
  sale: SaleDetail;
  customer?: CustomerDetail;
  action: SaleAction;
  prompt: PromptFn;
}) => {
  const serverCanContact = customer?.can_contact;
  const [canContact, setCanContact] = useState(serverCanContact ?? false);

  useEffect(() => {
    if (serverCanContact !== undefined) setCanContact(serverCanContact);
  }, [serverCanContact]);

  const editEmail = () =>
    prompt({
      title: "Edit email",
      message: "New email for this customer",
      defaultValue: customer?.email ?? sale.purchase_email,
      keyboardType: "email-address",
      onSubmit: (email) =>
        action.run((token) => saleActions.updateSale(sale.purchase_id, { email }, token), {
          successMessage: "Email updated successfully.",
        }),
    });
  return (
    <Group title="Email">
      <GroupRow>
        <Text selectable className="min-w-0 flex-1">
          {customer?.email ?? sale.purchase_email}
        </Text>
        {customer && !customer.is_existing_user && (
          <Button size="sm" className="-my-1.5" onPress={editEmail}>
            <Text>Edit</Text>
          </Button>
        )}
      </GroupRow>
      {customer?.is_existing_user && <InfoRow label="Gumroad account" value="Yes" />}
      {customer && (
        <GroupRow>
          <Text className="min-w-0 flex-1">Receives emails</Text>
          <Switch
            style={{ marginVertical: -4 }}
            accessibilityLabel="Receives emails"
            value={canContact}
            disabled={action.isBusy}
            onValueChange={(value) => {
              setCanContact(value);
              action
                .run((token) => saleActions.changeCanContact(sale.purchase_id, value, token))
                .then((ok) => {
                  if (!ok) setCanContact(!value);
                });
            }}
          />
        </GroupRow>
      )}
    </Group>
  );
};

const GifteeCard = ({
  sale,
  customer,
  action,
  prompt,
}: {
  sale: SaleDetail;
  customer: CustomerDetail;
  action: SaleAction;
  prompt: PromptFn;
}) => {
  if (!customer.giftee_email) return null;
  const editGiftee = () =>
    prompt({
      title: "Edit giftee email",
      message: "New email for the gift recipient",
      defaultValue: customer.giftee_email ?? "",
      keyboardType: "email-address",
      onSubmit: (email) =>
        action.run((token) => saleActions.updateSale(sale.purchase_id, { giftee_email: email }, token), {
          successMessage: "Email updated successfully.",
        }),
    });
  return (
    <Group title="Giftee email">
      <GroupRow>
        <Text selectable className="min-w-0 flex-1">
          {customer.giftee_email}
        </Text>
        <Button size="sm" className="-my-1.5" onPress={editGiftee}>
          <Text>Edit</Text>
        </Button>
      </GroupRow>
    </Group>
  );
};

const OrderCard = ({
  sale,
  customer,
  action,
  prompt,
}: {
  sale: SaleDetail;
  customer?: CustomerDetail;
  action: SaleAction;
  prompt: PromptFn;
}) => {
  const [showOptions, setShowOptions] = useState(false);
  const { data: options, isLoading: isLoadingOptions } = useSaleOptions(sale.purchase_id, showOptions);

  const editSeats = () =>
    prompt({
      title: "Edit seats",
      message: "Number of seats",
      defaultValue: String(sale.quantity),
      keyboardType: "number-pad",
      onSubmit: (value) => {
        const quantity = parseInt(value, 10);
        if (quantity > 0) action.run((token) => saleActions.updateSale(sale.purchase_id, { quantity }, token));
      },
    });

  return (
    <Group title="Order information">
      <InfoRow label="Order number" value={customer?.physical?.order_number ?? String(sale.order_id)} />
      {!!sale.formatted_total_price && <InfoRow label="Price" value={sale.formatted_total_price} />}
      {!!customer?.price.tip_cents && (
        <InfoRow label="Tip" value={`${sale.currency_symbol}${(customer.price.tip_cents / 100).toFixed(2)}`} />
      )}
      {customer?.is_multiseat_license ? (
        <InfoRow label="Seats" value={String(sale.quantity)} onPress={editSeats} />
      ) : (
        <InfoRow label="Quantity" value={String(sale.quantity)} />
      )}
      {!!sale.purchase_daystamp && <InfoRow label="Date" value={sale.purchase_daystamp} />}
      {!!customer?.physical?.sku && <InfoRow label="SKU" value={customer.physical.sku} />}
      {!!customer?.has_options && (
        <InfoRow
          label="Version"
          value={customer.option?.name ?? "None"}
          icon={showOptions ? "chevron-up" : "chevron-down"}
          isExpanded={showOptions}
          onPress={() => setShowOptions(!showOptions)}
        />
      )}
      {showOptions &&
        (isLoadingOptions ? (
          <GroupRow className="justify-center">
            <LoadingSpinner size="small" />
          </GroupRow>
        ) : (
          (options ?? []).map((option) => {
            const isCurrent = option.id === customer?.option?.id;
            return (
              <PressableRow
                key={option.id}
                accessibilityState={{ selected: isCurrent }}
                className="gap-3 py-4 pr-4 pl-8"
                onPress={() => {
                  setShowOptions(false);
                  if (!isCurrent) {
                    action.run((token) => saleActions.updateVariant(sale.purchase_id, option.id, sale.quantity, token));
                  }
                }}
              >
                <Text className={isCurrent ? "flex-1 font-bold" : "flex-1"}>{option.name}</Text>
                {isCurrent ? <LineIcon name="check" size={ROW_ICON_SIZE} className="text-foreground" /> : null}
              </PressableRow>
            );
          })
        ))}
      {!!customer?.discount && (
        <InfoRow
          label="Discount"
          value={`${customer.discount.code} (${formatDiscount(customer.discount, sale.currency_symbol)} off)`}
        />
      )}
      {!!customer?.upsell && <InfoRow label="Upsell" value={customer.upsell} />}
      {!!customer?.referrer && <InfoRow label="Referrer" value={customer.referrer} />}
      {!!customer?.ppp && (
        <InfoRow
          label="Purchasing power parity"
          value={`${customer.ppp.discount} off (${customer.ppp.country ?? "unknown"})`}
        />
      )}
      {customer?.download_count !== null && customer?.download_count !== undefined && (
        <InfoRow label="Downloads" value={String(customer.download_count)} />
      )}
      {customer?.transaction_url_for_seller ? (
        <InfoRow
          label="Transaction"
          value="View on processor"
          icon="arrow-up-right"
          onPress={() => safeOpenURL(assertDefined(customer.transaction_url_for_seller))}
        />
      ) : (
        <InfoRow label="Product" value={customer?.product.name ?? sale.name} />
      )}
    </Group>
  );
};

const ContentCard = ({
  productPurchases,
  onSelectSale,
}: {
  productPurchases: CustomerDetail[];
  onSelectSale: (id: string) => void;
}) => {
  if (productPurchases.length === 0) return null;
  return (
    <Group title="Content">
      {productPurchases.map((productPurchase) => (
        <PressableRow
          key={productPurchase.id}
          className="gap-3 px-4 py-4"
          onPress={() => onSelectSale(productPurchase.id)}
        >
          <Text className="flex-1 font-bold" numberOfLines={1}>
            {productPurchase.product.name}
          </Text>
          <Text className="text-muted">Manage</Text>
          <LineIcon name="chevron-right" size={ROW_ICON_SIZE} className="text-muted" />
        </PressableRow>
      ))}
    </Group>
  );
};

const fileRows = (
  files: { id: string; name: string; size: number; extension: string; key: string }[],
  action: SaleAction,
) =>
  files.map((file) => (
    <GroupRow key={file.id}>
      <Text className="min-w-0 flex-1" numberOfLines={2}>
        {file.name}.{file.extension.toLowerCase()} ({(file.size / 1024).toFixed(0)} KB)
      </Text>
      <Button
        size="sm"
        className="-my-1.5"
        onPress={() =>
          action.run(
            async (token) => {
              const result = await saleActions.blobUrl(file.key, token);
              if (result.url) safeOpenURL(result.url);
              return result;
            },
            { skipRefetch: true },
          )
        }
      >
        <Text>Download</Text>
      </Button>
    </GroupRow>
  ));

const CustomFieldsCard = ({ customer, action }: { customer: CustomerDetail; action: SaleAction }) => {
  if (customer.custom_fields.length === 0) return null;
  return (
    <Group title="Information provided">
      {customer.custom_fields.map((field) =>
        field.type === "text" ? (
          <InfoRow key={field.attribute} label={field.attribute} value={field.value} />
        ) : (
          <Fragment key={field.attribute}>
            <GroupRow>
              <Text className="font-bold">{field.attribute}</Text>
            </GroupRow>
            {fileRows(field.files, action)}
          </Fragment>
        ),
      )}
    </Group>
  );
};

const UtmLinkCard = ({ customer }: { customer: CustomerDetail }) => {
  const utmLink = customer.utm_link;
  if (!utmLink) return null;
  const rows = [
    { label: "Title", value: utmLink.title },
    { label: "Source", value: utmLink.source ?? "" },
    { label: "Medium", value: utmLink.medium ?? "" },
    { label: "Campaign", value: utmLink.campaign ?? "" },
    { label: "Term", value: utmLink.term ?? "" },
    { label: "Content", value: utmLink.content ?? "" },
  ].filter((row) => row.value);
  return (
    <Group title="UTM link">
      {rows.map((row) => (
        <InfoRow key={row.label} label={row.label} value={row.value} />
      ))}
    </Group>
  );
};

const MembershipCard = ({ customer, action }: { customer: CustomerDetail; action: SaleAction }) => {
  const subscription = customer.subscription;
  if (!subscription) return null;
  const isInstallmentPlan = subscription.is_installment_plan;
  const labels = isInstallmentPlan ? INSTALLMENT_PLAN_STATUS_LABELS : MEMBERSHIP_STATUS_LABELS;
  const entity = isInstallmentPlan ? "installment plan" : "membership";
  const cancellable = subscription.status === "alive" || subscription.status === "pending_failure";

  const confirmCancel = () =>
    Alert.alert(`Cancel ${entity}`, `Are you sure you want to cancel this ${entity}?`, [
      { text: "No", style: "cancel" },
      {
        text: "Yes, cancel",
        style: "destructive",
        onPress: () => action.run((token) => saleActions.cancelSubscription(subscription.id, token)),
      },
    ]);

  return (
    <Group title={isInstallmentPlan ? "Installment plan" : "Membership"}>
      {!!subscription.status && <InfoRow label="Status" value={labels[subscription.status] ?? subscription.status} />}
      {subscription.remaining_charges !== null && (
        <InfoRow label="Remaining charges" value={String(subscription.remaining_charges)} />
      )}
      {cancellable && (
        <GroupAction label={`Cancel ${entity}`} destructive disabled={action.isBusy} onPress={confirmCancel} />
      )}
    </Group>
  );
};

const ChargesCard = ({ charges, action }: { charges: SaleCharge[]; action: SaleAction }) => {
  const queryClient = useQueryClient();
  if (charges.length === 0) return null;

  const refundCharge = (charge: SaleCharge) =>
    Alert.alert("Refund charge", `Refund the ${formatDate(charge.created_at)} charge in full?`, [
      { text: "Cancel", style: "cancel" },
      {
        text: "Confirm refund",
        style: "destructive",
        onPress: () =>
          action.run(async (token) => {
            const result = await refundSale({ purchaseId: charge.id, accessToken: token });
            queryClient.invalidateQueries({ queryKey: ["analytics"] });
            return result;
          }),
      },
    ]);

  return (
    <Group title="Charges">
      {charges.map((charge) => (
        <GroupRow key={charge.id}>
          <Text>{formatDate(charge.created_at)}</Text>
          <View className="flex-row items-center gap-2">
            {charge.is_upgrade_purchase && (
              <Badge>
                <Text>Upgrade</Text>
              </Badge>
            )}
            {charge.chargedback ? (
              <Badge destructive>
                <Text>Chargedback</Text>
              </Badge>
            ) : charge.refunded ? (
              <Badge>
                <Text>Refunded</Text>
              </Badge>
            ) : charge.partially_refunded ? (
              <Badge>
                <Text>Partially refunded</Text>
              </Badge>
            ) : parseFloat(charge.amount_refundable) > 0 ? (
              <Button size="sm" className="-my-1.5" onPress={() => refundCharge(charge)}>
                <Text>Refund</Text>
              </Button>
            ) : null}
          </View>
        </GroupRow>
      ))}
    </Group>
  );
};

const EmailsCard = ({ sale, emails, action }: { sale: SaleDetail; emails: SaleEmail[]; action: SaleAction }) => {
  if (emails.length === 0) return null;
  const resend = (email: SaleEmail) =>
    action.run(
      (token) =>
        email.type === "receipt"
          ? saleActions.resendReceipt(sale.purchase_id, token)
          : saleActions.sendPost(sale.purchase_id, email.id, token),
      { successMessage: email.type === "receipt" ? "Receipt resent" : "Post resent", skipRefetch: true },
    );
  return (
    <Group title="Emails received">
      {emails.map((email, index) => (
        <GroupRow key={`${email.type}-${email.id}-${index}`}>
          <View className="min-w-0 flex-1 gap-0.5">
            <Text
              accessibilityRole={email.url ? "link" : undefined}
              className="font-bold"
              numberOfLines={2}
              onPress={email.url ? () => safeOpenURL(assertDefined(email.url)) : undefined}
            >
              {email.name}
            </Text>
            <Text className="text-sm text-muted">
              {email.state}
              {email.state_at ? ` · ${formatDate(email.state_at)}` : ""}
            </Text>
          </View>
          <Button size="sm" className="-my-1.5" onPress={() => resend(email)}>
            <Text>Resend</Text>
          </Button>
        </GroupRow>
      ))}
    </Group>
  );
};

const MissedPostsCard = ({ sale, action }: { sale: SaleDetail; action: SaleAction }) => {
  const queryClient = useQueryClient();
  const { data: missedPosts } = useMissedPosts(sale.purchase_id);
  const [sentPostIds, setSentPostIds] = useState<string[]>([]);
  if (!missedPosts || missedPosts.length === 0) return null;

  const send = (post: MissedPost) =>
    action
      .run((token) => saleActions.sendPost(sale.purchase_id, post.id, token), { skipRefetch: true })
      .then((ok) => {
        if (ok) {
          setSentPostIds((ids) => [...ids, post.id]);
          queryClient.invalidateQueries({ queryKey: ["missedPosts", sale.purchase_id] });
          queryClient.invalidateQueries({ queryKey: ["sale", sale.purchase_id] });
        }
      });

  return (
    <Group title="Send missed posts">
      {missedPosts.map((post) => (
        <GroupRow key={post.id}>
          <View className="min-w-0 flex-1 gap-0.5">
            <Text className="font-bold" numberOfLines={2}>
              {post.name}
            </Text>
            {!!post.published_at && <Text className="text-sm text-muted">{formatDate(post.published_at)}</Text>}
          </View>
          {sentPostIds.includes(post.id) ? (
            <Text className="text-muted">Sent</Text>
          ) : (
            <Button size="sm" className="-my-1.5" onPress={() => send(post)}>
              <Text>Send</Text>
            </Button>
          )}
        </GroupRow>
      ))}
    </Group>
  );
};

const ShippingCard = ({
  sale,
  customer,
  action,
  prompt,
}: {
  sale: SaleDetail;
  customer: CustomerDetail;
  action: SaleAction;
  prompt: PromptFn;
}) => {
  const shipping = customer.shipping;
  const serverAddress = shipping?.address ?? null;
  const [isEditing, setEditing] = useState(false);
  const [address, setAddress] = useState(serverAddress);

  useEffect(() => {
    if (!isEditing) setAddress(serverAddress);
  }, [serverAddress, isEditing]);

  if (!shipping || !address) return null;

  const saveAddress = () =>
    action
      .run((token) =>
        saleActions.updateSale(
          sale.purchase_id,
          {
            full_name: address.full_name,
            street_address: address.street_address,
            city: address.city,
            state: address.state,
            zip_code: address.zip_code,
            country: address.country,
          },
          token,
        ),
      )
      .then((ok) => ok && setEditing(false));

  const markShipped = () =>
    prompt({
      title: "Mark as shipped",
      message: "Tracking URL (optional)",
      defaultValue: shipping.tracking.url ?? "",
      keyboardType: "url",
      onSubmit: (trackingUrl) =>
        action.run((token) => saleActions.markAsShipped(sale.purchase_id, trackingUrl.trim() || null, token)),
    });

  const fields: { key: keyof typeof address; placeholder: string }[] = [
    { key: "full_name", placeholder: "Full name" },
    { key: "street_address", placeholder: "Street address" },
    { key: "city", placeholder: "City" },
    { key: "state", placeholder: "State" },
    { key: "zip_code", placeholder: "ZIP code" },
    { key: "country", placeholder: "Country" },
  ];

  return (
    <Group
      title="Shipping address"
      accessory={
        <Badge>
          <Text>{shipping.tracking.shipped ? "Shipped" : "Not shipped"}</Text>
        </Badge>
      }
    >
      {isEditing ? (
        <>
          {fields.map((field) => (
            <Input
              key={field.key}
              row
              accessibilityLabel={field.placeholder}
              placeholder={field.placeholder}
              value={address[field.key]}
              onChangeText={(value) => setAddress({ ...address, [field.key]: value })}
            />
          ))}
          <GroupAction label="Save address" disabled={action.isBusy} onPress={saveAddress} />
        </>
      ) : (
        <GroupRow className="items-start">
          <View className="min-w-0 flex-1 gap-0.5">
            <Text className="font-bold">{address.full_name}</Text>
            <Text>{address.street_address}</Text>
            <Text>
              {address.city}, {address.state} {address.zip_code}
            </Text>
            <Text>{address.country}</Text>
          </View>
          <Button size="sm" className="-my-1.5" onPress={() => setEditing(true)}>
            <Text>Edit</Text>
          </Button>
        </GroupRow>
      )}
      <InfoRow label="Shipping price" value={shipping.price} />
      {shipping.tracking.shipped ? (
        shipping.tracking.url ? (
          <LinkRow label="Track shipment" onPress={() => safeOpenURL(assertDefined(shipping.tracking.url))} />
        ) : null
      ) : (
        <GroupAction label="Mark as shipped" disabled={action.isBusy} onPress={markShipped} />
      )}
    </Group>
  );
};

const LicenseCard = ({ customer, action }: { customer: CustomerDetail; action: SaleAction }) => {
  const license = customer.license;
  if (!license) return null;

  const toggleLicense = () => {
    const run = () => action.run((token) => saleActions.updateLicense(license.id, !license.enabled, token));
    if (!license.enabled) {
      run();
      return;
    }
    Alert.alert("Disable license", "Are you sure you want to disable this license key?", [
      { text: "Cancel", style: "cancel" },
      { text: "Disable license", style: "destructive", onPress: run },
    ]);
  };

  return (
    <Group
      title="License key"
      accessory={
        license.enabled ? undefined : (
          <Badge destructive>
            <Text>Disabled</Text>
          </Badge>
        )
      }
    >
      <GroupRow>
        <Text selectable className="min-w-0 flex-1">
          {license.key}
        </Text>
      </GroupRow>
      <InfoRow label="Uses" value={String(license.uses)} />
      <GroupAction
        label={license.enabled ? "Disable license" : "Enable license"}
        destructive={license.enabled}
        disabled={action.isBusy}
        onPress={toggleLicense}
      />
    </Group>
  );
};

const AccessCard = ({ sale, customer, action }: { sale: SaleDetail; customer: CustomerDetail; action: SaleAction }) => {
  if (customer.is_access_revoked === null) return null;

  const confirmRevoke = () =>
    Alert.alert("Revoke access", "Are you sure you want to revoke this customer's access?", [
      { text: "Cancel", style: "cancel" },
      {
        text: "Revoke access",
        style: "destructive",
        onPress: () => action.run((token) => saleActions.revokeAccess(sale.purchase_id, token)),
      },
    ]);

  return (
    <Group title="Access">
      {customer.is_access_revoked ? (
        <GroupAction
          label="Re-enable access"
          disabled={action.isBusy}
          onPress={() => action.run((token) => saleActions.undoRevokeAccess(sale.purchase_id, token))}
        />
      ) : (
        <GroupAction label="Revoke access" destructive disabled={action.isBusy} onPress={confirmRevoke} />
      )}
    </Group>
  );
};

const CallCard = ({ customer, action, prompt }: { customer: CustomerDetail; action: SaleAction; prompt: PromptFn }) => {
  const call = customer.call;
  if (!call) return null;
  const editUrl = () =>
    prompt({
      title: "Edit call URL",
      message: "URL for joining the call",
      defaultValue: call.call_url ?? "",
      keyboardType: "url",
      onSubmit: (callUrl) => action.run((token) => saleActions.updateCallUrl(call.id, callUrl, token)),
    });
  return (
    <Group title="Call">
      <InfoRow label="Starts" value={new Date(call.start_time).toLocaleString()} />
      <InfoRow label="Ends" value={new Date(call.end_time).toLocaleString()} />
      {!!call.call_url && <LinkRow label={call.call_url} onPress={() => safeOpenURL(assertDefined(call.call_url))} />}
      <GroupAction label="Edit URL" onPress={editUrl} />
    </Group>
  );
};

const CommissionCard = ({ customer, action }: { customer: CustomerDetail; action: SaleAction }) => {
  const commission = customer.commission;
  if (!commission) return null;
  return (
    <Group
      title="Commission"
      accessory={
        <Badge>
          <Text>{commission.status.replace(/_/g, " ")}</Text>
        </Badge>
      }
    >
      {commission.files.length > 0 ? (
        fileRows(commission.files, action)
      ) : (
        <GroupRow>
          <Text className="text-muted">No files</Text>
        </GroupRow>
      )}
      {commission.status === "in_progress" && (
        <GroupAction
          label="Mark as complete"
          disabled={action.isBusy}
          onPress={() => action.run((token) => saleActions.completeCommission(commission.id, token))}
        />
      )}
    </Group>
  );
};

const ReviewCard = ({
  sale,
  customer,
  action,
  prompt,
}: {
  sale: SaleDetail;
  customer: CustomerDetail;
  action: SaleAction;
  prompt: PromptFn;
}) => {
  const review = customer.review;
  if (!review) return null;

  const editResponse = () =>
    prompt({
      title: "Respond to review",
      message: "Your public response",
      defaultValue: review.response?.message ?? "",
      onSubmit: (message) => action.run((token) => saleActions.updateReviewResponse(sale.purchase_id, message, token)),
    });
  const deleteResponse = () =>
    Alert.alert("Delete response", "Remove your response to this review?", [
      { text: "Cancel", style: "cancel" },
      {
        text: "Delete",
        style: "destructive",
        onPress: () => action.run((token) => saleActions.deleteReviewResponse(sale.purchase_id, token)),
      },
    ]);

  return (
    <Group title="Review">
      <GroupRow className="flex-col items-stretch justify-center gap-0.5">
        <Text className="font-bold">
          {"★".repeat(review.rating)}
          {"☆".repeat(Math.max(0, 5 - review.rating))}
        </Text>
        {!!review.message && <Text>{review.message}</Text>}
      </GroupRow>
      {review.videos.map((video) => (
        <GroupRow key={video.id}>
          <Text className="min-w-0 flex-1">Video review ({video.approval_status.replace(/_/g, " ")})</Text>
          <View className="flex-row gap-2">
            {video.can_approve && (
              <Button
                size="sm"
                className="-my-1.5"
                onPress={() => action.run((token) => saleActions.approveReviewVideo(video.id, token))}
              >
                <Text>Approve</Text>
              </Button>
            )}
            {video.can_reject && (
              <Button
                variant="destructive"
                size="sm"
                className="-my-1.5"
                onPress={() => action.run((token) => saleActions.rejectReviewVideo(video.id, token))}
              >
                <Text>Reject</Text>
              </Button>
            )}
          </View>
        </GroupRow>
      ))}
      {review.response ? (
        <GroupRow className="flex-col items-stretch justify-center gap-2">
          <View className="flex-row items-center justify-between gap-3">
            <Text className="font-bold">Your response</Text>
            <View className="flex-row gap-2">
              <Button size="sm" onPress={editResponse}>
                <Text>Edit</Text>
              </Button>
              <Button variant="destructive" size="sm" onPress={deleteResponse}>
                <Text>Delete</Text>
              </Button>
            </View>
          </View>
          <Text>{review.response.message}</Text>
        </GroupRow>
      ) : (
        <GroupAction label="Respond to review" disabled={action.isBusy} onPress={editResponse} />
      )}
    </Group>
  );
};

export const SaleDetailModal = ({ saleId, onClose }: { saleId: string | null; onClose: () => void }) => {
  const [overrideSaleId, setOverrideSaleId] = useState<string | null>(null);
  const currentSaleId = overrideSaleId ?? saleId;
  const { data, isLoading } = useSaleDetail(currentSaleId);
  const action = useSaleAction(currentSaleId);
  const { prompt, config: promptConfig, close: closePrompt } = usePrompt();
  const insets = useSafeAreaInsets();
  const sale = data?.purchase;
  const customer = data?.customer;

  useEffect(() => {
    setOverrideSaleId(null);
    closePrompt();
  }, [saleId, closePrompt]);

  return (
    <Sheet className="bg-grouped" open={!!saleId} onOpenChange={(open) => !open && onClose()}>
      <SheetHeader onClose={onClose}>
        <SheetTitle numberOfLines={1}>{sale?.name}</SheetTitle>
      </SheetHeader>
      <SheetContent>
        {isLoading ? (
          <View className="flex-1 items-center justify-center">
            <LoadingSpinner size="large" />
          </View>
        ) : sale ? (
          <ScrollView
            key={currentSaleId}
            className="flex-1"
            contentContainerStyle={[groupedContentStyle(insets.bottom), { paddingTop: 0 }]}
          >
            <StatusBadges sale={sale} customer={customer} />

            <EmailCard sale={sale} customer={customer} action={action} prompt={prompt} />

            {!!(customer?.name || sale.full_name) && (
              <Group title="Full name">
                <GroupRow>
                  <Text className="min-w-0 flex-1">{customer?.name || sale.full_name}</Text>
                </GroupRow>
              </Group>
            )}

            {customer && <GifteeCard sale={sale} customer={customer} action={action} prompt={prompt} />}

            <OrderCard sale={sale} customer={customer} action={action} prompt={prompt} />

            <ContentCard productPurchases={data?.product_purchases ?? []} onSelectSale={setOverrideSaleId} />

            {customer && (
              <>
                <CustomFieldsCard customer={customer} action={action} />
                <UtmLinkCard customer={customer} />
                <MembershipCard customer={customer} action={action} />
                <ChargesCard charges={data?.charges ?? []} action={action} />
                <EmailsCard sale={sale} emails={data?.emails ?? []} action={action} />
                <MissedPostsCard sale={sale} action={action} />
                <ShippingCard sale={sale} customer={customer} action={action} prompt={prompt} />
                <LicenseCard customer={customer} action={action} />
                <AccessCard sale={sale} customer={customer} action={action} />
                <CallCard customer={customer} action={action} prompt={prompt} />
                <CommissionCard customer={customer} action={action} />
                <ReviewCard sale={sale} customer={customer} action={action} prompt={prompt} />
                {!!customer.affiliate && (
                  <Group title="Affiliate">
                    <InfoRow label="Email" value={customer.affiliate.email} />
                    <InfoRow label="Commission" value={customer.affiliate.amount} />
                  </Group>
                )}
                {data?.can_ping && (
                  <Group title="Webhook">
                    <GroupAction
                      label="Resend webhook ping"
                      disabled={action.isBusy}
                      onPress={() =>
                        action.run((token) => saleActions.resendPing(sale.purchase_id, token), {
                          successMessage: "Ping sent",
                          skipRefetch: true,
                        })
                      }
                    />
                  </Group>
                )}
              </>
            )}

            <RefundForm sale={sale} />
          </ScrollView>
        ) : (
          <View className="flex-1 items-center justify-center">
            <Text className="text-lg text-muted">Sale not found</Text>
          </View>
        )}
      </SheetContent>
      <PromptModal config={promptConfig} onClose={closePrompt} />
    </Sheet>
  );
};
