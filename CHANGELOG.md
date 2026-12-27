# Changelog

## 0.3.1 — 2026-12-27

### Fixed
- 修复登录成功后黑屏并退回登录界面的问题：`azgd` 之前在守护进程自身进程里打开 greeter 的 PAM 会话，导致 `azgd` 成为 greeter 的 systemd-logind 会话领导者；随后在同一进程里为登录用户打开 PAM 会话时，`pam_systemd` 因调用进程已属于一个 logind 会话而拒绝注册新会话（该模块为 optional，PAM 仍返回成功），用户会话拿不到 `XDG_SESSION_ID` 与 seat 权限，`azc` 报 `drm: cannot open a seat via libseat.` 后立即退出，Niri 会话也同样因缺少用户运行时目录而退出。
- 现在 greeter 与用户的 PAM 会话都改由各自 fork 出的子进程在降权前打开，子进程成为自己的 logind 会话领导者；若子进程继承了某个 logind 会话的 cgroup，会先移出到根 cgroup 再注册。守护进程只负责认证（auth + account），不再自己持有 PAM 会话。
- 版本号更新为 0.3.1。

## 0.3.0 — 2026-12-26

- 自研原生 Zig 登录守护进程 `azgd`，彻底移除对第三方 `greetd` 的依赖。
- 新增 `src/daemon/`（动态加载 `libpam.so.0` 完成 PAM 认证与 `systemd-logind` 会话注册、密码缓冲区立即 `secureZero`、Unix 套接字 `/run/azgd/auth.sock` 0660 权限隔离、`SIGTERM`/`SIGINT` 优雅退出）。
- `src/greetd/` 迁移为 `src/ipc/`，环境变量与测试参数统一为 `AZGD_SOCK` 与 `--mock`。
- 新增 `packaging/azg.service`、`packaging/pam.d/azg`，更新 `packaging/azg.conf.example` 与 Arch `PKGBUILD`（无 `greetd` 依赖）。

## [0.2.1] - 2026-12-26

### Fixed
- 修复 4K（3840×2160）分辨率下登录界面严重卡顿的问题：
  - 新增静态背景缓存（深色底、柔和光晕、卡片阴影、卡片底框与左下角标识按分辨率只渲染一次），按键输入和点击时直接复用缓存，不再每帧重算 830 万像素。
  - 优化 `drawCardShadow`、`fillCircle`、`fillRect` 与 `blend`：阴影绘制跳过卡片不透明内部，仅混合外圈光晕；圆形与矩形改为水平扫描线填充；修复 `strokeRoundRectOutline` 顶底圆角区域实心填充问题。
  - 绘制前先合并处理队列中的 Wayland 输入事件，快速打字不再积压冗余重绘。
- 版本号更新为 0.2.1。

## [0.2.0] - 2026-12-26

### Changed
- 登录界面全面中文化：无论配置文件中的 language 设置为何值，界面都显示简体中文。内置会话显示为「AZRNOS 桌面」（即使已安装的配置仍写着 AZRNOS Desktop），会话文件中的 Name[zh_CN] 会优先显示。
- 常见的英文 PAM 提示和错误（如 Password:、Login incorrect、authentication failed）在界面上显示为中文。
- 电源按钮文字为「休眠」「重启」「关机」，确认提示改为「再次点击或按回车确认」。保留电源按钮距屏幕右侧和底部至少 32px 的边距。
- 视觉更新：登录卡片圆角 20px，柔和分层阴影；密码框获得焦点时显示清晰的电蓝色（#0066FF）描边和柔和外光；登录成功提示使用翠绿色（#10B981）；会话切换器和电源按钮为胶囊形；登录按钮为电蓝色胶囊。
- 版本号更新为 0.2.0。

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
