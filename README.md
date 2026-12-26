# AZG — AZRNOS Greeter

AZG 是 AZRNOS 原生登录界面（Greeter），使用 Zig 编写，作为**低权限** Wayland 客户端运行在
`AZC --greeter`（或早期验证用的 Cage / Weston）之上，通过 `greetd` 的 Unix Socket IPC
（`GREETD_SOCK`）完成认证与会话启动。

AZG **不直接调用 PAM**、**不以 root 运行**、**不保存密码**；PAM 认证和用户会话拉起全部由 `greetd` 负责。

本仓库完全独立、自包含，不依赖任何 AZ-UI / AZ-Common 等公共仓库。

## 功能

- 登录界面：用户头像（首字母）、用户选择（`<` `>`）、密码框 + 显示/隐藏切换、会话选择、登录按钮、状态/错误提示条
- `greetd` IPC 客户端：`create_session` / `post_auth_message_response` / `start_session` / `cancel_session`，
  处理 `success` / `error` / `auth_message`（`visible` / `secret` / `info` / `error`）
- 用户发现：解析 `/etc/passwd`，仅列出 UID ≥ 1000 且 < 65534、且 shell 不是 nologin/false 的用户
- 会话发现：解析 `/usr/share/wayland-sessions/*.desktop`（及 `/usr/local/share/wayland-sessions`），
  默认加入内置 `AZRNOS Desktop`（`azc --session --exec azs`）
- 电源操作：挂起 / 重启 / 关机，通过 `systemd-logind` D-Bus（`org.freedesktop.login1.Manager`），需二次点击确认
- 安全：密码缓冲区用 `std.crypto.secureZero` 清零；发送密码的协议帧发送后立即清零；日志不输出密码；
  连续失败指数退避；退出/异常时取消未完成的认证会话；严格校验用户名与会话命令
- 渲染：`wl_shm` 软件渲染 + FreeType/Fontconfig 文本（含中文字体回退），FreeType 不可用时使用内置点阵字体
- 窗口：优先使用 `wlr-layer-shell`（overlay 层、独占键盘），否则使用 `xdg-shell` 全屏窗口

## 命令行

```text
azg [OPTIONS]
  -h, --help            显示帮助
  -V, --version         显示版本
  -c, --config <path>   指定配置文件
      --check           检查用户、会话、配置和 greetd 套接字状态（不需要显示器）
      --mock-greetd     测试模式：若未设置 GREETD_SOCK，则启动内置 mock greetd（密码 azrnos）
      --exit-after <s>  若干秒后自动退出界面（测试用）
```

环境变量：`GREETD_SOCK`、`WAYLAND_DISPLAY`、`AZG_EXIT_AFTER`、`AZG_DUMP_PPM`（把首帧导出为 PPM，测试用）。

## 构建依赖

- Zig 0.17.1
- `wayland-scanner`、`wayland-client`、`xkbcommon`、`freetype2`、`fontconfig`、`dbus`（libdbus）

协议 XML 已随仓库放在 `protocols/`，构建不需要联网。

### Arch Linux 安装依赖

```bash
sudo pacman -S --needed zig wayland wayland-protocols libxkbcommon freetype2 fontconfig dbus \
    greetd cage weston noto-fonts ttf-noto-sans-cjk
```

## 构建与测试

```bash
zig build -Doptimize=ReleaseSafe
./zig-out/bin/azg --version
./zig-out/bin/azg --check
zig build test
zig fmt --check .
```

安装到系统：

```bash
sudo zig build -Doptimize=ReleaseSafe --prefix /usr
```

## 在 Arch Linux 上测试

### 1. 无显示检查

```bash
./zig-out/bin/azg --check
```

### 2. 在现有 Wayland 桌面里用 mock greetd 预览界面（不需要 greetd）

在已运行的 Wayland 会话（Niri、Weston 等）终端中：

```bash
./zig-out/bin/azg --mock-greetd
```

输入密码 `azrnos` 并回车即可看到“登录成功”；输入其他密码会提示失败并可重试。

也可以嵌套启动：

```bash
weston &
# 在新开的 Weston 窗口里的终端运行：
./zig-out/bin/azg --mock-greetd
```

键盘：直接输入密码，`Enter` 登录，`Tab` 切换焦点，`←/→` 切换用户或会话，`Esc` 取消认证，`F5` 显示/隐藏密码。

### 3. 用 greetd + Cage（或 Weston）做真实登录测试

> 建议先在 TTY 或虚拟机中测试，避免影响当前桌面会话。

1. 安装 AZG：

   ```bash
   sudo install -Dm755 zig-out/bin/azg /usr/local/bin/azg
   sudo install -Dm644 packaging/azg.conf.example /etc/azg/azg.conf
   ```

2. 备份并编辑 `/etc/greetd/config.toml`：

   ```toml
   [terminal]
   vt = 1

   [default_session]
   # Cage 作为 greeter 合成器（kiosk，全屏运行一个客户端）
   command = "cage -s -- /usr/local/bin/azg"
   user = "greeter"
   ```

   使用 Weston 作为 greeter 合成器时：

   ```toml
   [default_session]
   command = "weston --shell=kiosk-shell.so -- /usr/local/bin/azg"
   user = "greeter"
   ```

   AZC 可用后：

   ```toml
   [default_session]
   command = "azc --greeter -- /usr/local/bin/azg"
   user = "greeter"
   ```

3. 启动 greetd：

   ```bash
   sudo systemctl enable --now greetd
   # 或在空闲 TTY 上手动运行：
   sudo greetd
   ```

4. 验收：
   - 界面列出系统用户（UID ≥ 1000）
   - 正确密码 → 认证通过 → 启动所选会话（默认 `AZRNOS Desktop` = `azc --session --exec azs`）
   - 错误密码 → 显示错误，可重试；连续失败会出现等待倒计时
   - `Esc` 取消当前认证
   - 切换会话后登录进入对应会话
   - 挂起 / 重启 / 关机按钮（需再次点击确认）

5. 查看日志：

   ```bash
   journalctl -u greetd -b
   ```

### 电源按钮权限

greeter 用户通常处于非活动会话，logind 的电源操作由 polkit 授权。若提示被拒绝，可添加
`/etc/polkit-1/rules.d/10-azg-power.rules`：

```javascript
polkit.addRule(function(action, subject) {
    if (subject.user == "greeter" &&
        (action.id == "org.freedesktop.login1.power-off" ||
         action.id == "org.freedesktop.login1.reboot" ||
         action.id == "org.freedesktop.login1.suspend")) {
        return polkit.Result.YES;
    }
});
```

## 配置

默认读取 `/etc/azg/azg.conf`（或 `/etc/azg/config`），`--config <path>` 可指定。格式为 `key = value`：

| 键 | 默认值 | 说明 |
|---|---|---|
| `passwd_path` | `/etc/passwd` | 用户数据库 |
| `sessions_dirs` | `/usr/local/share/wayland-sessions:/usr/share/wayland-sessions` | 会话目录（冒号分隔） |
| `include_azrnos_session` | `true` | 是否加入内置 AZRNOS Desktop |
| `azrnos_session_name` | `AZRNOS Desktop` | 内置会话名称 |
| `azrnos_session_exec` | `azc --session --exec azs` | 内置会话命令 |
| `default_user` | 空 | 默认选中的用户 |
| `min_uid` | `1000` | 最小 UID |
| `use_layer_shell` | `true` | 优先使用 wlr-layer-shell |
| `backoff_base_ms` | `1000` | 失败退避基准 |
| `backoff_max_ms` | `30000` | 失败退避上限 |
| `language` | `en` | `en` 或 `zh` |

配置文件中不允许出现密码类字段（未知键会报错）。

## 目录结构

```text
azg/
├── README.md
├── CHANGELOG.md
├── build.zig / build.zig.zon
├── protocols/          # xdg-shell.xml, wlr-layer-shell-unstable-v1.xml
├── docs/               # ARCHITECTURE.md, SECURITY.md, TESTING.md
├── src/
│   ├── main.zig
│   ├── sys.zig
│   ├── ui/             # Wayland 客户端、画布/字体、登录界面
│   ├── greetd/         # greetd IPC 协议、客户端、认证流程、mock 服务
│   ├── session/
│   ├── power/
│   ├── user/
│   └── config/
├── tests/
│   ├── unit/
│   ├── security/
│   └── integration/
└── packaging/
    └── arch/PKGBUILD
```

## 许可证

AZG 源码 © Akylos。`protocols/` 中的 XML 保留其原始版权与许可声明。
