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

CREATE INDEX IF NOT EXISTS buckme_tx_changes ON buckme_transactions(changed_ms);
CREATE INDEX IF NOT EXISTS buckme_category_changes ON buckme_categories(changed_ms);

INSERT OR IGNORE INTO buckme_categories (id, name, icon, kind, color_hex, sort_order, is_archived) VALUES
  ('food', '餐饮', 'fork.knife', 'expense', '#BD684F', 0, 0),
  ('coffee', '奶茶咖啡', 'cup.and.saucer.fill', 'expense', '#936948', 1, 0),
  ('snacks', '零食便利', 'takeoutbag.and.cup.and.straw.fill', 'expense', '#D4823B', 2, 0),
  ('transport', '交通', 'tram.fill', 'expense', '#4276A4', 3, 0),
  ('shopping', '购物', 'bag.fill', 'expense', '#A75481', 4, 0),
  ('daily', '日用', 'house.fill', 'expense', '#60794D', 5, 0),
  ('fun', '娱乐', 'gamecontroller.fill', 'expense', '#8153AB', 6, 0),
  ('digital', '数码订阅', 'apps.iphone', 'expense', '#4A65C2', 7, 0),
  ('social', '人情社交', 'gift.fill', 'expense', '#C95B7A', 8, 0),
  ('study', '学习办公', 'book.fill', 'expense', '#4B7F83', 9, 0),
  ('medical', '医疗', 'cross.case.fill', 'expense', '#B34459', 10, 0),
  ('other_expense', '其他支出', 'ellipsis.circle.fill', 'expense', '#7A7485', 11, 0),
  ('tutoring_income', '家教收入', 'graduationcap.fill', 'income', '#1F8A5B', 12, 0),
  ('other_income', '其他收入', 'banknote.fill', 'income', '#357D72', 13, 0),
  ('vault_transfer', '锁进金库', 'lock.fill', 'vault', '#6228BA', 14, 0);
