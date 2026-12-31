import fs from "fs";
import path from "path";

const read = (file: string) => fs.readFileSync(path.join(__dirname, "../../..", file), "utf8");
const pageColor = (css: string, start: string, name: string) => {
  const block = css.slice(css.indexOf(start));
  return new RegExp(`${name}:\\s*(#[0-9a-f]{6})`, "u").exec(block)?.[1];
};

describe("dark page color", () => {
  it("is the same in the app and in the web pages it shows", () => {
    const app = pageColor(read("mobile/app/global.css"), "@variant dark", "--color-body-bg");
    const web = pageColor(
      read("app/javascript/stylesheets/tailwind.css"),
      "@media (prefers-color-scheme: dark) {\n    html[data-mobile-app]",
      "--body-bg",
    );

    expect(app).toBe("#000000");
    expect(web).toBe(app);
  });
});
