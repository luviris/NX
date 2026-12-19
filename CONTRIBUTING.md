# 参与贡献（Contributing）

欢迎为 NX 提交 Bug 反馈、功能建议与 Pull Request！

## 开发环境

- macOS 15+ 与 Xcode 16+
- `brew install xcodegen`
- Node.js 18+ 与 Python 3.10+

生成 Xcode 工程：

```sh
xcodegen generate --spec project.yml
```

## 提交 PR 前的必跑检查

请在提交前确保以下本地检查全部通过：

```sh
git diff --check
for script in Sources/Resources/Scripts/*.js Extensions/SafariExtension/Resources/*.js; do node --check "$script" || exit 1; done
node Tests/nx_web.test.cjs
python3 -B .github/scripts/public_privacy_audit.py --strict-public
python3 -B -m unittest discover -s Tests -p 'test_*.py'
bash Tests/run_core.sh
```

## 规范约定

- 保持主应用与内置扩展（Safari 网页扩展、系统分享扩展）无广告、无第三方追踪 SDK、无跨应用共享容器，最低部署版本维持 **iOS 17.0**。
- `Sources/App/NativeReader/` 核心目录保持零 `import WebKit`，避免在原生阅读路径重新引入网页依赖。
- 涉及版本升级时，请同步更新 `project.yml` 中的 `MARKETING_VERSION`、`CURRENT_PROJECT_VERSION` 及 `CHANGELOG.md`。
- 所有用户凭据、API Key 或敏感令牌只允许存储于 iOS Keychain 或隔离容器，不得写入代码、日志或诊断包。
