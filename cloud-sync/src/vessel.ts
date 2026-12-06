import { choice, InputError, instant, integer, object, text, type Fields } from "./validation";

type Cell = string | number | null;
type Rule = { read: (value: unknown, key: string) => Cell; fallback: Cell };
const epoch = "1970-01-01T00:00:00.000Z";
const string: Rule = { read: text, fallback: "deleted" };
const timestamp: Rule = { read: instant, fallback: epoch };
const int: Rule = { read: integer, fallback: 0 };
const nonnegative: Rule = { read: (v, k) => integer(v, k, 0), fallback: 0 };
const bool: Rule = { read(v, k) {
  if (typeof v !== "boolean") throw new InputError(`${k} must be a boolean`);
  return Number(v);
}, fallback: 0 };
const date: Rule = { read(v, k) {
  const day = text(v, k);
  instant(day + "T00:00:00Z", k);
  return day;
}, fallback: null };
const steps: Rule = { read(v) {
  if (!Array.isArray(v) || !v.every(step => typeof step === "string")) throw new InputError("steps must be a string array");
  return JSON.stringify(v);
}, fallback: "[]" };
const nullable = (rule: Rule): Rule => ({ read: (v, k) => v == null ? null : rule.read(v, k), fallback: null });
const note = nullable({ read: (v, k) => text(v, k, true), fallback: "" });
const oneOf = (...values: string[]): Rule => ({ read: (v, k) => choice(v, values, k), fallback: values[0] });

// Fallbacks supply the required wire fields when the first write for an ID is a bare tombstone.
// For an existing ID a sparse tombstone updates only the fields the device actually sent.
const fields = {
  stages: {
    code: string, title: string, theme: string, date_range_label: string,
    status: oneOf("active", "upcoming", "completed"), sort_order: int,
  },
  containers: {
    stage_id: string, code: note, title: string, category: oneOf("academic", "tech", "career", "finance", "interest"),
    archetype: oneOf("time", "fund", "milestone", "open", "pathway"), accent: oneOf("coral", "cyan", "gold", "amber"),
    soft_budget_minutes: nullable(nonnegative), soft_budget_cents: nullable(nonnegative), deadline_date: nullable(date),
    deadline_status: oneOf("none", "tbd", "needs_verification", "confirmed"), status: oneOf("active", "paused", "completed", "closed"),
    pinned_on_now: bool, steps, notes_md: note, sort_order: int, created_at: timestamp,
  },
  deposits: {
    container_id: string, kind: oneOf("time", "money", "milestone", "entry"), value_int: { ...int, fallback: 1 },
    involvement_mode: oneOf("solo", "ai_assisted", "ai_background", "na"), source_tag: note, note,
    occurred_at: timestamp, created_at: timestamp,
  },
  capability_checks: {
    container_id: string, label: string, is_verified: bool, evidence_note: note,
    verified_at: nullable(timestamp), sort_order: int,
  },
  intel_items: {
    container_id: nullable(string), kind: oneOf("confirmed_fact", "needs_verification", "historical_snapshot", "expected_uncredited", "reference_note"),
    content: string, is_resolved: bool, reference_date: nullable(date), created_at: timestamp,
  },
} satisfies Record<string, Record<string, Rule>>;
type Entity = keyof typeof fields;
const entities = Object.keys(fields) as Entity[];
const column = (key: string) => key === "steps" ? "steps_json" : key;

function only(row: Fields, keys: string[]) {
  for (const key of Object.keys(row)) {
    if (!keys.includes(key)) throw new InputError(`Unexpected field: ${key}`);
  }
}

function entityRow(entity: Entity, value: unknown) {
  const row = object(value);
  const rules = fields[entity];
  only(row, ["id", "updated_at", "deleted_at", ...Object.keys(rules)]);
  const deleted = nullable(timestamp).read(row.deleted_at, "deleted_at");
  const data: Record<string, Cell> = { id: text(row.id, "id"), updated_at: instant(row.updated_at, "updated_at"), deleted_at: deleted };
  const changes = ["updated_at", "deleted_at"];
  for (const [key, rule] of Object.entries(rules)) {
    if (deleted !== null && !Object.hasOwn(row, key)) {
      data[column(key)] = rule.fallback;
    } else {
      data[column(key)] = rule.read(row[key], key);
      changes.push(column(key));
    }
  }
  if (entity === "deposits" && (deleted === null || "kind" in row || "value_int" in row)) {
    const value = integer(row.value_int, "value_int");
    if (!("kind" in row) || (data.kind === "time" ? value <= 0 : data.kind === "money" ? value === 0 : value !== 1)) {
      throw new InputError("value_int is invalid for this deposit kind");
    }
  }
  return { data, changes };
}

function advance(db: D1Database) {
  return db.prepare("UPDATE vessel_meta SET cursor_ms = max(cursor_ms + 1, ?) WHERE id = 1").bind(Date.now());
}

function entityWrites(db: D1Database, entity: Entity, rows: unknown) {
  if (rows === undefined) return [];
  if (!Array.isArray(rows)) throw new InputError(`${entity} must be an array`);
  const columns = ["id", "updated_at", "deleted_at", ...Object.keys(fields[entity]).map(column)];
  const writes: D1PreparedStatement[] = [];
  const encoder = new TextEncoder();
  let chunk: string[] = [], bytes = 2, changes: string[] = [];
  function flush() {
    if (!chunk.length) return;
    const old = changes.map(key => `old.${key}`).join(", ");
    const incoming = changes.map(key => `excluded.${key}`).join(", ");
    writes.push(db.prepare(`
      INSERT INTO vessel_${entity} AS old (${columns.join(", ")}, changed_ms)
      SELECT ${columns.map(key => `value ->> '$.${key}'`).join(", ")}, (SELECT cursor_ms FROM vessel_meta WHERE id = 1)
      FROM json_each(?) WHERE true
      ON CONFLICT(id) DO UPDATE SET ${changes.map(key => `${key} = excluded.${key}`).join(", ")},
        changed_ms = CASE WHEN (${old}) IS (${incoming}) THEN old.changed_ms ELSE excluded.changed_ms END
      WHERE rtrim(excluded.updated_at, 'Z') >= rtrim(old.updated_at, 'Z')
      RETURNING id`).bind("[" + chunk.join(",") + "]"));
    chunk = [];
    bytes = 2;
  }
  for (const raw of rows) {
    const parsed = entityRow(entity, raw);
    const value = JSON.stringify(parsed.data);
    const size = encoder.encode(value).byteLength;
    if (size + 2 > 2_000_000) throw new InputError("Row exceeds D1 binding limit");
    if (bytes + size > 2_000_000 || parsed.changes.join() !== changes.join()) flush();
    changes = parsed.changes;
    chunk.push(value);
    bytes += size + 1;
  }
  flush();
  return writes;
}

const timerFields = {
  active: bool, container_id: nullable(string), container_title: note, accumulated_sec: nonnegative,
  started_at: nullable({ read: (v, k) => integer(v, k, 1), fallback: null }), updated_at: timestamp,
};
const tunnelFields = { url: { read(v: unknown) {
  if (v === null) return null;
  if (typeof v === "string" && v.startsWith("https://") && URL.canParse(v) && new URL(v).origin === v) return v;
  throw new InputError("url must be a clean HTTPS origin or null");
}, fallback: null }, updated_at: timestamp };

function metaWrite(db: D1Database, name: "timer" | "tutor_tunnel", value: unknown) {
  const row = object(value);
  const rules = name === "timer" ? timerFields : tunnelFields;
  only(row, Object.keys(rules));
  const entries = Object.entries(rules);
  const columns = entries.map(([key]) => `${name}_${key}`);
  const args = entries.map((_, index) => `?${index + 1}`);
  return db.prepare(`UPDATE vessel_meta SET ${columns.map((key, i) => `${key} = ${args[i]}`).join(", ")},
    ${name}_changed_ms = CASE WHEN (${columns.join(", ")}) IS (${args.join(", ")}) THEN ${name}_changed_ms ELSE cursor_ms END
    WHERE id = 1 AND rtrim(${args[args.length - 1]}, 'Z') >= rtrim(${name}_updated_at, 'Z') RETURNING id`)
    .bind(...entries.map(([key, rule]) => rule.read(row[key], key)));
}

export async function vesselHealth(db: D1Database) {
  if (!await db.prepare("SELECT id FROM vessel_meta WHERE id = 1").first()) throw new Error("schema");
  return { ok: true, server_time: new Date().toISOString(), schema: "vessel-v1" };
}

export async function vesselPull(db: D1Database, since: string | null) {
  const after = since === null ? -1 : Date.parse(instant(since, "since"));
  const results = await db.batch<Fields>([advance(db), ...entities.map(entity => {
    const columns = Object.keys(fields[entity]).map(column);
    return db.prepare(`SELECT id, ${columns.join(", ")}, updated_at, deleted_at FROM vessel_${entity}
      WHERE changed_ms > ? ORDER BY changed_ms, id`).bind(after);
  }), db.prepare("SELECT * FROM vessel_meta WHERE id = 1")]);
  const meta = results.at(-1)!.results[0];
  const data = Object.fromEntries(entities.map((entity, index) => [entity, results[index + 1].results.map(row => {
    if (entity === "containers") {
      const { steps_json, ...container } = row;
      return { ...container, steps: JSON.parse(String(steps_json)), pinned_on_now: Boolean(row.pinned_on_now) };
    }
    if (entity === "capability_checks") return { ...row, is_verified: Boolean(row.is_verified) };
    if (entity === "intel_items") return { ...row, is_resolved: Boolean(row.is_resolved) };
    return row;
  })]));
  return { ok: true, server_time: new Date(Number(meta.cursor_ms)).toISOString(), ...data,
    timer: { active: Boolean(meta.timer_active), container_id: meta.timer_container_id, container_title: meta.timer_container_title,
      accumulated_sec: meta.timer_accumulated_sec, started_at: meta.timer_started_at, updated_at: meta.timer_updated_at },
    tutor_tunnel: meta.tutor_tunnel_url ? { url: meta.tutor_tunnel_url, updated_at: meta.tutor_tunnel_updated_at } : null };
}

export async function vesselPush(db: D1Database, body: Fields) {
  only(body, [...entities, "timer", "tutor_tunnel"]);
  const writes = [advance(db)];
  const groups = entities.map(entity => {
    const start = writes.length;
    writes.push(...entityWrites(db, entity, body[entity]));
    return { entity, start, end: writes.length };
  });
  const timer = body.timer === undefined ? 0 : writes.push(metaWrite(db, "timer", body.timer)) - 1;
  const tunnel = body.tutor_tunnel === undefined ? 0 : writes.push(metaWrite(db, "tutor_tunnel", body.tutor_tunnel)) - 1;
  const results = await db.batch<Fields>([...writes, db.prepare("SELECT cursor_ms FROM vessel_meta WHERE id = 1")]);
  const ids = Object.fromEntries(groups.map(({ entity, start, end }) => [entity,
    [...new Set(results.slice(start, end).flatMap(result => result.results.map(row => row.id)))]]));
  return { ok: true, server_time: new Date(Number(results.at(-1)!.results[0].cursor_ms)).toISOString(),
    accepted: { ...ids, timer: !!(timer && results[timer].results.length), tutor_tunnel: !!(tunnel && results[tunnel].results.length) } };
}
