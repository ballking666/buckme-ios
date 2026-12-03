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

复制命令返回的 `database_id`，替换 `wrangler.toml` 里那串全零的占位值。保留现有的 `binding = "DB"`。如果 Wrangler 询问是否自动新增绑定，选择手动填写。然后执行下面这条命令，建立交易、分类和金库元数据表，并放入 12 个默认分类。[Cloudflare D1 入门](https://developers.cloudflare.com/d1/get-started/)

```sh
npx wrangler d1 execute buckme-db --remote --file=schema.sql
```

## 3. 设置同步令牌

```sh
npx wrangler secret put BUCKME_SYNC_TOKEN
```

用密码管理器生成并保存一串随机口令，再粘贴到交互提示中。首次部署若提示创建名为 `buckme-cloud-sync` 的 Worker，可确认创建。iPhone「访问令牌」填写同一串原文。令牌留在 Cloudflare 的 Secret 和自己的设备里。[Cloudflare Secrets](https://developers.cloudflare.com/workers/configuration/secrets/)

## 4. 发布并在手机验收

```sh
npx wrangler deploy
```

复制输出的 HTTPS 根地址。打开 buckme「设置 → 双端同步」，填写「服务器地址」和「访问令牌」，依次点「保存同步设置」「测试连接」「立即同步」。看见「连接成功」和新的「上次同步」时间，就可以记第一笔了。

若要单独检查服务，在已通过密码管理器设置 `BUCKME_BASE_URL` 和 `BUCKME_SYNC_TOKEN` 环境变量的 PowerShell 中运行以下命令。正常响应含 `"ok": true` 和 `server_time`。相同地址去掉认证头应返回 `401`。

```powershell
Invoke-RestMethod "$env:BUCKME_BASE_URL/api/buckme/health" -Headers @{
    Authorization = "Bearer $env:BUCKME_SYNC_TOKEN"
}
```
