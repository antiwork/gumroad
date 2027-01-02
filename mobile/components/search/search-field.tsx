import { AccountButton } from "@/components/account-button";
import { LineIcon } from "@/components/icon";
import { cn } from "@/lib/utils";
import { Stack } from "expo-router";
import { type Ref, useImperativeHandle, useRef } from "react";
import { Platform, TextInput, type TextInputInstance, TouchableOpacity, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { type SearchBarCommands } from "react-native-screens";
import { useCSSVariable } from "uniwind";

const SAME_TAP_MS = 500;
const isPad = Platform.OS === "ios" && Platform.isPad;

export interface SearchFieldHandle {
  focus: () => void;
}

interface SearchFieldProps {
  ref: Ref<SearchFieldHandle>;
  value: string;
  placeholder: string;
  onChangeText: (text: string) => void;
  onCancel: () => void;
}

const HeaderSearchField = ({ ref, value, placeholder, onChangeText, onCancel }: SearchFieldProps) => {
  const searchBar = useRef<SearchBarCommands>(null);
  const focusRequestedAt = useRef(0);
  const fill = useCSSVariable("--color-secondary") as string;
  useImperativeHandle(ref, () => {
    const focus = () => {
      focusRequestedAt.current = Date.now();
      searchBar.current?.focus();
    };
    return { focus };
  }, []);

  // iPadOS closes an empty search on any tap outside the field, even on the tap that asked for focus.
  const handleCancel = () => {
    const closedBySameTap = !value && Date.now() - focusRequestedAt.current < SAME_TAP_MS;
    if (closedBySameTap) searchBar.current?.focus();
    else onCancel();
  };

  return (
    <Stack.SearchBar
      ref={searchBar}
      placeholder={placeholder}
      autoCapitalize="none"
      hideWhenScrolling={false}
      placement="stacked"
      barTintColor={fill}
      hideNavigationBar={!isPad}
      onChangeText={(event) => onChangeText(event.nativeEvent.text)}
      onCancelButtonPress={handleCancel}
    />
  );
};

const InlineSearchField = ({ ref, value, placeholder, onChangeText, onCancel }: SearchFieldProps) => {
  const insets = useSafeAreaInsets();
  const input = useRef<TextInputInstance>(null);
  const [muted, foreground] = useCSSVariable(["--color-muted", "--color-foreground"]) as string[];
  useImperativeHandle(ref, () => ({ focus: () => input.current?.focus() }), []);

  return (
    <View
      className={cn("flex-row items-center pr-4 pb-1", Platform.OS !== "web" && "pl-4")}
      style={{ paddingTop: insets.top + 4 }}
    >
      <AccountButton />
      <View className="h-12 flex-1 flex-row items-center gap-2 rounded-full bg-secondary px-4 web:focus-within:outline-2">
        <LineIcon name="search" size={20} className="text-muted" />
        <TextInput
          ref={input}
          testID="search-field"
          className="flex-1 py-0 font-sans text-base text-foreground web:outline-none"
          placeholder={placeholder}
          placeholderTextColor={muted}
          cursorColor={foreground}
          value={value}
          onChangeText={onChangeText}
          autoCapitalize="none"
          autoCorrect={false}
          returnKeyType="search"
        />
        {value ? (
          <TouchableOpacity
            accessibilityRole="button"
            accessibilityLabel="Clear search"
            hitSlop={12}
            onPress={onCancel}
          >
            <LineIcon name="x" size={20} className="text-muted" />
          </TouchableOpacity>
        ) : null}
      </View>
    </View>
  );
};

export const SearchField = Platform.OS === "ios" ? HeaderSearchField : InlineSearchField;
