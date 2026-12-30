import { type HeaderAction } from "@/components/tab-stack";
import { useAuth } from "@/lib/auth-context";
import { useRouter } from "expo-router";
import { Alert } from "react-native";

export const useExportAllSalesAction = (): HeaderAction | undefined => {
  const router = useRouter();
  const { isCreator } = useAuth();

  if (isCreator === false) return undefined;

  return {
    label: "Export all sales",
    icon: "arrow-out-up-square-half",
    systemIcon: "square.and.arrow.up",
    onPress: () =>
      Alert.alert("Export all sales", "You'll get a CSV of every sale you've made. Large exports arrive by email.", [
        { text: "Cancel", style: "cancel" },
        { text: "Export", onPress: () => router.push("/sales-export") },
      ]),
  };
};
