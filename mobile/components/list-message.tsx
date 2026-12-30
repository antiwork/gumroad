import { Button } from "@/components/ui/button";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Text } from "@/components/ui/text";
import { View } from "react-native";

export const ListMessage = ({
  title,
  description,
  action,
}: {
  title: string;
  description?: string;
  action?: { label: string; onPress: () => void; disabled?: boolean };
}) => (
  <View className="items-center gap-2 px-8 py-24">
    <Text className="text-center text-lg font-bold">{title}</Text>
    {description ? <Text className="text-center text-muted">{description}</Text> : null}
    {action ? (
      <Button variant="outline" className="mt-2 rounded-full" disabled={action.disabled} onPress={action.onPress}>
        <Text>{action.label}</Text>
      </Button>
    ) : null}
  </View>
);

export const ListRetry = ({ message, onRetry }: { message: string; onRetry: () => void }) => (
  <View className="items-center gap-3 py-4">
    <Text className="text-center text-muted">{message}</Text>
    <Button variant="outline" className="rounded-full" onPress={onRetry}>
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
  <View className="items-center py-4">
    <LoadingSpinner size="small" />
  </View>
);
