import { readFileSync } from "node:fs";
import { DatabaseSync, type SQLInputValue } from "node:sqlite";
import { URL } from "node:url";

export const schema = readFileSync(new URL("../schema.sql", import.meta.url), "utf8");

export function testD1() {
  const sqlite = new DatabaseSync(":memory:");
  sqlite.exec(schema);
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
    async all() { return { results: this.rows(), success: true }; }
    async first() { return this.rows()[0] ?? null; }
  }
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
  return { sqlite, db: db as unknown as D1Database };
}
