import { getSavedTab, saveLastTab } from "@/lib/tab-preference";
import * as SecureStore from "expo-secure-store";

jest.mock("expo-secure-store", () => ({
  getItemAsync: jest.fn(),
  setItemAsync: jest.fn(async () => {}),
}));

describe("tab preference", () => {
  beforeEach(() => jest.clearAllMocks());

  it("restores a saved tab", async () => {
    jest.mocked(SecureStore.getItemAsync).mockResolvedValue("library");

    await expect(getSavedTab()).resolves.toBe("library");
  });

  it("ignores a tab saved by an older version that no longer exists", async () => {
    jest.mocked(SecureStore.getItemAsync).mockResolvedValue("agent");

    await expect(getSavedTab()).resolves.toBeNull();
  });

  it("saves the main tabs but not search", () => {
    saveLastTab("products");
    saveLastTab("search");

    expect(SecureStore.setItemAsync).toHaveBeenCalledTimes(1);
    expect(SecureStore.setItemAsync).toHaveBeenCalledWith("gumroad_last_tab", "products");
  });
});
