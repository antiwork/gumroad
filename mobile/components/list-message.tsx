import { Button } from "@/components/ui/button";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Text } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import { View } from "react-native";

export const ListMessage = ({
  title,
  description,
  action,
  className,
}: {
  title: string;
  description?: string;
  action?: { label: string; onPress: () => void; disabled?: boolean; isPrimary?: boolean };
  className?: string;
}) => (
  <View className={cn("items-center gap-2 px-8 py-24", className)}>
    <Text className="text-center text-lg font-bold">{title}</Text>
    {description ? <Text className="text-center text-muted">{description}</Text> : null}
    {action ? (
      <Button
        variant={action.isPrimary ? "primary" : "secondary"}
        className="mt-2"
        disabled={action.disabled}
        onPress={action.onPress}
      >
        <Text>{action.label}</Text>
      </Button>
    ) : null}
  </View>
);

export const ListRetry = ({ message, onRetry }: { message: string; onRetry: () => void }) => (
  <View className="items-center gap-4 pb-4">
    <Text className="text-center text-muted">{message}</Text>
    <Button onPress={onRetry}>
      <Text>Retry</Text>
    </Button>
  </View>
);

export const ListLoading = () => (
  <View className="items-center py-24">
    <LoadingSpinner size="large" />
  </View>
);

export const ListLoadingMore = () => (
  <View className="items-center pb-4">
    <LoadingSpinner size="small" />
  </View>
);
