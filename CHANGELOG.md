# Changelog

## [0.1.1] - 2026-12-26

### Changed
- 内置 `AZRNOS Desktop` 会话命令由 `azc --session` 改为 `azc --session --exec azs`，登录后自动拉起 AZS 桌面 Shell（修复真机登录后只显示 AZC 空白背景的问题）。
- 右下角电源按钮（Suspend / Reboot / Power off）距屏幕右侧和底部的边距由 24px 提升为至少 32px（高分辨率下按比例增大）；窄屏时按钮自动缩小，保证不超出屏幕。
- 版本号更新为 0.1.1。

### Added
- 新增电源按钮布局单元测试，覆盖 320×240 至 3840×2160 等多种分辨率。

## [0.1.0] - 2026-12-25

### Added
- 首个可运行版本，遵循《AZRNOS 桌面系统开发规范》V1.1。
- greetd IPC 客户端（长度前缀 + JSON）：create_session、post_auth_message_response、start_session、cancel_session。
- 认证状态机：处理 success / error / auth_message（visible、secret、info、error），失败重试与指数退避。
- 用户发现（/etc/passwd）与会话发现（wayland-sessions/*.desktop + 内置 AZRNOS Desktop）。
- systemd-logind D-Bus 电源操作（挂起 / 重启 / 关机），二次确认。
- Wayland 登录界面：xdg-shell / wlr-layer-shell、wl_shm、xkbcommon 键盘、指针点击、FreeType/Fontconfig 文本与点阵回退。
- CLI：--help、--version、--config、--check、--mock-greetd、--exit-after。
- 单元、安全与 mock greetd 集成测试。
- Arch Linux PKGBUILD。
