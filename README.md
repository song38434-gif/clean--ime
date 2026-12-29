# 清风输入法（clean-ime）

一款干净、无广告的 iOS 中文拼音输入法：基于开源「仓输入法」[imfuxiao/Hamster](https://github.com/imfuxiao/Hamster)（Rime 前端）定制，交付**未签名 IPA**，由用户用全能签 / 爱思类工具自行签名安装。

本仓库是文本工程：只放定制脚本与 CI workflow。构建时在 GitHub Actions 里克隆上游 Hamster 的固定 commit、应用定制、无签名打包，并把 IPA 发布到本仓库的 [Releases](../../releases) 供公开下载。

## 功能

当前版本（上游能力 + 定制减法）：

- **26 键拼音（默认）+ 中文九宫格**，在设置中切换；内置万象拼音方案（wanxiang-mini）。
- 候选词、词频学习（Rime userdb 本地学习）、符号面板、英文切换、数字键盘。
- 键盘颜色 / 布局细节可调（按键高度、滑动输入、工具栏、候选栏等，上游设置页）。
- **去臃肿定制**：显示名改为「清风输入法」；移除 iCloud/CloudKit 与推送 entitlements（原作者容器自签不可用）；`enableAppleCloud` 默认关闭；默认 26 键。
- 无账号、无广告、无弹窗；不含任何签名证书，签名在用户本地完成。

规划中（尚未实现，不要当作已有功能）：本机剪贴板历史（不同步）、成套皮肤一键切换、WebDAV 同步（词库/短语/设置，默认关）与本地备份导入导出。

> 隐私说明：定制版默认不启用 iCloud，但上游代码仍含用户主动触发的联网功能（如 WiFi 文件服务器、远程下载输入方案）。不用就不要打开；键盘扩展请求「完全访问」是词频学习与读写配置所必需，介意者请先想清楚。

## 下载与安装

1. 到 [Releases](../../releases) 下载最新的 `QingFeng-unsigned.ipa`（可用同名 `.sha256` 校验完整性）。
2. 用全能签 / 爱思类工具签名后安装（注意事项见下）。
3. iPhone 上：设置 → 通用 → 键盘 → 键盘 → 添加新键盘 → 启用「清风输入法」，再进入该键盘设置开启**「允许完全访问」**。密码输入框会自动切回系统键盘，属正常现象。

## 自签注意事项（重要）

1. **保留键盘扩展**：签名时不要勾选「移除扩展 / appex」。IPA 内含 `Payload/Hamster.app/PlugIns/HamsterKeyboard.appex`，签名前后都应核对它还在，否则装上也没有输入法。
2. **Bundle ID 关系**：扩展包名必须是主包名 + 后缀（上游为 `dev.fuxiao.app.Hamster` 与 `dev.fuxiao.app.Hamster.HamsterKeyboard`）。签名工具若改包名，主 App 与扩展须同步改且保持前缀关系；改名后可与原版仓输入法共存，但数据不互通。
3. **App Group**：主 App 与扩展靠 App Group（上游为 `group.dev.fuxiao.app.Hamster`）共享词库与设置。签名工具须为两者写入**一致**的 App Group entitlement 并与描述文件授权一致；若被剥离或不一致，键盘会读不到配置/词库、设置不生效——签完键盘空白先查这一项。
4. **不要保留 iCloud/推送**：定制版已移除相关 entitlements，不要让签名工具强行加回原作者的 iCloud 容器，会导致安装失败或异常。
5. **证书有效期**：证书过期后 App 打不开，用同一包名重签覆盖安装一般可保留数据；换包名则数据不保留。
6. 不要把证书、私钥、描述文件上传到任何构建服务；云端只构建未签名包。

## 构建方式

GitHub Actions（`.github/workflows/build.yml`，push 到 `main` 或手动 `workflow_dispatch` 触发）：

1. 克隆上游 Hamster 固定 commit `6fdc80b2bec64dd2f15d29f60e44c78f2b27b571`。
2. 运行 `scripts/customize.py`（幂等）：清理 entitlements / Info.plist、改显示名、默认 26 键并关闭 iCloud、锁定方案下载版本。
3. 下载锁定的 LibrimeKit Frameworks（`amorphobia/LibrimeKit` `v0.1.0`；上游原指向的 `imfuxiao/LibrimeKit` 已 404，且锁定 commit 已自带匹配的 Frameworks，自带存在时不覆盖降级）。
4. `make schema` 生成输入方案，`xcodebuild archive CODE_SIGNING_ALLOWED=NO` 无签名构建。
5. 校验 `PlugIns/HamsterKeyboard.appex` 存在、主包/扩展 bundle id 前缀关系与 App Group 一致，打包 `Payload/` 结构 IPA，上传 artifact 并发布到 Release（tag 为日期 + run number）。

本地预览定制效果（不构建）：克隆上游后运行 `python3 scripts/customize.py <上游目录>`，再 `git -C <上游目录> diff` 查看改动。

## 上游署名与许可证

本项目是上游开源项目的定制构建，功劳归原作者；分发时须保留许可证与署名，并遵守各组件许可证义务（尤其是 GPL 历史部分，不能闭源商用）。

| 组件 | 来源 | 许可证 |
| --- | --- | --- |
| 仓输入法 Hamster | [imfuxiao/Hamster](https://github.com/imfuxiao/Hamster) | MIT（限已按 MIT 授权的内容）；历史贡献有 GPL-3.0 遗留，维护者征询补充授权中，详见上游 `LICENSE.txt` / `LICENSING.md` / `AUTHORS.md` |
| librime（中州韻引擎） | [rime/librime](https://github.com/rime/librime) | BSD-3-Clause |
| 万象拼音 / wanxiang-mini | [amzxyz/rime-wanxiang](https://github.com/amzxyz/rime-wanxiang) / [imfuxiao/wanxiang-mini](https://github.com/imfuxiao/wanxiang-mini) | CC BY 4.0（需署名） |
| LibrimeKit Frameworks | [amorphobia/LibrimeKit](https://github.com/amorphobia/LibrimeKit) | 见该仓库 |
| 其他第三方（OpenCC、Boost、LevelDB、marisa-trie、yaml-cpp、KeyboardKit、ZIPFoundation、Yams、GCDWebServer 等） | 见上游 README「第三方库与内置方案」 | 各自许可证（Apache-2.0 / BSL-1.0 / BSD / MIT 等） |

本仓库自身的脚本与 workflow 以 MIT 授权；上游代码与方案数据不在本仓库内，构建时从上游拉取，适用上表许可证。

构建说明：macOS runner 容量紧张时任务可能排队较久，失败可重新触发。

构建重试记录：2026-12-28 macos-15-intel 池同样未接单，重新触发构建。

构建重试记录：2026-12-28 多池并行首轮四路均未接单，再次触发。

构建重试记录：2026-12-28 21:35 北京时间晚间再次触发，测试 runner 排队情况。

构建重试记录：2026-12-28 23:47 北京时间深夜再次触发，测试 runner 排队情况。

构建重试记录：2026-12-29 08:10 北京时间低峰期再次触发四池并行构建。

构建重试记录：2026-12-29 09:50 北京时间，Run #12 runner 掉线后重新触发。
