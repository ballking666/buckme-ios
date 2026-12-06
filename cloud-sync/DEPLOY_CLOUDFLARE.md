# 四步把账本放到 Cloudflare

准备一个 Cloudflare 账户和安装了 Node.js 24 LTS 的电脑。以下命令都在仓库的 `cloud-sync` 目录运行。Windows PowerShell 遇到脚本执行策略提示时，可分别使用 `npm.cmd` 和 `npx.cmd`。

## 1. 登录 Cloudflare

```sh
npm install
npx wrangler login
```

在浏览器完成授权，再回到终端。要核对当前账户，可运行 `npx wrangler whoami`。

## 2. 创建 D1 并初始化远端表

```sh
npx wrangler d1 create buckme-db
```

如果 Wrangler 询问是否把绑定写入配置，请选择手动填写。在 `.wrangler/` 目录内建立 `wrangler.toml` 的副本，命名为 `deploy.toml`。在副本里把 `main` 设为 `"../src/index.ts"`，把 `database_id` 设为命令返回的值，保留 `binding = "DB"`。Git 会忽略这个目录。

以下命令在新库中建立表和 21 个默认分类。在已有数据库上再次运行会补齐分类，迁移未编辑的旧默认项，并保留用户修改。[Cloudflare D1 入门](https://developers.cloudflare.com/d1/get-started/)

```sh
npx wrangler d1 execute buckme-db --remote --file=schema.sql --config .wrangler/deploy.toml
```

## 3. 设置同步令牌

```sh
npx wrangler secret put BUCKME_SYNC_TOKEN --config .wrangler/deploy.toml
```

用密码管理器生成并保存一串随机口令，再粘贴到交互提示中。首次部署若提示创建名为 `buckme-cloud-sync` 的 Worker，可确认创建。iPhone「访问令牌」填写同一串原文。令牌留在 Cloudflare 的 Secret 和自己的设备里。[Cloudflare Secrets](https://developers.cloudflare.com/workers/configuration/secrets/)

如需启用 Gemini 辅助识别，可运行 `npx wrangler secret put GEMINI_API_KEY --config .wrangler/deploy.toml` 并在提示时输入密钥。本地规则无法确认金额或分类时，Worker 才会向 Google 发送凭证文字和该收支类型的可用分类。默认模型为 `gemini-3.5-flash-lite`，可在本地部署配置的 `[vars]` 中设置 `GEMINI_MODEL`。

## 4. 发布并在手机验收

```sh
npx wrangler deploy --config .wrangler/deploy.toml
```

复制输出的 HTTPS 根地址。打开 buckme「设置 → 双端同步」，填写「服务器地址」和「访问令牌」，依次点「保存同步设置」「测试连接」「立即同步」。看见「连接成功」和新的「上次同步」时间，就可以记第一笔了。

若要单独检查服务，在已通过密码管理器设置 `BUCKME_BASE_URL` 和 `BUCKME_SYNC_TOKEN` 环境变量的 PowerShell 中运行以下命令。正常响应含 `"ok": true`、`server_time` 和表示密钥是否已配置的 `gemini_configured`。相同地址去掉认证头应返回 `401`。

```powershell
Invoke-RestMethod "$env:BUCKME_BASE_URL/api/buckme/health" -Headers @{
    Authorization = "Bearer $env:BUCKME_SYNC_TOKEN"
}
```
