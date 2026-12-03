# buckme

buckme 是一本 iOS 17 起可用的私人账本。长按 iPhone 操作按钮就能从付款页记一笔支出，也可以手动登记收入、查看本月预算，或把钱划进 Mac 金库。账本先存本机，需要跨端时再连接 Vessel 或自己的 Cloudflare Worker。

| 想做什么 | 从这里开始 |
| --- | --- |
| 在 iPhone 安装并接收更新 | [用 SideStore 安装 buckme](SIDESTORE_SETUP.md#安装-sidestore) |
| 给操作按钮或 Apple Pay 配记账动作 | [操作按钮一键记账](SIDESTORE_SETUP.md#操作按钮一键记账) · [Apple Pay 交易自动化](SIDESTORE_SETUP.md#apple-pay-交易自动化) |
| 手机和电脑共用一本账 | [连接 Vessel 或云端](SIDESTORE_SETUP.md#连接-vessel-或云端) |
| 部署独立云端 | [四步部署 Cloudflare Workers 和 D1](cloud-sync/DEPLOY_CLOUDFLARE.md) |

## 从自己的仓库发布

把完整项目推到公开 GitHub 仓库的 `main` 分支，或在 **Actions → 构建并发布 buckme → Run workflow** 手动运行。首次成功后，从任务摘要复制 **SideStore 更新源**，在手机添加一次。此后同一地址会指向最新版本。[构建工作流](.github/workflows/build-ipa.yml) · [GitHub 最新发行附件地址](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases)

CI 在 macOS 上用 XcodeGen 生成工程，选择可用的 iPhone 模拟器执行单元测试，再构建带小组件的设备版。发行标签为 `v1.0.<运行序号>`。Release 提供 `BuckMe.ipa` 和 `sidestore-source.json`，Actions 也保留一份 IPA 构建产物。设备包使用无证书的临时签名携带 App Group 权限，安装时由 SideStore 用你的 Apple 账户重签。

更新源从成品 IPA 读取版本、构建号与权限，并记录文件的字节数和 SHA-256。每个版本的下载链接都固定到自己的标签。首次发布会创建或更新 `gh-pages` 分支。若还想使用 Pages 域名，可在仓库 **Settings → Pages → Source** 选 **GitHub Actions** 并运行工作流。Release 更新源在 Pages 开通前即可使用。[SideStore 源格式](https://docs.sidestore.io/docs/advanced/app-sources) · [GitHub Pages 发布设置](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages)

## 本地开发

**iOS** 需要 macOS、稳定版 Xcode 和 iOS 17 或更高版本的模拟器。在仓库根目录运行以下命令，在 Xcode 里选 `BuckMeApp` 和一台 iPhone 模拟器，按 ⌘U 运行测试。

```sh
brew install xcodegen
cd ios
xcodegen generate
open BuckMe.xcodeproj
```

**云同步** 使用 Node.js 24 LTS。测试会在内存 SQLite 中执行生产 SQL。以下命令在仓库根目录开始。

```sh
cd cloud-sync
npm install
npx vitest run
npx tsc --noEmit
```

要启动本地服务，先运行 `npx wrangler d1 execute buckme-db --local --file=schema.sql`，把本地测试令牌放在 `cloud-sync/.dev.vars` 的 `BUCKME_SYNC_TOKEN` 中，再运行 `npx wrangler dev`。本地和线上 Worker 的所有接口都要求 `Authorization: Bearer <令牌>`。

| 接口 | 用途 |
| --- | --- |
| `GET /api/buckme/health` | 检查令牌和 D1 表是否就绪 |
| `GET /api/buckme/sync/pull?since=<ISO时间>` | 首次省略 `since` 获取全量，以后传上次拉取的 `server_time`。返回交易、分类和当前金库摘要 |
| `POST /api/buckme/sync/push` | 按 ID 合并交易和分类，也可传 `monthly_budget_cents`。同一条记录以较新的 `updated_at` 为准，时间相同接受本次写入 |
| `POST /api/buckme/quick-log` | 接收结构化金额或中文付款页文字，返回已入账的交易和通知文案 |
| `POST /api/buckme/sync/vault-mirror` | 接收 Vessel 的金库与家教汇总，下次拉取即可看到 |

交易金额始终用正整数分，收支方向由 `type` 表示。删除记录会保留 `deleted_at`，离线设备也能收到删除。快捷指令可在入口用 `amount_yuan` 传人民币元，服务端立即转为分。
