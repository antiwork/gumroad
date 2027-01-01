import { useState } from "react";
import { useCSSVariable } from "uniwind";

export const usePullToRefresh = (refresh: () => Promise<unknown>) => {
  const [refreshing, setRefreshing] = useState(false);
  const [accent, card] = useCSSVariable(["--color-accent", "--color-card"]) as [string, string];

  const onRefresh = async () => {
    setRefreshing(true);
    try {
      await refresh();
    } finally {
      setRefreshing(false);
    }
  };

  // iOS reads tintColor. Android reads the other two, and without them it draws a black arrow on a white disc.
  const colors = { tintColor: accent, colors: [accent], progressBackgroundColor: card };

  return { refreshing, onRefresh, refreshControlProps: { refreshing, onRefresh, ...colors } };
};
