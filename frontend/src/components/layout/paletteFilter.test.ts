import { describe, expect, it } from "vitest";
import { paletteFilter } from "./CommandPalette";

describe("paletteFilter", () => {
  it("matches words at their start", () => {
    expect(paletteFilter("Invoices Finance /finance/invoices", "inv")).toBeGreaterThan(0);
    expect(paletteFilter("Payroll HR /hr/payroll", "hr pay")).toBeGreaterThan(0);
  });
  it("rejects letters scattered across words", () => {
    expect(paletteFilter("setting Hide offline status Messaging", "hos")).toBe(0);
    expect(paletteFilter("Invoices Finance /finance/invoices", "voic")).toBe(0);
  });
  it("uses keywords", () => {
    expect(paletteFilter("Journal Finance /finance/journal", "ledger", ["ledger", "gl"])).toBeGreaterThan(0);
  });
  it("ranks a label hit above a trail hit", () => {
    expect(paletteFilter("Deals CRM /crm/deals", "deals")).toBeGreaterThan(paletteFilter("Pipeline Deals /crm/pipeline", "deals"));
  });
  it("always keeps records the server found", () => {
    expect(paletteFilter("record:/crm/contacts/1 Hoshino Aiko", "oshino")).toBe(1);
  });
});
