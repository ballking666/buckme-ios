import type { DatabaseSync } from "node:sqlite";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import worker, { type BuckMeCategoryDTO, type BuckMeTransactionDTO, type BuckMeVaultSummaryDTO, type Env } from "./index";
import { schema, testD1 } from "./testD1";

const token = crypto.randomUUID();
let sqlite: DatabaseSync;
let env: Env;

beforeEach(() => {
  const database = testD1();
  sqlite = database.sqlite;
  env = { DB: database.db, BUCKME_SYNC_TOKEN: token };
});
afterEach(() => { vi.unstubAllGlobals(); vi.restoreAllMocks(); vi.useRealTimers(); sqlite.close(); });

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
  ledger_id: string;
  budget_updated_at: string;
  last_transaction_ms: number;
  next_page?: string;
  has_transactions: boolean;
}

async function call(path: string, body?: unknown, headers: Record<string, string> = {}) {
  const response = await worker.fetch(new Request("https://example.test/api/buckme/" + path, {
    method: body === undefined ? "GET" : "POST",
    headers: { Authorization: "Bearer " + token, "Content-Type": "application/json", ...headers },
    body: JSON.stringify(body),
  }), env);
  return { status: response.status, data: await response.json() as Reply };
}

const updated = "2024-01-10T00:00:00.000Z";
const defaultIds = [
  "food", "coffee", "snacks", "transport", "shopping", "daily", "fun", "digital", "social", "study", "medical", "other_expense",
  "salary", "tutoring_income", "bonus", "refund", "invest", "redpacket", "secondhand", "other_income", "vault_transfer",
];
const seedTime = "1970-01-01T00:00:00.000Z";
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
    expect(await call("health")).toMatchObject({ status: 200, data: { ok: true, gemini_configured: false } });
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
  const v2 = { "X-BuckMe-Protocol": "2" };
  it("advances the catalog watermark exactly once even if there are no phone writes", async () => {
    const first = (await call("sync/pull", undefined, v2)).data;
    expect(first.categories.length).toBe(21);
    const after = async () => (await call("sync/pull?since=" + first.server_time, undefined, v2)).data;
    expect((await after()).categories).toEqual([]);
    sqlite.exec(schema);
    expect((await after()).categories).toEqual([]);
  });

  it("rolls back unsafe combined vault balances without rounding the response or saving unrelated rows", async () => {
    const large = { ...tx, type: "vault_in", amount_cents: Number.MAX_SAFE_INTEGER, category_id: "vault_transfer" };
    const first = await call("sync/push", { transactions: [large] });
    expect(first.data.vault.mac_fund_cents).toBe(Number.MAX_SAFE_INTEGER);
    const excess = { ...large, id: "two", amount_cents: 2 };
    const attempt = await call("sync/push", { transactions: [excess, { ...tx, id: "unrelated" }] });
    expect(attempt.status).toBe(409);
    expect((await call("quick-log", { type: "vault_in", amount_cents: 2 })).status).toBe(409);
    expect((await call("sync/vault-mirror", { ...vault, reconciled_ledger_cents: 0 })).status).toBe(409);
    const current = (await call("sync/pull", undefined, v2)).data;
    expect(current.server_time).toBe(first.data.server_time);
    expect(current.transactions).toEqual([large]);
    expect(current.vault.mac_fund_cents).toBe(Number.MAX_SAFE_INTEGER);
    const offset = { ...excess, id: "out", type: "vault_out" };
    expect((await call("sync/push", { transactions: [excess, offset] })).status).toBe(200);
  });

  it("does not round a negative vault conflict beyond the exact wire range", async () => {
    const out = { ...tx, type: "vault_out", amount_cents: Number.MAX_SAFE_INTEGER, category_id: "vault_transfer" };
    expect((await call("sync/push", { transactions: [out, { ...out, id: "more", amount_cents: 2 }] })).status).toBe(409);
    expect((await call("sync/pull")).data.transactions).toEqual([]);
  });
  it("does not overwrite a v2 edit with different content at exactly the same revision", async () => {
    const { data: state } = await call("sync/pull", undefined, v2);
    const headers = { ...v2, "X-BuckMe-Ledger": state.ledger_id };
    const send = async (row: BuckMeTransactionDTO) => (await call("sync/push", { transactions: [row] }, headers)).data;
    const first = await send(tx);
    expect(first.accepted_tx_ids).toEqual([tx.id]);
    expect((await send(tx)).accepted_tx_ids).toEqual([tx.id]);
    expect((await send({ ...tx, amount_cents: 995 })).accepted_tx_ids).toEqual([]);
    expect((await call("sync/pull")).data.transactions).toEqual([tx]);
    expect((await send({ ...tx, deleted_at: updated })).accepted_tx_ids).toEqual([tx.id]);
    expect((await send(tx)).accepted_tx_ids).toEqual([]);
  });

  it("requires the v2 budget revision even for a no-op without a previous version", async () => {
    const { data: state } = await call("sync/pull", undefined, v2);
    const headers = { ...v2, "X-BuckMe-Ledger": state.ledger_id };
    expect((await call("sync/push", { monthly_budget_cents: state.vault.monthly_budget_cents }, headers)).status).toBe(409);
  });

  it("validates sync category directions and allows historical archived categories and joint imports", async () => {
    for (const category_id of ["unknown", "salary", "vault_transfer"]) {
      expect((await call("sync/push", { transactions: [{ ...tx, category_id }] })).status).toBe(400);
    }
    const archived = { ...cat, is_archived: true };
    expect((await call("sync/push", { transactions: [{ ...tx, category_id: cat.id }], categories: [archived] })).status).toBe(200);
    expect((await call("sync/pull")).data.transactions[0].category_id).toBe(cat.id);
    expect((await call("sync/push", { transactions: [{ ...tx, note_typo: "bad" }] })).status).toBe(400);
  });

  it("reports a negative balance after offline merges, refuses further direct withdrawals and preserves history", async () => {
    const deposit = { ...tx, id: "seed", amount_cents: 10000, type: "vault_in", category_id: "vault_transfer" };
    const out = { ...deposit, amount_cents: 8000, type: "vault_out" };
    await call("sync/push", { transactions: [deposit] });
    for (const id of ["a", "b", "b"]) await call("sync/push", { transactions: [{ ...out, id }] });
    const reply = await call("sync/pull", undefined, v2);
    expect(reply.data).toMatchObject({ vault_conflict: true, vault: { mac_fund_cents: -6000 } });
    expect(reply.data.transactions).toHaveLength(3);
    expect((await call("quick-log", { type: "vault_out", amount_cents: 1 })).status).toBe(409);
    const topUp = await call("quick-log", { type: "vault_in", amount_cents: 7000 });
    expect(topUp.data.banner_text).toBe("buckme · 已记 活期 -¥70.00（金库存入）");
    const result = await call("quick-log", { type: "vault_out", amount_cents: 999 });
    expect(result.data.banner_text).toBe("buckme · 已记 活期 +¥9.99（金库取出）");
    expect((await call("sync/pull", undefined, v2)).data).toMatchObject({ vault_conflict: false, vault: { mac_fund_cents: 1 } });
  });

  it("keeps phone, Vessel, and mirror credentials independent", async () => {
    env.BUCKME_LEDGER_TOKEN = crypto.randomUUID();
    env.VESSEL_SYNC_TOKEN = crypto.randomUUID();
    env.BUCKME_MIRROR_TOKEN = crypto.randomUUID();
    const phone = { Authorization: "Bearer " + env.BUCKME_LEDGER_TOKEN };
    const vessel = { Authorization: "Bearer " + env.VESSEL_SYNC_TOKEN };
    const mirror = { Authorization: "Bearer " + env.BUCKME_MIRROR_TOKEN };
    expect((await call("sync/pull", undefined, phone)).status).toBe(200);
    expect((await call("sync/vault-mirror", vault, phone)).status).toBe(403);
    const { monthly_budget_cents: _, ...totals } = vault;
    expect((await call("sync/vault-mirror", vault, mirror)).status).toBe(400);
    expect((await call("sync/vault-mirror", { ...totals, reconciled_ledger_cents: 0 }, mirror)).status).toBe(200);
    expect((await call("sync/push", { monthly_budget_cents: 2 }, mirror)).status).toBe(403);
    expect((await call("sync/pull", undefined, vessel)).status).toBe(403);
    const url = "https://example.test/api/vessel/sync/pull";
    expect((await worker.fetch(new Request(url, { headers: vessel }), env)).status).toBe(200);
    expect((await worker.fetch(new Request(url, { headers: phone }), env)).status).toBe(403);
  });

  it("requires explicit reconciliation when the first mirror overlaps phone history", async () => {
    const deposit = { ...tx, type: "vault_in", amount_cents: 500, category_id: "vault_transfer" };
    await call("sync/push", { transactions: [deposit] });
    expect((await call("sync/vault-mirror", vault)).status).toBe(409);
    const result = await call("sync/vault-mirror", { ...vault, reconciled_ledger_cents: 0 });
    expect(result.data.vault.mac_fund_cents).toBe(vault.mac_fund_cents + 500);
  });

  it("keeps budgets independent from v2 PC snapshots and refuses conflicting replays", async () => {
    const { monthly_budget_cents: _, ...totals } = vault;
    const snapshot = { ...totals, reconciled_ledger_cents: 0 };
    const send = (body: object) => call("sync/vault-mirror", body, v2);
    expect((await send(totals)).status).toBe(400);
    expect((await send({ ...snapshot, monthly_budget_cents: 1 })).status).toBe(400);
    const a = await send(snapshot);
    expect(a.status).toBe(200);
    expect(a.data.vault.monthly_budget_cents).toBe(300000);
    expect((await send(snapshot)).data.vault).toEqual(a.data.vault);
    expect((await send({ ...snapshot, mac_fund_cents: 0 })).status).toBe(409);
    expect((await send({ ...snapshot, updated_at: "2020-01-01T00:00:00Z" })).status).toBe(409);
    expect((await call("sync/pull")).data.vault).toEqual(a.data.vault);
    const b = { ...snapshot, mac_fund_cents: 100, updated_at: "2025-01-01T00:00:00Z" };
    expect((await send(b)).data.vault.mac_fund_cents).toBe(100);
  });
  it("pages a shared revision by ID and delivers edits during paging in the next delta", async () => {
    const rows = ["a", "b", "c", "d", "e"].map(id => ({ ...tx, id }));
    await call("sync/push", { transactions: rows });
    const probe = await call("sync/pull?probe=1", undefined, v2);
    expect(probe.data).toMatchObject({ transactions: [], categories: [], has_transactions: true });
    const first = (await call("sync/pull?limit=2", undefined, v2)).data;
    expect(first.transactions.map(row => row.id)).toEqual(["a", "b"]);
    expect(first.next_page).toBeTruthy();
    await call("sync/push", { transactions: ["c", "f"].map(id => ({ ...tx, id, amount_cents: 777 })) });
    const second = (await call("sync/pull?limit=2&page=" + encodeURIComponent(first.next_page!), undefined, v2)).data;
    expect(second.transactions.map(row => row.id)).toEqual(["d", "e"]);
    expect(second.categories).toEqual([]);
    expect(second.server_time).toBe(first.server_time);
    expect(second.next_page).toBeUndefined();
    const edits = (await call("sync/pull?since=" + first.server_time, undefined, v2)).data;
    expect(edits.transactions.map(row => row.id)).toEqual(["c", "f"]);
    expect(edits.transactions.map(row => row.amount_cents)).toEqual([777, 777]);
    expect((await call("sync/pull?limit=bogus", undefined, v2)).status).toBe(400);
    expect((await call("sync/pull?limit=2&page=oops", undefined, v2)).status).toBe(400);
  });
  it("binds writes to a stable ledger, including after migration and a database replacement", async () => {
    const state = (await call("health", undefined, v2)).data;
    expect(state.ledger_id).toMatch(/^[a-f0-9]{32}$/);
    expect(state.has_transactions).toBe(false);
    sqlite.exec(schema);
    const bind = { ...v2, "X-BuckMe-Ledger": state.ledger_id };
    const first = (await call("sync/push", { transactions: [tx] }, bind)).data;
    expect(first.ledger_id).toBe(state.ledger_id);
    expect(first.last_transaction_ms).toBeGreaterThan(0);
    const delta = (await call("sync/pull?since=" + first.server_time, undefined, bind)).data;
    expect(delta).toMatchObject({ transactions: [], has_transactions: true, last_transaction_ms: first.last_transaction_ms });
    sqlite.exec("DELETE FROM buckme_identity; DELETE FROM buckme_transactions;");
    sqlite.exec(schema);
    expect((await call("sync/push", { transactions: [tx] }, bind)).status).toBe(409);
    expect((await call("sync/pull")).data.transactions).toEqual([]);
  });

  it("protects concurrent budget writes and treats a lost response as a replay", async () => {
    const state = (await call("sync/pull", undefined, v2)).data;
    const headers = { ...v2, "X-BuckMe-Ledger": state.ledger_id, "X-BuckMe-Budget": state.budget_updated_at };
    const first = await call("sync/push", { monthly_budget_cents: 1000 }, headers);
    expect(first.status).toBe(200);
    expect(first.data.budget_updated_at).not.toBe(state.budget_updated_at);
    expect((await call("sync/push", { monthly_budget_cents: 1000 }, headers)).status).toBe(200);
    expect((await call("sync/push", { monthly_budget_cents: 2000 }, headers)).status).toBe(409);
    expect((await call("sync/pull")).data.vault.monthly_budget_cents).toBe(1000);
    expect((await call("sync/push", { monthly_budget_cents: 2000 },
      { ...headers, "X-BuckMe-Budget": first.data.budget_updated_at })).status).toBe(200);
  });

  it("cannot resurrect deleted rows at the same revision, but allows a later undo", async () => {
    await call("sync/push", { transactions: [{ ...tx, deleted_at: updated }] });
    const replay = await call("sync/push", { transactions: [tx] });
    expect(replay.data.accepted_tx_ids).toEqual([]);
    expect((await call("sync/pull")).data.transactions[0].deleted_at).toBe(updated);
    const undo = { ...tx, updated_at: "2024-01-10T00:00:00.001Z" };
    expect((await call("sync/push", { transactions: [undo] })).data.accepted_tx_ids).toEqual([tx.id]);
    expect((await call("sync/pull")).data.transactions).toEqual([undo]);
  });

  it("does not let a newer unchanged mirror absorb concurrent deposits or withdrawals", async () => {
    await call("sync/vault-mirror", vault);
    const deposit = { ...tx, type: "vault_in", category_id: "vault_transfer", amount_cents: 500 };
    const withdrawal = { ...deposit, id: "out", type: "vault_out", amount_cents: 300 };
    await call("sync/push", { transactions: [deposit, withdrawal] });
    const next = { ...vault, updated_at: "2024-01-11T00:00:00.000Z" };
    expect((await call("sync/vault-mirror", next)).data.vault.mac_fund_cents).toBe(vault.mac_fund_cents + 200);
    expect((await call("sync/vault-mirror", next)).data.vault.mac_fund_cents).toBe(vault.mac_fund_cents + 200);
    await call("sync/push", { transactions: [{ ...deposit, deleted_at: next.updated_at, updated_at: next.updated_at }] });
    expect((await call("sync/pull")).data.vault.mac_fund_cents).toBe(vault.mac_fund_cents - 300);
  });

  it("rejects misspelled writes and invalid quick-log categories without breaking empty deltas", async () => {
    expect((await call("sync/push", { transations: [tx] })).status).toBe(400);
    expect((await call("sync/push", { transactions: [], categories: [] })).status).toBe(200);
    expect((await call("quick-log", { amount_cents: 90, category_id: "salary" })).status).toBe(400);
    expect((await call("quick-log", { amount_cents: 90, category_id: "missing" })).status).toBe(400);
    sqlite.exec("UPDATE buckme_categories SET is_archived = 1 WHERE id = 'coffee'");
    expect((await call("quick-log", { amount_cents: 90, category_id: "coffee" })).status).toBe(400);
    expect((await call("quick-log", { raw_text: "商户名称：瑞幸咖啡\n¥9.90" })).data.transaction.category_id).toBe("other_expense");
    sqlite.exec("DROP TABLE buckme_categories");
    expect((await call("health")).status).toBe(500);
  });

  it("limits a quick-log credential to creating and replaying its own request", async () => {
    env.BUCKME_QUICK_LOG_TOKEN = crypto.randomUUID();
    const limited = { Authorization: "Bearer " + env.BUCKME_QUICK_LOG_TOKEN };
    await call("sync/push", { transactions: [{ ...tx, note: "private" }] });
    const body = { id: tx.id, amount_cents: 11, category_id: "daily" };
    const fresh = await call("quick-log", body, limited);
    expect(fresh.status).toBe(200);
    expect(JSON.stringify(fresh)).not.toContain("private");
    expect((await call("quick-log", body, limited)).status).toBe(200);
    expect((await call("sync/pull")).data.transactions).toHaveLength(2);
    for (const [path, data] of [["sync/pull", undefined], ["sync/push", { monthly_budget_cents: 1 }],
      ["sync/vault-mirror", vault], ["quick-log", { type: "vault_out", amount_cents: 5 }]] as const) {
      expect((await call(path, data, limited)).status).toBe(403);
    }
    expect((await worker.fetch(new Request("https://example.test/api/vessel/sync/pull", { headers: limited }), env)).status).toBe(403);
    env.BUCKME_QUICK_LOG_TOKEN = crypto.randomUUID();
    expect((await call("quick-log", body, limited)).status).toBe(401);
    expect((await call("health")).status).toBe(200);
  });

  it("returns the frozen full snapshot and empty subsequent delta", async () => {
    const { data } = await call("sync/pull");
    expect(Object.keys(data).sort()).toEqual(["categories", "ok", "server_time", "transactions", "vault"]);
    expect(data.transactions).toEqual([]);
    expect(data.categories.map(c => c.id)).toEqual(defaultIds);
    expect(data.categories.map(c => c.sort_order)).toEqual(defaultIds.map((_, i) => i));
    expect(data.categories.every(c => c.updated_at === seedTime && !c.is_archived)).toBe(true);
    expect(data.categories[1]).toMatchObject({ id: "coffee", name: "奶茶咖啡", is_archived: false });
    expect(data.categories[0]).not.toHaveProperty("changed_ms");
    expect(data.vault).toMatchObject({ mac_fund_cents: 0, tutoring_earned_cents: 0, tutoring_allocated_cents: 0, monthly_budget_cents: 300000 });
    const delta = await call("sync/pull?since=" + data.server_time);
    expect(delta.data).toMatchObject({ categories: [], transactions: [], vault: data.vault });
    expect((await call("sync/pull?since=invalid")).status).toBe(400);
  });

  it("upgrades an existing catalog once and delivers the migrated defaults on an incremental pull", async () => {
    sqlite.exec(`DELETE FROM buckme_categories WHERE id IN ('salary','bonus','refund','invest','redpacket','secondhand');
      UPDATE buckme_categories SET name = '家教收入', icon = 'graduationcap.fill', color_hex = '#1F8A5B', sort_order = 12 WHERE id = 'tutoring_income';
      UPDATE buckme_categories SET sort_order = 13 WHERE id = 'other_income';
      UPDATE buckme_categories SET sort_order = 14 WHERE id = 'vault_transfer'`);
    const before = (await call("sync/pull")).data.server_time;
    sqlite.exec(schema);
    const { data } = await call("sync/pull?since=" + before);
    expect(data.categories.map(c => c.id)).toEqual(defaultIds.slice(12));
    expect(data.categories.map(c => c.sort_order)).toEqual(defaultIds.slice(12).map((_, i) => 12 + i));
    expect(data.categories.every(c => c.updated_at === seedTime)).toBe(true);
    expect(data.categories[1]).toMatchObject({ name: "兼职收入", icon: "briefcase.fill", color_hex: "#2B9348" });
    sqlite.exec(schema);
    expect((await call("sync/pull?since=" + data.server_time)).data.categories).toEqual([]);
  });

  it("preserves edited and archived defaults when the schema is reapplied", async () => {
    const edits = ["tutoring_income", "other_income", "vault_transfer"].map(id => ({
      ...cat, id, kind: id === "vault_transfer" ? "vault" : "income", name: "家教收入", sort_order: 2, is_archived: true,
    }));
    await call("sync/push", { categories: edits });
    sqlite.exec(schema);
    const { data } = await call("sync/pull");
    for (const edit of edits) expect(data.categories).toContainEqual(edit);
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
    const rows = Array.from({ length: 220 }, (_, i) => ({ ...tx, id: "vt-" + i, type: "income", category_id: "tutoring_income", source: "vessel_tutoring" }));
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
    expect((await call("sync/vault-mirror", { ...vault, reconciled_ledger_cents: 2500 })).data.vault).toEqual(vault);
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
    await call("sync/push", { transactions: [{ ...tx, type: "vault_in", category_id: "vault_transfer", amount_cents: 300 }] });
    const snapshot = { ...vault, reconciled_ledger_cents: 0 };
    await call("sync/vault-mirror", snapshot);
    expect((await call("sync/pull")).data.vault.mac_fund_cents).toBe(vault.mac_fund_cents + 300);
  });
});

describe("optional Gemini fallback", () => {
  beforeEach(() => { env.GEMINI_API_KEY = crypto.randomUUID(); });
  const reply = (text: string) => Response.json({ candidates: [{ content: { parts: [{ text }] } }] });

  it("uses an active custom category and keeps the locally known amount", async () => {
    await call("sync/push", { categories: [cat, { ...cat, id: "retired", is_archived: true }] });
    const fetcher = vi.fn<typeof fetch>().mockResolvedValue(reply('{"amount_cents":400,"category_id":"custom"}'));
    vi.stubGlobal("fetch", fetcher);
    const timeout = vi.spyOn(AbortSignal, "timeout");
    const { status, data } = await call("quick-log", { raw_text: "支付成功 ¥4.00\n商户名称：小铺" });
    expect(status).toBe(200);
    expect(data.transaction).toMatchObject({ amount_cents: 400, category_id: "custom", type: "expense" });
    const [url, options] = fetcher.mock.calls[0];
    expect(url).toBe("https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent");
    expect(new Headers(options?.headers).get("x-goog-api-key")).toBe(env.GEMINI_API_KEY);
    expect(timeout).toHaveBeenCalledWith(2500);
    const request = JSON.parse(String(options?.body));
    expect(request.generationConfig.responseMimeType).toBe("application/json");
    expect(request.contents[0].parts[0].text).toContain("custom");
    expect(request.contents[0].parts[0].text).not.toMatch(/retired|tutoring_income/);
  });

  it("rejects a conflicting suggestion including the category", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(reply('{"amount_cents":9999,"category_id":"coffee"}')));
    const { data } = await call("quick-log", { raw_text: "支付成功 ¥4.00" });
    expect(data.transaction).toMatchObject({ amount_cents: 400, category_id: "other_expense" });
  });

  it("reads explicit financial numerals locally and safely replays the saved row", async () => {
    const fetcher = vi.fn<typeof fetch>().mockResolvedValueOnce(reply('{"amount_cents":800,"category_id":"food"}'));
    vi.stubGlobal("fetch", fetcher);
    const input = { id: "ocr-retry", raw_text: "支付成功\n实付捌元整", category_id: "daily" };
    const first = await call("quick-log", input);
    expect(first.data.transaction).toMatchObject({ amount_cents: 800, category_id: "daily" });
    expect(fetcher).not.toHaveBeenCalled();
    delete env.GEMINI_API_KEY;
    expect(await call("quick-log", input)).toEqual(first);
    expect(fetcher).not.toHaveBeenCalled();
  });

  it("keeps a locally recognized income category for an explicit amount in financial numerals", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(reply('{"amount_cents":800,"category_id":"redpacket"}')));
    const { data } = await call("quick-log", { raw_text: "退款到账 捌元整" });
    expect(data.transaction).toMatchObject({ type: "income", category_id: "refund", amount_cents: 800 });
  });

  it("can refine an uncategorized credit using an active income category", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(reply('{"amount_cents":null,"category_id":"invest"}')));
    const { data } = await call("quick-log", { raw_text: "到账通知\n+88.00" });
    expect(data.transaction).toMatchObject({ type: "income", category_id: "invest", amount_cents: 8800 });
  });

  it.each([
    'not JSON', '```json\n{"category_id":"food","amount_cents":1}\n```',
    '{"category_id":"missing","amount_cents":null}', '{"category_id":"archived","amount_cents":null}',
    '{"category_id":"salary","amount_cents":null}', '{"category_id":"food","amount_cents":1.5}',
    '{"category_id":"food","amount_cents":-1}', '{"category_id":"food","amount_cents":"990"}',
    '{"category_id":"food","amount_cents":9007199254740992}', '{"category_id":"food","amount_cents":null,"type":"income"}',
  ])("ignores an invalid suggestion %s", async (suggestion) => {
    await call("sync/push", { categories: [{ ...cat, id: "archived", is_archived: true }] });
    const fetcher = vi.fn().mockResolvedValue(reply(suggestion));
    vi.stubGlobal("fetch", fetcher);
    const { data } = await call("quick-log", { raw_text: "实付 ¥4.00" });
    expect(data.transaction).toMatchObject({ amount_cents: 400, category_id: "other_expense" });
    expect(fetcher).toHaveBeenCalledTimes(1);
  });

  it("revalidates a suggested category if it is archived during the model call", async () => {
    await call("sync/push", { categories: [cat] });
    vi.stubGlobal("fetch", vi.fn(async () => {
      await call("sync/push", { categories: [{ ...cat, is_archived: true }] });
      return reply('{"category_id":"custom","amount_cents":null}');
    }));
    const { data } = await call("quick-log", { raw_text: "实付 ¥4.00" });
    expect(data.transaction).toMatchObject({ amount_cents: 400, category_id: "other_expense" });
  });

  it("retains local responses on network, HTTP, timeout, or empty candidate errors", async () => {
    const fetcher = vi.fn<typeof fetch>()
      .mockRejectedValueOnce(new TypeError("offline"))
      .mockResolvedValueOnce(new Response(null, { status: 429 }))
      .mockRejectedValueOnce(new DOMException("timed out", "TimeoutError"))
      .mockResolvedValueOnce(Response.json({ candidates: [] }));
    vi.stubGlobal("fetch", fetcher);
    for (let attempt = 0; attempt < 4; attempt++) {
      expect((await call("quick-log", { raw_text: "实付 ¥4.00" })).data.transaction).toMatchObject({ amount_cents: 400, category_id: "other_expense" });
    }
    expect(fetcher).toHaveBeenCalledTimes(4);
  });

  it("never asks the model to resolve ambiguities or save a non-payment", async () => {
    const fetcher = vi.fn<typeof fetch>().mockImplementation(async () => reply('{"amount_cents":900,"category_id":"coffee"}'));
    vi.stubGlobal("fetch", fetcher);
    for (const raw_text of ["实付金额模糊", "退款处理中 ¥12", "交易状态：已取消 ¥18", "订单已取消 ¥29",
      "支付成功\n¥12.00\n¥18.00", "实付 ¥0.00", "交易金额 12SGD", "退款成功\n原订单实付 ¥36", "壹佰元优惠券", "实付捌元整\n实付柒元整",
      "微信支付\n交易时间：2026-12-03 09:41\n订单号：4200000000000012"]) {
      expect((await call("quick-log", { raw_text })).status, raw_text).toBe(400);
    }
    expect((await call("quick-log", { raw_text: "支付失败 ¥9", amount_cents: 900 })).status).toBe(400);
    expect(fetcher).not.toHaveBeenCalled();
    expect((await call("sync/pull")).data.transactions).toHaveLength(0);
  });

  it("skips Gemini for resolved or structured input, invalid payments and a blank key", async () => {
    const fetcher = vi.fn<typeof fetch>();
    vi.stubGlobal("fetch", fetcher);
    expect((await call("health")).data).toMatchObject({ ok: true, gemini_configured: true });
    for (const body of [
      { raw_text: "支付成功\n收款方：瑞幸咖啡\n¥4.00" }, { amount_cents: 400, raw_text: "  " },
      { amount_cents: 400, raw_text: "小铺", category_id: "other_expense" },
    ]) expect((await call("quick-log", body)).status).toBe(200);
    for (const raw_text of ["实付金额 4.00 USD", "付款失败 ¥4.00"]) {
      expect((await call("quick-log", { raw_text })).status).toBe(400);
    }
    expect((await call("quick-log", { amount_yuan: "1.234", raw_text: "实付 ¥4.00" })).status).toBe(400);
    env.GEMINI_API_KEY = "  ";
    expect((await call("quick-log", { raw_text: "实付 ¥4.00" })).status).toBe(200);
    expect((await call("health")).data).toMatchObject({ ok: true, gemini_configured: false });
    expect(fetcher).not.toHaveBeenCalled();
  });
});

describe("quick-log", () => {
  it.each(["¥ 4.00", "¥\n4.00", "Y 4.00", "4.00"])("records the Chengdu metro fare with amount line %j", async (line) => {
    const raw_text = [
      "扣费凭证", "通过零钱扣款", line, "扣费项目 成都地铁免密支付（乘车码）",
      "乘车路线 4号线成都西站-8号线净居寺", "乘车时间 2026-12-05 07:29:49",
      "备注 你在成都地铁的账号成都地铁微信代扣扣费成功，你可以点击消息管理你的扣费项目",
    ].join("\n");
    const { data } = await call("quick-log", { raw_text });
    expect(data.transaction).toMatchObject({ amount_cents: 400, type: "expense", category_id: "transport", note: expect.stringContaining("成都地铁") });
  });

  it.each([
    ["收到红包\n已存入零钱\n+¥88.00", "income", "redpacket"],
    ["收到转账\n兼职家教课时费\n+ 88.00", "income", "tutoring_income"],
    ["退款成功\n原路退回\n到账金额 88.00", "income", "refund"],
    ["到账通知\n代发工资\n收款金额：88.00", "income", "salary"],
    ["闲鱼卖出二手书\n收款成功\n88.00", "income", "secondhand"],
    ["奖金发放\n入账金额 88.00", "income", "bonus"],
    ["收益到账\n理财分红\n88.00", "income", "invest"],
    ["已收款\n88.00", "income", "other_income"],
    ["+ 88.00", "income", "other_income"],
    ["支付成功\n收款方：瑞幸咖啡\n¥88.00", "expense", "coffee"],
    ["通过余额扣款\n收款商户：瑞幸咖啡\n+¥88.00", "expense", "coffee"],
    ["通过零钱扣款\n收款商户：自选式自动售货柜\n先购后付\n88.00", "expense", "snacks"],
    ["付款成功\nApple Pay\nApp Store 会员续费\n¥88.00", "expense", "digital"],
    ["支付成功\n请客聚餐\n¥88.00", "expense", "social"],
  ])("infers %s", async (raw_text, type, category_id) => {
    const { data } = await call("quick-log", { raw_text });
    expect(data.transaction).toMatchObject({ amount_cents: 8800, type, category_id });
  });

  it("recognizes a credit sign when the amount comes from the Shortcut", async () => {
    const { data } = await call("quick-log", { raw_text: "+￥", amount_cents: 8800 });
    expect(data.transaction).toMatchObject({ type: "income", amount_cents: 8800, category_id: "other_income" });
  });

  it("honors an explicit direction even when the receipt indicates income", async () => {
    const body = { raw_text: "收到转账\n+¥88.00", type: "expense" };
    const { data } = await call("quick-log", body);
    expect(data.transaction).toMatchObject({ amount_cents: 8800, type: "expense", category_id: "social" });
  });

  it("ignores route numbers, quantities, account details, and non-payment prices", async () => {
    const fields = ["乘车路线", "路线", "车次", "班次", "座位号", "取餐号", "余额", "优惠金额", "立减", "折扣", "原价", "手续费",
      "订单号", "交易单号", "流水号", "卡号", "卡号尾号", "末四位"];
    const raw_text = ["扣款成功", ...fields.map(label => label + "：\n¥\n8.00"),
      ...[..."号线站路楼层栋室座期次天周月年人件份杯个折%％"].map(unit => "¥8.00" + unit), "4.00"].join("\n");
    const { data } = await call("quick-log", { raw_text });
    expect(data.transaction).toMatchObject({ amount_cents: 400, type: "expense" });
  });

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
    expect(data.banner_text).toBe("buckme · 已记 +¥1.15（兼职收入）");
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
