# BuckMe 同步与对账

新版 iPhone 用 `X-BuckMe-Protocol: 2` 请求增强协议。未升级的服务可能忽略该标头。建议先按[部署指南](../cloud-sync/DEPLOY_CLOUDFLARE.md)备份、执行结构升级、部署 Worker，最后启用新版客户端。兼容旧接口时，账本身份、分页和预算版本保护有限。

## 数据流

1. 测试连接只发 GET。先检查 `/api/buckme/health`，旧服务未提供该接口时用拉取验证。测试不保存令牌、不上传流水。确认启用后，应用才可同步完整账本。更换地址或关闭时保留本机流水及金库、课费显示基数，直到首次同步成功。
2. `GET /api/buckme/sync/pull?probe=1` 返回身份与版本信息。比对 `ledger_id`、`last_transaction_ms` 和上次成功的 `server_time`。遇到换库、回退或旧服务缺少曾同步记录，暂停上传并保留本地进度。`probe` 返回的空数组不能用于替换本地记录。
3. `POST /api/buckme/sync/push` 带 `X-BuckMe-Ledger` 和 `X-BuckMe-Last-Transaction`。修改 `monthly_budget_cents` 时还要传原先的 `X-BuckMe-Budget`。手机每批最多 500 笔，第一批同时传分类和待提交预算。仅对已确认的 ID 清除待同步状态。中途断网时保留 ID，恢复后可安全重试。单笔超出范围会保留本机待核对状态，其余可用记录继续同步。
4. `GET /api/buckme/sync/pull?limit=500` 分页读取。后续同步带上一次完整拉取的 `since`。有 `next_page` 时，将其原值作为 URL 查询参数 `page` 传回，保持相同的 `since` 和 `limit`。所有页面共用首个 `server_time`，第一页含分类。全部读取、校验、保存成功后才更新本机进度。分页期间的变更会进入下一轮。
5. 流水按 ID 和带时区的 `updated_at` 合并，删除保留 `deleted_at`。同时间的相同内容可重发，删除优先于未删除的旧副本。普通等时冲突保留服务端已存版本，客户端重新拉取。恢复已删除的流水须提供更晚的编辑时间。已归档分类可用于历史流水，新快捷记账只接受启用且方向正确的分类。
6. 金额按整数分存储，单笔范围为 `1…9007199254740991`，预算可为 0。快捷记账也接受最多两位小数的人民币元。相同提交重试时复用原 `id`。直写专用令牌重试成功会返回 `duplicate: true`，不会再次返回交易详情。该标志表示此编号用过，请勿为不同交易复用同一编号。

## 电脑快照

先把两端同一笔存取的 ID 对齐，再用同一份电脑快照的汇总和明细计算。最终金库余额等于电脑快照金额，加上云端有效存入减取出的净额，再减去电脑快照已包含的存取净额。快照没有纳入的手机操作会保留。

下例仅适用于 **电脑一次返回完整流水，且金库汇总已纳入这些有效存取** 的情况。若电脑只返回部分流水、另有人工核对口径，或两端尚未对齐，请先取得该快照实际包含的净额，勿用最新云端余额反推。快照专用令牌须提供 `reconciled_ledger_cents`，不接受预算字段。预算通过账本同步另行修改。

```powershell
$pcHeaders = @{ Authorization = "Bearer $env:VESSEL_TOKEN" }
$cloudHeaders = @{
    Authorization = "Bearer $env:BUCKME_MIRROR_TOKEN"
    "X-BuckMe-Protocol" = "2"
}
$snapshot = Invoke-RestMethod "$env:VESSEL_BASE_URL/api/buckme/sync/pull" -Headers $pcHeaders
if (!$snapshot.ok -or !$snapshot.vault -or $null -eq $snapshot.transactions -or $snapshot.next_page) {
    throw "未取得完整电脑快照，请先核对"
}
[long]$net = 0
foreach ($row in $snapshot.transactions) {
    if ($null -ne $row.deleted_at) { continue }
    if ($row.type -eq "vault_in") { $net += [long]$row.amount_cents }
    if ($row.type -eq "vault_out") { $net -= [long]$row.amount_cents }
}
$body = @{
    mac_fund_cents = $snapshot.vault.mac_fund_cents
    tutoring_earned_cents = $snapshot.vault.tutoring_earned_cents
    tutoring_allocated_cents = $snapshot.vault.tutoring_allocated_cents
    updated_at = $snapshot.vault.updated_at
    reconciled_ledger_cents = $net
} | ConvertTo-Json -Compress
$mirror = @{
    Uri = "$env:BUCKME_BASE_URL/api/buckme/sync/vault-mirror"
    Method = "Post"
    Headers = $cloudHeaders
    ContentType = "application/json; charset=utf-8"
    Body = $body
}
Invoke-RestMethod @mirror
```

收到成功响应后，在手机点「立即同步」，核对余额和课费。重复发送同一快照不会吞掉之后的手机存款。旧时间或相同时间但内容不同的 v2 快照会收到 409。仅旧版全权限令牌的兼容路径仍接受旧预算字段，首次快照遇到已有非零金库净额时也须提供核对数。

## 处理提示

| 提示 | 建议操作 |
| --- | --- |
| 账本待核对 | 先导出 JSON，检查服务器地址、D1 绑定和账本编号。确实要换库时再选「核对后合并全部本机记录」。合并包括备注和删除记录。旧服务缺少身份时先升级。 |
| 选择预算 | 对比本机与云端预算。选保留本机或采用云端。若在提交期间远端再次改动，需要再核对一次。 |
| 金库负余额 | 离线并发存取可能使合计为负。保留原始流水，先检查重复取款、缺少的存入和电脑快照净额。不要用虚构存款消除提示。 |
| 金库合计超限 | 批次结束时，存取净额和纳入快照后的余额都必须能用安全整数分表示。超限会返回 `409 vault_range` 并回滚该写入批次。检查单笔存取与快照，修正后再试。 |
| 课费明细未对齐 | 已有的逐节课收入仅计一次。已删除的课时仍视为汇总覆盖过的明细，避免删除后又被作为未列明收入补回。最终金额以核对后的完整明细与电脑汇总为准。 |
| 待核对 | 在「账单」展开「待核对」，更正未到的交易日期或错误金额。更正已删除行的金额不会恢复该行。 |
| 401 或 403 | 检查令牌是否配给了对应的应用、快捷指令或快照用途。切勿把全权限令牌复制给共享快捷指令。 |
