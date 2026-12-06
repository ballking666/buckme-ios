export type Fields = Record<string, unknown>;

export class InputError extends Error {}

export function object(value: unknown): Fields {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new InputError("需要 JSON 对象");
  return value as Fields;
}

export function text(value: unknown, field: string, allowEmpty = false): string {
  if (typeof value !== "string" || (!allowEmpty && !value.trim())) throw new InputError(`请检查 ${field}`);
  return value;
}

export function integer(value: unknown, field: string, minimum = Number.MIN_SAFE_INTEGER): number {
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < minimum) {
    throw new InputError(`请检查 ${field} 的整数范围`);
  }
  return value;
}

export function choice<T extends string>(value: unknown, choices: readonly T[], field: string): T {
  if (!choices.includes(value as T)) throw new InputError(`无法识别 ${field}`);
  return value as T;
}

export function instant(value: unknown, field: string): string {
  const raw = text(value, field);
  const match = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d{1,9}))?(Z|[+-]\d{2}:?\d{2})$/.exec(raw);
  const ms = Date.parse(raw);
  if (!match || !Number.isFinite(ms) || new Date(match[1] + "Z").toISOString().slice(0, 19) !== match[1]) {
    throw new InputError(`${field} 需要带时区的 ISO 8601 时间`);
  }
  const submillis = (match[2] ?? "").slice(3).replace(/0+$/, "");
  return new Date(ms).toISOString().slice(0, -1) + submillis + "Z";
}
