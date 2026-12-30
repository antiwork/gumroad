import { refundSale, SaleDetail } from "@/components/dashboard/use-sales-analytics";
import { Group, GroupAction, GroupRow } from "@/components/ui/group";
import { Input } from "@/components/ui/input";
import { Text } from "@/components/ui/text";
import { useAuth } from "@/lib/auth-context";
import { safeOpenURL } from "@/lib/open-url";
import * as Sentry from "@sentry/react-native";
import { useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { Alert, Keyboard } from "react-native";

const REFUND_FEE_HELP_URL = "https://help.gumroad.com/article/15-refunds";

export const RefundForm = ({ sale, onRefundSuccess }: { sale: SaleDetail; onRefundSuccess?: () => void }) => {
  const { accessToken } = useAuth();
  const queryClient = useQueryClient();

  const [refundAmountInput, setRefundAmountInput] = useState("");
  const [isRefunding, setIsRefunding] = useState(false);
  const [refundError, setRefundError] = useState<string | null>(null);
  const [refundSuccess, setRefundSuccess] = useState(false);
  const [isPartialRefund, setIsPartialRefund] = useState(false);

  const amountRefundable = parseFloat(sale.amount_refundable_in_currency) || 0;
  const inputAmount = parseFloat(refundAmountInput) || 0;
  const isPartialAmount = refundAmountInput !== "" && inputAmount < amountRefundable;

  if (sale.in_app_purchase_platform) {
    const platformName = sale.in_app_purchase_platform === "apple" ? "Apple" : "Google";
    return (
      <Group title="Refund">
        <GroupRow>
          <Text className="min-w-0 flex-1">
            In-app purchases cannot be refunded directly. The buyer can request a refund from {platformName}.
          </Text>
        </GroupRow>
      </Group>
    );
  }

  if (sale.refunded || sale.partially_refunded || refundSuccess) {
    return (
      <Group title="Refund">
        <GroupRow>
          <Text className="min-w-0 flex-1 text-muted">
            {isPartialRefund || sale.partially_refunded ? "Partially refunded" : "Refunded"}
          </Text>
        </GroupRow>
      </Group>
    );
  }

  if (amountRefundable <= 0) {
    return null;
  }

  const handleRefund = () => {
    const refundAmount = refundAmountInput.trim() || sale.amount_refundable_in_currency;
    const displayAmount = `${sale.currency_symbol}${refundAmount}`;

    Alert.alert("Purchase refund", `Would you like to confirm this purchase refund of ${displayAmount}?`, [
      { text: "Cancel", style: "cancel" },
      {
        text: "Confirm refund",
        style: "destructive",
        onPress: confirmRefund,
      },
    ]);
  };

  const confirmRefund = async () => {
    if (!accessToken) return;

    Keyboard.dismiss();
    setIsRefunding(true);
    setRefundError(null);

    try {
      const response = await refundSale({
        purchaseId: sale.purchase_id,
        amount: refundAmountInput.trim() || undefined,
        accessToken,
      });

      if (response.success) {
        setRefundSuccess(true);
        setIsPartialRefund(isPartialAmount);

        queryClient.invalidateQueries({ queryKey: ["sale", sale.purchase_id] });
        queryClient.invalidateQueries({ queryKey: ["analytics"] });

        onRefundSuccess?.();
      } else {
        setRefundError(response.message || "Refund failed");
      }
    } catch (error) {
      Sentry.captureException(error);
      setRefundError(error instanceof Error ? error.message : "Refund failed");
    } finally {
      setIsRefunding(false);
    }
  };

  const buttonText = isPartialAmount ? "Issue partial refund" : "Refund fully";

  return (
    <Group
      title="Refund"
      footnote={
        sale.refund_fee_notice_shown ? undefined : (
          <>
            Going forward, Gumroad does not return the payment processor fees when a payment is refunded.{" "}
            <Text
              accessibilityRole="link"
              className="text-sm font-bold"
              onPress={() => safeOpenURL(REFUND_FEE_HELP_URL)}
            >
              Learn more
            </Text>
          </>
        )
      }
    >
      <GroupRow className="py-0">
        <Text className="text-muted">{sale.currency_symbol}</Text>
        <Input
          row
          className="flex-1 px-0"
          accessibilityLabel="Refund amount"
          placeholder={sale.amount_refundable_in_currency}
          value={refundAmountInput}
          onChangeText={setRefundAmountInput}
          keyboardType="decimal-pad"
          editable={!isRefunding}
        />
      </GroupRow>
      {refundError && (
        <GroupRow>
          <Text className="min-w-0 flex-1 text-sm text-destructive">{refundError}</Text>
        </GroupRow>
      )}
      <GroupAction label={buttonText} destructive isBusy={isRefunding} onPress={handleRefund} />
    </Group>
  );
};
