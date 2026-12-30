import { Button } from "@/components/ui/button";
import { Text } from "@/components/ui/text";
import { useRouter } from "expo-router";
import { View } from "react-native";

export const GettingStartedPlaceholder = ({ message }: { message: string }) => {
  const router = useRouter();
  return (
    <View className="items-center gap-4 px-8 py-24">
      <Text className="text-center font-sans text-2xl text-foreground">You&apos;re just getting started.</Text>
      <Text className="text-center font-sans text-base text-muted">{message}</Text>
      <Button variant="accent" className="mt-2" onPress={() => router.push("/create-product")}>
        <Text>Create your first product</Text>
      </Button>
    </View>
  );
};
