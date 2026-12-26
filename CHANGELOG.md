# Changelog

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
