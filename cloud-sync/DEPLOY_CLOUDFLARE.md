# 四步把账本放到 Cloudflare

准备一个 Cloudflare 账户和安装了 Node.js 24 LTS 的电脑。以下命令都在仓库的 `cloud-sync` 目录运行。Windows PowerShell 遇到脚本执行策略提示时，可分别使用 `npm.cmd` 和 `npx.cmd`。

## 1. 登录 Cloudflare

```sh
npm ci
npm run typecheck
npm test
npm run test:worker
npx wrangler login
```

在浏览器完成授权，再回到终端。要核对当前账户，可运行 `npx wrangler whoami`。

## 2. 新建或升级 D1

新用户先创建数据库。已有用户沿用现有 ID 和配置，跳过创建步骤。

```sh
npx wrangler d1 create buckme-db
```

如果 Wrangler 询问是否把绑定写入配置，请选择手动填写。在 `.wrangler/` 目录内建立 `wrangler.toml` 的副本，命名为 `deploy.toml`。在副本里把 `main` 设为 `"../src/index.ts"`，把 `database_id` 设为命令返回的值，保留 `binding = "DB"`。Git 会忽略这个目录。

**已有账本先备份。** 先核对 `deploy.toml` 指向目标库。下例导出的是整个远端数据库，文件含真实数据，保存在本机受保护的位置。再次导出前请改用新的文件名。

```sh
npx wrangler d1 export buckme-db --remote --output .wrangler/buckme-before-upgrade.sql --config .wrangler/deploy.toml
```

**先应用结构，再发布 Worker。** 此版新增账本身份表、分页索引、金库存取索引和合计范围校验触发器。重复执行不会更改已有账本身份。以下命令在新库中建立表和 21 个默认分类。在已有数据库上再次运行会补齐分类，迁移未编辑的旧默认项，并保留用户修改。[Cloudflare D1 入门](https://developers.cloudflare.com/d1/get-started/)

```sh
npx wrangler d1 execute buckme-db --remote --file=schema.sql --config .wrangler/deploy.toml
```

备份完成后请将 SQL 文件另存到受保护的位置，避免清理本地工具目录时一并移除。生产账本升级前，可以在测试库先验证恢复与旧版客户端拉取。

## 3. 分配设备令牌

仅设置会用到的令牌。每项使用不同的随机值，使用 Wrangler 的交互提示输入。手机应用使用第一行。以下命令在 `cloud-sync` 目录运行。

```sh
npx wrangler secret put BUCKME_LEDGER_TOKEN --config .wrangler/deploy.toml
npx wrangler secret put BUCKME_QUICK_LOG_TOKEN --config .wrangler/deploy.toml
npx wrangler secret put BUCKME_MIRROR_TOKEN --config .wrangler/deploy.toml
npx wrangler secret put VESSEL_SYNC_TOKEN --config .wrangler/deploy.toml
```

| 使用方 | 用途 |
| --- | --- |
| iPhone 应用 · `BUCKME_LEDGER_TOKEN` | 读取健康状态、拉取与提交 BuckMe 账本 |
| 直接请求服务器的快捷指令 · `BUCKME_QUICK_LOG_TOKEN` | 只写日常收支，重试时复用 `id` |
| 电脑金库快照 · `BUCKME_MIRROR_TOKEN` | 只发布带已核对净额的金库与课费汇总 |
| Vessel 客户端 · `VESSEL_SYNC_TOKEN` | 仅 Vessel 接口 |

旧版 `BUCKME_SYNC_TOKEN` 仍有全套权限。现有客户端可在升级过渡期继续用它，逐台改用相应令牌并验收后，再由管理员决定何时停用旧令牌。请勿在快捷指令中放入全权限令牌。新部署无需配置旧令牌。参见 [Cloudflare Secrets](https://developers.cloudflare.com/workers/configuration/secrets/)。

默认不需要 Google 密钥。可选的 `GEMINI_API_KEY` 只用于服务端快捷记账的分类辅助。配置后，金额已确定且仍需分类时，Worker 可向 Google 发送凭证文字和可用分类。模型给出不同金额时忽略其建议。金额不清的记录须自行核对。手机「Gemini 智能分类」开关只控制手机上的自动文字辅助。

## 4. 发布并在手机验收

```sh
npx wrangler deploy --config .wrangler/deploy.toml
```

复制输出的 HTTPS 根地址。打开 buckme「设置 → 云端与电脑同步」，填写「服务器地址」和「访问令牌」，依次点「测试连接 → 保存同步设置 → 确认启用 → 立即同步」。查看上次同步时间，核对笔数、预算、金库与课费。若提示更换账本，先检查部署绑定，勿直接确认合并。

也可在 PowerShell 里通过环境变量检查新服务。正常响应含 `ok`、`ledger_id`、`last_transaction_ms`、`budget_updated_at` 和 `gemini_configured`。账本标识应与升级后的首次核对结果一致。

```powershell
Invoke-RestMethod "$env:BUCKME_BASE_URL/api/buckme/health" -Headers @{
    Authorization = "Bearer $env:BUCKME_LEDGER_TOKEN"
    "X-BuckMe-Protocol" = "2"
}
```

见 [同步协议、电脑快照示例与故障处理](../docs/sync-v2.md)。若新版本异常，先暂停写入、保留现有数据和备份，核对工作版本、绑定与身份后再决定恢复方案。
