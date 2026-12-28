import { MiniAudioPlayer } from "@/components/mini-audio-player";
import { fireEvent, render, screen } from "@testing-library/react-native";
import TrackPlayer from "react-native-track-player";

const mockFullAudioPlayer = jest.fn();
let mockActiveTrack: { url: string; title: string } | undefined;

jest.mock("@/components/styled", () => ({ StyledImage: () => null }));
jest.mock("@/components/full-audio-player", () => ({
  FullAudioPlayer: (props: { visible: boolean }) => {
    mockFullAudioPlayer(props);
    return null;
  },
}));
jest.mock("@/components/use-audio-player-sync", () => ({ withPlayerReady: (component: unknown) => component }));

jest.mock("react-native-track-player", () => ({
  __esModule: true,
  default: { getActiveTrack: jest.fn(), pause: jest.fn() },
  State: { Playing: "playing", Buffering: "buffering", Loading: "loading" },
  usePlaybackState: () => ({ state: "playing" }),
  useActiveTrack: () => mockActiveTrack,
  useProgress: () => ({ position: 30, duration: 120 }),
}));

beforeEach(() => {
  jest.clearAllMocks();
  mockActiveTrack = { url: "https://example.com/audio.mp3", title: "Warm pads" };
  jest.mocked(TrackPlayer.getActiveTrack).mockImplementation(async () => mockActiveTrack);
});

describe("MiniAudioPlayer", () => {
  it("shows nothing until a track is loaded", async () => {
    mockActiveTrack = undefined;
    render(<MiniAudioPlayer />);
    expect(screen.toJSON()).toBeNull();

    mockActiveTrack = { url: "https://example.com/audio.mp3", title: "Warm pads" };
    screen.rerender(<MiniAudioPlayer />);
    expect(await screen.findByText("Warm pads")).toBeTruthy();
  });

  it("opens the full player when tapped", async () => {
    render(<MiniAudioPlayer />);
    await screen.findByText("Warm pads");
    expect(mockFullAudioPlayer).toHaveBeenLastCalledWith(expect.objectContaining({ visible: false }));

    fireEvent.press(screen.getByRole("button", { name: "Warm pads" }));
    expect(mockFullAudioPlayer).toHaveBeenLastCalledWith(expect.objectContaining({ visible: true }));
  });

  it("offers play and skip above the tab bar, and only play in the minimized tab bar", async () => {
    render(<MiniAudioPlayer placement="regular" />);
    expect(await screen.findByLabelText("Pause")).toBeTruthy();
    expect(screen.getByLabelText("Skip forward 30 seconds")).toBeTruthy();

    screen.rerender(<MiniAudioPlayer placement="inline" />);
    expect(screen.getByLabelText("Pause")).toBeTruthy();
    expect(screen.queryByLabelText("Skip forward 30 seconds")).toBeNull();
  });

  it("extends below its controls into the system gesture area when asked", async () => {
    render(<MiniAudioPlayer bottomInset={34} />);
    await screen.findByText("Warm pads");

    expect(screen.getByTestId("mini-audio-player")).toHaveStyle({ paddingBottom: 34 });
  });
});
