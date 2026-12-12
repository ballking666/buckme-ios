// Run the bundled Worker on a disposable local D1 database. No Cloudflare account or network required.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { buildSync } from "esbuild";
import { Miniflare, convertV4MiniflareOptions } from "miniflare";

const secret = crypto.randomUUID();
const quick = crypto.randomUUID();
const code = buildSync({ entryPoints: ["src/index.ts"], bundle: true, format: "esm", platform: "node", write: false });
const options = convertV4MiniflareOptions({ cf: false, host: "127.0.0.1", port: 0, workers: [{
  name: "buckme", modules: [{ type: "ESModule", path: "src/worker.mjs", contents: code.outputFiles[0].text }],
  compatibilityDate: "2026-06-01", compatibilityFlags: ["nodejs_compat"], d1Databases: ["DB"],
  bindings: { BUCKME_LEDGER_TOKEN: secret, BUCKME_QUICK_LOG_TOKEN: quick },
}] });
const mf = new Miniflare({ ...options, telemetry: { enabled: false }, enableDevRegistry: false });
const pageSize = 500;
const stamp = "2026-01-01T00:00:00.000Z";
const tx = i => ({
  id: `t-${String(i).padStart(6, "0")}`, type: i % 100 ? "expense" : "vault_in",
  category_id: i % 100 ? "food" : "vault_transfer", amount_cents: 100, note: "样本", source: "manual",
  occurred_at: stamp, updated_at: stamp, deleted_at: null,
});
let ledger;
async function call(path, body, token = secret, status = 200) {
  const headers = { Authorization: "Bearer " + token, "Content-Type": "application/json", "X-BuckMe-Protocol": "2" };
  if (ledger) headers["X-BuckMe-Ledger"] = ledger;
  const response = await mf.dispatchFetch("https://offline.invalid/api/buckme/" + path, {
    method: body ? "POST" : "GET", headers, body: JSON.stringify(body),
  });
  const text = await response.text();
  assert.equal(response.status, status, path + " " + text.slice(0, 180));
  return { data: JSON.parse(text), bytes: Buffer.byteLength(text) };
}

async function measure(size) {
  const start = performance.now();
  let peak = 0, pages = 0, page, cursor;
  const ids = new Set();
  do {
    const { data, bytes } = await call(`sync/pull?limit=${pageSize}` + (page ? "&page=" + encodeURIComponent(page) : ""));
    assert.equal(data.ledger_id, ledger);
    assert.equal(data.vault.mac_fund_cents, size);
    assert.equal(data.server_time, cursor ?? data.server_time);
    cursor = data.server_time;
    peak = Math.max(peak, bytes);
    assert.ok(data.transactions.length <= pageSize);
    for (const row of data.transactions) ids.add(row.id);
    page = data.next_page;
    assert.ok(++pages <= Math.ceil(size / pageSize));
  } while (page);
  assert.equal(ids.size, size);
  const fullMs = Math.round(performance.now() - start);
  const empty = "sync/pull?limit=500&since=" + encodeURIComponent(cursor);
  const times = [];
  for (let i = 0; i < 11; i++) {
    const before = performance.now();
    const { data } = await call(empty);
    times.push(performance.now() - before);
    assert.equal(data.server_time, cursor);
    assert.equal(data.transactions.length + data.categories.length, 0);
  }
  const delta = { ...tx(1), amount_cents: size, updated_at: new Date(Date.parse(stamp) + size).toISOString() };
  await call("sync/push", { transactions: [delta] });
  const edit = (await call(empty)).data;
  assert.deepEqual(edit.transactions, [delta]);
  await call("sync/push", { transactions: [delta] });
  assert.equal((await call("sync/pull?since=" + edit.server_time)).data.transactions.length, 0);
  console.log(JSON.stringify({ rows: size, pages, peakPageBytes: peak, fullMs, medianEmptyMs: +times.sort((a,b) => a-b)[5].toFixed(2) }));
}

try {
  const db = await mf.getD1Database("DB");
  // A trigger's last SELECT and END belong to a single SQLite statement.
  const statements = readFileSync("schema.sql", "utf8").replace(/^--.*$/gm, "").split(/;(?!\s*END;)/i).map(x => x.trim()).filter(Boolean);
  const migrate = () => db.batch(statements.map(s => db.prepare(s)));
  await migrate();
  ledger = (await call("health")).data.ledger_id;
  assert.match(ledger, /^[0-9a-f]{32}$/);
  await call("sync/pull", undefined, quick, 403);
  const initial = (await call("sync/pull")).data;
  assert.equal(initial.categories.length, 21);
  assert.deepEqual((await call("sync/pull?since=" + initial.server_time)).data.categories, []);
  const huge = { ...tx(0), amount_cents: Number.MAX_SAFE_INTEGER };
  const rejected = await call("sync/push", { transactions: [huge, { ...huge, id: "overflow", amount_cents: 2 }] }, secret, 409);
  assert.equal(rejected.data.code, "vault_range");
  const unchanged = (await call("sync/pull")).data;
  assert.equal(unchanged.server_time, initial.server_time);
  assert.equal(unchanged.transactions.length, 0);
  let count = 0;
  for (const size of process.argv.includes("--large") ? [1000, 10000, 50000] : [1000]) {
    while (count < size) {
      const transactions = Array.from({ length: pageSize }, (_, n) => tx(count + n));
      const { data } = await call("sync/push", { transactions });
      assert.equal(data.accepted_tx_ids.length, pageSize);
      count += pageSize;
    }
    await measure(size);
  }
  await migrate();
  assert.equal((await call("health")).data.ledger_id, ledger);
  const first = (await call("sync/pull?limit=500")).data;
  const updated = { ...tx(count - 1), updated_at: "2026-05-01T00:00:00.000Z", note: "分页中修改" };
  await call("sync/push", { transactions: [updated] });
  const next = (await call("sync/pull?limit=500&page=" + encodeURIComponent(first.next_page))).data;
  assert.equal(next.server_time, first.server_time);
  assert.deepEqual((await call("sync/pull?since=" + first.server_time)).data.transactions, [updated]);
  const samples = JSON.parse(readFileSync("../ios/BuckMeTests/Receipts.json", "utf8"));
  for (const sample of samples) {
    const input = { id: sample.id, raw_text: sample.raw };
    const { data } = await call("quick-log", input, quick, sample.type === "review" ? 400 : 200);
    if (sample.type === "review") continue;
    assert.equal(data.transaction.type, sample.type, sample.id);
    assert.equal(data.transaction.amount_cents, sample.cents, sample.id);
    if (sample.category) assert.equal(data.transaction.category_id, sample.category, sample.id);
    const replay = (await call("quick-log", input, quick)).data;
    assert.deepEqual(replay, { ok: true, id: data.transaction.id, duplicate: true });
  }
  console.log(`Verified ${samples.length} receipt cases, scoped retries, migrations and concurrent pagination.`);
} finally {
  await mf.dispose();
}
