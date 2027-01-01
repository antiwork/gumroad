import { Button } from "@/components/ui/button";
import { Text } from "@/components/ui/text";
import { createRoot } from "react-dom/client";
import { type Alert, View } from "react-native";

export const showAlert: typeof Alert.alert = (title, message, buttons = [{ text: "OK" }]) => {
  const container = document.body.appendChild(document.createElement("div"));
  const root = createRoot(container);
  let dialog: HTMLDialogElement | null = null;
  let pressed = buttons.find(({ style }) => style === "cancel");

  root.render(
    <dialog
      ref={(element) => {
        dialog = element;
        element?.showModal();
      }}
      role="alertdialog"
      aria-label={title ?? undefined}
      onClose={() => {
        root.unmount();
        container.remove();
        pressed?.onPress?.();
      }}
      className="m-auto w-80 rounded-surface bg-card p-5 backdrop:bg-scrim"
    >
      <View className="gap-1">
        <Text className="font-bold">{title}</Text>
        {message ? <Text className="text-muted">{message}</Text> : null}
      </View>
      <View className="mt-5 gap-2">
        {buttons.map((button) => (
          <Button
            key={button.text}
            variant={button.style === "destructive" ? "destructive" : "secondary"}
            onPress={() => {
              pressed = button;
              dialog?.close();
            }}
          >
            <Text>{button.text}</Text>
          </Button>
        ))}
      </View>
    </dialog>,
  );
};
