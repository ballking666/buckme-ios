import { readFileSync } from "node:fs";
import { DatabaseSync, type SQLInputValue } from "node:sqlite";
import { URL } from "node:url";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import worker, { type BuckMeCategoryDTO, type BuckMeTransactionDTO, type BuckMeVaultSummaryDTO, type Env } from "./index";

const schema = readFileSync(new URL("../schema.sql", import.meta.url), "utf8");
const token = crypto.randomUUID();
let sqlite: DatabaseSync;
let env: Env;

// Execute the Worker's actual prepared statements and roll back the whole batch on a SQL error, as D1 does.
class Statement {
  constructor(readonly sql: string, readonly args: SQLInputValue[] = []) {}
  bind(...args: SQLInputValue[]) {
    if (args.length > 100 || args.some((arg) => typeof arg === "string" && Buffer.byteLength(arg) > 2_000_000)) {
      throw new Error("D1 binding limit");
    }
    return new Statement(this.sql, args);
  }
  rows() { return sqlite.prepare(this.sql).all(...this.args); }
  async first() { return this.rows()[0] ?? null; }
}

beforeEach(() => {
  sqlite = new DatabaseSync(":memory:");
  sqlite.exec(schema);
  const db = {
    prepare: (sql: string) => new Statement(sql),
    async batch(statements: Statement[]) {
      sqlite.exec("BEGIN");
      try {
        const results = statements.map((statement) => ({ results: statement.rows(), success: true }));
        sqlite.exec("COMMIT");
        return results;
      } catch (error) {
        sqlite.exec("ROLLBACK");
        throw error;
      }
    },
  };
  env = { DB: db as unknown as D1Database, BUCKME_SYNC_TOKEN: token };
});
afterEach(() => { vi.useRealTimers(); sqlite.close(); });

interface Reply {
  ok: boolean;
  server_time: string;
  transactions: BuckMeTransactionDTO[];
  categories: BuckMeCategoryDTO[];
  vault: BuckMeVaultSummaryDTO;
  accepted_tx_ids: string[];
  accepted_category_ids: string[];
  transaction: BuckMeTransactionDTO;
  banner_text: string;
}

async function call(path: string, body?: unknown) {
  const response = await worker.fetch(new Request("https://example.test/api/buckme/" + path, {
    method: body === undefined ? "GET" : "POST",
    headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
    body: JSON.stringify(body),
  }), env);
  return { status: response.status, data: await response.json() as Reply };
}

const updated = "2024-01-10T00:00:00.000Z";
const tx: BuckMeTransactionDTO = {
  id: "a42cf926-5f1c-4420-ac46-ae96494623d1", type: "expense", amount_cents: 990,
  category_id: "coffee", note: "", source: "manual", occurred_at: updated, updated_at: updated, deleted_at: null,
};
const cat: BuckMeCategoryDTO = {
  id: "custom", name: "早餐", icon: "sunrise", kind: "expense", color_hex: "#6228BA", sort_order: 42,
  is_archived: false, updated_at: updated,
};
const vault: BuckMeVaultSummaryDTO = {
  mac_fund_cents: 12500, tutoring_earned_cents: 5700, tutoring_allocated_cents: 2400,
  monthly_budget_cents: 280000, updated_at: updated,
};

describe("authentication and routing", () => {
  it.each(["health", "sync/pull", "sync/push", "quick-log", "sync/vault-mirror"])("protects %s before reading the body or D1", async (path) => {
    const url = "https://example.test/api/buckme/" + path;
    for (const headers of [{}, { Authorization: "Bearer wrong" }, { Authorization: "Basic " + token }, { "X-BuckMe-Token": token }]) {
      const res = await worker.fetch(new Request(url, { headers: headers as Record<string, string> }), env);
      expect(res.status).toBe(401);
      expect(res.headers.get("WWW-Authenticate")).toBe("Bearer");
    }
    for (const secret of [undefined, "", " "]) {
      const req = new Request(url, { headers: { Authorization: "Bearer " + token } });
      expect((await worker.fetch(req, { ...env, BUCKME_SYNC_TOKEN: secret })).status).toBe(401);
    }
  });

  it("checks the initialized database and distinguishes HTTP errors", async () => {
    expect(await call("health")).toMatchObject({ status: 200, data: { ok: true } });
    expect((await call("health", {})).status).toBe(405);
    expect((await call("nothing")).status).toBe(404);
    const req = new Request("https://example.test/api/buckme/quick-log", {
      method: "POST", body: "{", headers: { Authorization: "bearer " + token },
    });
    expect((await worker.fetch(req, env)).status).toBe(400);
    sqlite.exec("DROP TABLE buckme_meta");
    expect((await call("health")).status).toBe(500);
  });
});

describe("sync", () => {
  it("returns the frozen full snapshot and empty subsequent delta", async () => {
    const { data } = await call("sync/pull");
    expect(Object.keys(data).sort()).toEqual(["categories", "ok", "server_time", "transactions", "vault"]);
    expect(data.transactions).toEqual([]);
    expect(data.categories).toHaveLength(12);
    expect(data.categories[1]).toMatchObject({ id: "coffee", name: "奶茶咖啡", is_archived: false });
    expect(data.categories[0]).not.toHaveProperty("changed_ms");
    expect(data.vault).toMatchObject({ mac_fund_cents: 0, tutoring_earned_cents: 0, tutoring_allocated_cents: 0, monthly_budget_cents: 300000 });
    const delta = await call("sync/pull?since=" + data.server_time);
    expect(delta.data).toMatchObject({ categories: [], transactions: [], vault: data.vault });
    expect((await call("sync/pull?since=invalid")).status).toBe(400);
  });

  it("accepts offline edits after the last pull, even in the same server millisecond", async () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2025-01-01T00:00:00Z"));
    const before = (await call("sync/pull")).data.server_time;
    const changes = { transactions: [tx], categories: [cat], monthly_budget_cents: 123456 };
    const pushed = (await call("sync/push", changes)).data;
    expect(pushed).toMatchObject({ accepted_tx_ids: [tx.id], accepted_category_ids: ["custom"], vault: { monthly_budget_cents: 123456 } });
    const first = (await call("sync/pull?since=" + before)).data;
    expect(first.transactions).toEqual([tx]);
    expect(first.categories).toEqual([cat]);
    expect((await call("sync/push", changes)).data.accepted_tx_ids).toEqual([tx.id]);
    expect((await call("sync/pull?since=" + first.server_time)).data).toMatchObject({ categories: [], transactions: [] });
  });

  it("normalizes offsets, compares submillisecond edits, accepts ties and keeps tombstones", async () => {
    const deleted = { ...tx, updated_at: "2024-01-10T08:00:00.000100+08:00", deleted_at: updated };
    await call("sync/push", { transactions: [deleted], categories: [{ ...cat, is_archived: true }] });
    const stale = await call("sync/push", { transactions: [tx], categories: [{ ...cat, updated_at: "2024-01-09T23:59:59Z" }] });
    expect(stale.data).toMatchObject({ accepted_tx_ids: [], accepted_category_ids: [] });
    const first = (await call("sync/pull")).data;
    expect(first.transactions).toEqual([{ ...deleted, updated_at: "2024-01-10T00:00:00.0001Z" }]);
    expect(first.categories.find((row) => row.id === cat.id)?.is_archived).toBe(true);
    const tie = { ...deleted, updated_at: "2024-01-10T00:00:00.0001Z", note: "更正" };
    await call("sync/push", { transactions: [tie] });
    expect((await call("sync/pull?since=" + first.server_time)).data.transactions).toEqual([tie]);
    const retry = await call("quick-log", { id: tx.id, amount_cents: 990 });
    expect(retry.status).toBe(409);
  });

  it("validates all rows before applying a push and rolls back on a database failure", async () => {
    for (const bad of [
      { transactions: [tx, { ...tx, amount_cents: 1.1 }] }, { transactions: [{ ...tx, amount_cents: 0 }] },
      { transactions: [{ ...tx, occurred_at: "2024-02-31T12:00:00Z" }] }, { categories: [{ ...cat, is_archived: 0 }] },
      { transactions: [tx], monthly_budget_cents: -1 }, { transactions: [tx], categories: "wrong" },
    ]) expect((await call("sync/push", bad)).status).toBe(400);
    sqlite.exec("CREATE TRIGGER fail_category BEFORE INSERT ON buckme_categories BEGIN SELECT RAISE(ABORT, 'test rollback'); END");
    expect((await call("sync/push", { transactions: [tx], categories: [cat] })).status).toBe(500);
    expect((await call("sync/pull")).data.transactions).toEqual([]);
  });

  it("accepts a multi-row import with stable Vessel IDs within D1's bind limit", async () => {
    const rows = Array.from({ length: 220 }, (_, i) => ({ ...tx, id: "vt-" + i, type: "income", source: "vessel_tutoring" }));
    expect((await call("sync/push", { transactions: [...rows, rows[0]] })).data.accepted_tx_ids).toHaveLength(220);
    expect((await call("sync/pull")).data.transactions).toHaveLength(220);
  });

  it("imports a multi-megabyte first sync without splitting a D1 transaction", async () => {
    const rows = Array.from({ length: 800 }, (_, i) => ({ ...tx, id: "backfill-" + i, note: "账".repeat(900) }));
    const { data } = await call("sync/push", { transactions: rows, categories: [cat] });
    expect(data.accepted_tx_ids).toHaveLength(rows.length);
    expect(data.accepted_category_ids).toEqual([cat.id]);
    expect((await call("sync/pull")).data.transactions).toHaveLength(rows.length);
  });

  it("recomputes standalone vault transfers and uses the absolute Vessel snapshot once mirrored", async () => {
    const deposit = { ...tx, type: "vault_in", amount_cents: 2500, category_id: "vault_transfer" };
    const out = { ...deposit, id: "second", type: "vault_out", amount_cents: 400 };
    expect((await call("sync/push", { transactions: [deposit, out] })).data.vault.mac_fund_cents).toBe(2100);
    expect((await call("sync/push", { transactions: [{ ...out, deleted_at: updated }] })).data.vault.mac_fund_cents).toBe(2500);
    expect((await call("sync/vault-mirror", vault)).data.vault).toEqual(vault);
    await call("sync/vault-mirror", { ...vault, mac_fund_cents: 1, monthly_budget_cents: 1, updated_at: "2024-01-01T00:00:00Z" });
    expect((await call("sync/pull")).data.vault).toEqual(vault);
    await call("sync/push", { monthly_budget_cents: 310000 });
    await call("sync/vault-mirror", vault);
    expect((await call("sync/pull")).data.vault).toMatchObject({ mac_fund_cents: 12500, monthly_budget_cents: 310000 });
    expect((await call("sync/vault-mirror", { ...vault, tutoring_earned_cents: 1.1 })).status).toBe(400);
  });

  it("keeps post-snapshot phone transfers visible across retries and counts them once when Vessel catches up", async () => {
    await call("sync/vault-mirror", vault);
    const deposit = { ...tx, type: "vault_in", category_id: "vault_transfer", amount_cents: 500 };
    const expected = vault.mac_fund_cents + 500;
    expect((await call("sync/push", { transactions: [deposit] })).data.vault.mac_fund_cents).toBe(expected);
    expect((await call("sync/vault-mirror", vault)).data.vault.mac_fund_cents).toBe(expected);
    const next = { ...vault, mac_fund_cents: expected, updated_at: "2024-01-11T00:00:00.000Z" };
    expect((await call("sync/vault-mirror", next)).data.vault).toEqual(next);
    await call("sync/push", { transactions: [{ ...deposit, deleted_at: next.updated_at, updated_at: next.updated_at }] });
    expect((await call("sync/pull")).data.vault.mac_fund_cents).toBe(vault.mac_fund_cents);
  });

  it("keeps a concurrent transfer that the PC had not yet seen when taking its snapshot", async () => {
    await call("sync/push", { transactions: [{ ...tx, type: "vault_in", amount_cents: 300 }] });
    const snapshot = { ...vault, reconciled_ledger_cents: 0 };
    await call("sync/vault-mirror", snapshot);
    expect((await call("sync/pull")).data.vault.mac_fund_cents).toBe(vault.mac_fund_cents + 300);
  });
});

describe("quick-log", () => {
  it.each([
    ["微信支付 支付成功 瑞幸咖啡 ￥9.90", 990, "coffee"],
    ["支付宝\n订单金额：￥19.90\n优惠：￥10.00\n实付：￥9.90\n商户名称：瑞幸咖啡", 990, "coffee"],
    ["Apple Pay\n交易金额 CNY 12.30\n上海地铁", 1230, "transport"],
    ["微信支付\n-9.90\n商户名称\n喜茶", 990, "coffee"],
    ["微信支付 支付成功 -9.90 瑞幸咖啡", 990, "coffee"],
    ["支付宝\n实付金额（元）\n9.90\n原价 20元\n喜茶", 990, "coffee"],
    ["Apple Pay\n交易金额：人民币１，２３４．５６\n书店", 123456, "study"],
    ["支付宝 电影票 35元", 3500, "fun"],
  ])("parses %s", async (raw_text, cents, category_id) => {
    const { status, data } = await call("quick-log", { raw_text });
    expect(status).toBe(200);
    expect(data.transaction).toMatchObject({ amount_cents: cents, category_id, type: "expense", source: "shortcut_ocr", deleted_at: null });
    if (category_id === "coffee") expect(data.banner_text).toBe("buckme · 已记 -¥9.90（奶茶咖啡）");
    expect((await call("sync/pull")).data.transactions).toEqual([data.transaction]);
  });

  it("honors structured amount, custom category, date and note; a retry returns the recorded row", async () => {
    await call("sync/push", { categories: [cat] });
    const input = { id: tx.id, amount_cents: 115, amount_yuan: 99, category_id: cat.id,
      note: "豆浆", merchant: "早餐铺", occurred_at: "2024-01-10T08:00:00+08:00", source: "apple_pay" };
    const [first, replay] = await Promise.all([call("quick-log", input), call("quick-log", input)]);
    expect(first.data).toEqual(replay.data);
    expect(first.data.banner_text).toBe("buckme · 已记 -¥1.15（早餐）");
    expect(first.data.transaction).toMatchObject({ id: tx.id, amount_cents: 115, note: "豆浆", occurred_at: updated, source: "apple_pay" });
    expect((await call("quick-log", { ...input, amount_cents: 999 })).data).toEqual(first.data);
    expect((await call("sync/pull")).data.transactions).toHaveLength(1);
  });

  it("converts structured yuan exactly and infers an income category", async () => {
    const { data } = await call("quick-log", { type: "income", amount_yuan: 1.15, merchant: "家教课时" });
    expect(data.transaction).toMatchObject({ amount_cents: 115, category_id: "tutoring_income", note: "家教课时" });
    expect(data.banner_text).toBe("buckme · 已记 +¥1.15（家教收入）");
  });

  it.each([
    {}, { amount_cents: -5 }, { amount_cents: 1.1 }, { amount_cents: Number.MAX_SAFE_INTEGER + 1 },
    { amount_yuan: "1.111" }, { amount_yuan: 0 }, { raw_text: "订单编号 20241001987654" },
    { raw_text: "支付成功 余额 ¥123.45" }, { raw_text: "支付成功 ¥12.00 ¥18.00" },
    { raw_text: "微信支付 付款失败 ￥9.90" }, { raw_text: "Apple Pay\n交易金额：9.90 USD" },
    { raw_text: "实付 ¥0.00\n原价 ¥20.00" }, { amount_cents: 1, type: "typo" },
  ])("rejects unusable shortcut input %j", async (body) => {
    expect((await call("quick-log", body)).status).toBe(400);
    expect((await call("sync/pull")).data.transactions).toHaveLength(0);
  });
});
