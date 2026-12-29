import { Tabs } from "@/components/ui/tabs";
import { fireEvent, render, screen } from "@testing-library/react-native";
import { Platform } from "react-native";

const mockSegmentedControl = jest.fn();

jest.mock("@/components/ui/segmented-control", () => ({
  SegmentedControl: (props: unknown) => {
    mockSegmentedControl(props);
    return null;
  },
}));

const options = [
  { label: "Sales", value: "sales" },
  { label: "Referrers", value: "traffic" },
];

describe("Tabs", () => {
  const originalOS = Platform.OS;

  afterEach(() => {
    Platform.OS = originalOS;
    mockSegmentedControl.mockClear();
  });

  it("is the system segmented control on iOS", () => {
    Platform.OS = "ios";
    const handleChange = jest.fn();
    render(<Tabs options={options} value="sales" onChange={handleChange} />);

    expect(mockSegmentedControl).toHaveBeenCalledWith({ options, value: "sales", onChange: handleChange });
    expect(screen.queryByRole("tab")).toBeNull();
  });

  it("marks the current tab and reports the one that was pressed on Android", () => {
    Platform.OS = "android";
    const handleChange = jest.fn();
    render(<Tabs options={options} value="sales" onChange={handleChange} />);

    expect(screen.getByRole("tab", { name: "Sales" })).toBeSelected();
    expect(screen.getByRole("tab", { name: "Referrers" })).not.toBeSelected();

    fireEvent.press(screen.getByRole("tab", { name: "Referrers" }));
    expect(handleChange).toHaveBeenCalledWith("traffic");
  });
});
