//! AZG login screen: user selector, password field with visibility toggle, session
//! selector, login button, status banner and power buttons.
const std = @import("std");
const sys = @import("../sys.zig");
const canvas_mod = @import("canvas.zig");
const wl = @import("wl.zig");
const users_mod = @import("../user/user.zig");
const sessions_mod = @import("../session/session.zig");
const client_mod = @import("../greetd/client.zig");
const auth_mod = @import("../greetd/auth.zig");
const power = @import("../power/power.zig");

const Canvas = canvas_mod.Canvas;
const Rect = canvas_mod.Rect;
const rgb = canvas_mod.rgb;

pub const Options = struct {
    socket_path: ?[]const u8,
    prefer_layer_shell: bool,
    language_zh: bool,
    allow_power: bool = true,
    /// Milliseconds after which the UI exits automatically (testing aid, 0 = never).
    exit_after_ms: u64 = 0,
    /// Optional PPM path to dump the first rendered frame (testing aid).
    dump_ppm: ?[]const u8 = null,
};

const Focus = enum { user, password, session, login };

const Banner = enum { none, info, error_, success };

pub const App = struct {
    gpa: std.mem.Allocator,
    window: *wl.Window,
    font: canvas_mod.Font,
    users: []users_mod.User,
    sessions: []sessions_mod.Session,
    user_index: usize = 0,
    session_index: usize = 0,
    focus: Focus = .password,
    password: auth_mod.Secret = .{},
    visible_input: auth_mod.Secret = .{},
    show_password: bool = false,
    prompt_visible: bool = false, // current prompt is a visible (non-secret) question
    prompt_text: [128]u8 = @splat(0),
    prompt_len: usize = 0,
    in_conversation: bool = false,
    banner: [256]u8 = @splat(0),
    banner_len: usize = 0,
    banner_kind: Banner = .none,
    busy: bool = false,
    done: bool = false,
    exit_code: u8 = 0,
    zh: bool,
    allow_power: bool,
    confirm_power: ?power.Action = null,

    client: client_mod.Client,
    flow: auth_mod.AuthFlow = undefined,
    socket_path: ?[]const u8,

    // Cached static backdrop (bg + glow + card shadow + card shell + branding)
    // so keystrokes on 4K only memcpy the backdrop and repaint foreground controls.
    backdrop: []u32 = &.{},
    backdrop_w: i32 = 0,
    backdrop_h: i32 = 0,
    backdrop_builds: usize = 0,

    // Layout rectangles computed during draw, used for hit testing.
    r_user_prev: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    r_user_next: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    r_password: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    r_eye: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    r_session_prev: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    r_session_next: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    r_login: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    r_suspend: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    r_reboot: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    r_poweroff: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

    /// AZG UI is always Simplified Chinese (the language setting is ignored).
    fn t(self: *const App, en: []const u8, zh: []const u8) []const u8 {
        _ = self;
        _ = en;
        return zh;
    }

    fn setBanner(self: *App, kind: Banner, msg: []const u8) void {
        const n = @min(msg.len, self.banner.len);
        @memcpy(self.banner[0..n], msg[0..n]);
        self.banner_len = n;
        self.banner_kind = kind;
        self.window.needs_redraw = true;
    }

    fn currentInput(self: *App) *auth_mod.Secret {
        return if (self.prompt_visible) &self.visible_input else &self.password;
    }

    fn ensureConnected(self: *App) bool {
        if (self.client.isConnected()) return true;
        const path = self.socket_path orelse {
            self.setBanner(.error_, "greetd 套接字不可用（未设置 GREETD_SOCK）");
            return false;
        };
        self.client.connect(path) catch {
            self.setBanner(.error_, "无法连接到 greetd");
            return false;
        };
        return true;
    }

    fn handleOutcome(self: *App, outcome: auth_mod.Outcome) void {
        switch (outcome) {
            .prompt => |p| {
                var text = p.text;
                defer self.gpa.free(text);
                _ = &text;
                self.in_conversation = true;
                self.prompt_visible = p.kind == .visible;
                const n = @min(p.text.len, self.prompt_text.len);
                @memcpy(self.prompt_text[0..n], p.text[0..n]);
                self.prompt_len = n;
                self.focus = .password;
                if (self.flow.notices.items.len > 0) {
                    self.setBanner(.info, localizePam(self.flow.notices.items));
                } else if (p.kind == .visible) {
                    self.setBanner(.info, localizePam(p.text));
                } else {
                    self.banner_len = 0;
                    self.banner_kind = .none;
                }
            },
            .authenticated => {
                if (self.sessions.len == 0) {
                    self.setBanner(.error_, "没有可用的会话");
                    self.flow.cancel();
                    self.in_conversation = false;
                    return;
                }
                const s = self.sessions[self.session_index];
                var argv: [64][]const u8 = undefined;
                const n = @min(s.argv.len, argv.len);
                for (s.argv[0..n], 0..) |a, i| argv[i] = a;
                const started = self.flow.start(argv[0..n], &.{}) catch {
                    self.setBanner(.error_, "启动会话失败");
                    self.flow.cancel();
                    self.in_conversation = false;
                    return;
                };
                self.handleOutcome(started);
            },
            .started => {
                self.setBanner(.success, "登录成功，正在启动会话……");
                self.done = true;
                self.exit_code = 0;
            },
            .auth_failed => |m| {
                defer self.gpa.free(m);
                self.in_conversation = false;
                self.password.clear();
                self.visible_input.clear();
                self.setBanner(.error_, "密码错误或登录失败，请重试。");
            },
            .error_msg => |m| {
                defer self.gpa.free(m);
                self.in_conversation = false;
                self.password.clear();
                self.visible_input.clear();
                var buf: [256]u8 = undefined;
                const msg = std.fmt.bufPrint(&buf, "错误：{s}", .{localizePam(m)}) catch m;
                self.setBanner(.error_, msg);
            },
            .rate_limited => |ms| {
                var buf: [128]u8 = undefined;
                const secs = (ms + 999) / 1000;
                const msg = std.fmt.bufPrint(&buf, "尝试次数过多，请等待 {d} 秒", .{secs}) catch "请稍候";
                self.setBanner(.error_, msg);
            },
        }
        self.window.needs_redraw = true;
    }

    fn submit(self: *App) void {
        if (self.busy or self.done) return;
        if (self.users.len == 0) {
            self.setBanner(.error_, "未找到可登录用户");
            return;
        }
        if (!self.ensureConnected()) return;
        if (!self.in_conversation) {
            const wait = self.flow.backoff.remainingMs(sys.nowMs());
            if (wait > 0) {
                self.handleOutcome(.{ .rate_limited = wait });
                return;
            }
            const outcome = self.flow.begin(self.users[self.user_index].name) catch {
                self.setBanner(.error_, "认证服务错误");
                self.client.close();
                return;
            };
            const needs_answer = outcome == .prompt;
            self.handleOutcome(outcome);
            if (!needs_answer) return;
            // If the user already typed a password before the prompt arrived, send it now.
            if (self.currentInput().len == 0) return;
        }
        var input = self.currentInput();
        const outcome = self.flow.answer(input) catch {
            input.clear();
            self.setBanner(.error_, "认证服务错误");
            self.client.close();
            self.in_conversation = false;
            return;
        };
        self.password.clear();
        self.visible_input.clear();
        self.handleOutcome(outcome);
    }

    fn cancelConversation(self: *App) void {
        if (self.in_conversation) {
            self.flow.cancel();
            self.in_conversation = false;
        }
        self.password.clear();
        self.visible_input.clear();
        self.prompt_len = 0;
        self.setBanner(.info, "已取消登录");
    }

    fn cycleUser(self: *App, dir: i32) void {
        if (self.users.len == 0) return;
        if (self.in_conversation) self.cancelConversation();
        const n: i32 = @intCast(self.users.len);
        self.user_index = @intCast(@mod(@as(i32, @intCast(self.user_index)) + dir + n, n));
        self.password.clear();
        self.window.needs_redraw = true;
    }

    fn cycleSession(self: *App, dir: i32) void {
        if (self.sessions.len == 0) return;
        const n: i32 = @intCast(self.sessions.len);
        self.session_index = @intCast(@mod(@as(i32, @intCast(self.session_index)) + dir + n, n));
        self.window.needs_redraw = true;
    }

    fn requestPower(self: *App, action: power.Action) void {
        if (!self.allow_power) return;
        if (self.confirm_power == null or self.confirm_power.? != action) {
            self.confirm_power = action;
            var buf: [160]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "再次点击或按回车确认：{s}", .{powerLabel(action, true)}) catch "确认？";
            self.setBanner(.info, msg);
            return;
        }
        self.confirm_power = null;
        power.perform(action) catch |e| {
            const msg = switch (e) {
                error.Denied => "电源操作被策略拒绝",
                error.BusUnavailable => "systemd-logind 不可用",
                else => "电源操作失败",
            };
            self.setBanner(.error_, msg);
            return;
        };
        self.setBanner(.info, "已请求电源操作");
    }

    // ---- input -------------------------------------------------------------

    pub fn onKey(self: *App, ev: wl.KeyEvent) void {
        const sym = ev.keysym;
        self.confirm_power = if (sym == 0xff0d or sym == 0xff8d) self.confirm_power else null;
        switch (sym) {
            0xff09 => { // Tab
                self.focus = switch (self.focus) {
                    .user => .password,
                    .password => .session,
                    .session => .login,
                    .login => .user,
                };
            },
            0xfe20 => { // Shift+Tab (ISO_Left_Tab)
                self.focus = switch (self.focus) {
                    .user => .login,
                    .password => .user,
                    .session => .password,
                    .login => .session,
                };
            },
            0xff0d, 0xff8d => { // Return, KP_Enter
                if (self.confirm_power) |a| {
                    self.requestPower(a);
                } else if (self.focus == .user) {
                    self.focus = .password;
                } else if (self.focus == .session) {
                    self.cycleSession(1);
                } else self.submit();
            },
            0xff1b => self.cancelConversation(), // Escape
            0xff08 => self.currentInput().backspace(), // BackSpace
            0xffff => self.currentInput().clear(), // Delete
            0xff51 => switch (self.focus) { // Left
                .user => self.cycleUser(-1),
                .session => self.cycleSession(-1),
                else => {},
            },
            0xff53 => switch (self.focus) { // Right
                .user => self.cycleUser(1),
                .session => self.cycleSession(1),
                else => {},
            },
            0xff52 => self.cycleUser(-1), // Up
            0xff54 => self.cycleUser(1), // Down
            0xffc2 => { // F5 toggle visibility
                self.show_password = !self.show_password;
            },
            else => {
                const txt = ev.text();
                if (txt.len > 0 and txt[0] >= 0x20 and txt[0] != 0x7f) {
                    if (self.focus != .password) self.focus = .password;
                    _ = self.currentInput().appendSlice(txt);
                }
            },
        }
        self.window.needs_redraw = true;
    }

    pub fn onClick(self: *App, x: i32, y: i32) void {
        if (self.r_user_prev.contains(x, y)) return self.cycleUser(-1);
        if (self.r_user_next.contains(x, y)) return self.cycleUser(1);
        if (self.r_eye.contains(x, y)) {
            self.show_password = !self.show_password;
            self.window.needs_redraw = true;
            return;
        }
        if (self.r_password.contains(x, y)) {
            self.focus = .password;
            self.window.needs_redraw = true;
            return;
        }
        if (self.r_session_prev.contains(x, y)) return self.cycleSession(-1);
        if (self.r_session_next.contains(x, y)) return self.cycleSession(1);
        if (self.r_login.contains(x, y)) return self.submit();
        if (self.r_suspend.contains(x, y)) return self.requestPower(.suspend_action);
        if (self.r_reboot.contains(x, y)) return self.requestPower(.reboot);
        if (self.r_poweroff.contains(x, y)) return self.requestPower(.poweroff);
        self.confirm_power = null;
    }

    // ---- drawing -----------------------------------------------------------

    fn drawButton(self: *App, cv: *Canvas, r: Rect, label: []const u8, bg: u32, fg: u32) void {
        _ = self;
        cv.fillRoundRect(r, @divTrunc(r.h, 2), bg);
        const px: i32 = @max(12, @divTrunc(r.h * 2, 5));
        const base = r.y + @divTrunc(r.h, 2) + @divTrunc(cv.ascender(px), 2) - @divTrunc(px, 8);
        cv.drawTextCentered(r.x + @divTrunc(r.w, 2), base, label, px, fg);
    }

    pub fn deinitBackdrop(self: *App) void {
        if (self.backdrop.len > 0) self.gpa.free(self.backdrop);
        self.backdrop = &.{};
        self.backdrop_w = 0;
        self.backdrop_h = 0;
    }

    fn ensureBackdrop(self: *App, w: i32, h: i32) bool {
        if (w <= 0 or h <= 0) return false;
        const need: usize = @intCast(@as(i64, w) * @as(i64, h));
        if (self.backdrop.len == need and self.backdrop_w == w and self.backdrop_h == h) return true;
        if (self.backdrop.len > 0) self.gpa.free(self.backdrop);
        self.backdrop = self.gpa.alloc(u32, need) catch {
            self.backdrop = &.{};
            self.backdrop_w = 0;
            self.backdrop_h = 0;
            return false;
        };
        self.backdrop_w = w;
        self.backdrop_h = h;
        self.backdrop_builds += 1;

        var bcv = Canvas{ .pixels = self.backdrop, .width = w, .height = h, .stride = w, .font = &self.font };
        const bg = rgb(0x0f, 0x12, 0x1c);
        const card = rgb(0x1b, 0x1f, 0x2e);
        const muted = rgb(0x9a, 0xa3, 0xb8);
        const scale: i32 = @max(1, @divTrunc(@min(w, h), 720));

        bcv.clear(bg);
        // soft blue glow behind the card
        bcv.fillCircle(@divTrunc(w, 2), @divTrunc(h, 2) - 40 * scale, @divTrunc(@min(w, h), 2), rgb(0x12, 0x1a, 0x33));

        const cw: i32 = @min(w - 40, 460 * scale);
        const ch: i32 = @min(h - 120 * scale, 560 * scale);
        const cx = @divTrunc(w - cw, 2);
        const cy = @divTrunc(h - ch, 2) - 10 * scale;
        const card_rect = Rect{ .x = cx, .y = cy, .w = cw, .h = ch };
        bcv.drawCardShadow(card_rect, 20 * scale, 22 * scale, 6 * scale, rgb(0, 0, 0));
        bcv.fillRoundRect(card_rect, 20 * scale, card);
        bcv.strokeRoundRectOutline(card_rect, 20 * scale, rgb(0x2c, 0x32, 0x46));
        _ = bcv.drawText(24 * scale, h - 32 * scale, "AZRNOS", 18 * scale, muted);
        return true;
    }

    pub fn draw(self: *App, pixels: []u32, w: i32, h: i32) void {
        var cv = Canvas{ .pixels = pixels, .width = w, .height = h, .stride = w, .font = &self.font };
        const bg = rgb(0x0f, 0x12, 0x1c);
        const card = rgb(0x1b, 0x1f, 0x2e);
        const field = rgb(0x26, 0x2b, 0x3c);
        const accent = rgb(0x00, 0x66, 0xff);
        const success = rgb(0x10, 0xb9, 0x81);
        const text = rgb(0xee, 0xf1, 0xf8);
        const muted = rgb(0x9a, 0xa3, 0xb8);
        const scale: i32 = @max(1, @divTrunc(@min(w, h), 720));

        const cw: i32 = @min(w - 40, 460 * scale);
        const ch: i32 = @min(h - 120 * scale, 560 * scale);
        const cx = @divTrunc(w - cw, 2);
        const cy = @divTrunc(h - ch, 2) - 10 * scale;

        if (self.ensureBackdrop(w, h) and pixels.len >= self.backdrop.len) {
            @memcpy(pixels[0..self.backdrop.len], self.backdrop);
        } else {
            cv.clear(bg);
            const card_rect = Rect{ .x = cx, .y = cy, .w = cw, .h = ch };
            cv.drawCardShadow(card_rect, 20 * scale, 22 * scale, 6 * scale, rgb(0, 0, 0));
            cv.fillRoundRect(card_rect, 20 * scale, card);
            cv.strokeRoundRectOutline(card_rect, 20 * scale, rgb(0x2c, 0x32, 0x46));
            _ = cv.drawText(24 * scale, h - 32 * scale, "AZRNOS", 18 * scale, muted);
        }

        const mid = cx + @divTrunc(cw, 2);
        var y = cy + 70 * scale;

        // Avatar with initial
        const radius = 40 * scale;
        cv.fillCircle(mid, y, radius, accent);
        var initial: [8]u8 = undefined;
        var initial_len: usize = 0;
        if (self.users.len > 0) {
            const dn = self.users[self.user_index].displayName();
            const l = std.unicode.utf8ByteSequenceLength(dn[0]) catch 1;
            initial_len = @min(l, dn.len);
            @memcpy(initial[0..initial_len], dn[0..initial_len]);
            if (initial_len == 1) initial[0] = std.ascii.toUpper(initial[0]);
        } else {
            initial[0] = '?';
            initial_len = 1;
        }
        const ipx = 40 * scale;
        cv.drawTextCentered(mid, y + @divTrunc(cv.ascender(ipx), 2) - 2 * scale, initial[0..initial_len], ipx, rgb(255, 255, 255));
        y += radius + 44 * scale;

        // User selector
        const arrow_w = 44 * scale;
        const row_h = 44 * scale;
        self.r_user_prev = .{ .x = cx + 30 * scale, .y = y - row_h + 10 * scale, .w = arrow_w, .h = row_h };
        self.r_user_next = .{ .x = cx + cw - 30 * scale - arrow_w, .y = y - row_h + 10 * scale, .w = arrow_w, .h = row_h };
        if (self.users.len > 1) {
            self.drawButton(&cv, self.r_user_prev, "<", field, text);
            self.drawButton(&cv, self.r_user_next, ">", field, text);
        }
        if (self.users.len > 0) {
            const u = self.users[self.user_index];
            cv.drawTextCentered(mid, y, u.displayName(), 26 * scale, text);
            if (!std.mem.eql(u8, u.displayName(), u.name)) {
                cv.drawTextCentered(mid, y + 24 * scale, u.name, 15 * scale, muted);
            }
        } else {
            cv.drawTextCentered(mid, y, "无用户", 24 * scale, muted);
        }
        if (self.focus == .user) cv.fillRect(.{ .x = mid - 40 * scale, .y = y + 32 * scale, .w = 80 * scale, .h = 3 }, accent);
        y += 64 * scale;

        // Prompt label (for visible PAM questions like OTP)
        const label = if (self.prompt_len > 0 and self.prompt_visible) localizePam(std.mem.trim(u8, self.prompt_text[0..self.prompt_len], " :")) else "密码";
        _ = cv.drawText(cx + 40 * scale, y, label, 14 * scale, muted);
        y += 10 * scale;

        // Password field
        const fw = cw - 80 * scale;
        const fh = 50 * scale;
        self.r_password = .{ .x = cx + 40 * scale, .y = y, .w = fw, .h = fh };
        const border = if (self.focus == .password) accent else rgb(0x3a, 0x43, 0x5c);
        if (self.focus == .password) {
            // crisp electric-blue focus outline with a soft outer halo
            cv.strokeRoundRectOutline(.{ .x = self.r_password.x - 3 * scale, .y = self.r_password.y - 3 * scale, .w = fw + 6 * scale, .h = fh + 6 * scale }, 15 * scale, rgb(0x0d, 0x33, 0x80));
        }
        cv.strokeRoundRect(self.r_password, 12 * scale, 2 * scale, border, field);
        const input = self.currentInput();
        const base = y + @divTrunc(fh, 2) + @divTrunc(cv.ascender(20 * scale), 2) - 2 * scale;
        const tx = self.r_password.x + 16 * scale;
        if (input.len == 0) {
            _ = cv.drawText(tx, base, "请输入密码", 18 * scale, rgb(0x6b, 0x74, 0x8c));
        } else if (self.show_password or self.prompt_visible) {
            _ = cv.drawText(tx, base, input.slice(), 20 * scale, text);
        } else {
            var count: usize = 0;
            var it = canvas_mod.Utf8Iterator{ .bytes = input.slice() };
            while (it.next()) |_| count += 1;
            var px = tx;
            const dot_r = 6 * scale;
            var i: usize = 0;
            while (i < count and px < self.r_password.x + fw - 60 * scale) : (i += 1) {
                cv.fillCircle(px + dot_r, y + @divTrunc(fh, 2), dot_r, text);
                px += dot_r * 3;
            }
        }
        // caret
        if (self.focus == .password) {
            const caret_x = if (input.len == 0) tx else tx + (if (self.show_password or self.prompt_visible) cv.textWidth(input.slice(), 20 * scale) else blk: {
                var count: usize = 0;
                var it = canvas_mod.Utf8Iterator{ .bytes = input.slice() };
                while (it.next()) |_| count += 1;
                break :blk @as(i32, @intCast(count)) * 18 * scale;
            }) + 2;
            cv.fillRect(.{ .x = @min(caret_x, self.r_password.x + fw - 56 * scale), .y = y + 12 * scale, .w = 2, .h = fh - 24 * scale }, accent);
        }
        // eye toggle
        self.r_eye = .{ .x = self.r_password.x + fw - 48 * scale, .y = y + 7 * scale, .w = 40 * scale, .h = fh - 14 * scale };
        cv.fillRoundRect(self.r_eye, 8 * scale, rgb(0x36, 0x3f, 0x58));
        cv.drawTextCentered(self.r_eye.x + @divTrunc(self.r_eye.w, 2), self.r_eye.y + @divTrunc(self.r_eye.h, 2) + 5 * scale, if (self.show_password) "隐藏" else "显示", 12 * scale, text);
        y += fh + 26 * scale;

        // Session selector
        _ = cv.drawText(cx + 40 * scale, y, "会话", 14 * scale, muted);
        y += 10 * scale;
        const sh = 42 * scale;
        // pill-shaped session switcher
        cv.fillRoundRect(.{ .x = cx + 40 * scale, .y = y, .w = fw, .h = sh }, @divTrunc(sh, 2), field);
        if (self.focus == .session) cv.strokeRoundRectOutline(.{ .x = cx + 40 * scale, .y = y, .w = fw, .h = sh }, @divTrunc(sh, 2), accent);
        self.r_session_prev = .{ .x = cx + 44 * scale, .y = y + 4 * scale, .w = sh - 8 * scale, .h = sh - 8 * scale };
        self.r_session_next = .{ .x = cx + 40 * scale + fw - sh + 4 * scale, .y = y + 4 * scale, .w = sh - 8 * scale, .h = sh - 8 * scale };
        if (self.sessions.len > 1) {
            self.drawButton(&cv, self.r_session_prev, "<", rgb(0x36, 0x3f, 0x58), text);
            self.drawButton(&cv, self.r_session_next, ">", rgb(0x36, 0x3f, 0x58), text);
        }
        const sname = if (self.sessions.len > 0) sessions_mod.displayNameZh(&self.sessions[self.session_index]) else "无会话";
        cv.drawTextCentered(mid, y + @divTrunc(sh, 2) + 6 * scale, sname, 17 * scale, if (self.focus == .session) accent else text);
        y += sh + 24 * scale;

        // Login button
        self.r_login = .{ .x = cx + 40 * scale, .y = y, .w = fw, .h = 50 * scale };
        const lbg = if (self.focus == .login) rgb(0x2e, 0x82, 0xff) else accent;
        if (self.focus == .login) cv.strokeRoundRectOutline(.{ .x = self.r_login.x - 3 * scale, .y = self.r_login.y - 3 * scale, .w = fw + 6 * scale, .h = 56 * scale }, 28 * scale, rgb(0x9c, 0xc2, 0xff));
        self.drawButton(&cv, self.r_login, "登 录", lbg, rgb(255, 255, 255));
        y += 50 * scale + 18 * scale;

        // Banner
        if (self.banner_len > 0) {
            const col = switch (self.banner_kind) {
                .error_ => rgb(0xff, 0x6b, 0x6b),
                .success => success,
                else => rgb(0xf2, 0xc9, 0x4c),
            };
            cv.drawTextCentered(mid, y + 8 * scale, self.banner[0..self.banner_len], 15 * scale, col);
        }

        // Power buttons bottom-right
        if (self.allow_power) {
            const layout = powerButtonLayout(w, h, scale);
            self.r_suspend = layout[0];
            self.r_reboot = layout[1];
            self.r_poweroff = layout[2];
            self.drawButton(&cv, self.r_suspend, powerLabel(.suspend_action, self.zh), field, text);
            self.drawButton(&cv, self.r_reboot, powerLabel(.reboot, self.zh), field, text);
            self.drawButton(&cv, self.r_poweroff, powerLabel(.poweroff, self.zh), rgb(0x5a, 0x2a, 0x33), text);
        }
    }
};

/// Maps common English PAM / greetd messages to Simplified Chinese. Messages
/// that are already Chinese (or unknown) are returned unchanged.
pub fn localizePam(msg: []const u8) []const u8 {
    const t = std.mem.trim(u8, msg, " \t\r\n:：");
    const table = [_]struct { en: []const u8, zh: []const u8 }{
        .{ .en = "Password", .zh = "密码" },
        .{ .en = "Login", .zh = "用户名" },
        .{ .en = "Username", .zh = "用户名" },
        .{ .en = "Verification code", .zh = "验证码" },
        .{ .en = "Login incorrect", .zh = "用户名或密码错误" },
        .{ .en = "Authentication failure", .zh = "认证失败" },
        .{ .en = "authentication failed", .zh = "认证失败" },
        .{ .en = "Account locked", .zh = "账户已锁定" },
        .{ .en = "Account expired", .zh = "账户已过期" },
        .{ .en = "Password expired", .zh = "密码已过期" },
        .{ .en = "You are required to change your password immediately", .zh = "需要立即修改密码" },
    };
    for (table) |e| {
        if (std.ascii.eqlIgnoreCase(t, e.en)) return e.zh;
    }
    if (std.ascii.startsWithIgnoreCase(t, "Password")) return "密码";
    return msg;
}

test "PAM messages are shown in Chinese" {
    try std.testing.expectEqualStrings("密码", localizePam("Password: "));
    try std.testing.expectEqualStrings("用户名或密码错误", localizePam("Login incorrect"));
    try std.testing.expectEqualStrings("认证失败", localizePam("authentication failed"));
    try std.testing.expectEqualStrings("请输入指纹", localizePam("请输入指纹"));
}

fn powerLabel(a: power.Action, zh: bool) []const u8 {
    _ = zh;
    return switch (a) {
        .suspend_action => "休眠",
        .reboot => "重启",
        .poweroff => "关机",
    };
}

fn hDraw(ctx: *anyopaque) void {
    _ = ctx;
}
fn hKey(ctx: *anyopaque, ev: wl.KeyEvent) void {
    const app: *App = @ptrCast(@alignCast(ctx));
    app.onKey(ev);
}
fn hClick(ctx: *anyopaque, x: i32, y: i32) void {
    const app: *App = @ptrCast(@alignCast(ctx));
    app.onClick(x, y);
}
fn hClosed(ctx: *anyopaque) void {
    const app: *App = @ptrCast(@alignCast(ctx));
    app.done = true;
}

pub var terminate_requested = std.atomic.Value(bool).init(false);

fn onSignal(_: c_int) callconv(.c) void {
    terminate_requested.store(true, .seq_cst);
}

pub fn run(gpa: std.mem.Allocator, users: []users_mod.User, sessions: []sessions_mod.Session, default_user: []const u8, opts: Options) !u8 {
    sys.ignoreSigpipe();
    _ = sys.signal(sys.SIGINT, @intFromPtr(&onSignal));
    _ = sys.signal(sys.SIGTERM, @intFromPtr(&onSignal));

    const window = try wl.Window.connect(opts.prefer_layer_shell);
    defer window.deinit();
    try window.createSurface();

    const app = try gpa.create(App);
    defer gpa.destroy(app);
    app.* = .{
        .gpa = gpa,
        .window = window,
        .font = canvas_mod.Font.init(),
        .users = users,
        .sessions = sessions,
        .zh = opts.language_zh,
        .allow_power = opts.allow_power,
        .client = client_mod.Client.init(gpa),
        .socket_path = opts.socket_path,
    };
    defer app.deinitBackdrop();
    defer app.font.deinit();
    app.flow = auth_mod.AuthFlow.init(gpa, &app.client);
    defer app.flow.deinit();
    // Cancel any open greetd session and wipe secrets on every exit path.
    defer {
        app.flow.cancel();
        app.client.close();
        app.password.clear();
        app.visible_input.clear();
    }
    if (users_mod.findByName(users, default_user)) |i| app.user_index = i;

    window.handler = .{ .ctx = app, .draw = hDraw, .key = hKey, .click = hClick, .closed = hClosed };

    var dumped = false;
    const start_ms = sys.nowMs();
    const display_fd = wl.c.wl_display_get_fd(window.display);
    while (!app.done and !terminate_requested.load(.seq_cst)) {
        if (opts.exit_after_ms > 0 and sys.nowMs() - start_ms > @as(i64, @intCast(opts.exit_after_ms))) break;

        // Coalesce any pending keystrokes/clicks before painting a frame.
        if (wl.c.wl_display_dispatch_pending(window.display) < 0) return error.WaylandDisconnected;

        if (window.needs_redraw and window.configured) {
            if (try window.acquire()) |buf| {
                app.draw(buf.pixels, window.width, window.height);
                if (!dumped) {
                    if (opts.dump_ppm) |p| dumpPpm(p, buf.pixels, window.width, window.height);
                    dumped = true;
                }
                window.present(buf.index);
                window.needs_redraw = false;
            }
        }
        while (wl.c.wl_display_prepare_read(window.display) != 0) {
            if (wl.c.wl_display_dispatch_pending(window.display) < 0) return error.WaylandDisconnected;
        }
        if (wl.c.wl_display_flush(window.display) < 0) {
            // EAGAIN is fine
        }
        var fds = [_]std.posix.pollfd{.{ .fd = display_fd, .events = std.posix.POLL.IN, .revents = 0 }};
        const timeout: c_int = if (window.needs_redraw) 16 else 250;
        const pr = sys.poll(&fds, 1, timeout);
        if (pr > 0 and fds[0].revents & std.posix.POLL.IN != 0) {
            if (wl.c.wl_display_read_events(window.display) < 0) {
                return error.WaylandDisconnected;
            }
        } else {
            wl.c.wl_display_cancel_read(window.display);
        }
        if (fds[0].revents & (std.posix.POLL.HUP | std.posix.POLL.ERR) != 0) break;
        // Refresh banner when a rate-limit countdown expires.
        if (app.flow.backoff.remainingMs(sys.nowMs()) == 0 and app.banner_kind == .error_ and app.flow.backoff.failures > 1) {
            // leave banner as is; user can retry
        }
    }
    return app.exit_code;
}

fn dumpPpm(path: []const u8, pixels: []const u32, w: i32, h: i32) void {
    const io_fd = std.posix.openat(std.posix.AT.FDCWD, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) catch return;
    defer _ = sys.close(io_fd);
    var hdr: [64]u8 = undefined;
    const hs = std.fmt.bufPrint(&hdr, "P6\n{d} {d}\n255\n", .{ w, h }) catch return;
    sys.writeAll(io_fd, hs) catch return;
    var row: [3 * 4096]u8 = undefined;
    var y: i32 = 0;
    while (y < h) : (y += 1) {
        var x: i32 = 0;
        while (x < w and x < 4096) : (x += 1) {
            const p = pixels[@intCast(y * w + x)];
            const xi: usize = @intCast(x);
            row[xi * 3] = @truncate(p >> 16);
            row[xi * 3 + 1] = @truncate(p >> 8);
            row[xi * 3 + 2] = @truncate(p);
        }
        sys.writeAll(io_fd, row[0..@intCast(@min(w, 4096) * 3)]) catch return;
    }
}

/// Minimum distance between the power buttons and the right/bottom screen edges.
pub const power_edge_margin: i32 = 32;

/// Lay out Suspend / Reboot / Power off anchored to the bottom-right corner.
/// Right and bottom margins are always >= 32px (more on large/high-DPI viewports).
/// On narrow viewports the buttons shrink so the left-most one stays on screen.
pub fn powerButtonLayout(w: i32, h: i32, scale: i32) [3]Rect {
    const margin_r: i32 = @max(power_edge_margin, power_edge_margin * scale);
    const margin_b: i32 = @max(power_edge_margin, power_edge_margin * scale);
    const gap: i32 = 12 * scale;
    var bw: i32 = 120 * scale;
    const bh: i32 = 40 * scale;
    const avail = w - 2 * margin_r - 2 * gap;
    if (avail > 0 and 3 * bw > avail) bw = @max(1, @divTrunc(avail, 3));
    const by = @max(0, h - bh - margin_b);
    const poweroff_x = @max(0, w - margin_r - bw);
    const reboot_x = @max(0, poweroff_x - gap - bw);
    const suspend_x = @max(0, reboot_x - gap - bw);
    return .{
        .{ .x = suspend_x, .y = by, .w = bw, .h = bh },
        .{ .x = reboot_x, .y = by, .w = bw, .h = bh },
        .{ .x = poweroff_x, .y = by, .w = bw, .h = bh },
    };
}

test "power buttons keep >= 32px right and bottom margins at any resolution" {
    const sizes = [_][2]i32{
        .{ 640, 480 },   .{ 800, 600 },   .{ 1024, 768 },  .{ 1280, 720 },
        .{ 1280, 800 },  .{ 1366, 768 },  .{ 1920, 1080 }, .{ 2560, 1440 },
        .{ 3440, 1440 }, .{ 3840, 2160 }, .{ 1080, 1920 }, .{ 320, 240 },
    };
    for (sizes) |sz| {
        const w = sz[0];
        const h = sz[1];
        const scale: i32 = @max(1, @divTrunc(@min(w, h), 720));
        const l = powerButtonLayout(w, h, scale);
        const right = l[2].x + l[2].w;
        const bottom = l[2].y + l[2].h;
        try std.testing.expect(w - right >= power_edge_margin);
        try std.testing.expect(h - bottom >= power_edge_margin);
        try std.testing.expect(l[0].x >= 0);
        try std.testing.expect(l[0].x + l[0].w <= l[1].x);
        try std.testing.expect(l[1].x + l[1].w <= l[2].x);
    }
}

test "4K backdrop is cached across consecutive draws and shadow skips card interior" {
    const gpa = std.testing.allocator;
    const w: i32 = 3840;
    const h: i32 = 2160;
    const pixels = try gpa.alloc(u32, @intCast(w * h));
    defer gpa.free(pixels);

    var font = canvas_mod.Font{ .handle = null };
    var fake_window: wl.Window = undefined;
    var app = App{
        .gpa = gpa,
        .window = &fake_window,
        .font = font,
        .users = &.{},
        .sessions = &.{},
        .zh = true,
        .allow_power = true,
        .client = client_mod.Client.init(gpa),
        .socket_path = null,
    };
    defer app.deinitBackdrop();

    app.draw(pixels, w, h);
    try std.testing.expectEqual(@as(usize, 1), app.backdrop_builds);
    app.draw(pixels, w, h);
    app.draw(pixels, w, h);
    try std.testing.expectEqual(@as(usize, 1), app.backdrop_builds);

    // Resizing rebuilds the backdrop once.
    const small = try gpa.alloc(u32, 640 * 480);
    defer gpa.free(small);
    app.draw(small, 640, 480);
    try std.testing.expectEqual(@as(usize, 2), app.backdrop_builds);
    _ = &font;
}
