# 编译、测试和发布

本地验证环境为 macOS、Xcode 27.3、iPhoneOS SDK 27.3。部署目标为 iOS 26.0。使用系统框架，未引入第三方 Swift 包。

## 本地编译

打开 Aevum.xcodeproj，选择 Aevum Scheme。若自行签名，为主应用和 AevumWidgets 选择自己的开发团队及唯一 Bundle ID，扩展标识以主应用标识加点开头。在两个 Target 中配置同一 App Group，并同步修改 AEVUM_APP_GROUP。仓库中的 group.app.aevum.shared 为占位值。

```bash
bash Scripts/test.sh
bash Scripts/build.sh
```

首条命令使用合成 PDF 和模拟签名配置测试。第二条命令在临时目录中构建真机 Release，检查可执行文件、共享组、版本、摘要与更新下载来源，输出未签名 IPA 和 SHA-256 到 dist。实际小组件显示、教务登录、文件选择及通知仍需真机验证。

## 发布流程

1. 保持主应用和小组件的 MARKETING_VERSION 与 CURRENT_PROJECT_VERSION 一致，更新 CHANGELOG.md。每次发布使用新的两段式版本号。
2. 将提交推送到 main，检查 Actions 的测试和构建结果。对发布提交创建对应标签，例如 v4.10，推送该标签。
3. 标签构建通过后，Actions 创建包含 IPA 与校验文件的草稿。检查附件和发布说明后发布正式版。不要重复推送已有的版本标签。
4. 在 GitHub Releases 最新正式版中保留一个符合 Aevum-版本-build构建号-iOS-Unsigned.ipa 命名的安装包。更新检查读取 GitHub API 的 digest。缺少校验信息、超过 20 MiB、版本或程序标识不匹配的包会被拒绝。

## 派生项目

Community.swift 的 ServiceConfig.repository 指向上游。若独立分发，请改为自己的仓库，同步调整 UpdatePackage 中核对的两个 Bundle ID、文档链接和品牌资源。保留下载来源与完整性校验。没有配置独立发行渠道时请勿让用户误装上游包。
