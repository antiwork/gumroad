import { Screen } from "@/components/ui/screen";
import { render, screen } from "@testing-library/react-native";
import { Text } from "react-native";

describe("Screen", () => {
  it("stays in the native tree so the system bars can find the scroll view inside it", () => {
    render(
      <Screen testID="screen">
        <Text>Content</Text>
      </Screen>,
    );

    expect(screen.getByTestId("screen").props.collapsable).toBe(false);
  });
});
