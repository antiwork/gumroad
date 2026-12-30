import { type Purchase } from "@/components/library/use-purchases";
import { ListRow } from "@/components/list-row";
import { StyledImage } from "@/components/styled";
import { Badge } from "@/components/ui/badge";
import { Text } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import { ComponentProps } from "react";
import { View } from "react-native";

export const CreatorByline = ({ purchase, className }: { purchase: Purchase; className?: string }) => (
  <View className={cn("flex-row items-center gap-1.5", className)}>
    <StyledImage
      source={{ uri: purchase.creator_profile_picture_url }}
      className="size-4 rounded-full bg-body-bg"
      autoplay={false}
    />
    <Text className="shrink text-sm text-muted" numberOfLines={1}>
      {purchase.creator_name}
    </Text>
  </View>
);

export const LibraryItem = ({
  purchase,
  ...props
}: { purchase: Purchase } & Omit<ComponentProps<typeof ListRow>, "title" | "thumbnailUrl" | "subtitle" | "badge">) => (
  <ListRow
    {...props}
    thumbnailUrl={purchase.thumbnail_url}
    title={purchase.name}
    badge={
      purchase.is_archived ? (
        <Badge variant="muted">
          <Text>Archived</Text>
        </Badge>
      ) : null
    }
    subtitle={<CreatorByline purchase={purchase} />}
  />
);
