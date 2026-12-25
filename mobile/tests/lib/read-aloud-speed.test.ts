import { getStoredReadAloudSpeed, nextSpeed, READ_ALOUD_SPEEDS, speechRate } from "@/lib/read-aloud-speed";
import * as SecureStore from "expo-secure-store";
import { Platform } from "react-native";

jest.mock("expo-secure-store", () => ({ getItemAsync: jest.fn(async () => null), setItemAsync: jest.fn() }));

describe("read aloud speed", () => {
  it("steps through every speed and returns to normal", () => {
    const seen = READ_ALOUD_SPEEDS.map((_, index) => {
      let speed: (typeof READ_ALOUD_SPEEDS)[number] = 1;
      for (let step = 0; step < index; step++) speed = nextSpeed(speed);
      return speed;
    });
    expect(seen).toEqual([1, 1.25, 1.5, 2, 0.75]);
    expect(nextSpeed(0.75)).toBe(1);
  });

  it("passes the speed as it is on Android, and corrects it on iOS", () => {
    const platform = jest.replaceProperty(Platform, "OS", "android");
    expect(READ_ALOUD_SPEEDS.map(speechRate)).toEqual([1, 1.25, 1.5, 2, 0.75]);
    platform.replaceValue("ios");
    expect(speechRate(1)).toBe(1);
    expect(speechRate(2)).toBeLessThan(1.5);
    platform.restore();
  });

  it("ignores a stored speed that is not offered", async () => {
    jest.mocked(SecureStore.getItemAsync).mockResolvedValueOnce("3");
    expect(await getStoredReadAloudSpeed()).toBeNull();
  });
});
