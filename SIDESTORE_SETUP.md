# 在 iPhone 16 Pro 安装 buckme

准备一台电脑、一根能传数据的 USB 线、可登录的 Apple 账户，以及连上 Wi-Fi 的 iPhone。第一次需要电脑配对，后续安装、更新和续签都能在手机上完成。[SideStore 准备清单](https://docs.sidestore.io/docs/installation/prerequisites)

## 安装 SideStore

1. 按官方准备清单在电脑安装 **iloader**，在 iPhone 安装 **LocalDevVPN**。打开 LocalDevVPN，允许添加 VPN 配置。Windows 用户按准备清单安装适用于该系统的苹果设备驱动。[准备清单](https://docs.sidestore.io/docs/installation/prerequisites)
2. 用 USB 连接并解锁手机，点「信任」并输入锁屏密码。打开 iloader，登录自己的 Apple 账户，选中这台 iPhone，点 **Install SideStore (Stable)**。[官方安装步骤](https://docs.sidestore.io/docs/installation/install)
3. 打开 iPhone「设置 → 通用 → VPN 与设备管理」，信任自己账户下的开发者 App。按系统提示允许并重启。接着在「设置 → 隐私与安全性 → 开发者模式」打开开关，重启后确认。打开 LocalDevVPN 点 **Connect**，再打开 SideStore，登录刚才的账户。在 **My Apps** 点 SideStore 旁的天数完成首次刷新。[官方安装步骤](https://docs.sidestore.io/docs/installation/install)
4. 配对文件由 iloader 放到手机上。遇到配对失效、特别是系统更新后，把手机重新接到电脑，在 iloader 里点 **Delete Stored Pairing**，重新信任设备，再点 **Manage Pairing File → SideStore → Place**。配对文件留在自己的设备上。[配对文件说明](https://docs.sidestore.io/docs/advanced/pairing-file)

**在国内使用其他 VPN 时**，先确认当前 Wi-Fi 能打开 GitHub Release 附件。安装、更新或续签前，断开占用 VPN 配置的代理，切回 LocalDevVPN 并确认显示 **Connected**。若切换后附件下载失败，可换能直接访问 GitHub 的 Wi-Fi，再重试。完成后即可切回日常网络。免费 Apple 账户通常需要在七天内刷新，SideStore 自身也要一起刷新。[SideStore 常见问题](https://docs.sidestore.io/docs/faq)

## 添加更新源

1. 打开公开仓库的 **Actions → 构建并发布 buckme**，点最近一次成功的运行。从摘要复制 **SideStore 更新源** 后面的完整网址。它的格式如下，只需添加一次。第一次发布时，在 `main` 手动运行发布工作流或提交 iOS 改动。[GitHub Release 固定地址](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases)

   ```text
   https://github.com/<仓库所有者>/<仓库名>/releases/latest/download/sidestore-source.json
   ```

2. 在手机 SideStore 打开 **Sources → ＋**，粘贴刚复制的网址并确认添加。部分版本的 **Sources** 位于 **Browse** 右上角。打开「buckme 更新源」，点 **buckme → GET / 安装**。如果询问是否保留扩展，想用桌面小组件就选保留。[SideStore 应用源](https://docs.sidestore.io/docs/advanced/app-sources)
3. 打开 buckme 一次。下次有新版时，在 **My Apps** 点 **Update** 即可。免费账户的签名有效期与软件版本分别管理，点剩余天数可给当前安装续签。[SideStore 常见问题](https://docs.sidestore.io/docs/faq)

## 操作按钮一键记账

长按约一秒触发快捷指令，完成时间取决于文字识别和所选记账方式。下面以微信支付或支付宝的付款成功页为例。

1. 打开「快捷指令」，点「＋」，命名为「付款页记一笔」。依次添加「截屏」和「从图像提取文本」（搜索「提取文本」即可），把**截屏结果**作为提取文本的输入。文字识别在 iPhone 上进行。
2. 搜索 `buckme`，添加**记一笔（自动识别收支）**（`QuickLogExpenseIntent`）。展开参数，把上一步的文本变量放入**原始识别文本**，金额和分类留空。这样离线也能记，确实读不出金额时，快捷指令会请你补上。[原生快捷指令实现](ios/BuckMeApp/Intents/BuckMeAppIntents.swift)
3. 在「设置 → 操作按钮」滑到「快捷指令」，点「选取快捷指令」，选「付款页记一笔」。在已解锁的付款详情页长按操作按钮，保持金额和商户名清晰可见。[Apple 操作按钮说明](https://support.apple.com/zh-cn/guide/iphone/iphe89d61d66/ios)
4. 可以先用「文本」动作输入 `微信支付 支付成功 瑞幸咖啡 ￥9.90` 替代截屏，验证一次。打开「账单」核对是否只新增一笔 ¥9.90 的奶茶咖啡支出。隐藏金额时成功提示只显示已记一笔。删除测试记录后再接回截屏动作。

先解锁手机。失败、取消、处理中和外币凭证请手动核对。需要重试时，请给「提交编号（同一笔重试请沿用）」传入同一个交易编号或提前生成并保留的 UUID。「往金库存一笔」也支持该编号。未填编号时，90 秒内金额、方向和备注完全相同会请求确认。重新运行时另生成一个 UUID 会被视为新交易。

### 让快捷指令直接写入服务器

需要把这笔账立即存到 Vessel 或 D1 时，把第 2 步换成「获取 URL 内容」，同一条快捷指令只留一个记账动作。手机会向所选服务器发送识别出的文字，截图本身留在手机上。

| 快捷指令里的位置 | 填什么 |
| --- | --- |
| URL | 服务器根地址加 `/api/buckme/quick-log` |
| 方法 | `POST` |
| 标头 | `Authorization` 填 `Bearer ` 加专用 `BUCKME_QUICK_LOG_TOKEN`，`Content-Type` 填 `application/json` |
| 请求正文 | 选 `JSON`。文本字段 `raw_text` 选「提取的文本」，文本字段 `source` 填 `shortcut_ocr`，`id` 填该笔交易的稳定编号 |
| 结果 | 用「获取字典值」读取 `ok`，若 `duplicate` 为真就结束。首次成功可显示「已记一笔」，失败时显示 `error`。`banner_text` 含真实金额，服务器不会读取手机的隐藏设置 |

网络超时后要重发同一笔时，可以在首次请求中提供 `id`，为重试保留并复用同一个 UUID。省略 `id` 时每次发起都会生成一笔新交易。遇到两个不同的候选金额，可改用结构化字段 `amount_cents`（整数分）或 `amount_yuan`（人民币元，最多两位小数）。分享快捷指令前删去其中的令牌。

## Apple Pay 交易自动化

1. 在「快捷指令 → 自动化 → ＋」选择「交易」，在刷卡触发条件中勾选要记账的 Wallet 卡片，选「立即运行」，新建一个空白自动化。[Apple 交易触发器说明](https://support.apple.com/guide/shortcuts/apd65c67538a/ios)
2. 添加 buckme「记一笔（自动识别收支）」。点「金额（元）」选择「快捷指令输入」里的交易金额，点「商户或备注」选择商户名称。原始识别文本留空。系统或发卡行未提供金额时，用「询问输入」补填。以其他币种结算时，先确认折合人民币的金额。
3. 如果使用服务器记账，把上一步换为同一个 `POST /api/buckme/quick-log` 操作。正文里 `source` 填 `apple_pay`，`amount_yuan` 选择数字类型的金额变量，`merchant` 选择商户名称。提供与该笔交易绑定的 `id`，重试时保持不变，遇到 `duplicate` 就结束。下次使用所选卡片刷卡后，核对流水、金额和商户即可。

## 连接 Vessel 或云端

打开 buckme「设置 → 云端与电脑同步」，填写服务器**根地址**和「访问令牌」，依次点「测试连接 → 保存同步设置 → 确认启用 → 立即同步」。应用自行拼接接口路径。令牌填原文，存入本机钥匙串。测试通过后若再改地址或令牌，需要重新测试。启用前请确认目标账本，保存后允许自动上传全部本机流水、备注、删除标记、分类和待同步预算。

| 连接方式 | 地址和检查方法 |
| --- | --- |
| Vessel 局域网 | 手机和电脑连同一 Wi-Fi。填电脑的局域网主机名及 Vessel 服务端口，例如 `http://<电脑名>.local:<端口>`。让 Vessel 监听局域网接口，并在 iPhone 提示时允许「本地网络」。手机上的 `localhost` 指向手机自身。 |
| Vessel 隧道 | 填自己的 HTTPS 隧道根地址，并填 Vessel 配置的远程访问令牌。让隧道路由能将 `/api/buckme/` 的请求和认证头转发到电脑。 |
| Cloudflare Workers + D1 | 填 `wrangler deploy` 打印的 HTTPS 地址和 `BUCKME_LEDGER_TOKEN` 的值。部署方法见[四步部署指南](cloud-sync/DEPLOY_CLOUDFLARE.md)。 |

## 从 Vessel 发布金库快照

电脑端请用专用令牌和[带核对净额的示例](docs/sync-v2.md#电脑快照)。首次发布前先对齐手机和电脑的流水 ID，快照只声明它已包含的存取净额。看到「账本待核对」时保留旧手机和服务器，先[导出 JSON 备份](README.md#换机和隐私)。

## 隐私和重签

原生记账可以离线使用。自动文字分类、手动发图与服务器端 Gemini 配置分开控制。需要本机处理时，关闭自动文字辅助，使用原生动作，避免发送截图或配置服务器端识别。使用同一张卡时，不要同时启用截屏直写和交易自动化。

预览包与正式版应用标识相同，安装前请备份。重签后打开应用一次，检查设置中的共享容器提示，再核对小组件。若显示「待更新」，先检查是否保留了小组件扩展和 App Group。开启金额保护或应用锁后，小组件不展示金额。
