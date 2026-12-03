import { createHash, timingSafeEqual } from "node:crypto";
import { inferCategory, parseReceipt, yuanToCents, type BuckMeTxType } from "./parser";
export type { BuckMeTxType } from "./parser";

export interface Env {
  DB: D1Database;
  BUCKME_SYNC_TOKEN?: string;
}

const txTypes = ["expense", "income", "vault_in", "vault_out"] as const;
const sources = ["manual", "shortcut_ocr", "apple_pay", "vessel_tutoring", "vessel_vault"] as const;
const kinds = ["expense", "income", "vault"] as const;
type Fields = Record<string, unknown>;

export interface BuckMeTransactionDTO {
  id: string;
  type: BuckMeTxType;
  amount_cents: number;
  category_id: string;
  note: string;
  source: (typeof sources)[number];
  occurred_at: string;
  updated_at: string;
  deleted_at: string | null;
}

export interface BuckMeCategoryDTO {
  id: string;
  name: string;
  icon: string;
  kind: (typeof kinds)[number];
  color_hex: string;
  sort_order: number;
  is_archived: boolean;
  updated_at: string;
}

export interface BuckMeVaultSummaryDTO {
  mac_fund_cents: number;
  tutoring_earned_cents: number;
  tutoring_allocated_cents: number;
  monthly_budget_cents: number;
  updated_at: string;
}

class InputError extends Error {}

function object(value: unknown): Fields {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new InputError("需要 JSON 对象");
  return value as Fields;
}

function list(value: unknown): unknown[] {
  if (value === undefined) return [];
  if (!Array.isArray(value)) throw new InputError("交易和分类都需要用数组传入");
  return value;
}

function text(value: unknown, field: string, allowEmpty = false): string {
  if (typeof value !== "string" || (!allowEmpty && !value.trim())) throw new InputError(`请检查 ${field}`);
  return value;
}

function integer(value: unknown, field: string, minimum = Number.MIN_SAFE_INTEGER): number {
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < minimum) {
    throw new InputError(`请检查 ${field} 的整数范围`);
  }
  return value;
}

function choice<T extends string>(value: unknown, choices: readonly T[], field: string): T {
  if (!choices.includes(value as T)) throw new InputError(`无法识别 ${field}`);
  return value as T;
}

function instant(value: unknown, field: string): string {
  const raw = text(value, field);
  const match = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d{1,9}))?(Z|[+-]\d{2}:?\d{2})$/.exec(raw);
  const ms = Date.parse(raw);
  if (!match || !Number.isFinite(ms) || new Date(match[1] + "Z").toISOString().slice(0, 19) !== match[1]) {
    throw new InputError(`${field} 需要带时区的 ISO 8601 时间`);
  }
  const submillis = (match[2] ?? "").slice(3).replace(/0+$/, "");
  return new Date(ms).toISOString().slice(0, -1) + submillis + "Z";
}

function transaction(value: unknown): BuckMeTransactionDTO {
  const row = object(value);
  return {
    id: text(row.id, "id"),
    type: choice(row.type, txTypes, "type"),
    amount_cents: integer(row.amount_cents, "amount_cents", 1),
    category_id: text(row.category_id, "category_id"),
    note: text(row.note ?? "", "note", true),
    source: choice(row.source, sources, "source"),
    occurred_at: instant(row.occurred_at, "occurred_at"),
    updated_at: instant(row.updated_at, "updated_at"),
    deleted_at: row.deleted_at == null ? null : instant(row.deleted_at, "deleted_at"),
  };
}

function category(value: unknown): BuckMeCategoryDTO {
  const row = object(value);
  if (typeof row.is_archived !== "boolean") throw new InputError("is_archived 需要布尔值");
  return {
    id: text(row.id, "id"),
    name: text(row.name, "name"),
    icon: text(row.icon, "icon"),
    kind: choice(row.kind, kinds, "kind"),
    color_hex: text(row.color_hex, "color_hex"),
    sort_order: integer(row.sort_order, "sort_order"),
    is_archived: row.is_archived,
    updated_at: instant(row.updated_at, "updated_at"),
  };
}

const txColumns = ["id", "type", "amount_cents", "category_id", "note", "source", "occurred_at", "updated_at", "deleted_at"];
const categoryColumns = ["id", "name", "icon", "kind", "color_hex", "sort_order", "is_archived", "updated_at"];
const clockValue = "(SELECT cursor_ms FROM buckme_meta WHERE id = 1)";

// Every batch shares one server cursor. An offline edit can arrive long after its client updated_at.
function advanceClock(db: D1Database) {
  return db.prepare("UPDATE buckme_meta SET cursor_ms = max(cursor_ms + 1, ?) WHERE id = 1").bind(Date.now());
}

// Each JSON binding stays within D1's 2 MB string limit. All chunks commit in the same batch.
function upsertRows(
  db: D1Database, table: "buckme_transactions" | "buckme_categories", rows: (BuckMeTransactionDTO | BuckMeCategoryDTO)[],
) {
  const columns = table === "buckme_transactions" ? txColumns : categoryColumns;
  const data = columns.slice(1);
  const incoming = data.map((key) => `excluded.${key}`);
  const statement = db.prepare(`
    INSERT INTO ${table} AS old (${columns.join(", ")}, changed_ms)
    SELECT ${columns.map((key) => `value ->> '$.${key}'`).join(", ")}, ${clockValue}
    FROM json_each(?) WHERE true
    ON CONFLICT(id) DO UPDATE SET
      ${data.map((key) => `${key} = excluded.${key}`).join(", ")},
      changed_ms = CASE WHEN (${data.map((key) => `old.${key}`).join(", ")}) IS (${incoming.join(", ")})
                        THEN old.changed_ms ELSE excluded.changed_ms END
    WHERE rtrim(excluded.updated_at, 'Z') >= rtrim(old.updated_at, 'Z')
    RETURNING id
  `);
  const statements: D1PreparedStatement[] = [];
  const encoder = new TextEncoder();
  const limit = 2_000_000;
  let chunk: string[] = [];
  let size = 2; // JSON array brackets
  for (const row of rows) {
    const value = JSON.stringify(row);
    const bytes = encoder.encode(value).byteLength;
    if (bytes + 2 > limit) throw new InputError("单条记录超过了 D1 的 2 MB 上限");
    if (size + bytes > limit) {
      statements.push(statement.bind("[" + chunk.join(",") + "]"));
      chunk = [];
      size = 2;
    }
    chunk.push(value);
    size += bytes + 1;
  }
  if (chunk.length) statements.push(statement.bind("[" + chunk.join(",") + "]"));
  return statements;
}

const ledgerBalance = `(SELECT coalesce(sum(CASE type WHEN 'vault_in' THEN amount_cents ELSE -amount_cents END), 0)
  FROM buckme_transactions WHERE deleted_at IS NULL AND type IN ('vault_in', 'vault_out'))`;

const readState = `
  SELECT cursor_ms, monthly_budget_cents, budget_updated_at, mirror_updated_at,
    tutoring_earned_cents, tutoring_allocated_cents,
    coalesce(mac_fund_cents, 0) + (${ledgerBalance} - mirror_ledger_cents) AS mac_fund_cents,
    (SELECT max(changed_ms) FROM buckme_transactions WHERE changed_ms > mirror_cursor_ms) AS ledger_ms
  FROM buckme_meta WHERE id = 1`;

function syncState(row: Fields) {
  const times = [String(row.budget_updated_at), new Date(Number(row.ledger_ms)).toISOString()];
  if (row.mirror_updated_at) times.push(String(row.mirror_updated_at));
  const vault: BuckMeVaultSummaryDTO = {
    mac_fund_cents: Number(row.mac_fund_cents),
    tutoring_earned_cents: Number(row.tutoring_earned_cents),
    tutoring_allocated_cents: Number(row.tutoring_allocated_cents),
    monthly_budget_cents: Number(row.monthly_budget_cents),
    updated_at: times.map((time) => time.slice(0, -1)).sort().at(-1) + "Z",
  };
  return { ok: true, server_time: new Date(Number(row.cursor_ms)).toISOString(), vault };
}

async function pull(db: D1Database, since: string | null) {
  const after = since === null ? -1 : Date.parse(instant(since, "since"));
  const [, txs, cats, state] = await db.batch<Fields>([
    advanceClock(db),
    db.prepare(`SELECT ${txColumns.join(", ")} FROM buckme_transactions WHERE changed_ms > ? ORDER BY changed_ms, id`).bind(after),
    db.prepare(`SELECT ${categoryColumns.join(", ")} FROM buckme_categories WHERE changed_ms > ? ORDER BY sort_order, id`).bind(after),
    db.prepare(readState),
  ]);
  return {
    ...syncState(state.results[0]),
    transactions: txs.results,
    categories: cats.results.map((row) => ({ ...row, is_archived: Boolean(row.is_archived) })),
  };
}

async function push(db: D1Database, body: Fields) {
  const txs = upsertRows(db, "buckme_transactions", list(body.transactions).map(transaction));
  const cats = upsertRows(db, "buckme_categories", list(body.categories).map(category));
  const writes = [advanceClock(db), ...txs, ...cats];
  if (body.monthly_budget_cents !== undefined) {
    const budget = integer(body.monthly_budget_cents, "monthly_budget_cents", 0);
    writes.push(db.prepare(`UPDATE buckme_meta SET monthly_budget_cents = ?1,
      budget_updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', cursor_ms / 1000.0, 'unixepoch')
      WHERE id = 1 AND monthly_budget_cents <> ?1`).bind(budget));
  }
  const results = await db.batch<Fields>([...writes, db.prepare(readState)]);
  function acceptedIds(start: number, count: number) {
    const ids = results.slice(start, start + count).flatMap((result) => result.results.map((row) => String(row.id)));
    return [...new Set(ids)];
  }
  return {
    ...syncState(results.at(-1)!.results[0]),
    accepted_tx_ids: acceptedIds(1, txs.length),
    accepted_category_ids: acceptedIds(1 + txs.length, cats.length),
  };
}

async function mirrorVault(db: D1Database, body: Fields) {
  const updated = instant(body.updated_at, "updated_at");
  const macFund = integer(body.mac_fund_cents, "mac_fund_cents");
  const reconciled = body.reconciled_ledger_cents === undefined ? null
    : integer(body.reconciled_ledger_cents, "reconciled_ledger_cents");
  const results = await db.batch<Fields>([
    advanceClock(db),
    // A new PC total already includes reconciled ledger transfers. Replaying it must keep newer phone edits.
    db.prepare(`UPDATE buckme_meta SET mirror_ledger_cents = coalesce(?3, ${ledgerBalance}), mirror_cursor_ms = cursor_ms
      WHERE id = 1 AND (mirror_updated_at IS NULL OR rtrim(?1, 'Z') > rtrim(mirror_updated_at, 'Z')
        OR (?1 = mirror_updated_at AND (?2 <> mac_fund_cents OR (?3 IS NOT NULL AND ?3 <> mirror_ledger_cents))))`)
      .bind(updated, macFund, reconciled),
    db.prepare(`UPDATE buckme_meta SET mac_fund_cents = ?, tutoring_earned_cents = ?,
      tutoring_allocated_cents = ?, mirror_updated_at = ? WHERE id = 1
      AND (mirror_updated_at IS NULL OR rtrim(?, 'Z') >= rtrim(mirror_updated_at, 'Z'))`)
      .bind(macFund, integer(body.tutoring_earned_cents, "tutoring_earned_cents", 0),
        integer(body.tutoring_allocated_cents, "tutoring_allocated_cents", 0), updated, updated),
    db.prepare(`UPDATE buckme_meta SET monthly_budget_cents = ?, budget_updated_at = ? WHERE id = 1
      AND rtrim(?, 'Z') >= rtrim(budget_updated_at, 'Z')`).bind(integer(body.monthly_budget_cents, "monthly_budget_cents", 0), updated, updated),
    db.prepare(readState),
  ]);
  return syncState(results.at(-1)!.results[0]);
}

async function quickLog(db: D1Database, body: Fields) {
  const type = choice(body.type ?? "expense", txTypes, "type");
  const raw = text(body.raw_text ?? "", "raw_text", true);
  const receipt = parseReceipt(raw);
  const merchant = text(body.merchant ?? receipt.merchant, "merchant", true);
  const amount = body.amount_cents !== undefined ? integer(body.amount_cents, "amount_cents", 1)
    : body.amount_yuan !== undefined ? yuanToCents(body.amount_yuan) : receipt.amountCents;
  if (amount === null) throw new InputError("没认准实付金额，请填入明确的人民币金额");
  const id = text(body.id ?? crypto.randomUUID(), "id");
  const cat = text(body.category_id ?? inferCategory(type, merchant + "\n" + raw), "category_id");
  const now = new Date().toISOString();
  const [, , found] = await db.batch<Fields>([
    advanceClock(db),
    db.prepare(`INSERT INTO buckme_transactions (${txColumns.join(", ")}, changed_ms)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, ${clockValue}) ON CONFLICT(id) DO NOTHING`)
      .bind(id, type, amount, cat, text(body.note ?? merchant, "note", true),
        choice(body.source ?? "shortcut_ocr", sources, "source"), instant(body.occurred_at ?? now, "occurred_at"), now),
    db.prepare(`SELECT ${txColumns.map((key) => "t." + key).join(", ")}, coalesce(c.name, t.category_id) AS category_name
      FROM buckme_transactions t LEFT JOIN buckme_categories c ON c.id = t.category_id WHERE t.id = ?`).bind(id),
  ]);
  const { category_name, ...tx } = found.results[0];
  if (tx.deleted_at !== null) return json({ ok: false, error: "这笔记录已经删除" }, 409);
  const digits = String(tx.amount_cents).padStart(3, "0");
  const sign = tx.type === "expense" || tx.type === "vault_out" ? "-" : "+";
  return json({
    ok: true,
    transaction: tx,
    banner_text: `buckme · 已记 ${sign}¥${digits.slice(0, -2)}.${digits.slice(-2)}（${category_name}）`,
  });
}

function authorized(request: Request, expected?: string): boolean {
  const bearer = /^Bearer ([^\s,]+)$/i.exec(request.headers.get("Authorization") ?? "");
  if (!expected?.trim() || !bearer) return false;
  const digest = (value: string) => createHash("sha256").update(value).digest();
  return timingSafeEqual(digest(bearer[1]), digest(expected));
}

function json(body: unknown, status = 200, headers: Record<string, string> = {}) {
  return Response.json(body, { status, headers: { "Cache-Control": "no-store", ...headers } });
}

const routes = new Map([
  ["/api/buckme/health", "GET"], ["/api/buckme/sync/pull", "GET"], ["/api/buckme/sync/push", "POST"],
  ["/api/buckme/quick-log", "POST"], ["/api/buckme/sync/vault-mirror", "POST"],
]);

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (!authorized(request, env.BUCKME_SYNC_TOKEN)) {
      return json({ ok: false, error: "请检查同步口令" }, 401, { "WWW-Authenticate": "Bearer" });
    }
    const url = new URL(request.url);
    const method = routes.get(url.pathname);
    if (!method) return json({ ok: false, error: "接口不存在" }, 404);
    if (request.method !== method) return json({ ok: false, error: "请求方法不对" }, 405, { Allow: method });
    try {
      if (url.pathname === "/api/buckme/health") {
        if (!await env.DB.prepare("SELECT id FROM buckme_meta WHERE id = 1").first()) throw new Error("schema");
        return json({ ok: true, server_time: new Date().toISOString() });
      }
      if (url.pathname === "/api/buckme/sync/pull") return json(await pull(env.DB, url.searchParams.get("since")));
      const body = object(await request.json().catch(() => { throw new InputError("请求正文需要有效的 JSON"); }));
      if (url.pathname === "/api/buckme/sync/push") return json(await push(env.DB, body));
      if (url.pathname === "/api/buckme/sync/vault-mirror") return json(await mirrorVault(env.DB, body));
      return await quickLog(env.DB, body);
    } catch (error) {
      if (error instanceof InputError) return json({ ok: false, error: error.message }, 400);
      return json({ ok: false, error: "账本暂时读写失败，请稍后再试" }, 500);
    }
  },
} satisfies ExportedHandler<Env>;
