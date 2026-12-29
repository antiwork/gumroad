import { Text, TextClassContext } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import { View, type ViewProps, type ViewInstance, type TextInstance } from "react-native";

function Card({ className, ...props }: ViewProps & React.RefAttributes<ViewInstance>) {
  return (
    <TextClassContext.Provider value="text-card-foreground">
      <View
        className={cn("flex flex-col overflow-hidden rounded-3xl bg-background dark:bg-body-bg", className)}
        {...props}
      />
    </TextClassContext.Provider>
  );
}

function CardHeader({ className, ...props }: ViewProps & React.RefAttributes<ViewInstance>) {
  return <View className={cn("flex flex-col gap-1.5 px-4 pt-4", className)} {...props} />;
}

function CardTitle({ className, ...props }: React.ComponentProps<typeof Text> & React.RefAttributes<TextInstance>) {
  return <Text role="heading" aria-level={3} className={cn("leading-tight font-bold", className)} {...props} />;
}

function CardDescription({
  className,
  ...props
}: React.ComponentProps<typeof Text> & React.RefAttributes<TextInstance>) {
  return <Text className={cn("text-sm text-muted-foreground", className)} {...props} />;
}

function CardContent({ className, ...props }: ViewProps & React.RefAttributes<ViewInstance>) {
  return <View className={cn("mx-4 py-4", className)} {...props} />;
}

function CardFooter({ className, ...props }: ViewProps & React.RefAttributes<ViewInstance>) {
  return <View className={cn("flex flex-row items-center p-4", className)} {...props} />;
}

export { Card, CardContent, CardDescription, CardFooter, CardHeader, CardTitle };
