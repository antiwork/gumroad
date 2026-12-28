const loadLargeTitleHeaderOptions = ({ hasLiquidGlass }: { hasLiquidGlass: boolean }) => {
  let options = {};
  jest.isolateModules(() => {
    jest.doMock("@/lib/liquid-glass", () => ({ hasLiquidGlass }));
    options = require("@/lib/header-options").largeTitleHeaderOptions;
  });
  return options;
};

describe("largeTitleHeaderOptions", () => {
  it("leaves the background to the system where Liquid Glass is available", () => {
    const options = loadLargeTitleHeaderOptions({ hasLiquidGlass: true });

    expect(options).toHaveProperty("headerLargeTitleEnabled", true);
    expect(options).not.toHaveProperty("headerBlurEffect");
  });

  it("blurs rows behind the collapsed title on older iOS versions", () => {
    const options = loadLargeTitleHeaderOptions({ hasLiquidGlass: false });

    expect(options).toMatchObject({
      headerLargeTitleEnabled: true,
      headerBlurEffect: "systemChromeMaterial",
      headerLargeStyle: { backgroundColor: "transparent" },
    });
  });
});
