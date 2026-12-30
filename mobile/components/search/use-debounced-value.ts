import { useEffect, useState } from "react";

const SEARCH_DEBOUNCE_MS = 300;

export const useDebouncedValue = <Value>(value: Value) => {
  const [debouncedValue, setDebouncedValue] = useState(value);

  useEffect(() => {
    const timer = setTimeout(() => setDebouncedValue(value), SEARCH_DEBOUNCE_MS);
    return () => clearTimeout(timer);
  }, [value]);

  return debouncedValue;
};
