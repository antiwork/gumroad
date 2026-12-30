import { UnderlineTabs } from "@/components/ui/underline-tabs";
import { fireEvent, render, screen } from "@testing-library/react-native";

const options = [
  { label: "Sales", value: "sales" },
  { label: "Traffic", value: "traffic" },
];

describe("UnderlineTabs", () => {
  it("marks the current tab and reports the one that was pressed", () => {
    const handleChange = jest.fn();
    render(<UnderlineTabs options={options} value="sales" onChange={handleChange} />);

    expect(screen.getByRole("tab", { name: "Sales" })).toBeSelected();
    expect(screen.getByRole("tab", { name: "Traffic" })).not.toBeSelected();

    fireEvent.press(screen.getByRole("tab", { name: "Traffic" }));
    expect(handleChange).toHaveBeenCalledWith("traffic");
  });
});
