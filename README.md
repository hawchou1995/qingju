# 青橘

基于 [FluxDO](https://github.com/Lingyan000/fluxdo) 二次开发的 **青橘社区官方客户端**，使用 Flutter，沿用 Material 3 布局与原有论坛交互。青橘不是 FluxDO 官方产品；保留 FluxDO 原作者署名、Git 历史与 GPL-3.0 许可证。

## 适配范围

- 默认站点为 `https://qingju.me`，独立应用标识 `me.qingju.client`。
- 应用名、图标、默认青绿色主题、通知与分享文案独立于 FluxDO。
- 登录使用青橘自身完整网页登录流程，不复用 Linux.do 的 hCaptcha 配置。
- 保留话题浏览、分类标签、搜索、发帖回复、上传、点赞书签、通知与个人资料功能。
- 隐藏原站 LDC/CDK、Connect 等级及打赏入口，不加载原站专属插件。
- HTTPS 主站以外的请求不携带青橘会话与 CSRF；旧站专属请求由网络边界拒绝。

## 版本与发布

本仓库当前版本为 `0.2.37`。正式发布、历史版本与安装包以下载页为准：

- Releases：<https://github.com/hawchou1995/qingju/releases>
- 标签格式 `qingju-v<版本>`（例如 `qingju-v0.2.36`），与上游 `v*` 发版流水线互不触发。
- 每个平台资产附 `BUILD-<platform>.txt`（源码提交）与 `SHA256SUMS-<platform>.txt`（SHA-256 校验清单）。Android 为固定测试证书签名的 debug 包，iOS 为无签名 IPA，macOS 为 adhoc 临时签名。
- 反馈与讨论：<https://qingju.me/t/topic/6945>

- [青橘适配、构建与发布说明](docs/qingju.md)
- [领域术语](CONTEXT.md)
- [原有开发工具说明](docs/development.md)
- 工作流：`.github/workflows/qingju-build.yml`、`.github/workflows/qingju-release.yml`
- 分支：`qingju`；上游远端：`upstream`。

## 构建

项目通过根目录 `mise.toml` 固定 Flutter 3.50.2、Rust 1.96.0 与 JDK 21。安装工具链并初始化工作区：

```sh
mise install
mise init
mise dev windows
```

新克隆或新 worktree 必须执行 `mise init`（拉取 `fluxdo_render` 子模块、同步 SDK 链接、`melos bootstrap`、生成本地化与证书资源），详见 [docs/development.md](docs/development.md)。Android 需要 Android SDK，原生核心需要 Rust 与 CMake（Windows 还需 NASM）。Apple 构建在 macOS 上进行；Linux CI 使用 Arch/WPE 依赖链。

针对性测试：

```sh
mise test test/services/qingju_site_boundary_test.dart
```

## 许可证与上游归属

本项目保留 FluxDO 的 Git 历史、原作者归属及 GPL-3.0 许可证，详见 [LICENSE](LICENSE)。感谢 Lingyan000 与 FluxDO 贡献者。本仓库的青橘适配修改同样按 GPL-3.0 提供；未改动的第三方组件遵循各自许可证。
