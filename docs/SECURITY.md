# AZG 安全说明

对应规范 V1.1 第 5.2 节安全要求。

## 1. 密码不落盘、不入日志

- 密码只保存在 `Secret` 固定缓冲区（`src/greetd/secret.zig`）中。
- 提交后 `AuthFlow.answer` 立即用 `std.crypto.secureZero` 清空；退格删除的字节也会清零。
- 编码后的 `post_auth_message_response` 帧在发送后立即 `secureZero`，然后释放。
- AZG 的任何日志都不打印输入内容；配置文件不接受密码类键。
- 建议系统关闭 greeter 进程的 core dump（greetd 默认以专用用户运行，可配合 `LimitCORE=0`）。

## 2. 低权限运行

- UI 以 root（euid 0）启动时直接拒绝运行。
- 认证由 greetd 完成，AZG 不链接 libpam。
- 电源操作通过 logind D-Bus，由 logind/polkit 决定是否允许。

## 3. 输入校验

- 用户名必须匹配 `[A-Za-z_][A-Za-z0-9_.-]*`，长度 ≤ 32，且必须来自发现的用户列表。
- 会话命令只能来自发现的 `.desktop` 条目或配置中的内置会话，且拒绝控制字符。
- 会话以 argv 传递，不经过 shell，避免命令注入。
- greetd 响应严格解析：非法 JSON、未知类型、未知 auth_message_type、超长帧（> 64 KiB）或空帧都会被拒绝。

## 4. 失败重试限制

- 第 1 次失败不延迟；之后按 `backoff_base_ms` 指数增长，上限 `backoff_max_ms`。
- 退避期间提交登录会提示剩余等待秒数，不会向 greetd 发送请求。

## 5. 会话清理

- `Client` 跟踪是否有未结束的认证会话。
- 取消、切换用户、UI 退出（包括 SIGINT/SIGTERM）和错误路径都会发送 `cancel_session` 并关闭套接字。

## 已知限制

- 内存未调用 `mlock`，极端情况下密码页可能被换出；后续可加入 `mlock`。
- 电源按钮的授权取决于 polkit 规则，见 README。
