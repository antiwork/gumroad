import { useIsFocused } from "expo-router";
import { useState } from "react";

// Native tabs mount every tab at launch, so a tab waits for its first visit before it loads anything.
export const useHasBeenOpened = () => {
  const isFocused = useIsFocused();
  const [hasBeenOpened, setHasBeenOpened] = useState(isFocused);
  if (isFocused && !hasBeenOpened) setHasBeenOpened(true);
  return hasBeenOpened;
};
