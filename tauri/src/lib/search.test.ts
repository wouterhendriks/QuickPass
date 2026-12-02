/* pnpm --dir tauri test */
import { describe, expect, it } from "vitest";
import { highlight, results } from "./search";

const gmail = { title: "Gmail (wouter@webwerf.nl)", username: "wouter@webwerf.nl" };
const wehkamp = { title: "Wehkamp", username: "wouterhendriks@live.com" };
const gmailLynn = { title: "Gmail Lynn", username: "lynn@schootman.com" };
const google = { title: "Google", username: "wouter@tech42.nl" };
const cafe = { title: "Café de Paris", username: "" };
const logins = [wehkamp, gmailLynn, gmail, google, cafe];

describe("search", () => {
  it("needs every word, each in the title or the username, like Apple Passwords", () => {
    expect(results("gmail wou", logins, [])).toEqual([gmail]);
  });

  it("matches a word in the username alone", () => {
    expect(results("tech42", logins, [])).toEqual([google]);
  });

  it("puts titles that start with the search first", () => {
    expect(results("wou", logins, []).map((l) => l.title)).toEqual(["Gmail (wouter@webwerf.nl)", "Wehkamp", "Google"]);
    expect(results("g", logins, [])[0].title).toMatch(/^G/);
  });

  it("ignores case, accents and extra spaces", () => {
    expect(results("  CAFE   paris ", logins, [])).toEqual([cafe]);
  });

  it("shows a login that Passwords holds twice only once, so every row has its own key", () => {
    expect(results("wehk", [wehkamp, { ...wehkamp }, gmail], [{ ...wehkamp }])).toEqual([wehkamp]);
  });

  it("shows the favorites for an empty search", () => {
    expect(results("   ", logins, [google])).toEqual([google]);
  });
});

describe("highlight", () => {
  it("marks every searched word in the text, like Apple Passwords shows in bold", () => {
    expect(highlight("Gmail (wouter@webwerf.nl)", "gmail wou")).toEqual([
      { text: "Gmail", match: true },
      { text: " (", match: false },
      { text: "wou", match: true },
      { text: "ter@webwerf.nl)", match: false },
    ]);
  });

  it("keeps the original accents and case", () => {
    expect(highlight("Café de Paris", "cafe")).toEqual([
      { text: "Café", match: true },
      { text: " de Paris", match: false },
    ]);
  });

  it("returns the text unmarked without a search", () => {
    expect(highlight("Google", " ")).toEqual([{ text: "Google", match: false }]);
  });
});
