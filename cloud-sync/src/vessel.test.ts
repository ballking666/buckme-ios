import { afterEach, beforeEach, expect, it, vi } from "vitest";
import worker from "./index";
import { schema, testD1 } from "./testD1";

const token = crypto.randomUUID();
const epoch = "1970-01-01T00:00:00.000Z";
const t = "2026-04-01T10:01:02.003Z";
const newer = "2026-04-01T10:01:02.003456Z";
const version = { id: "one", updated_at: t, deleted_at: null };
const samples = {
  stages: { ...version, code: "S1", title: "Stage", theme: "Theme", date_range_label: "Apr", status: "active", sort_order: -1 },
  containers: { ...version, stage_id: "one", code: null, title: "Study", category: "academic", archetype: "time", accent: "cyan",
    soft_budget_minutes: 45, soft_budget_cents: null, deadline_date: "2028-02-29", deadline_status: "confirmed",
    status: "active", pinned_on_now: true, steps: ["read", "练习"], notes_md: "", sort_order: 3, created_at: t },
  deposits: { ...version, container_id: "one", kind: "time", value_int: 25, involvement_mode: "solo", source_tag: null,
    note: "", occurred_at: t, created_at: t },
  capability_checks: { ...version, container_id: "one", label: "Read", is_verified: false, evidence_note: null, verified_at: null, sort_order: 1 },
  intel_items: { ...version, container_id: null, kind: "reference_note", content: "Text", is_resolved: true, reference_date: null, created_at: t },
};
type Entity = keyof typeof samples;
const names = Object.keys(samples) as Entity[];
const timer = { active: true, container_id: "one", container_title: "Study", accumulated_sec: 52, started_at: 12345, updated_at: t };
const tunnel = { url: "https://tutor.example.test", updated_at: t };
const emptyIds = Object.fromEntries(names.map(name => [name, []]));
type Reply = Record<Entity, Record<string, unknown>[]> & {
  ok: boolean; server_time: string; accepted: Record<Entity, string[]> & { timer: boolean; tutor_tunnel: boolean };
  timer: typeof timer; tutor_tunnel: typeof tunnel | null;
};
let fixture: ReturnType<typeof testD1>;
beforeEach(() => { fixture = testD1(); });
afterEach(() => { fixture.sqlite.close(); vi.restoreAllMocks(); });
async function call(path: string, data?: unknown, auth = token) {
  const res = await worker.fetch(new Request("https://example.test/api/vessel/" + path, {
    method: data === undefined ? "GET" : "POST", headers: { Authorization: "Bearer " + auth },
    body: data === undefined ? undefined : JSON.stringify(data),
  }), { DB: fixture.db, BUCKME_SYNC_TOKEN: token });
  return { status: res.status, body: await res.json() as Reply };
}
const push = (body: unknown) => call("sync/push", body);
const pull = (since?: string) => call("sync/pull" + (since ? "?since=" + encodeURIComponent(since) : ""));

it.each(["health", "sync/push", "sync/pull"])("requires the shared bearer on %s", async path => {
  expect((await call(path, undefined, "invalid")).status).toBe(401);
});

it("health verifies the initialized Vessel schema and the router enforces methods", async () => {
  expect(await call("health")).toEqual({ status: 200, body: { ok: true, server_time: expect.any(String), schema: "vessel-v1" } });
  expect((await call("health", {})).status).toBe(405);
  expect((await call("sync/push")).status).toBe(405);
  expect((await pull("not-a-cursor")).status).toBe(400);
  fixture.sqlite.exec("DELETE FROM vessel_meta");
  expect((await call("health")).status).toBe(500);
});

it("reapplies the schema over an existing ledger without changing its data or the Vessel cursor", async () => {
  fixture.sqlite.exec("UPDATE buckme_categories SET name = 'My coffee' WHERE id = 'coffee'");
  const ledger = () => fixture.sqlite.prepare("SELECT * FROM buckme_categories ORDER BY id").all();
  const before = ledger();
  await push({ stages: [samples.stages], timer });
  const state = () => fixture.sqlite.prepare("SELECT * FROM vessel_meta").get();
  const meta = state();
  fixture.sqlite.exec(schema);
  fixture.sqlite.exec(schema);
  expect(ledger()).toEqual(before);
  expect(state()).toEqual(meta);
  expect((await pull()).body.stages).toEqual([samples.stages]);
});

it("returns the exact snapshot, integer/boolean conversions, and stable singleton fields on an empty delta", async () => {
  vi.spyOn(Date, "now").mockReturnValue(Date.parse(t));
  const first = await pull();
  expect(first.body).toEqual({ ok: true, server_time: t, ...emptyIds, tutor_tunnel: null,
    timer: { active: false, container_id: null, container_title: null, accumulated_sec: 0, started_at: null, updated_at: epoch } });
  const rows = Object.fromEntries(names.map(name => [name, [samples[name]]]));
  const write = await push({ ...rows, timer, tutor_tunnel: tunnel });
  expect(write.body.accepted).toEqual({ ...Object.fromEntries(names.map(name => [name, ["one"]])), timer: true, tutor_tunnel: true });
  const delta = await pull(first.body.server_time);
  expect(delta.body).toEqual({ ok: true, server_time: expect.any(String), ...rows, timer, tutor_tunnel: tunnel });
  expect(delta.body.server_time > write.body.server_time && write.body.server_time > t).toBe(true);
  expect((await pull(delta.body.server_time)).body).toMatchObject({ ...emptyIds, timer, tutor_tunnel: tunnel });
});

it.each(names)("%s applies fractional LWW, accepts identical replays and keeps their changed_ms", async entity => {
  const newest = { ...samples[entity], updated_at: newer };
  await push({ [entity]: [newest] });
  const cursor = (await pull()).body.server_time;
  expect((await push({ [entity]: [samples[entity]] })).body.accepted[entity]).toEqual([]);
  expect((await push({ [entity]: [newest] })).body.accepted[entity]).toEqual(["one"]);
  expect((await pull(cursor)).body[entity]).toEqual([]);
  const edit = { ...newest, deleted_at: newer };
  expect((await push({ [entity]: [edit] })).body.accepted[entity]).toEqual(["one"]);
  expect((await pull(cursor)).body[entity]).toEqual([edit]);
});

it.each(names)("%s preserves known tombstone fields and keeps unseen deletes ahead of stale creates", async entity => {
  await push({ [entity]: [samples[entity]] });
  const tomb = { id: "one", updated_at: newer, deleted_at: newer };
  const unseen = { ...tomb, id: "unknown" };
  const result = await push({ [entity]: [tomb, unseen] });
  expect(result.body.accepted[entity]).toEqual(["one", "unknown"]);
  const { body } = await pull();
  expect(body[entity][0]).toEqual({ ...samples[entity], ...tomb });
  expect(Object.keys(body[entity][1]).sort()).toEqual(Object.keys(samples[entity]).sort());
  expect(body[entity][1]).toMatchObject(unseen);
  expect((await push({ [entity]: [{ ...samples[entity], id: "unknown" }] })).body.accepted[entity]).toEqual([]);
  const echoed = await push({ [entity]: body[entity] });
  expect(echoed.status).toBe(200);
  expect(echoed.body.accepted[entity]).toEqual(["one", "unknown"]);
  await push({ [entity]: [tomb, unseen] });
  expect((await pull(body.server_time)).body[entity]).toEqual([]);
});

it("compares timer and tunnel versions separately, preserves replay clocks, and clears the URL", async () => {
  const latest = { ...timer, updated_at: newer };
  const latestTunnel = { ...tunnel, updated_at: newer };
  await push({ timer: latest, tutor_tunnel: latestTunnel });
  const clocks = () => fixture.sqlite.prepare("SELECT timer_changed_ms, tutor_tunnel_changed_ms FROM vessel_meta").get();
  const before = clocks();
  expect((await push({ timer, tutor_tunnel: { url: null, updated_at: t } })).body.accepted).toMatchObject({ timer: false, tutor_tunnel: false });
  expect((await push({ timer: latest, tutor_tunnel: latestTunnel })).body.accepted).toMatchObject({ timer: true, tutor_tunnel: true });
  expect(clocks()).toEqual(before);
  const paused = { ...latest, started_at: null, accumulated_sec: 70 };
  await push({ timer: paused, tutor_tunnel: { url: null, updated_at: newer } });
  expect(clocks()).not.toEqual(before);
  expect((await pull()).body).toMatchObject({ timer: paused, tutor_tunnel: null });
  expect((await push({ tutor_tunnel: tunnel })).body.accepted.tutor_tunnel).toBe(false);
  expect((await pull()).body.tutor_tunnel).toBeNull();
});

it.each(["http://example.test", "https://example.test/", "https://example.test/path", "https://example.test?x=1",
  "https://example.test#hash", "https://user@example.test", " https://example.test", "", "https://", 123, undefined])
("rejects a tunnel value that is not a clean HTTPS origin (%s)", async url => {
  expect((await push({ tutor_tunnel: { url, updated_at: t } })).status).toBe(400);
});

it.each([
  { deposits: {} }, { intel_items: null }, { extra: [] }, { stages: [{ ...samples.stages, id: " " }] },
  { stages: [{ ...samples.stages, sort_order: 0.5 }] }, { stages: [{ ...samples.stages, status: "closed" }] },
  { containers: [{ ...samples.containers, steps: [1] }] }, { containers: [{ ...samples.containers, pinned_on_now: 1 }] },
  { containers: [{ ...samples.containers, soft_budget_cents: -1 }] }, { containers: [{ ...samples.containers, deadline_date: "2025-02-29" }] },
  { deposits: [{ ...samples.deposits, kind: "time", value_int: 0 }] }, { deposits: [{ ...samples.deposits, kind: "money", value_int: 0 }] },
  { deposits: [{ ...samples.deposits, kind: "entry", value_int: 2 }] }, { deposits: [{ ...samples.deposits, kind: "milestone", value_int: -1 }] },
  { deposits: [{ ...samples.deposits, occurred_at: "2025-02-29T12:00:00Z" }] }, { deposits: [{ ...samples.deposits, source_tag: false }] },
  { capability_checks: [{ ...samples.capability_checks, is_verified: 0 }] }, { intel_items: [{ ...samples.intel_items, is_resolved: null }] },
  { stages: [{ ...version, deleted_at: newer, title: 3 }] }, { timer: { ...timer, active: 0 } },
  { timer: { ...timer, accumulated_sec: -1 } }, { timer: { ...timer, started_at: 0.1 } }, { timer: null },
  { tutor_tunnel: { url: null, updated_at: "yesterday" } },
])("rejects invalid fields before committing any writes (%#)", async bad => {
  expect((await push({ stages: [samples.stages], ...bad })).status).toBe(400);
  expect(fixture.sqlite.prepare("SELECT cursor_ms FROM vessel_meta").get()).toEqual({ cursor_ms: 0 });
});

it("supports omitted nullable Swift fields, UTC offsets and signed money", async () => {
  const { deleted_at, source_tag, note, ...deposit } = samples.deposits;
  const res = await push({ deposits: [{ ...deposit, kind: "money", value_int: -200, updated_at: "2026-04-01T12:01:02.003456+02:00" }] });
  expect(res.status).toBe(200);
  expect((await pull()).body.deposits[0]).toMatchObject({ updated_at: newer, kind: "money", value_int: -200, deleted_at, source_tag, note: null });
});

it("uploads records spanning multiple D1 bindings and rolls back all groups on a database error", async () => {
  const rows = Array.from({ length: 6 }, (_, i) => ({ ...samples.intel_items, id: String(i), content: "练".repeat(130_000) }));
  expect((await push({ intel_items: rows })).body.accepted.intel_items).toHaveLength(6);
  fixture.sqlite.exec("CREATE TRIGGER fail_timer BEFORE UPDATE OF timer_active ON vessel_meta BEGIN SELECT RAISE(ABORT, 'test'); END");
  expect((await push({ stages: [samples.stages], timer })).status).toBe(500);
  expect((await pull()).body.stages).toEqual([]);
});
