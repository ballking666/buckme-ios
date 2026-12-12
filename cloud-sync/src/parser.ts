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

const currency = /(?:CN¥|CNY|RMB|人民币|¥)/i.source;
const price = /((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)(?![\d.,:/-]|[ \t]*[号线站路楼层栋室座期次天周月年人件份杯个折%])/.source;
const beforePrice = String.raw`\s*(?:\((?:元|人民币|人民币元|CNY)\))?\s*:?\s*[-+−]?\s*(?:${currency}\s*)?[-+−]?\s*`;
const paidLabel = /实际(?:支付|付款)(?:金额)?|实付(?:合计|款?(?:金额)?)/;
const amountLabel = /支付金额|付款金额|交易金额|扣款金额|收款金额|入账金额|到账金额|退款金额|合计/;
const expenseMarker = /扣费凭证|通过.{0,12}扣款|支付成功|付款成功|扣费成功|扣款成功|实付|免密支付|扣费项目/;
const incomeMarker = /收款成功|已收款|收到转账|已存入零钱|转入零钱|退款到账|退款成功|原路退回|到账通知|收到红包|工资发放|代发工资|报销到账|奖金发放|收益到账|收款金额|入账金额|到账金额/;
const refund = /退款成功|已退款|退款到账|原路退回|退款金额/;
const refundAmount = new RegExp(String.raw`(?:退款金额|到账金额|退回金额)${beforePrice}${price}`, "gi");
const metadataLabel = /乘车路线|路线|乘车时间|车次|班次|座位号|取餐号|余额(?!宝|[ \t]*(?:扣款|支付|付款))|(?:会员)?积分(?:奖励|抵扣)?|优惠|立减|折扣|原价|红包抵扣|手续费|订单(?:编)?号|交易单号|流水号|卡号(?:尾号|末四位)?|尾号|末四位/;
// OCR may put a field's value on the next line, or put the next payment field on the same line.
const metadataField = new RegExp(
  String.raw`(?:${metadataLabel.source})(?:金额)?[ \t]*(?:\(元\))?[ \t]*:?[ \t]*(?:\n[ \t]*)?(?:${currency}[ \t]*\n[ \t]*)?[^\n]*?` +
  String.raw`(?=\n|$|${paidLabel.source}|${amountLabel.source}|${expenseMarker.source}|${incomeMarker.source})`, "gi",
);

const amountPatterns = [
  new RegExp(String.raw`(?:${paidLabel.source})${beforePrice}${price}`, "gi"),
  new RegExp(String.raw`(?:${amountLabel.source})${beforePrice}${price}`, "gi"),
  new RegExp(String.raw`[-+−]?[ \t]*${currency}\s*[-+−]?\s*${price}|(?<![\d.,])[-+−]?[ \t]*${price}\s*元`, "gi"),
  new RegExp(String.raw`(?:${expenseMarker.source}|${incomeMarker.source}|交易成功)${beforePrice}${price}`, "gi"),
  new RegExp(String.raw`\+\s*${price}`, "g"),
  /^[ \t]*(?:Y[ \t]*)?[-+−]?[ \t]*(\d+\.\d{2})[ \t]*$/gim,
];

function unsupportedReceipt(text: string): boolean {
  if (/\b(?:failed|declined|cancelled|canceled|pending|reversed|unpaid|unsuccessful|processing)\b/i.test(text)) return true;
  return /(?:支付|付款|交易|订单|扣款|收款|退款|转账)(?:状态)?[:：]?(?:已)?(?:失败|取消|关闭|撤销|处理中|待确认|未成功)|(?:已|状态:)(?:取消|关闭|撤销|失败)|待(?:支付|付款|收款|入账)|等待(?:支付|付款|收款)|未(?:支付|付款|到账)|退款中|申请退款|退款申请|审核中/.test(text.replace(/\s/g, ""))
    || /(?<![a-z])(?:USD|HKD|JPY|EUR|GBP|SGD|AUD|CAD|TWD|KRW|THB|MYR|INR|CHF|NZD|PHP|IDR|VND|MOP)(?![a-z])|[$€£₩₹฿]|美元|美金|港[元币]|日[元圆]|欧元|英镑|新台币|新加坡元|新币|新加坡币|韩元|泰铢|澳元|加元|马币|令吉/i.test(text);
}

function receiptAmount(text: string, isRefund: boolean) {
  const written = [...text.matchAll(/[零壹贰叁肆伍陆柒捌玖拾佰仟万]+[元圆][整正]/g)];
  if (written.length) {
    // Only unambiguous whole yuan up to 99 with a payment label. Never use a model for missing money.
    if (written.length !== 1 || /\d/.test(text) || !/(?:实付|交易金额|付款金额|收款金额|退款到账|退款金额|支付金额)\s*:?\s*$/.test(text.slice(0, written[0].index))) return null;
    const digits = "零壹贰叁肆伍陆柒捌玖";
    const numeral = written[0][0].slice(0, -2);
    if (!/^(?:[壹贰叁肆伍陆柒捌玖]?拾[壹贰叁肆伍陆柒捌玖]?|[壹贰叁肆伍陆柒捌玖])$/.test(numeral)) return null;
    const [tens, units] = numeral.split("拾");
    const yuan = units === undefined ? digits.indexOf(tens) : 10 * digits.indexOf(tens || "壹") + digits.indexOf(units || "零");
    text = text.replace(written[0][0], yuan + "元");
  }
  // An original order is context, never evidence of how much was returned.
  const original = /原(?:订单|支付|交易|实付)|实付|支付成功|订单金额/.test(text);
  const patterns = isRefund ? (original ? [refundAmount] : [refundAmount, ...amountPatterns]) : amountPatterns;
  for (const pattern of patterns) {
    let amount: number | null = null;
    let plus = false;
    for (const match of text.matchAll(pattern)) {
      const cents = yuanToCents(match[1] ?? match[2]);
      if (cents === null || (amount !== null && amount !== cents)) return null;
      amount = cents;
      plus ||= match[0].includes("+");
    }
    if (amount !== null) return { amount, plus };
  }
  return null;
}

export function parseReceipt(raw: string) {
  const text = raw.normalize("NFKC").replace(/\r\n?/g, "\n");
  const payment = text.replace(metadataField, "\n");
  const isRefund = refund.test(text);
  const unsupported = unsupportedReceipt(text);
  const result = unsupported ? null : receiptAmount(payment, isRefund);
  const incoming = isRefund || (!expenseMarker.test(text) && (incomeMarker.test(text) || result?.plus || /^\s*\+\s*¥\s*$/.test(payment)));
  const type: "income" | "expense" = incoming ? "income" : "expense";
  const merchant = /(?:商户全称|商户名称|商家名称|收款方|收款商户|商户|商家|Merchant|扣费项目)\s*:?\s*([^\n¥:]{1,80})/i
    .exec(text)?.[1].split(/\s+(?:实付|付款|交易|订单|支付|乘车路线|路线|CNY|RMB)/i)[0].trim() ?? "";
  return { type, amountCents: result?.amount ?? null, merchant, unsupported };
}

const expenseCategories: [RegExp, string][] = [
  [/买药|京东健康|药房|药店|医院|诊所|医疗/, "medical"],
  [/快递|顺丰|菜鸟/, "daily"],
  [/美团单车|共享单车/, "transport"],
  [/\bsteam\b/i, "fun"],
  [/自动售货|售货柜|先购后付|先享后付|便利店|全家|罗森|7-11|零食|饮料/i, "snacks"],
  [/咖啡|奶茶|拿铁|瑞幸|星巴克|蜜雪|喜茶|茶百道|霸王茶姬|古茗|奈雪|coffee|luckin|starbucks/i, "coffee"],
  [/\bapple\b(?!\s*pay\b)|iCloud|App\s*Store|OpenAI|ChatGPT|Claude|GitHub|会员|续费|话费/i, "digital"],
  [/红包|请客|礼物|鲜花|聚餐|转账/, "social"],
  [/地铁|公交|打车|滴滴|铁路|火车|停车|加油|交通|出行|打的/, "transport"],
  [/餐|饭|食堂|面馆|外卖|美团|饿了么|麦当劳|肯德基|汉堡|火锅|小吃|披萨/, "food"],
  [/书店|文具|学习|办公|教材|课程|打印/, "study"],
  [/电影|影院|游戏|娱乐|演出|KTV/i, "fun"],
  [/超市|日用|水电/, "daily"],
  [/购物|淘宝|天猫|京东|商场|拼多多|百货/, "shopping"],
];

const incomeCategories: [RegExp, string][] = [
  [/退款|报销|退费|原路退回/, "refund"],
  [/兼职|家教|课时|课费|辅导|劳务|稿费|外快|tutoring/i, "tutoring_income"],
  [/奖金|补贴|津贴|年终奖|补助|绩效奖/, "bonus"],
  [/工资|薪酬|薪资|薪水|发薪/, "salary"],
  [/理财|收益|利息|分红|股息|基金|股票/, "invest"],
  [/闲鱼|闲置|二手|转转/, "secondhand"],
  [/红包|转账|汇款|压岁钱/, "redpacket"],
];

export function inferCategory(type: BuckMeTxType, text: string): string {
  if (type === "vault_in" || type === "vault_out") return "vault_transfer";
  const rules = type === "income" ? incomeCategories : expenseCategories;
  return rules.find(([pattern]) => pattern.test(text))?.[1] ?? (type === "income" ? "other_income" : "other_expense");
}
