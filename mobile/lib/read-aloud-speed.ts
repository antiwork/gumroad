import * as SecureStore from "expo-secure-store";
import { Platform } from "react-native";

export const READ_ALOUD_SPEEDS = [1, 1.25, 1.5, 2, 0.75] as const;
export type ReadAloudSpeed = (typeof READ_ALOUD_SPEEDS)[number];
const READ_ALOUD_SPEED_KEY = "read_aloud_speed";

// The iOS rate is not a multiplier: 2 speaks about 4 times as fast. Values measured with AVSpeechSynthesizer.
const IOS_RATES: Record<ReadAloudSpeed, number> = { 0.75: 0.46, 1: 1, 1.25: 1.085, 1.5: 1.174, 2: 1.345 };

export const speechRate = (speed: ReadAloudSpeed) => (Platform.OS === "ios" ? IOS_RATES[speed] : speed);

export const nextSpeed = (speed: ReadAloudSpeed) =>
  READ_ALOUD_SPEEDS[(READ_ALOUD_SPEEDS.indexOf(speed) + 1) % READ_ALOUD_SPEEDS.length]!;

export const getStoredReadAloudSpeed = async () => {
  const stored = Number(await SecureStore.getItemAsync(READ_ALOUD_SPEED_KEY));
  return READ_ALOUD_SPEEDS.find((speed) => speed === stored) ?? null;
};

export const setStoredReadAloudSpeed = (speed: ReadAloudSpeed) =>
  SecureStore.setItemAsync(READ_ALOUD_SPEED_KEY, speed.toString());
