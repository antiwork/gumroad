import { SalePurchase } from "@/components/dashboard/use-sales-analytics";
import { ListRow } from "@/components/list-row";
import { Badge } from "@/components/ui/badge";
import { Text } from "@/components/ui/text";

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
      <Badge destructive>
        <Text>Chargedback</Text>
      </Badge>
    );
  if (sale.refunded)
    return (
      <Badge>
        <Text>Refunded</Text>
      </Badge>
    );
  if (sale.partially_refunded)
    return (
      <Badge>
        <Text>Partially refunded</Text>
      </Badge>
    );
  return null;
};
