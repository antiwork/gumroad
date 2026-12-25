const { withGradleProperties } = require("expo/config-plugins");

const setProperty = (properties, key, value) => {
  const existing = properties.find((item) => item.type === "property" && item.key === key);
  if (existing) {
    existing.value = value;
    return;
  }
  properties.push({ type: "property", key, value });
};

module.exports = (config) =>
  withGradleProperties(config, (config) => {
    setProperty(config.modResults, "android.enableMinifyInReleaseBuilds", "true");
    return config;
  });

module.exports.setAndroidReleaseOptimization = (properties) => {
  setProperty(properties, "android.enableMinifyInReleaseBuilds", "true");
  return properties;
};
