import type * as SecureStore from "expo-secure-store";

// A browser has no place that keeps a secret from scripts, so nothing is kept.
export const getItemAsync: typeof SecureStore.getItemAsync = async () => null;

export const setItemAsync: typeof SecureStore.setItemAsync = async () => undefined;

export const deleteItemAsync: typeof SecureStore.deleteItemAsync = async () => undefined;
