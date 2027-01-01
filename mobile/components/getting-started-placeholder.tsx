import { ListMessage } from "@/components/list-message";
import { useRouter } from "expo-router";

export const GettingStartedPlaceholder = ({ message }: { message: string }) => {
  const router = useRouter();
  return (
    <ListMessage
      title="You're just getting started."
      description={message}
      action={{ label: "Create your first product", isPrimary: true, onPress: () => router.push("/create-product") }}
    />
  );
};
