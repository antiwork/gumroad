import { TabStack } from "@/components/tab-stack";
import { Stack } from "expo-router";
import { Platform } from "react-native";

export default function SearchLayout() {
  return Platform.OS === "ios" ? <TabStack title="Search" /> : <Stack screenOptions={{ headerShown: false }} />;
}
