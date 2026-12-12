// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it } from "vitest";

import { CreateProduct, GetProduct, UpdateProduct } from "$app/components/ApiDocumentation/Endpoints/Products";

afterEach(cleanup);

const responseSnippet = () => {
  const figure = screen.getByText("Example response:").closest("figure");
  const code = figure?.querySelector("code");
  if (!code) throw new Error("Could not find the example response snippet");

  return code.textContent;
};

describe("product additional details in the API documentation", () => {
  it("lists additional_details as a create parameter with the whole-list rule", () => {
    const { container } = render(<CreateProduct />);

    expect(container.textContent).toContain(
      "additional_details (optional) array of { name, value } rows for the product page's Additional details section, in display order; each row needs a name",
    );
  });

  it("lists additional_details as an update parameter that is left alone when omitted", () => {
    const { container } = render(<UpdateProduct />);

    expect(container.textContent).toContain(
      "additional_details (optional) array of { name, value } rows for the product page's Additional details section, in display order; each row needs a name, and the list replaces the current rows. Omit it to keep them, or send an empty array to clear them",
    );
  });

  it("documents the additional_details response field and shows it in the example product", () => {
    const { container } = render(<GetProduct />);

    expect(container.textContent).toContain(
      "additional_details (array) — Name and value rows shown under Additional details on the product page, in display order; rows with neither a name nor a value are left out",
    );
    expect(responseSnippet()).toContain(
      '"additional_details": [{ "name": "Format", "value": "PSD" }, { "name": "Pages", "value": "12" }],',
    );
  });
});
