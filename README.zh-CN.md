<p align="center">
  <img src="Sources/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="NX App Icon" width="112" height="112" />
</p>

<h1 align="center">NX</h1>

<p align="center">
  纯开源、无广告、无第三方追踪 SDK 的 iOS / iPadOS X（Twitter）原生客户端
</p>

<p align="center">
  <a href="https://github.com/luviris/NX/releases"><img src="https://img.shields.io/github/v/release/luviris/NX?style=flat-square&label=Release" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/iOS%20%2F%20iPadOS-16.0%2B-0A84FF?style=flat-square" alt="iOS 16.0+" />
  <img src="https://img.shields.io/badge/Swift-5.9-F05138?style=flat-square" alt="Swift 5.9" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-34C759?style=flat-square" alt="MIT License" /></a>
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <img src="docs/images/hero.jpg" alt="NX 原生 iOS / iPadOS X 客户端总览" width="100%" />
</p>

---

NX 以原生 UIKit / SwiftUI 驱动核心时间线、帖子详情、媒体播放、富媒体创作与离线缓存，在原生模式报错或遇到无法解决的问题时提供上下文临时网页兜底，亦可在「设置 → 网页模式」按需临时切换（关闭或重启自动回到原生）。内置 **Safari 网页扩展**与**系统分享扩展**，支持 **iOS / iPadOS 16.0 及以上**，内置简体中文与 English 双语界面。

## 核心特性

### 原生时间线与离线引擎

<p align="center">
  <img src="docs/images/feature-timeline.jpg" alt="原生时间线、投票、断层补齐、社区附注与作者主页四分栏" width="100%" />
</p>

- **双流独立与 0 pt 保位**：推荐（For You）、关注（Following）、媒体、收藏分栏独立刷新与分页，支持持久型微型头像叠层「新帖胶囊」、断层补齐卡片、跨多页冷启动精确恢复阅读位置与断网防抖重试。
- **SQLite WAL 秒开缓存与请求治理**：内置 SQLite WAL 引擎与后台防抖持久化，冷启动直接以 120Hz 渲染首屏缓存并配合图像预解码与视频预热；内置出站并发控制、令牌桶节流与分级限流退避，显著降低日常浏览与刷新触发 429 的概率。
- **可折叠对话树与主页分栏**：帖子详情支持父帖链、按相关性/时间/点赞排序、只看楼主筛选、点按中轴线折叠子分支、底部快捷回复；个人/作者主页提供视差头图、本机备注与「帖子 / 回复 / 媒体 / 喜欢」四分栏。
- **全形态内容原生渲染**：支持富链接卡片、投票（Polls）、X 长文章、社区附注（Community Notes）、GIF 无缝循环、显式敏感媒体遮罩、推广广告过滤、关键词/正则屏蔽与作者静音。

### 原生互动与富媒体创作

<p align="center">
  <img src="docs/images/feature-composer.jpg" alt="原生富媒体串推编辑器、Alt-Text 与 7 类通知筛选" width="100%" />
</p>

- **登录会话原生直连**：登录 X 账号后即可直接原生点赞、转发/取消转发、引用、评论、发帖、删帖、关注/取关、书签与投票，无需额外开发者配置或 OAuth 2.0 绑定，并支持 CSRF 令牌轮转自动重试与幂等状态处理；支持分片媒体上传（图片/视频 + Alt-Text）、串推（Thread）、加权字数环、`@`/`#` 联想、回复范围与本地草稿箱。
- **探索、通知与云端书签**：原生支持实时趋势探索、7 类通知筛选与未读红点、X 云端书签搜索、本地浏览历史与稍后看。

### 原生媒体播放、超分与下载

<p align="center">
  <img src="docs/images/feature-media.jpg" alt="原生 HLS 播放器、Metal GPU 实时超分菜单与原图/MP4 实时传输悬浮条" width="100%" />
</p>

- **专业原生播放器**：默认极致原画 HLS 自适应起播并实时显示当前分辨率，支持多档 MP4/HLS 画质切换、跨画质续播、画中画（PiP）、后台音频与和谐音频焦点共存（静音不打断音乐、来电暂停恢复、拔耳机防外放）。
- **GPU 实时超分与手势**：内置 Metal GPU 实时超分管线（FSR+RCAS / Anime4K）、双击快进退、横滑定位、左缘调亮度、长按 2× 倍速、倍速菜单、定时关闭与下滑退出。
- **原图 / MP4 保存与云盘上传**：支持原图单张/批量保存到相册、按所选 MP4 画质下载到相册或上传至 Google Drive（自动生成 `NX_<作者>_<推文ID>.mp4` 清晰文件名，含实时传输悬浮条与前台直传开关）。
- **外链防跳浏览器**：基于 `WKContentRuleListStore` 与公共后缀域名锁拦截弹窗和跨站跳转，支持 YouTube 极简嵌入及媒体流嗅探。

### 翻译、AI 摘要、外观与多端体验

<p align="center">
  <img src="docs/images/feature-experience.jpg" alt="iPadOS 多栏阅读、必应内联译文、AI 摘要与四档校准外观设置" width="100%" />
</p>

- **智能翻译与 Vision OCR**：基于 `NaturalLanguage` 自动识别语种（仅对外语帖展示译文入口），默认接入免 Key 微软必应翻译（更少触发共享网络限流），同时保留谷歌翻译网页服务（带备用节点回退与分服务商独立冷却）、Google Cloud Translation、OpenAI、Claude、Gemini、DeepSeek、通义千问（Qwen）、硅基流动（SiliconFlow）及自定义 OpenAI 兼容接口进行翻译与 AI 摘要；画廊内置端侧 Vision OCR 识字与分享图片卡片生成。所有 API Key 均仅存于本机 iOS Keychain。
- **四档外观与 iPadOS 多栏**：内置日光白 / 暖纸白（Paper）/ 深灰夜览（Dim）/ 纯黑省电（OLED）四档校准表面、6 款主题色、3 档排版密度、3 种字体风格、Zen 隐藏互动数模式、单手左右滑手势及 JSON 外观导入导出；适配 iPadOS `NavigationSplitView` 多栏布局与硬件键盘快捷键（`J/K/L/R/T/B/N/⌘R/⌘F/Space/Esc`），提供 iOS 18+ 浅色/暗色/着色三态图标。
- **多账号容器与内置代理（iOS 17+）**：基于 iOS 17+ `WKWebsiteDataStore(forIdentifier:)` 实现多账号独立隔离容器一键切换；内置原生 HTTP / SOCKS5 代理（`Network.ProxyConfiguration`），覆盖协议、图片、视频、翻译与外链全链路（iOS 16 自动降级为默认容器与系统网络/VPN，并在设置页提示需 iOS 17+）。
- **Safari 网页扩展与系统分享扩展**：支持在 Safari 中自动或一键将 X / Twitter 链接跳转到 NX 打开（自动跳过登录/OAuth/设置流程），并支持通过系统分享菜单将网页链接发送至 NX 打开或复制。

---

## 安装与自签

### 方式一：AltStore / SideStore 在线订阅（推荐）

可在 **AltStore / SideStore** 中直接添加以下订阅源，一键安装并接收后续版本更新：

```text
https://raw.githubusercontent.com/luviris/NX/altstore/source.json
```

1. 打开 **AltStore** 或 **SideStore**，进入 **Sources（源）** 页面，点击右上角 **`+`**。
2. 粘贴上方订阅源地址并添加，随后即可在源列表中找到 **NX** 并一键安装/更新。

### 方式二：手动下载 IPA 并校验

1. 前往 [Releases](https://github.com/luviris/NX/releases) 下载对应版本的 `NX-v<版本>-b<构建号>-unsigned.ipa` 与 `SHA256SUMS`。
2. （推荐）将两个文件放在同一目录，在 macOS 终端验证安装包完整性：
   ```sh
   shasum -a 256 -c SHA256SUMS
   ```
3. 使用 **Sideloadly / AltStore / SideStore / TrollStore** 等工具签名并安装到 iOS / iPadOS 16.0+ 设备。

> **自签扩展配额提示**：正式包内置主应用、Safari 扩展与系统分享扩展（共 3 个 App ID）。使用付费开发者证书或 TrollStore 可完整保留全部扩展；若使用免费 Apple ID 在 AltStore / SideStore 中受 3 个 App ID 上限影响，可在安装提示中选择移除扩展仅安装主应用。

### 启用 Safari 网页扩展

首次安装包含扩展的完整包后，需在系统中手动开启 Safari 扩展：

1. 前往系统 **设置 → App → Safari 浏览器 → 扩展**（iOS 16–17 为 **设置 → Safari 浏览器 → 扩展**）。
2. 开启 **NX Safari**，并在下方网站权限中允许访问 `x.com` 与 `twitter.com`。
3. 在 Safari 中打开 X 链接时，即可自动跳转至 NX，或点击地址栏扩展图标手动切换「访问 X 链接时自动跳转」/ 一键打开。

### 登录与传输注意事项

- Google 禁止在 App 内嵌 `WKWebView` 中进行 Google OAuth 登录（会返回 `disallowed_useragent`），请在登录弹窗中直接使用 **X 账号 / 邮箱 + 密码** 登录。
- 如在侧载设备上遇到后台下载守护进程报错，可在「设置 → Google Drive → 传输方式」中开启**优先前台直传（侧载兼容）**。

---

## 从源码构建

### 环境要求

- macOS 15+
- Xcode 16+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）
- Node.js 18+ 与 Python 3.10+（用于运行离线回归测试与隐私审计）

### 生成工程并编译

```sh
xcodegen generate --spec project.yml
open NX.xcodeproj
```

或在命令行构建未签名真机 Release 包：

```sh
xcodebuild -project NX.xcodeproj -scheme NX -configuration Release \
  -destination 'generic/platform=iOS' -sdk iphoneos \
  -derivedDataPath "$PWD/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGNING_IDENTITY="" build
```

### 运行离线回归测试与隐私审计

```sh
git diff --check
for script in Sources/Resources/Scripts/*.js Extensions/SafariExtension/Resources/*.js; do node --check "$script" || exit 1; done
node Tests/nx_web.test.cjs
python3 -B .github/scripts/public_privacy_audit.py --strict-public
python3 -B -m unittest discover -s Tests -p 'test_*.py'
bash Tests/run_core.sh
```

> **iOS 18.5 模拟器调试提示**：若在 iOS 18.5 模拟器运行时遇到 `Library not loaded: /usr/lib/swift/libswiftWebKit.dylib`，可仅在该次模拟器构建命令中附加 `IPHONEOS_DEPLOYMENT_TARGET=18.4`，无需修改 `project.yml`（正式包最低系统保持 iOS 16.0）。

---

## 隐私与诊断日志

- NX 不包含任何广告框架或第三方统计 / 崩溃上报 SDK。
- 所有登录会话、API Key 与 Google Drive OAuth 令牌均仅保存在本机隔离容器或 iOS Keychain 中，不会上传至任何第三方自有服务器。
- 诊断日志与本机性能测量默认仅在本地脱敏记录固定分类与数值，不记录账号、密码、Cookie、密钥或帖子正文，仅在用户主动导出时生成文本或 JSON 报告。

---

## 相关文档

- [更新日志（CHANGELOG）](CHANGELOG.md)
- [参与贡献（CONTRIBUTING）](CONTRIBUTING.md)
- [安全策略（SECURITY）](SECURITY.md)

## 友情链接

- [LINUX DO](https://linux.do/) — 新的理想型社区，开源与技术交流社区。

## 免责声明

本项目为独立开发的第三方开源客户端，与 X Corp. 无任何隶属、赞助或官方合作关系，仅供个人学习与研究使用。请遵守目标平台的服务条款与当地法律法规。

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
