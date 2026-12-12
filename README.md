# buckme

buckme 是一本 iOS 17 起可用的私人账本。可以用操作按钮识别收支，手工记账，按自定义账期查看预算，或把钱划进金库。账本先存本机，需要跨端时再连接 Vessel 或自己的 Cloudflare Worker。

| 想做什么 | 从这里开始 |
| --- | --- |
| 在 iPhone 安装并接收更新 | [用 SideStore 安装 buckme](SIDESTORE_SETUP.md#安装-sidestore) |
| 给操作按钮或 Apple Pay 配记账动作 | [操作按钮一键记账](SIDESTORE_SETUP.md#操作按钮一键记账) · [Apple Pay 交易自动化](SIDESTORE_SETUP.md#apple-pay-交易自动化) |
| 手机和电脑共用一本账 | [连接 Vessel 或云端](SIDESTORE_SETUP.md#连接-vessel-或云端) |
| 部署独立云端 | [四步部署 Cloudflare Workers 和 D1](cloud-sync/DEPLOY_CLOUDFLARE.md) |

## 第一次打开

1. 先离线试记一笔。用「快捷指令」的文本动作输入 `微信支付 支付成功 瑞幸咖啡 ￥9.90`，传给「记一笔（自动识别收支）」的「原始识别文本」。在「账单」核对支出 ¥9.90 和「奶茶咖啡」，然后删除测试记录。操作按钮和 Apple Pay 只选一条记账路径。
2. 在「设置 → 预算与周期」选账单起始日，预算填 0 表示未设预算。月度战报按完整账期生成，账单页 CSV 跟随筛选。分享图默认隐藏金额，若要显示请先检查预览。
3. 需要跨设备时再打开「设置 → 云端与电脑同步」。测试连接只读，保存并确认新地址后才允许上传。新版 Worker 升级前请先备份 D1 并应用 [schema.sql](cloud-sync/schema.sql)，再部署。详见 [同步协议与故障处理](docs/sync-v2.md)。

## 换机和隐私

- 旧手机先在「设置 → 备份账本与固定账（JSON）」保存一份文件。文件含真实备注和金额，开启隐藏时需先显示金额才能导出。文件单独妥善保存，CSV 不能用于完整恢复。
- 在未配置同步、无流水和固定账、分类仍为默认值的新设备，选「从 JSON 恢复到空账本」。核对有效笔数、删除记录和分类后再确认。旧版 JSON 缺少的固定账、目标和账期须另行核对。新备份也不含令牌、密钥、商户记忆或同步连接。
- 核对金库与课费后再连接服务器。首次成功同步会采用服务器的汇总。电脑独有的金库基数和课费需在电脑端单独核对发布。请勿为恢复文件删除唯一一份现有账本。
- 可在「设置」开启「Face ID 锁定」或「启动时隐藏金额」。保护开启时小组件隐藏金额，重签缺少共享容器时显示「待更新」。快捷指令要求本机解锁，使用 App 锁时还会检查应用授权。详见 [Apple 的本机认证策略](https://developer.apple.com/documentation/appintents/intentauthenticationpolicy/requireslocaldeviceauthentication)。
- 「Gemini 智能分类」的自动文字辅助、手动文字测试、点按「发送此图给 Gemini 识别」以及自建 Worker 的 AI 开关相互独立。扫图会送出整张压缩图与分类，请先裁掉不相关信息。每张最多预览 20 笔，请对照原图核对笔数、日期和重复项。

## 从自己的仓库发布

`main` 分支改动 `ios/**`、SideStore 模板或发布工作流会触发发布，也可在 **Actions → 构建并发布 buckme → Run workflow** 选择 `main` 手动运行。普通开发分支和 PR 运行只读检查，成功时提供保留 7 天的 `BuckMe-preview`，不会更新正式发布源。预览包与正式版共用应用标识，安装前请先备份。首次成功后，从任务摘要复制 **SideStore 更新源**，在手机添加一次。此后同一地址会指向最新版本。[构建工作流](.github/workflows/build-ipa.yml) · [GitHub 最新发行附件地址](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases)

发布依赖 Worker 类型检查、单元测试和本地 D1 集成验证通过。CI 在 macOS 上用 XcodeGen 生成工程，选择可用的 iPhone 模拟器执行单元测试，再构建带小组件的设备版。发行标签为 `v1.0.<运行序号>`。Release 提供 `BuckMe.ipa` 和 `sidestore-source.json`，Actions 也保留一份 IPA 构建产物。设备包使用无证书的临时签名携带 App Group 权限，安装时由 SideStore 用你的 Apple 账户重签。

更新源从成品 IPA 读取版本、构建号与权限，并记录文件的字节数和 SHA-256。每个版本的下载链接都固定到自己的标签。首次发布会创建或更新 `gh-pages` 分支。若还想使用 Pages 域名，可在仓库 **Settings → Pages → Source** 选 **GitHub Actions** 并运行工作流。Release 更新源在 Pages 开通前即可使用。[SideStore 源格式](https://docs.sidestore.io/docs/advanced/app-sources) · [GitHub Pages 发布设置](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages)

## 本地开发

**iOS** 需要 macOS、稳定版 Xcode 和 iOS 17 或更高版本的模拟器。在仓库根目录运行以下命令，在 Xcode 里选 `BuckMeApp` 和一台 iPhone 模拟器，按 ⌘U 运行测试。

```sh
brew install xcodegen
cd ios
xcodegen generate
open BuckMe.xcodeproj
```

**云同步** 使用 Node.js 24。单元测试在内存 SQLite 上执行生产 SQL，集成测试还会用本地 workerd 和 D1 运行打包后的 Worker。两端读取[同一份凭证样本](ios/BuckMeTests/Receipts.json)。以下命令在仓库根目录开始。

```sh
cd cloud-sync
npm ci
npm run typecheck
npm test
npm run test:worker
# 可选，使用 1 千、1 万和 5 万笔模拟流水核对分页性能
npm run test:worker -- --large
```

要启动本地服务，先运行 `npx wrangler d1 execute buckme-db --local --file=schema.sql`，把本地测试令牌放在 `cloud-sync/.dev.vars` 的 `BUCKME_LEDGER_TOKEN` 中，再运行 `npx wrangler dev`。本地和线上 Worker 的所有接口都要求 `Authorization: Bearer <令牌>`。

| 接口 | 用途 |
| --- | --- |
| `GET /api/buckme/health` | 检查令牌和 D1 表是否就绪 |
| `GET /api/buckme/sync/pull?since=<ISO时间>` | 首次省略 `since` 获取全量，以后传上次拉取的 `server_time`。返回交易、分类和当前金库摘要 |
| `POST /api/buckme/sync/push` | 按 ID 合并交易和分类。v2 重试可复用同一版记录，同一时间的删除优先。修改预算须带原版本 |
| `POST /api/buckme/quick-log` | 用专用令牌提交日常收支。首次成功返回交易和提示文案，同一编号重试只返回去重确认 |
| `POST /api/buckme/sync/vault-mirror` | 用快照专用令牌提交金库和家教汇总，须提供已核对的存取净额 |

交易金额始终用正整数分，收支方向由 `type` 表示。删除记录会保留 `deleted_at`，离线设备也能收到删除。快捷指令可在入口用 `amount_yuan` 传人民币元，服务端立即转为分。
