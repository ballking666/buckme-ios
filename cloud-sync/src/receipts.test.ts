import { readFileSync } from "node:fs";
import { URL } from "node:url";
import { expect, it } from "vitest";
import { inferCategory, parseReceipt } from "./parser";

interface Receipt {
  id: string;
  scenario: string;
  raw: string;
  type: "expense" | "income" | "review";
  cents: number | null;
  category: string | null;
}

const samples: Receipt[] = JSON.parse(readFileSync(new URL("../../ios/BuckMeTests/Receipts.json", import.meta.url), "utf8"));

it.each(samples)("receipt $id $scenario", ({ raw, type, cents, category }) => {
  const result = parseReceipt(raw);
  expect(result.amountCents).toBe(cents);
  if (type === "review") return;
  expect(result.type).toBe(type);
  if (category) expect(inferCategory(result.type, raw)).toBe(category);
});
