CREATE TABLE IF NOT EXISTS buckme_meta (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  cursor_ms INTEGER NOT NULL DEFAULT 0,
  mac_fund_cents INTEGER,
  mirror_ledger_cents INTEGER NOT NULL DEFAULT 0,
  mirror_cursor_ms INTEGER NOT NULL DEFAULT 0,
  tutoring_earned_cents INTEGER NOT NULL DEFAULT 0,
  tutoring_allocated_cents INTEGER NOT NULL DEFAULT 0,
  mirror_updated_at TEXT,
  monthly_budget_cents INTEGER NOT NULL DEFAULT 300000 CHECK (monthly_budget_cents >= 0),
  budget_updated_at TEXT NOT NULL DEFAULT '1970-01-01T00:00:00.000Z'
) STRICT;

INSERT OR IGNORE INTO buckme_meta (id) VALUES (1);

-- Keep the identity stable when upgrading an existing database.
CREATE TABLE IF NOT EXISTS buckme_identity (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  ledger_id TEXT NOT NULL
) STRICT;
INSERT OR IGNORE INTO buckme_identity (id, ledger_id) VALUES (1, lower(hex(randomblob(16))));

CREATE TABLE IF NOT EXISTS buckme_transactions (
  id TEXT PRIMARY KEY,
  type TEXT NOT NULL CHECK (type IN ('expense', 'income', 'vault_in', 'vault_out')),
  amount_cents INTEGER NOT NULL CHECK (amount_cents > 0),
  category_id TEXT NOT NULL,
  note TEXT NOT NULL DEFAULT '',
  source TEXT NOT NULL CHECK (source IN ('manual', 'shortcut_ocr', 'apple_pay', 'vessel_tutoring', 'vessel_vault')),
  occurred_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  deleted_at TEXT,
  changed_ms INTEGER NOT NULL
) STRICT;

CREATE TABLE IF NOT EXISTS buckme_categories (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  icon TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('expense', 'income', 'vault')),
  color_hex TEXT NOT NULL,
  sort_order INTEGER NOT NULL,
  is_archived INTEGER NOT NULL CHECK (is_archived IN (0, 1)),
  updated_at TEXT NOT NULL DEFAULT '1970-01-01T00:00:00.000Z',
  changed_ms INTEGER NOT NULL DEFAULT 0
) STRICT;

CREATE INDEX IF NOT EXISTS buckme_tx_page ON buckme_transactions(changed_ms, id);
DROP INDEX IF EXISTS buckme_tx_changes;
CREATE INDEX IF NOT EXISTS buckme_live_vault ON buckme_transactions(type, amount_cents)
  WHERE deleted_at IS NULL AND type IN ('vault_in', 'vault_out');
CREATE INDEX IF NOT EXISTS buckme_category_changes ON buckme_categories(changed_ms);

-- The edit time stays at the epoch so offline user edits win. The separate change
-- cursor makes these three upgrades visible to clients that already pulled the catalog.
UPDATE buckme_categories SET changed_ms = (SELECT cursor_ms + 1 FROM buckme_meta WHERE id = 1)
WHERE updated_at = '1970-01-01T00:00:00.000Z' AND (
  (id = 'tutoring_income' AND name = '家教收入') OR
  (id = 'other_income' AND sort_order < 19) OR (id = 'vault_transfer' AND sort_order < 20)
);

WITH defaults(id, name, icon, kind, color_hex, sort_order) AS (VALUES
  ('food', '餐饮', 'fork.knife', 'expense', '#BD684F', 0),
  ('coffee', '奶茶咖啡', 'cup.and.saucer.fill', 'expense', '#936948', 1),
  ('snacks', '零食便利', 'takeoutbag.and.cup.and.straw.fill', 'expense', '#D4823B', 2),
  ('transport', '交通', 'tram.fill', 'expense', '#4276A4', 3),
  ('shopping', '购物', 'bag.fill', 'expense', '#A75481', 4),
  ('daily', '日用', 'house.fill', 'expense', '#60794D', 5),
  ('fun', '娱乐', 'gamecontroller.fill', 'expense', '#8153AB', 6),
  ('digital', '数码订阅', 'apps.iphone', 'expense', '#4A65C2', 7),
  ('social', '人情社交', 'gift.fill', 'expense', '#C95B7A', 8),
  ('study', '学习办公', 'book.fill', 'expense', '#4B7F83', 9),
  ('medical', '医疗', 'cross.case.fill', 'expense', '#B34459', 10),
  ('other_expense', '其他支出', 'ellipsis.circle.fill', 'expense', '#7A7485', 11),
  ('salary', '工资薪酬', 'building.columns.fill', 'income', '#1C7C54', 12),
  ('tutoring_income', '兼职收入', 'briefcase.fill', 'income', '#2B9348', 13),
  ('bonus', '奖金补贴', 'sparkles', 'income', '#C88A1E', 14),
  ('refund', '退款报销', 'arrow.uturn.backward.circle.fill', 'income', '#2A7B9B', 15),
  ('invest', '理财收益', 'chart.line.uptrend.xyaxis', 'income', '#5B5EA6', 16),
  ('redpacket', '红包转账', 'envelope.open.fill', 'income', '#C94A5A', 17),
  ('secondhand', '闲置回血', 'shippingbox.fill', 'income', '#9E6B43', 18),
  ('other_income', '其他收入', 'banknote.fill', 'income', '#357D72', 19),
  ('vault_transfer', '锁进金库', 'lock.fill', 'vault', '#6228BA', 20)
)
INSERT OR IGNORE INTO buckme_categories (id, name, icon, kind, color_hex, sort_order, is_archived, changed_ms)
SELECT defaults.*, 0, (SELECT cursor_ms + 1 FROM buckme_meta WHERE id = 1) FROM defaults;

UPDATE buckme_categories SET name = '兼职收入', icon = 'briefcase.fill', color_hex = '#2B9348', sort_order = 13 WHERE id = 'tutoring_income' AND name = '家教收入' AND updated_at = '1970-01-01T00:00:00.000Z';
UPDATE buckme_categories SET sort_order = 19 WHERE id = 'other_income' AND sort_order < 19 AND updated_at = '1970-01-01T00:00:00.000Z';
UPDATE buckme_categories SET sort_order = 20 WHERE id = 'vault_transfer' AND sort_order < 20 AND updated_at = '1970-01-01T00:00:00.000Z';

-- Seed changes must be included in the first read-only v2 cursor, even before the first push.
UPDATE buckme_meta SET cursor_ms = (SELECT max(changed_ms) FROM buckme_categories)
WHERE id = 1 AND cursor_ms < (SELECT max(changed_ms) FROM buckme_categories);

-- The Worker advances the clock after applying the batch. Validate the final balance here, before
-- SQLite hands any integers to JavaScript. An error rolls back the entire batch including its clock.
CREATE TRIGGER IF NOT EXISTS buckme_check_vault_range BEFORE UPDATE OF cursor_ms ON buckme_meta
WHEN EXISTS (
  SELECT 1 FROM (
    SELECT coalesce(sum(CASE type WHEN 'vault_in' THEN amount_cents ELSE -amount_cents END), 0) AS net
    FROM buckme_transactions WHERE deleted_at IS NULL AND type IN ('vault_in', 'vault_out')
  )
  WHERE net NOT BETWEEN -9007199254740991 AND 9007199254740991
     OR coalesce(NEW.mac_fund_cents, 0) + net - NEW.mirror_ledger_cents NOT BETWEEN -9007199254740991 AND 9007199254740991
)
BEGIN
  SELECT RAISE(ABORT, 'buckme_vault_out_of_range');
END;

CREATE TABLE IF NOT EXISTS vessel_meta (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  cursor_ms INTEGER NOT NULL DEFAULT 0,
  timer_active INTEGER NOT NULL DEFAULT 0,
  timer_container_id TEXT,
  timer_container_title TEXT,
  timer_accumulated_sec INTEGER NOT NULL DEFAULT 0,
  timer_started_at INTEGER,
  timer_updated_at TEXT NOT NULL DEFAULT '1970-01-01T00:00:00.000Z',
  timer_changed_ms INTEGER NOT NULL DEFAULT 0,
  tutor_tunnel_url TEXT,
  tutor_tunnel_updated_at TEXT NOT NULL DEFAULT '1970-01-01T00:00:00.000Z',
  tutor_tunnel_changed_ms INTEGER NOT NULL DEFAULT 0
) STRICT;
INSERT OR IGNORE INTO vessel_meta (id) VALUES (1);

CREATE TABLE IF NOT EXISTS vessel_stages (
  id TEXT PRIMARY KEY, code TEXT NOT NULL, title TEXT NOT NULL, theme TEXT NOT NULL,
  date_range_label TEXT NOT NULL, status TEXT NOT NULL CHECK (status IN ('active','upcoming','completed')),
  sort_order INTEGER NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT, changed_ms INTEGER NOT NULL
) STRICT;

CREATE TABLE IF NOT EXISTS vessel_containers (
  id TEXT PRIMARY KEY, stage_id TEXT NOT NULL, code TEXT, title TEXT NOT NULL,
  category TEXT NOT NULL CHECK (category IN ('academic','tech','career','finance','interest')),
  archetype TEXT NOT NULL CHECK (archetype IN ('time','fund','milestone','open','pathway')),
  accent TEXT NOT NULL CHECK (accent IN ('coral','cyan','gold','amber')),
  soft_budget_minutes INTEGER, soft_budget_cents INTEGER, deadline_date TEXT,
  deadline_status TEXT NOT NULL CHECK (deadline_status IN ('none','tbd','needs_verification','confirmed')),
  status TEXT NOT NULL CHECK (status IN ('active','paused','completed','closed')),
  pinned_on_now INTEGER NOT NULL CHECK (pinned_on_now IN (0,1)),
  steps_json TEXT NOT NULL DEFAULT '[]', notes_md TEXT, sort_order INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT, changed_ms INTEGER NOT NULL
) STRICT;

CREATE TABLE IF NOT EXISTS vessel_deposits (
  id TEXT PRIMARY KEY, container_id TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('time','money','milestone','entry')), value_int INTEGER NOT NULL,
  involvement_mode TEXT NOT NULL CHECK (involvement_mode IN ('solo','ai_assisted','ai_background','na')),
  source_tag TEXT, note TEXT, occurred_at TEXT NOT NULL, created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL, deleted_at TEXT, changed_ms INTEGER NOT NULL
) STRICT;

CREATE TABLE IF NOT EXISTS vessel_capability_checks (
  id TEXT PRIMARY KEY, container_id TEXT NOT NULL, label TEXT NOT NULL,
  is_verified INTEGER NOT NULL CHECK (is_verified IN (0,1)),
  evidence_note TEXT, verified_at TEXT, sort_order INTEGER NOT NULL DEFAULT 0,
  updated_at TEXT NOT NULL, deleted_at TEXT, changed_ms INTEGER NOT NULL
) STRICT;

CREATE TABLE IF NOT EXISTS vessel_intel_items (
  id TEXT PRIMARY KEY, container_id TEXT,
  kind TEXT NOT NULL CHECK (kind IN ('confirmed_fact','needs_verification','historical_snapshot','expected_uncredited','reference_note')),
  content TEXT NOT NULL, is_resolved INTEGER NOT NULL CHECK (is_resolved IN (0,1)),
  reference_date TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT, changed_ms INTEGER NOT NULL
) STRICT;

CREATE INDEX IF NOT EXISTS vessel_stage_changes ON vessel_stages(changed_ms);
CREATE INDEX IF NOT EXISTS vessel_container_changes ON vessel_containers(changed_ms);
CREATE INDEX IF NOT EXISTS vessel_deposit_changes ON vessel_deposits(changed_ms);
CREATE INDEX IF NOT EXISTS vessel_check_changes ON vessel_capability_checks(changed_ms);
CREATE INDEX IF NOT EXISTS vessel_intel_changes ON vessel_intel_items(changed_ms);
