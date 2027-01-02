import createOrderedStyleSheet from "react-native-web/dist/exports/StyleSheet/dom/createOrderedCSSStyleSheet";

const BASE_STYLES = 1;

// React Native Web's base styles must lose to the app's classes, so they go into a layer of their own.
// Uniwind 1.2 moves them there only once, when it starts, and a style that comes later gets lost.
// Uniwind 1.3 does the same as this file, which can then go.
const createLayeredStyleSheet = (sheet) => {
  // Uniwind finds the styles to move by this id.
  sheet.ownerNode.removeAttribute("id");
  sheet.insertRule("@layer rnw {}", 0);

  const base = createOrderedStyleSheet(sheet.cssRules[0]);
  const rest = createOrderedStyleSheet({
    insertRule: (rule, index) => sheet.insertRule(rule, index + 1),
    cssRules: {
      get length() {
        return sheet.cssRules.length - 1;
      },
    },
  });

  return { insert: (rule, group) => (group <= BASE_STYLES ? base : rest).insert(rule, group) };
};

export default createLayeredStyleSheet;
