# 青橘

青橘社区（qingju.me）**官方客户端**，基于 [FluxDO](https://github.com/Lingyan000/fluxdo) 二次开发，使用 Flutter，沿用 Material 3 布局与原有论坛交互。

## 适配范围

- 默认站点为 `https://qingju.me`，独立应用标识 `me.qingju.client`。
- 应用名、图标、默认青绿色主题、通知与分享文案独立于 FluxDO。
- 登录使用青橘自身完整网页登录流程，不复用 Linux.do 的 hCaptcha 配置。
- 保留话题浏览、分类标签、搜索、发帖回复、上传、点赞书签、通知与个人资料功能。
- 隐藏原站 LDC/CDK、Connect 等级及打赏入口，不加载原站专属插件。
- HTTPS 主站以外的请求不携带青橘会话与 CSRF；旧站专属请求由网络边界拒绝。

## 构建与验收

当前为开发验收构建，同时提供 GitHub 预发布（Prerelease）下载：

- 最新预发布：<https://github.com/hawchou1995/qingju/releases>
- 标签格式 `qingju-v*`（例如 `qingju-v0.2.28.1`），与上游 `v*` 发版流水线互不触发。
- 各平台包内附 `BUILD.txt` / `SHA256SUMS.txt`；iOS 为无签名 IPA，需自行重签。

- [青橘适配、构建与验收说明](docs/qingju.md)
- [领域术语](CONTEXT.md)
- [原有开发工具说明](docs/development.md)
- 工作流：`.github/workflows/qingju-build.yml`
- 分支：`qingju`；上游远端：`upstream`。

项目工具链由 `mise.toml` 统一管理（Flutter 3.50.2、Rust 1.96.0、JDK 21）。推荐使用 mise：

```sh
mise install
mise init
mise dev windows
```

不安装 mise 时，可直接用 Dart 入口完成初始化（含子模块、依赖、l10n 与代理证书）并运行：

```sh
dart tool/init_workspace.dart
dart tool/cli.dart dev windows
```

Android 需要 Android SDK/JDK 21，原生核心需要 Rust、CMake（Windows 还需 NASM）。Apple 构建在 macOS 上进行；Linux CI 使用 Arch/WPE 依赖链。不要跳过项目预处理，它负责本地化代码与证书资源。

针对性测试：

```sh
dart tool/cli.dart test test/services/qingju_site_boundary_test.dart
```

## 许可证与上游归属

本项目保留 FluxDO 的 Git 历史、原作者归属及 GPL-3.0 许可证，详见 [LICENSE](LICENSE)。感谢 Lingyan000 与 FluxDO 贡献者。本仓库的青橘适配修改同样按 GPL-3.0 提供；未改动的第三方组件遵循各自许可证。
