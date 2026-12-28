import createConfig from "../app.config";

describe("app.config", () => {
  const config = createConfig({ config: {} } as never);

  it("declares camera and microphone usage descriptions so WebView media capture cannot crash the app", () => {
    expect(config.ios?.infoPlist?.NSCameraUsageDescription).toEqual(expect.any(String));
    expect(config.ios?.infoPlist?.NSMicrophoneUsageDescription).toEqual(expect.any(String));
  });

  it("keeps the photo library save usage description", () => {
    expect(config.ios?.infoPlist?.NSPhotoLibraryAddUsageDescription).toEqual(expect.any(String));
  });

  it("does not opt out of the current iOS design, which is what draws the glass tab bar", () => {
    expect(config.ios?.infoPlist).not.toHaveProperty("UIDesignRequiresCompatibility");
  });

  it("allows fullscreen video to rotate while the rest of the app starts in portrait", () => {
    expect(config.orientation).toBe("default");
    expect(config.ios?.requireFullScreen).toBeUndefined();
    expect(config.plugins).toContain("./plugins/android-portrait-orientation");
    expect(config.plugins).toContainEqual([
      "expo-screen-orientation",
      {
        initialOrientation: "PORTRAIT_UP",
      },
    ]);
  });

  it("turns on R8 for Android release builds, which Play requires for apps over 10 MB of DEX", () => {
    expect(config.plugins).toContain("./plugins/android-release-optimization");
  });

  it("declares the light, dark and tinted iOS icons so prebuild writes all three asset appearances", () => {
    expect(config.ios?.icon).toEqual({
      light: "./assets/images/icon.png",
      dark: "./assets/images/icon-dark.png",
      tinted: "./assets/images/icon-tinted.png",
    });
  });
});
