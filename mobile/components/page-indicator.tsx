import { FloatingButton } from "@/components/ui/floating";
import { Input } from "@/components/ui/input";
import { Text } from "@/components/ui/text";
import { useEffect, useRef, useState } from "react";
import { Keyboard, Platform, View, type TextInputInstance } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

const BOTTOM_MARGIN = 8;

export const PageIndicator = ({
  currentPage,
  totalPages,
  onJumpToPage,
}: {
  currentPage: number;
  totalPages: number;
  onJumpToPage: (page: number) => void;
}) => {
  const [isEditing, setIsEditing] = useState(false);
  const [inputValue, setInputValue] = useState("");
  const inputRef = useRef<TextInputInstance>(null);
  const [keyboardHeight, setKeyboardHeight] = useState(0);
  const { bottom: safeAreaBottom } = useSafeAreaInsets();

  useEffect(() => {
    const showEvent = Platform.OS === "ios" ? "keyboardWillShow" : "keyboardDidShow";
    const hideEvent = Platform.OS === "ios" ? "keyboardWillHide" : "keyboardDidHide";
    const showSub = Keyboard.addListener(showEvent, (e) => setKeyboardHeight(e.endCoordinates.height));
    const hideSub = Keyboard.addListener(hideEvent, () => {
      setKeyboardHeight(0);
      if (Platform.OS === "android") setIsEditing(false);
    });
    return () => {
      showSub.remove();
      hideSub.remove();
    };
  }, []);

  const handleSubmit = () => {
    const page = parseInt(inputValue, 10);
    if (page >= 1 && page <= totalPages) {
      onJumpToPage(page);
    }
    setIsEditing(false);
    Keyboard.dismiss();
  };

  return (
    <View
      pointerEvents="box-none"
      className="absolute inset-x-0 items-center"
      style={{
        bottom:
          keyboardHeight > 0
            ? keyboardHeight + (Platform.OS === "android" ? safeAreaBottom : 0) + BOTTOM_MARGIN
            : safeAreaBottom + BOTTOM_MARGIN,
      }}
    >
      <FloatingButton
        accessibilityLabel={`Page ${currentPage} of ${totalPages}`}
        onPress={() => {
          if (isEditing) {
            inputRef.current?.focus();
            return;
          }
          setInputValue(String(currentPage));
          setIsEditing(true);
          if (Platform.OS === "ios") {
            requestAnimationFrame(() => inputRef.current?.focus());
          }
        }}
        className="gap-2 px-4"
      >
        {isEditing ? (
          <>
            <Text className="text-muted">Jump to</Text>
            <Input
              row
              ref={inputRef}
              value={inputValue}
              onChangeText={setInputValue}
              onSubmitEditing={handleSubmit}
              onBlur={() => setIsEditing(false)}
              keyboardType={Platform.OS === "ios" ? "number-pad" : "numeric"}
              returnKeyType="go"
              autoFocus={Platform.OS === "android"}
              selectTextOnFocus
              className="min-h-0 min-w-8 px-0 py-0 text-center font-bold"
            />
            <Text className="text-muted">/ {totalPages}</Text>
          </>
        ) : (
          <Text className="font-bold">
            {currentPage} / {totalPages}
          </Text>
        )}
      </FloatingButton>
    </View>
  );
};
