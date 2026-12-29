import { Screen } from "@/components/ui/screen";
import { act, render, screen } from "@testing-library/react-native";
import { DeviceEventEmitter, Platform, Text } from "react-native";

const showKeyboard = (height: number) =>
  act(() => DeviceEventEmitter.emit("keyboardDidShow", { endCoordinates: { height } }));

describe("Screen", () => {
  const originalOS = Platform.OS;
  afterEach(() => {
    Platform.OS = originalOS;
  });

  it("ends above the Android keyboard while it is open", () => {
    Platform.OS = "android";
    render(
      <Screen testID="screen" avoidKeyboard>
        <Text>Content</Text>
      </Screen>,
    );

    showKeyboard(300);
    expect(screen.getByTestId("screen")).toHaveStyle({ paddingBottom: 300 });

    act(() => DeviceEventEmitter.emit("keyboardDidHide", {}));
    expect(screen.getByTestId("screen")).toHaveStyle({ paddingBottom: 0 });
  });

  it("leaves the keyboard to the web view on iOS", () => {
    Platform.OS = "ios";
    render(
      <Screen testID="screen" avoidKeyboard>
        <Text>Content</Text>
      </Screen>,
    );

    showKeyboard(300);
    expect(screen.getByTestId("screen")).toHaveStyle({ paddingBottom: 0 });
  });

  it("stays in the native tree so the system bars can find the scroll view inside it", () => {
    render(
      <Screen testID="screen">
        <Text>Content</Text>
      </Screen>,
    );

    expect(screen.getByTestId("screen").props.collapsable).toBe(false);
  });
});
