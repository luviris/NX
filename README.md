<p align="center">
  <img src="Sources/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="NX App Icon" width="112" height="112" />
</p>

<h1 align="center">NX</h1>

<p align="center">
  An open-source, ad-free, zero-tracking native X (Twitter) client for iOS &amp; iPadOS
</p>

<p align="center">
  <a href="https://github.com/luviris/NX/releases"><img src="https://img.shields.io/github/v/release/luviris/NX?style=flat-square&label=Release" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/iOS%20%2F%20iPadOS-16.0%2B-0A84FF?style=flat-square" alt="iOS 16.0+" />
  <img src="https://img.shields.io/badge/Swift-5.9-F05138?style=flat-square" alt="Swift 5.9" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-34C759?style=flat-square" alt="MIT License" /></a>
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="docs/images/hero.jpg" alt="NX native iOS and iPadOS X client overview" width="100%" />
</p>

---

Built natively with UIKit and SwiftUI, NX powers timelines, thread views, pro media playback, rich composition, and offline caching, offering a temporary enhanced web fallback whenever native mode encounters an error or on demand from Settings (returning to native automatically on close or relaunch). It bundles both a **Safari Web Extension** and a **System Share Extension**, supports **iOS / iPadOS 16.0+**, and ships with bilingual **English & Simplified Chinese** localization.

## Key Features

### Native Timeline & Offline Engine

<p align="center">
  <img src="docs/images/feature-timeline.jpg" alt="Native timelines, polls, gap-fill cards, Community Notes, and profile tabs" width="100%" />
</p>

- **Independent Lanes & 0 pt Position Restore**: Independent refresh and pagination for For You, Following, Media, and Saved lanes, with a persistent stacked-avatar "new posts" pill, gap-fill cards, exact multi-page reading position restoration across cold starts, and debounced retry on network recovery.
- **SQLite WAL Instant Cold Start & Request Governance**: Local SQLite WAL storage with debounced background persistence renders cached timelines immediately at 120Hz with off-main-thread image pre-decoding and video prewarming. Built-in concurrency throttling, token-bucket pacing, and smart rate-limit backoff minimize burst 429 errors across browsing and background checks.
- **Collapsible Conversation Trees & Profile Tabs**: Thread view supports ancestor chains, sorting by relevance/recency/likes, author-only filtering, tap-to-collapse branch spines, and a bottom quick-reply bar. Profiles feature a parallax cover header, local author notes, and four tabs (Posts / Replies / Media / Likes).
- **Rich Native Content Rendering**: Supports rich link cards, polls, X Articles, Community Notes, seamless looping GIFs, explicit sensitive-media overlays, promoted-ad filtering, keyword/regex mute rules, and author muting.

### Native Interactions & Rich Composer

<p align="center">
  <img src="docs/images/feature-composer.jpg" alt="Native multi-post thread composer with Alt-Text and 7-category notifications" width="100%" />
</p>

- **Direct Session Interactions**: Native support for likes, reposts/undo, quotes, replies, posting, deleting posts, follow/unfollow, bookmarks, and poll voting directly via your signed-in X session—no developer API or OAuth 2.0 setup required, with automatic CSRF token rotation retry and idempotent state handling. Includes chunked media uploads (images/videos + Alt-Text), multi-post threads, weighted character counter ring, `@`/`#` suggestions, reply audience controls, and local drafts.
- **Explore, Notifications & Cloud Bookmarks**: Real-time trending topics, 7 notification category filters with unread badges, X cloud bookmark search, local browsing history, and Watch Later.

### Pro Media Player, Super-Resolution & Transfers

<p align="center">
  <img src="docs/images/feature-media.jpg" alt="Native HLS player with Metal GPU super-resolution menu and live transfer pill" width="100%" />
</p>

- **Native Media Player**: Defaults to uncapped adaptive HLS playback with live resolution readout, multi-tier MP4/HLS quality switching with position continuity, Picture-in-Picture (PiP), background audio, and polite `AVAudioSession` coexistence (muted autoplay won't interrupt music; calls pause/resume cleanly; headphone unplug prevents speaker blast).
- **Metal GPU Super-Resolution & Gestures**: Real-time Metal GPU super-resolution pipeline (FSR+RCAS / Anime4K), double-tap seek, horizontal scrub, left-edge brightness drag, long-press 2× speed, playback speed menu, sleep timer, and swipe-to-dismiss.
- **Original Photo / MP4 Saves & Google Drive Upload**: Save single or batch full-resolution photos to Photos, or save/upload MP4 videos at your chosen quality to Photos or Google Drive with clean `NX_<author>_<tweetID>.mp4` filenames, a live floating transfer pill, and a foreground direct transfer toggle.
- **Anti-Redirect In-App Browser**: Uses `WKContentRuleListStore` and public-suffix domain locking to block popups and cross-site hijacks, with minimal YouTube embeds and media stream sniffing.

### Translation, AI Summaries, Themes & Multi-Device Experience

<p align="center">
  <img src="docs/images/feature-experience.jpg" alt="iPadOS split view with inline Bing translation, AI summary, and four calibrated surfaces" width="100%" />
</p>

- **Smart Translation & Vision OCR**: Uses on-device `NaturalLanguage` language detection (offering translation only for foreign-language posts). Defaults to keyless Microsoft Bing Translate (with far lower shared-IP throttling), and also supports Google Translate web service (with automatic backup endpoint fallback and isolated per-provider cooldowns), Google Cloud Translation, OpenAI, Claude, Gemini, DeepSeek, Qwen, SiliconFlow, and custom OpenAI-compatible endpoints for translation and AI summaries. Built-in gallery Vision OCR and shareable post image card generation. All API keys stay strictly in local iOS Keychain.
- **4 Calibrated Surfaces & iPadOS Split View**: Choose from Daylight, Paper, Dim, and OLED surfaces, 6 accent colors, 3 reading densities, 3 font designs, Zen mode (hide engagement counts), customizable card swipe actions, and JSON theme import/export. Supports iPadOS `NavigationSplitView`, hardware keyboard shortcuts (`J/K/L/R/T/B/N/⌘R/⌘F/Space/Esc`), and iOS 18+ Light/Dark/Tinted app icons.
- **Multi-Account Containers & Built-in Proxy (iOS 17+)**: One-tap multi-account switching via isolated iOS 17+ `WKWebsiteDataStore(forIdentifier:)` containers, plus native HTTP / SOCKS5 proxy support (`Network.ProxyConfiguration`) across API requests, images, video, translation, and external web views (on iOS 16, these show an iOS 17+ notice and fall back to the default container and system network / VPN).
- **Safari Web Extension & Share Extension**: Automatically or manually redirect X / Twitter links in Safari straight into NX (skipping login/OAuth/settings flows), or send web links from the iOS Share Sheet to open in NX or copy.

---

## Installation & Sideloading

### Option 1: AltStore / SideStore Source (Recommended)

Add the official source URL directly in **AltStore** or **SideStore** for one-tap installation and update alerts:

```text
https://raw.githubusercontent.com/luviris/NX/altstore/source.json
```

1. Open **AltStore** or **SideStore**, go to **Sources**, and tap **`+`** in the top-right corner.
2. Paste the URL above to add the source, then find **NX** in the source list to install or update.

### Option 2: Manual IPA Download & Verification

1. Download `NX-v<version>-b<build>-unsigned.ipa` and `SHA256SUMS` from [Releases](https://github.com/luviris/NX/releases).
2. *(Recommended)* Place both files in the same directory and verify the checksum on macOS:
   ```sh
   shasum -a 256 -c SHA256SUMS
   ```
3. Sign and install on an iOS / iPadOS 16.0+ device using **Sideloadly**, **AltStore**, **SideStore**, or **TrollStore**.

> **Free Apple ID App ID Limit**: Release IPAs bundle the main app, Safari Web Extension, and Share Extension (3 App IDs total). Paid developer certificates and TrollStore keep all extensions intact. If you hit the 3-App-ID cap with a free Apple ID in AltStore / SideStore, choose to remove extensions during installation to install the main app only.

### Enabling the Safari Web Extension

After installing the full package with extensions for the first time, enable the Safari extension in iOS Settings:

1. Open **Settings → Apps → Safari → Extensions** (on iOS 16–17: **Settings → Safari → Extensions**).
2. Turn on **NX Safari** and grant website access for `x.com` and `twitter.com`.
3. X links opened in Safari can then redirect automatically into NX, or be toggled/opened on demand from Safari's toolbar extension menu.

### Login & Transfer Notes

- Google blocks OAuth sign-in inside embedded `WKWebView` instances (`disallowed_useragent`). Sign in directly with your **X username / email + password** in the login sheet.
- If a sideloaded installation encounters iOS background transfer daemon (`nsurlsessiond`) errors, enable **Prefer Foreground Direct Transfer (Sideload Compatibility)** under **Settings → Google Drive → Transfer Mode**.

---

## Building from Source

### Requirements

- macOS 15+
- Xcode 16+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- Node.js 18+ & Python 3.10+ (for offline regression tests and privacy audit)

### Generate Project & Build

```sh
xcodegen generate --spec project.yml
open NX.xcodeproj
```

Or build an unsigned Release `.app` for iOS devices from the command line:

```sh
xcodebuild -project NX.xcodeproj -scheme NX -configuration Release \
  -destination 'generic/platform=iOS' -sdk iphoneos \
  -derivedDataPath "$PWD/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGNING_IDENTITY="" build
```

### Run Offline Regression Tests & Privacy Audit

```sh
git diff --check
for script in Sources/Resources/Scripts/*.js Extensions/SafariExtension/Resources/*.js; do node --check "$script" || exit 1; done
node Tests/nx_web.test.cjs
python3 -B .github/scripts/public_privacy_audit.py --strict-public
python3 -B -m unittest discover -s Tests -p 'test_*.py'
bash Tests/run_core.sh
```

> **iOS 18.5 Simulator Tip**: If launching on an iOS 18.5 simulator fails with `Library not loaded: /usr/lib/swift/libswiftWebKit.dylib`, pass `IPHONEOS_DEPLOYMENT_TARGET=18.4` to that simulator build command only—do not modify `project.yml` (release builds remain iOS 16.0+).

---

## Privacy & Diagnostics

- NX contains zero ad frameworks and zero third-party analytics or crash-reporting SDKs.
- All login sessions, API keys, and Google Drive OAuth tokens are stored exclusively in local isolated app containers or iOS Keychain—never transmitted to any third-party backend.
- Diagnostic logs and local performance metrics record only redacted event categories and numeric counters locally, excluding accounts, passwords, cookies, keys, and post text, and export text/JSON reports only when explicitly triggered by the user.

---

## Related Documents

- [Changelog (CHANGELOG.md)](CHANGELOG.md)
- [Contributing Guide (CONTRIBUTING.md)](CONTRIBUTING.md)
- [Security Policy (SECURITY.md)](SECURITY.md)

## Links

- [LINUX DO](https://linux.do/) — An open, friendly tech and developer community.

## Disclaimer

NX is an independent open-source third-party client and is not affiliated with, endorsed by, or sponsored by X Corp. It is provided for personal learning and research use. Please comply with the target platform's Terms of Service and applicable local laws.

## License

Released under the [MIT License](LICENSE).
