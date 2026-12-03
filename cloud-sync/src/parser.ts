export type BuckMeTxType = "expense" | "income" | "vault_in" | "vault_out";

// 拼接元与分的十进制数字，避免 1.15 * 100 之类的浮点误差。
export function yuanToCents(value: unknown): number | null {
  if (typeof value !== "string" && typeof value !== "number") return null;
  const match = /^(\d+|\d{1,3}(?:,\d{3})+)(?:\.(\d{1,2}))?$/.exec(
    String(value).normalize("NFKC").trim(),
  );
  if (!match) return null;
  const cents = Number(match[1].replaceAll(",", "") + (match[2] ?? "").padEnd(2, "0"));
  return Number.isSafeInteger(cents) && cents > 0 ? cents : null;
}

const price = String.raw`((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)(?![\d.,])`;
const currency = String.raw`(?:CN¥|CNY|RMB|人民币|¥)`;
const beforePrice = String.raw`\s*(?:\((?:元|人民币|人民币元|CNY)\))?\s*:?\s*[-−]?\s*(?:${currency}\s*)?[-−]?\s*`;
const nonPayment = /(?:余额|优惠(?:金额)?|折扣|立减|原价|红包抵扣|手续费)\s*[:]?\s*[-−]?\s*$/;

function receiptAmount(text: string): number | null {
  if (/(?:支付|付款|交易)(?:失败|已取消|已关闭)|等待付款|待付款/.test(text)) return null;
  if (/\b(?:USD|HKD|JPY|EUR|GBP|SGD|AUD|CAD|TWD|KRW)\b|[$€£₩]|美元|港[元币]|日[元圆]|欧元|英镑|新台币/i.test(text)) return null;
  const patterns = [
    new RegExp(String.raw`(?:实际支付|实际付款|实付款?(?:金额)?|实付合计)${beforePrice}${price}`, "gi"),
    new RegExp(String.raw`(?:支付金额|付款金额|交易金额|扣款金额|合计)${beforePrice}${price}`, "gi"),
    new RegExp(String.raw`${currency}\s*[-−]?\s*${price}|(?<![\d.,])${price}\s*元`, "gi"),
    /(?:付款成功|支付成功|交易成功)\s*:?\s*[-−]?(\d+\.\d{2})(?![\d.,])/g,
  ];
  if (/支付|交易|付款|扣款|Apple Pay|Wallet/i.test(text)) {
    // 有些交易详情只在单独一行显示带两位小数的金额。
    patterns.push(/^[ \t]*[-−]?(\d+\.\d{2})[ \t]*$/gm);
  }
  for (const pattern of patterns) {
    const candidates = new Set<number>();
    for (const match of text.matchAll(pattern)) {
      if (nonPayment.test(text.slice(Math.max(0, match.index - 48), match.index))) continue;
      const cents = yuanToCents(match[1] ?? match[2]);
      if (cents === null) return null;
      candidates.add(cents);
    }
    if (candidates.size > 1) return null;
    if (candidates.size === 1) return [...candidates][0];
  }
  return null;
}

export function parseReceipt(raw: string) {
  const text = raw.normalize("NFKC").replace(/\r\n?/g, "\n");
  const merchant = /(?:商户全称|商户名称|商家名称|收款方|收款商户|商户|商家|Merchant)\s*[:：]?\s*([^\n¥:]{1,80})/i
    .exec(text)?.[1].split(/\s+(?:实付|付款|交易|订单|支付|CNY|RMB)/i)[0].trim() ?? "";
  return { amountCents: receiptAmount(text), merchant };
}

const expenseCategories: [RegExp, string][] = [
  [/咖啡|奶茶|拿铁|瑞幸|星巴克|蜜雪|喜茶|茶百道|霸王茶姬|古茗|奈雪|coffee|luckin|starbucks/i, "coffee"],
  [/餐|饭|食堂|面馆|外卖|美团|饿了么|麦当劳|肯德基|汉堡|火锅|小吃|披萨/i, "food"],
  [/地铁|公交|打车|滴滴|铁路|火车|停车|加油|交通|出行|打的/i, "transport"],
  [/药房|药店|医院|诊所|医疗/i, "medical"],
  [/书店|文具|学习|办公|教材|课程/i, "study"],
  [/电影|影院|游戏|娱乐|KTV/i, "fun"],
  [/超市|便利店|日用|水电|全家|罗森/i, "daily"],
  [/购物|淘宝|京东|商场|拼多多|百货/i, "shopping"],
];

export function inferCategory(type: BuckMeTxType, text: string): string {
  if (type === "vault_in" || type === "vault_out") return "vault_transfer";
  if (type === "income") return /家教|课时|辅导|tutoring/i.test(text) ? "tutoring_income" : "other_income";
  return expenseCategories.find(([pattern]) => pattern.test(text))?.[1] ?? "other_expense";
}
