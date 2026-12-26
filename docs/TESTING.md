# AZG 测试

## 自动化测试

```bash
zig build test
```

| 目录 | 等级 | 内容 |
|---|---|---|
| `src/**` 内联测试 | L1 | passwd 解析、Exec/desktop 解析、配置、协议编解码、密码清零、退避、画布 |
| `tests/unit/` | L1 | 从磁盘读取 passwd 文件、扫描 wayland-sessions 目录、加载配置文件 |
| `tests/security/` | L7 | 密码清零、退格清零、恶意用户名、非法会话命令、畸形响应、超长帧、退避上限 |
| `tests/integration/` | L2 | 真实 Unix Socket 上的 mock greetd：成功登录、错误密码 + 重试、取消、限速、原始帧 |

集成测试流程：

```text
create_session -> auth_message(secret) -> post_auth_message_response -> success -> start_session -> success
```

并覆盖错误密码失败、再次 `create_session` 重试成功、`cancel_session`，以及关闭连接时自动取消未完成会话。

## 手动测试

```bash
zig build -Doptimize=ReleaseSafe
./zig-out/bin/azg --version
./zig-out/bin/azg --check
./zig-out/bin/azg --mock-greetd --check
```

界面测试（在 Wayland 会话中）：

```bash
./zig-out/bin/azg --mock-greetd
AZG_DUMP_PPM=/tmp/azg.ppm ./zig-out/bin/azg --mock-greetd --exit-after 2   # 导出首帧
```

无头 Weston：

```bash
mkdir -p /tmp/rt && chmod 700 /tmp/rt
XDG_RUNTIME_DIR=/tmp/rt weston --backend=headless --socket=azg-wl &
XDG_RUNTIME_DIR=/tmp/rt WAYLAND_DISPLAY=azg-wl ./zig-out/bin/azg --mock-greetd
```

真实 greetd 测试见 README “用 greetd + Cage（或 Weston）做真实登录测试”。

## 本次构建环境记录

- 系统：Debian 13 x86_64
- Zig：0.17.1
- 界面验证：Weston 14.0.2 headless 后端，xdg-shell 全屏，1280×800，首帧导出检查通过
