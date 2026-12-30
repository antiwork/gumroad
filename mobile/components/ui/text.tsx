import { cn } from "@/lib/utils";
import { createContext, useContext, type ComponentProps } from "react";
import { Text as RNText } from "react-native";

export const TextClassContext = createContext<string | undefined>(undefined);

export const Text = ({ className, ...props }: ComponentProps<typeof RNText>) => {
  const textClass = useContext(TextClassContext);
  return <RNText className={cn("font-sans text-base text-foreground", textClass, className)} {...props} />;
};
