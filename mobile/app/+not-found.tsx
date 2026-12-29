import { ListMessage } from "@/components/list-message";
import { Screen } from "@/components/ui/screen";
import { useRouter } from "expo-router";

export default function NotFoundScreen() {
  const router = useRouter();

  return (
    <Screen className="bg-background">
      <ListMessage
        className="flex-1 justify-center"
        title="Page not found"
        description="The page you're looking for doesn't exist."
        action={{ label: "Go back", onPress: () => router.back() }}
      />
    </Screen>
  );
}
