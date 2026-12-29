import { SalePurchase } from "@/components/dashboard/use-sales-analytics";
import { ListRow } from "@/components/list-row";
import { Text } from "@/components/ui/text";
import { Badge } from "../ui/badge";

export const SaleItem = ({ sale, onPress }: { sale: SalePurchase; onPress: () => void }) => (
  <ListRow
    thumbnailUrl={sale.product_thumbnail_url}
    title={sale.product_name}
    badge={<StatusBadge sale={sale} />}
    value={sale.formatted_total_price}
    subtitle={
      <Text className="text-sm text-muted" numberOfLines={1}>
        {sale.email}
      </Text>
    }
    detail={sale.timestamp}
    onPress={onPress}
  />
);

const StatusBadge = ({ sale }: { sale: SalePurchase }) => {
  if (sale.chargedback)
    return (
      <Badge variant="destructive" className="rounded-full">
        <Text>Chargedback</Text>
      </Badge>
    );
  if (sale.refunded)
    return (
      <Badge variant="muted">
        <Text>Refunded</Text>
      </Badge>
    );
  if (sale.partially_refunded)
    return (
      <Badge variant="muted">
        <Text>Partially refunded</Text>
      </Badge>
    );
  return null;
};
