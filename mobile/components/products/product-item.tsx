import { ListRow } from "@/components/list-row";
import { SellerProduct } from "@/components/products/use-products";
import { Badge } from "@/components/ui/badge";
import { Text } from "@/components/ui/text";

const statusLabel = (status: SellerProduct["status"]) => {
  if (status === "unpublished") return "Unpublished";
  if (status === "preorder") return "Preorder";
  return null;
};

export const ProductItem = ({
  product,
  onPress,
  onLongPress,
}: {
  product: SellerProduct;
  onPress: () => void;
  onLongPress?: () => void;
}) => {
  const label = statusLabel(product.status);

  return (
    <ListRow
      accessibilityLabel={product.name}
      thumbnailUrl={product.thumbnail_url}
      title={product.name}
      badge={
        label ? (
          <Badge variant="muted">
            <Text>{label}</Text>
          </Badge>
        ) : null
      }
      subtitle={
        <Text className="text-sm text-muted" numberOfLines={1}>
          {product.price_formatted}
        </Text>
      }
      onPress={onPress}
      onLongPress={onLongPress}
    />
  );
};
