import { ListRow } from "@/components/list-row";
import { Text } from "@/components/ui/text";
import { render, screen } from "@testing-library/react-native";

const mockUseLargeText = jest.fn();

jest.mock("@/components/styled", () => ({ StyledImage: () => null }));
jest.mock("@/lib/text-size", () => ({ useLargeText: () => mockUseLargeText() }));

const renderRow = () =>
  render(
    <ListRow
      title="480 hand-drawn icons"
      value="$32"
      subtitle={<Text>nina.sato@example.com</Text>}
      detail="about 7 hours ago"
      onPress={jest.fn()}
    />,
  );

describe("ListRow", () => {
  it("keeps the title on one line at the usual text sizes", () => {
    mockUseLargeText.mockReturnValue(false);
    renderRow();

    expect(screen.getByText("480 hand-drawn icons").props.numberOfLines).toBe(1);
  });

  it("gives the title a second line and still shows every part at accessibility text sizes", () => {
    mockUseLargeText.mockReturnValue(true);
    renderRow();

    expect(screen.getByText("480 hand-drawn icons").props.numberOfLines).toBe(2);
    for (const text of ["nina.sato@example.com", "$32", "about 7 hours ago"]) {
      expect(screen.getByText(text)).toBeTruthy();
    }
  });
});
