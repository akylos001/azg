# AZG 架构

## 定位

AZG 是 AZRNOS Desktop 三个独立项目（AZC / AZS / AZG）之一，负责登录界面。

```text
greetd ──启动──> AZC --greeter ──启动──> AZG
                                          │
                         greetd Unix Socket IPC (GREETD_SOCK)
                                          │
                                     greetd (PAM 认证)
                                          │ 认证成功并 start_session
                              AZC --session ──> AZS
```

AZG 不调用 PAM、不以 root 运行、不接管显示设备。

## 模块

| 模块 | 文件 | 职责 |
|---|---|---|
| CLI | `src/main.zig` | 参数解析、`--check`、`--mock-greetd`、启动 UI |
| 系统封装 | `src/sys.zig` | libc socket / poll / 信号等薄封装 |
| 配置 | `src/config/config.zig` | `key = value` 配置解析，严格拒绝未知键 |
| 用户 | `src/user/user.zig` | `/etc/passwd` 解析与登录用户过滤、用户名校验 |
| 会话 | `src/session/session.zig` | `.desktop` 解析、Exec 分词、内置 AZRNOS Desktop |
| greetd 协议 | `src/greetd/protocol.zig` | 本机字节序 u32 长度前缀 + JSON 编解码 |
| greetd 客户端 | `src/greetd/client.zig` | Unix Socket 连接、请求/响应、会话状态跟踪 |
| 密码缓冲 | `src/greetd/secret.zig` | 固定大小缓冲区，`secureZero` 清零 |
| 认证流程 | `src/greetd/auth.zig` | 状态机、info/error 消息自动应答、失败退避 |
| mock greetd | `src/greetd/mock.zig` | 进程内 mock 服务，用于 `--mock-greetd` 和集成测试 |
| 电源 | `src/power/power.zig` | libdbus 调用 logind Manager |
| Wayland | `src/ui/wl.zig`, `src/ui/wl_shim.c` | 注册全局对象、shm 双缓冲、xdg-shell / layer-shell、键盘、指针 |
| 画布 | `src/ui/canvas.zig`, `src/ui/text_shim.c` | 软件绘制、FreeType/Fontconfig 文本、点阵回退 |
| 界面 | `src/ui/app.zig` | 登录界面布局、输入处理、事件循环 |

## Wayland 协议

- `wl_compositor`、`wl_shm`、`wl_seat`（`wl_keyboard`、`wl_pointer`）
- `zwlr_layer_shell_v1`：overlay 层，四边锚定，独占键盘（优先）
- `xdg_wm_base`：全屏 toplevel（回退）

协议 XML 位于 `protocols/`，由 `build.zig` 调用 `wayland-scanner` 生成。
C 内联函数通过 `src/ui/wl_shim.c` 暴露给 Zig（Zig 0.17 不再提供 `@cImport`）。

## greetd 认证流程

```text
create_session(username)
  -> auth_message(secret|visible)  -> post_auth_message_response(response)
  -> auth_message(info|error)      -> post_auth_message_response(null)   (自动确认)
  -> success                       -> start_session(cmd, env)
  -> error(auth_error)             -> 会话已被 greetd 终止，显示错误，退避后可重试
取消 / 退出 / 出错                 -> cancel_session（若会话仍打开）
```

会话命令以 argv 数组传给 greetd，不经过 shell。

## 外部依赖

`libwayland-client`、`libxkbcommon`、`libfreetype`、`libfontconfig`、`libdbus-1`、libc。
