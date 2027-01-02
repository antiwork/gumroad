// @vitest-environment happy-dom
import { cleanup, render } from "@testing-library/react";
import { readdirSync } from "node:fs";
import { resolve } from "node:path";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import Api from "$app/pages/Public/Api";
import Ping from "$app/pages/Public/Ping";

// The Markdown copies leave license devices out until the license_device_limit switch is removed.
vi.mock("@inertiajs/react", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@inertiajs/react")>()),
  usePage: () => ({ props: { license_device_limit_enabled: false } }),
}));
vi.mock("$app/components/Developer/Layout", () => ({
  Layout: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
}));

const ORIGIN = "https://gumroad.com";
const DOCS_DIRECTORY = "../../../views/public/markdown";

const isResource = (element: Element) =>
  element.parentElement?.tagName === "ARTICLE" && element.querySelector('[role="heading"]') !== null;

// Markdown has no anchors, so a link to a part of the same page keeps only its text.
const linkUrl = (link: Element) => {
  const href = link.getAttribute("href") ?? "#";
  if (!href.startsWith("#")) return new URL(href, ORIGIN).href;
  const target = document.getElementById(href.slice(1));
  const resource = [...document.querySelectorAll("article > *")].filter(isResource).find((section) => section.contains(target));
  return resource && !resource.contains(link) ? `${ORIGIN}/api/${resource.id}.md` : null;
};

const isField = (element: Element | null) =>
  element?.tagName === "P" && element.firstChild?.nodeName === "STRONG" && !element.querySelector("br");

const tableMarkdown = (table: Element) => {
  const rows = [...table.querySelectorAll("tr")].map((row) => {
    const cells = [...row.children].map((cell) => childrenMarkdown(cell).trim().replaceAll("|", "\\|"));
    return `| ${cells.join(" | ")} |`;
  });
  const divider = `|${" --- |".repeat(table.querySelectorAll("th").length)}`;
  return `\n\n${[rows[0], divider, ...rows.slice(1)].join("\n")}\n\n`;
};

const childrenMarkdown = (node: Node) => [...node.childNodes].map(toMarkdown).join("");

const toMarkdown = (node: Node): string => {
  if (!(node instanceof Element)) return (node.textContent ?? "").replace(/\s+/gu, " ");
  // The phone layout of a table repeats the column name in every cell.
  if (node.classList.contains("lg:hidden")) return "";
  if (node.getAttribute("role") === "heading") {
    return `\n\n### ${[...node.childNodes].map(toMarkdown).join(" ")}\n\n`;
  }
  const content = childrenMarkdown(node);
  switch (node.tagName) {
    case "H1":
    case "H2":
    case "H4":
    case "H5":
      return `\n\n${"#".repeat(Number(node.tagName[1]))} ${content}\n\n`;
    case "P":
      return isField(node) ? `\n- ${content}\n` : `\n\n${content}\n\n`;
    case "DIV":
      // A response field lists its nested fields in the element after its own line.
      return isField(node.previousElementSibling) ? content.replace(/^(?=.)/gmu, "  ") : content;
    case "LI":
      return `\n- ${content}`;
    case "UL":
    case "OL":
      return `\n\n${content}\n\n`;
    case "FIGCAPTION":
      return `\n\n${content.replace(/:$/u, "")}:`;
    case "PRE":
      return `\n\n\`\`\`\n${node.textContent.trim()}\n\`\`\`\n\n`;
    case "TABLE":
      return tableMarkdown(node);
    case "STRONG":
      return `**${content}**`;
    case "EM":
      return `*${content}*`;
    case "CODE":
      return `\`${content}\``;
    case "BR":
      return "\n\n";
    case "A": {
      const url = linkUrl(node);
      return url ? `[${content}](${url})` : content;
    }
    default:
      return content;
  }
};

const tidy = (markdown: string) =>
  `${markdown
    .replace(/[ \t]+$/gmu, "")
    .replace(/\n{3,}/gu, "\n\n")
    .replace(/^( *- .*)\n\n(?= *- )/gmu, "$1\n")
    .trim()}\n`;

const renderArticle = (page: React.ReactElement) => {
  const article = render(page).container.querySelector("article");
  if (!article) throw new Error("The page has no <article>");
  return article;
};

const endpointLine = (heading: Element) => {
  const [method] = heading.children;
  // A description can hold a <pre> with an example before the one with the URL.
  const url = [...(heading.parentElement?.querySelectorAll("pre") ?? [])]
    .map((pre) => pre.textContent)
    .find((text) => text.startsWith("https://"));
  const description = heading.nextElementSibling;
  if (!method || !url || !description) return null;
  const [firstLine = ""] = tidy(toMarkdown(description)).split("\n");
  const firstSentence = /^.*?\.(?= |$)/u.exec(firstLine)?.[0] ?? firstLine;
  return `- \`${method.textContent} ${url}\` ${firstSentence}`;
};

const resourceIndex = (resource: Element) => {
  const name = resource.querySelector("h2")?.textContent;
  const lines = [...resource.querySelectorAll('[role="heading"]')].flatMap((heading) => endpointLine(heading) ?? []);
  return `### [${name}](${ORIGIN}/api/${resource.id}.md)\n\n${lines.join("\n")}`;
};

beforeEach(() => {
  vi.stubGlobal("Routes", { settings_advanced_path: () => "/settings/advanced", api_path: () => "/api" });
});

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

// A failed run prints this name, so it says how to update the files.
describe("Markdown docs: update with `npx vitest run app/javascript/pages/Public/markdownDocs.test.tsx -u`", () => {
  it("match the API page", async () => {
    const sections = [...renderArticle(<Api />).children];
    const resources = sections.filter(isResource);
    const overview = sections.filter((section) => !isResource(section));

    await expect(
      tidy(
        [
          "# Gumroad API",
          ...overview.map(toMarkdown),
          "## Endpoints\n\nEach resource links to its parameters, response fields and examples.",
          ...resources.map(resourceIndex),
        ].join("\n\n"),
      ),
    ).toMatchFileSnapshot(`${DOCS_DIRECTORY}/api.md`);
    for (const resource of resources) {
      await expect(tidy(`# Gumroad API: ${tidy(toMarkdown(resource)).replace(/^## /u, "")}`)).toMatchFileSnapshot(
        `${DOCS_DIRECTORY}/api/${resource.id}.md`,
      );
    }
    expect(readdirSync(resolve(__dirname, DOCS_DIRECTORY, "api")).sort()).toEqual(
      resources.map((resource) => `${resource.id}.md`).sort(),
    );
  });

  it("match the Ping page", async () => {
    await expect(tidy(toMarkdown(renderArticle(<Ping />)))).toMatchFileSnapshot(`${DOCS_DIRECTORY}/ping.md`);
  });
});
