const { setAndroidReleaseOptimization } = require("../plugins/android-release-optimization");

const buildProperties = (entries) => entries.map(([key, value]) => ({ type: "property", key, value }));

describe("android release optimization plugin", () => {
  it("turns on R8 minification when the generated project has it missing", () => {
    const properties = buildProperties([["android.useAndroidX", "true"]]);

    setAndroidReleaseOptimization(properties);

    expect(properties).toContainEqual({ type: "property", key: "android.enableMinifyInReleaseBuilds", value: "true" });
  });

  it("turns on R8 minification when the generated project turned it off", () => {
    const properties = buildProperties([["android.enableMinifyInReleaseBuilds", "false"]]);

    setAndroidReleaseOptimization(properties);

    expect(properties.filter((item) => item.key === "android.enableMinifyInReleaseBuilds")).toEqual([
      { type: "property", key: "android.enableMinifyInReleaseBuilds", value: "true" },
    ]);
  });

  it("leaves the other gradle properties alone", () => {
    const properties = buildProperties([["android.enablePngCrunchInReleaseBuilds", "true"]]);

    setAndroidReleaseOptimization(properties);

    expect(properties).toContainEqual({ type: "property", key: "android.enablePngCrunchInReleaseBuilds", value: "true" });
  });
});
