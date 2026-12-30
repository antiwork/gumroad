import { findPages } from "@/components/search/find-pages";

const titles = (query: string, isCreator: boolean | null = true) =>
  findPages(query, isCreator).map(({ title }) => title);

describe("findPages", () => {
  it("finds a page by the start of its name", () => {
    expect(titles("workf")).toEqual(["Workflows"]);
  });

  it("finds a page by its subject", () => {
    expect(titles("1099")).toEqual(["Payouts"]);
  });

  it("puts names before subjects and stops at three", () => {
    const found = titles("cu");
    expect(found).toHaveLength(3);
    expect(found[0]).toBe("Custom pages");
  });

  it("needs two letters and a match for every word", () => {
    expect(titles("p")).toEqual([]);
    expect(titles("payout zebra")).toEqual([]);
    expect(titles("  ")).toEqual([]);
  });

  it("leaves out the pages for sellers when the account is a buyer", () => {
    expect(titles("workflows", false)).toEqual([]);
    expect(titles("wishlists", false)).toContain("Wishlists");
  });
});
