// @vitest-environment happy-dom
import { cleanup, render, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, expect, it, vi } from "vitest";

import { Description } from "$app/components/Product/Description";

vi.hoisted(() => vi.stubGlobal("SSR", false));

afterEach(cleanup);

it("shows a stored image gallery as one grid with a link on each image", async () => {
  const figure = (name: string) =>
    `<figure><a href="https://example.com/${name}"><img src="https://cdn.example.com/${name}.png"></a><p class="figcaption"></p></figure>`;
  const { container } = render(
    <Description
      html={`<p>Intro</p><div class="image-gallery">${figure("one")}${figure("two")}</div>`}
      publicFiles={[]}
      fallback={null}
    />,
  );

  await waitFor(() => expect(container.querySelectorAll(".image-gallery figure")).toHaveLength(2));
  expect([...container.querySelectorAll(".image-gallery a")].map((link) => link.getAttribute("href"))).toEqual([
    "https://example.com/one",
    "https://example.com/two",
  ]);
});
