//! Minimal Wayland client: registry binding, wl_shm buffers, xdg-shell / wlr-layer-shell
//! surface, keyboard (xkbcommon) and pointer input.
const std = @import("std");
const sys = @import("../sys.zig");

pub const c = struct {
    pub extern "c" fn wl_display_connect(name: ?[*:0]const u8) ?*anyopaque;
    pub extern "c" fn wl_display_disconnect(d: *anyopaque) void;
    pub extern "c" fn azg_display_get_registry(d: *anyopaque) ?*anyopaque;
    pub extern "c" fn wl_display_roundtrip(d: *anyopaque) c_int;
    pub extern "c" fn wl_display_dispatch(d: *anyopaque) c_int;
    pub extern "c" fn wl_display_dispatch_pending(d: *anyopaque) c_int;
    pub extern "c" fn wl_display_flush(d: *anyopaque) c_int;
    pub extern "c" fn wl_display_get_fd(d: *anyopaque) c_int;
    pub extern "c" fn wl_display_prepare_read(d: *anyopaque) c_int;
    pub extern "c" fn wl_display_read_events(d: *anyopaque) c_int;
    pub extern "c" fn wl_display_cancel_read(d: *anyopaque) void;

    pub extern "c" fn azg_registry_bind(r: *anyopaque, name: u32, iface: *const anyopaque, version: u32) ?*anyopaque;
    pub extern "c" fn azg_add_listener(proxy: *anyopaque, listener: *const anyopaque, data: ?*anyopaque) c_int;
    pub extern "c" fn azg_proxy_destroy(proxy: *anyopaque) void;
    pub extern "c" fn azg_iface_compositor() *const anyopaque;
    pub extern "c" fn azg_iface_shm() *const anyopaque;
    pub extern "c" fn azg_iface_seat() *const anyopaque;
    pub extern "c" fn azg_iface_xdg_wm_base() *const anyopaque;
    pub extern "c" fn azg_iface_layer_shell() *const anyopaque;

    pub extern "c" fn azg_compositor_create_surface(comp: *anyopaque) ?*anyopaque;
    pub extern "c" fn azg_surface_attach(s: *anyopaque, b: *anyopaque) void;
    pub extern "c" fn azg_surface_damage(s: *anyopaque, w: i32, h: i32) void;
    pub extern "c" fn azg_surface_commit(s: *anyopaque) void;
    pub extern "c" fn azg_surface_destroy(s: *anyopaque) void;

    pub extern "c" fn azg_shm_create_pool(shm: *anyopaque, fd: c_int, size: i32) ?*anyopaque;
    pub extern "c" fn azg_shm_pool_create_buffer(p: *anyopaque, off: i32, w: i32, h: i32, stride: i32) ?*anyopaque;
    pub extern "c" fn azg_shm_pool_destroy(p: *anyopaque) void;
    pub extern "c" fn azg_buffer_destroy(b: *anyopaque) void;

    pub extern "c" fn azg_seat_get_keyboard(s: *anyopaque) ?*anyopaque;
    pub extern "c" fn azg_seat_get_pointer(s: *anyopaque) ?*anyopaque;
    pub extern "c" fn azg_keyboard_release(k: *anyopaque) void;
    pub extern "c" fn azg_pointer_release(p: *anyopaque) void;

    pub extern "c" fn azg_xdg_get_xdg_surface(b: *anyopaque, s: *anyopaque) ?*anyopaque;
    pub extern "c" fn azg_xdg_surface_get_toplevel(s: *anyopaque) ?*anyopaque;
    pub extern "c" fn azg_xdg_surface_ack_configure(s: *anyopaque, serial: u32) void;
    pub extern "c" fn azg_xdg_wm_base_pong(b: *anyopaque, serial: u32) void;
    pub extern "c" fn azg_xdg_toplevel_set_title(t: *anyopaque, title: [*:0]const u8) void;
    pub extern "c" fn azg_xdg_toplevel_set_app_id(t: *anyopaque, id: [*:0]const u8) void;
    pub extern "c" fn azg_xdg_toplevel_set_fullscreen(t: *anyopaque) void;
    pub extern "c" fn azg_xdg_toplevel_destroy(t: *anyopaque) void;
    pub extern "c" fn azg_xdg_surface_destroy(s: *anyopaque) void;

    pub extern "c" fn azg_layer_get_surface(ls: *anyopaque, s: *anyopaque) ?*anyopaque;
    pub extern "c" fn azg_layer_surface_setup(ls: *anyopaque) void;
    pub extern "c" fn azg_layer_surface_ack_configure(ls: *anyopaque, serial: u32) void;
    pub extern "c" fn azg_layer_surface_destroy(ls: *anyopaque) void;

    pub extern "c" fn mmap(addr: ?*anyopaque, len: usize, prot: c_int, flags: c_int, fd: c_int, off: i64) ?*anyopaque;
    pub extern "c" fn munmap(addr: *anyopaque, len: usize) c_int;

    // xkbcommon
    pub extern "c" fn xkb_context_new(flags: c_int) ?*anyopaque;
    pub extern "c" fn xkb_context_unref(ctx: *anyopaque) void;
    pub extern "c" fn xkb_keymap_new_from_string(ctx: *anyopaque, str: [*:0]const u8, format: c_int, flags: c_int) ?*anyopaque;
    pub extern "c" fn xkb_keymap_unref(km: *anyopaque) void;
    pub extern "c" fn xkb_state_new(km: *anyopaque) ?*anyopaque;
    pub extern "c" fn xkb_state_unref(st: *anyopaque) void;
    pub extern "c" fn xkb_state_update_mask(st: *anyopaque, dep: u32, lat: u32, loc: u32, dgrp: u32, lgrp: u32, grp: u32) c_int;
    pub extern "c" fn xkb_state_key_get_utf8(st: *anyopaque, key: u32, buf: [*]u8, size: usize) c_int;
    pub extern "c" fn xkb_state_key_get_one_sym(st: *anyopaque, key: u32) u32;
};

pub const KeyEvent = struct {
    keysym: u32,
    utf8: [16]u8,
    utf8_len: usize,

    pub fn text(self: *const KeyEvent) []const u8 {
        return self.utf8[0..self.utf8_len];
    }
};

pub const Handler = struct {
    ctx: *anyopaque,
    draw: *const fn (ctx: *anyopaque) void,
    key: *const fn (ctx: *anyopaque, ev: KeyEvent) void,
    click: *const fn (ctx: *anyopaque, x: i32, y: i32) void,
    closed: *const fn (ctx: *anyopaque) void,
};

const Buffer = struct {
    wl_buffer: ?*anyopaque = null,
    data: []align(std.heap.page_size_min) u8 = &.{},
    busy: bool = false,
};

pub const Window = struct {
    display: *anyopaque,
    registry: *anyopaque,
    compositor: ?*anyopaque = null,
    shm: ?*anyopaque = null,
    seat: ?*anyopaque = null,
    wm_base: ?*anyopaque = null,
    layer_shell: ?*anyopaque = null,
    surface: ?*anyopaque = null,
    xdg_surface: ?*anyopaque = null,
    xdg_toplevel: ?*anyopaque = null,
    layer_surface: ?*anyopaque = null,
    keyboard: ?*anyopaque = null,
    pointer: ?*anyopaque = null,

    prefer_layer_shell: bool = true,
    configured: bool = false,
    width: i32 = 1280,
    height: i32 = 720,
    buffers: [2]Buffer = .{ .{}, .{} },
    needs_redraw: bool = true,
    handler: ?Handler = null,

    xkb_ctx: ?*anyopaque = null,
    xkb_keymap: ?*anyopaque = null,
    xkb_state: ?*anyopaque = null,

    pointer_x: i32 = 0,
    pointer_y: i32 = 0,

    pub fn connect(prefer_layer_shell: bool) !*Window {
        const display = c.wl_display_connect(null) orelse return error.NoWaylandDisplay;
        const self = try std.heap.page_allocator.create(Window);
        self.* = .{ .display = display, .registry = undefined, .prefer_layer_shell = prefer_layer_shell };
        self.registry = c.azg_display_get_registry(display) orelse return error.NoRegistry;
        _ = c.azg_add_listener(self.registry, &registry_listener, self);
        _ = c.wl_display_roundtrip(display);
        if (self.compositor == null or self.shm == null) return error.MissingGlobals;
        if (self.seat != null) {
            _ = c.wl_display_roundtrip(display);
        }
        self.xkb_ctx = c.xkb_context_new(0);
        return self;
    }

    pub fn createSurface(self: *Window) !void {
        self.surface = c.azg_compositor_create_surface(self.compositor.?) orelse return error.SurfaceFailed;
        if (self.prefer_layer_shell and self.layer_shell != null) {
            self.layer_surface = c.azg_layer_get_surface(self.layer_shell.?, self.surface.?) orelse return error.SurfaceFailed;
            _ = c.azg_add_listener(self.layer_surface.?, &layer_surface_listener, self);
            c.azg_layer_surface_setup(self.layer_surface.?);
        } else if (self.wm_base != null) {
            self.xdg_surface = c.azg_xdg_get_xdg_surface(self.wm_base.?, self.surface.?) orelse return error.SurfaceFailed;
            _ = c.azg_add_listener(self.xdg_surface.?, &xdg_surface_listener, self);
            self.xdg_toplevel = c.azg_xdg_surface_get_toplevel(self.xdg_surface.?) orelse return error.SurfaceFailed;
            _ = c.azg_add_listener(self.xdg_toplevel.?, &xdg_toplevel_listener, self);
            c.azg_xdg_toplevel_set_title(self.xdg_toplevel.?, "AZRNOS Greeter");
            c.azg_xdg_toplevel_set_app_id(self.xdg_toplevel.?, "azg");
            c.azg_xdg_toplevel_set_fullscreen(self.xdg_toplevel.?);
        } else return error.NoShellProtocol;
        c.azg_surface_commit(self.surface.?);
        _ = c.wl_display_roundtrip(self.display);
    }

    fn destroyBuffers(self: *Window) void {
        for (&self.buffers) |*b| {
            if (b.wl_buffer) |wb| c.azg_buffer_destroy(wb);
            if (b.data.len > 0) std.posix.munmap(b.data);
            b.* = .{};
        }
    }

    fn createBuffer(self: *Window, b: *Buffer) !void {
        const stride = self.width * 4;
        const size: usize = @intCast(stride * self.height);
        const fd = try std.posix.memfd_create("azg-shm", 1); // MFD_CLOEXEC
        defer _ = sys.close(fd);
        if (sys.ftruncate(fd, @intCast(size)) != 0) return error.ShmFailed;
        const map = try std.posix.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        const pool = c.azg_shm_create_pool(self.shm.?, fd, @intCast(size)) orelse return error.ShmFailed;
        defer c.azg_shm_pool_destroy(pool);
        const wb = c.azg_shm_pool_create_buffer(pool, 0, self.width, self.height, stride) orelse return error.ShmFailed;
        _ = c.azg_add_listener(wb, &buffer_listener, b);
        b.* = .{ .wl_buffer = wb, .data = map };
    }

    /// Acquire a free buffer's pixel memory (as u32 XRGB), or null if both busy.
    pub fn acquire(self: *Window) !?struct { pixels: []u32, index: usize } {
        for (&self.buffers, 0..) |*b, i| {
            if (b.busy) continue;
            const want: usize = @intCast(self.width * self.height * 4);
            if (b.data.len != want) {
                if (b.wl_buffer) |wb| c.azg_buffer_destroy(wb);
                if (b.data.len > 0) std.posix.munmap(b.data);
                b.* = .{};
                try self.createBuffer(b);
            }
            const pixels: [*]u32 = @ptrCast(@alignCast(b.data.ptr));
            return .{ .pixels = pixels[0..@as(usize, @intCast(self.width * self.height))], .index = i };
        }
        return null;
    }

    pub fn present(self: *Window, index: usize) void {
        const b = &self.buffers[index];
        b.busy = true;
        c.azg_surface_attach(self.surface.?, b.wl_buffer.?);
        c.azg_surface_damage(self.surface.?, self.width, self.height);
        c.azg_surface_commit(self.surface.?);
    }

    pub fn deinit(self: *Window) void {
        self.destroyBuffers();
        if (self.layer_surface) |l| c.azg_layer_surface_destroy(l);
        if (self.xdg_toplevel) |t| c.azg_xdg_toplevel_destroy(t);
        if (self.xdg_surface) |s| c.azg_xdg_surface_destroy(s);
        if (self.surface) |s| c.azg_surface_destroy(s);
        _ = c.wl_display_flush(self.display);
        if (self.xkb_state) |s| c.xkb_state_unref(s);
        if (self.xkb_keymap) |k| c.xkb_keymap_unref(k);
        if (self.xkb_ctx) |x| c.xkb_context_unref(x);
        c.wl_display_disconnect(self.display);
        std.heap.page_allocator.destroy(self);
    }

    fn resize(self: *Window, w: i32, h: i32) void {
        if (w > 0 and h > 0 and (w != self.width or h != self.height)) {
            self.width = w;
            self.height = h;
        }
        self.needs_redraw = true;
    }
};

fn win(data: ?*anyopaque) *Window {
    return @ptrCast(@alignCast(data.?));
}

// ---- registry ---------------------------------------------------------------

const RegistryListener = extern struct {
    global: *const fn (?*anyopaque, ?*anyopaque, u32, ?[*:0]const u8, u32) callconv(.c) void,
    global_remove: *const fn (?*anyopaque, ?*anyopaque, u32) callconv(.c) void,
};

fn registryGlobal(data: ?*anyopaque, registry: ?*anyopaque, name: u32, iface_c: ?[*:0]const u8, version: u32) callconv(.c) void {
    const self = win(data);
    const iface = std.mem.span(iface_c orelse return);
    const reg = registry.?;
    if (std.mem.eql(u8, iface, "wl_compositor")) {
        self.compositor = c.azg_registry_bind(reg, name, c.azg_iface_compositor(), @min(version, 4));
    } else if (std.mem.eql(u8, iface, "wl_shm")) {
        self.shm = c.azg_registry_bind(reg, name, c.azg_iface_shm(), 1);
    } else if (std.mem.eql(u8, iface, "wl_seat")) {
        self.seat = c.azg_registry_bind(reg, name, c.azg_iface_seat(), @min(version, 5));
        if (self.seat) |s| _ = c.azg_add_listener(s, &seat_listener, self);
    } else if (std.mem.eql(u8, iface, "xdg_wm_base")) {
        self.wm_base = c.azg_registry_bind(reg, name, c.azg_iface_xdg_wm_base(), 1);
        if (self.wm_base) |b| _ = c.azg_add_listener(b, &wm_base_listener, self);
    } else if (std.mem.eql(u8, iface, "zwlr_layer_shell_v1")) {
        self.layer_shell = c.azg_registry_bind(reg, name, c.azg_iface_layer_shell(), 1);
    }
}

fn registryRemove(_: ?*anyopaque, _: ?*anyopaque, _: u32) callconv(.c) void {}

const registry_listener = RegistryListener{ .global = registryGlobal, .global_remove = registryRemove };

// ---- seat / keyboard / pointer ----------------------------------------------

const SeatListener = extern struct {
    capabilities: *const fn (?*anyopaque, ?*anyopaque, u32) callconv(.c) void,
    name: *const fn (?*anyopaque, ?*anyopaque, ?[*:0]const u8) callconv(.c) void,
};

fn seatCapabilities(data: ?*anyopaque, seat: ?*anyopaque, caps: u32) callconv(.c) void {
    const self = win(data);
    if (caps & 2 != 0 and self.keyboard == null) {
        self.keyboard = c.azg_seat_get_keyboard(seat.?);
        if (self.keyboard) |k| _ = c.azg_add_listener(k, &keyboard_listener, self);
    }
    if (caps & 1 != 0 and self.pointer == null) {
        self.pointer = c.azg_seat_get_pointer(seat.?);
        if (self.pointer) |p| _ = c.azg_add_listener(p, &pointer_listener, self);
    }
}

fn seatName(_: ?*anyopaque, _: ?*anyopaque, _: ?[*:0]const u8) callconv(.c) void {}

const seat_listener = SeatListener{ .capabilities = seatCapabilities, .name = seatName };

const KeyboardListener = extern struct {
    keymap: *const fn (?*anyopaque, ?*anyopaque, u32, i32, u32) callconv(.c) void,
    enter: *const fn (?*anyopaque, ?*anyopaque, u32, ?*anyopaque, ?*anyopaque) callconv(.c) void,
    leave: *const fn (?*anyopaque, ?*anyopaque, u32, ?*anyopaque) callconv(.c) void,
    key: *const fn (?*anyopaque, ?*anyopaque, u32, u32, u32, u32) callconv(.c) void,
    modifiers: *const fn (?*anyopaque, ?*anyopaque, u32, u32, u32, u32, u32) callconv(.c) void,
    repeat_info: *const fn (?*anyopaque, ?*anyopaque, i32, i32) callconv(.c) void,
};

fn kbKeymap(data: ?*anyopaque, _: ?*anyopaque, format: u32, fd: i32, size: u32) callconv(.c) void {
    const self = win(data);
    defer _ = sys.close(fd);
    if (format != 1 or self.xkb_ctx == null) return; // WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1
    const map = c.mmap(null, size, 1, 0x02, fd, 0) orelse return; // PROT_READ, MAP_PRIVATE
    if (@intFromPtr(map) == std.math.maxInt(usize)) return;
    defer _ = c.munmap(map, size);
    const km = c.xkb_keymap_new_from_string(self.xkb_ctx.?, @ptrCast(map), 1, 0) orelse return;
    const st = c.xkb_state_new(km) orelse {
        c.xkb_keymap_unref(km);
        return;
    };
    if (self.xkb_state) |s| c.xkb_state_unref(s);
    if (self.xkb_keymap) |k| c.xkb_keymap_unref(k);
    self.xkb_keymap = km;
    self.xkb_state = st;
}

fn kbEnter(_: ?*anyopaque, _: ?*anyopaque, _: u32, _: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {}
fn kbLeave(_: ?*anyopaque, _: ?*anyopaque, _: u32, _: ?*anyopaque) callconv(.c) void {}

fn kbKey(data: ?*anyopaque, _: ?*anyopaque, _: u32, _: u32, key: u32, state: u32) callconv(.c) void {
    const self = win(data);
    if (state != 1) return;
    const st = self.xkb_state orelse return;
    const keycode = key + 8;
    var ev = KeyEvent{ .keysym = c.xkb_state_key_get_one_sym(st, keycode), .utf8 = @splat(0), .utf8_len = 0 };
    const n = c.xkb_state_key_get_utf8(st, keycode, &ev.utf8, ev.utf8.len);
    if (n > 0) ev.utf8_len = @intCast(@min(@as(usize, @intCast(n)), ev.utf8.len));
    if (self.handler) |h| h.key(h.ctx, ev);
}

fn kbModifiers(data: ?*anyopaque, _: ?*anyopaque, _: u32, dep: u32, lat: u32, loc: u32, grp: u32) callconv(.c) void {
    const self = win(data);
    if (self.xkb_state) |st| _ = c.xkb_state_update_mask(st, dep, lat, loc, 0, 0, grp);
}

fn kbRepeatInfo(_: ?*anyopaque, _: ?*anyopaque, _: i32, _: i32) callconv(.c) void {}

const keyboard_listener = KeyboardListener{
    .keymap = kbKeymap,
    .enter = kbEnter,
    .leave = kbLeave,
    .key = kbKey,
    .modifiers = kbModifiers,
    .repeat_info = kbRepeatInfo,
};

const PointerListener = extern struct {
    enter: *const fn (?*anyopaque, ?*anyopaque, u32, ?*anyopaque, i32, i32) callconv(.c) void,
    leave: *const fn (?*anyopaque, ?*anyopaque, u32, ?*anyopaque) callconv(.c) void,
    motion: *const fn (?*anyopaque, ?*anyopaque, u32, i32, i32) callconv(.c) void,
    button: *const fn (?*anyopaque, ?*anyopaque, u32, u32, u32, u32) callconv(.c) void,
    axis: *const fn (?*anyopaque, ?*anyopaque, u32, u32, i32) callconv(.c) void,
    frame: *const fn (?*anyopaque, ?*anyopaque) callconv(.c) void,
    axis_source: *const fn (?*anyopaque, ?*anyopaque, u32) callconv(.c) void,
    axis_stop: *const fn (?*anyopaque, ?*anyopaque, u32, u32) callconv(.c) void,
    axis_discrete: *const fn (?*anyopaque, ?*anyopaque, u32, i32) callconv(.c) void,
};

fn fixedToInt(v: i32) i32 {
    return v >> 8;
}

fn ptEnter(data: ?*anyopaque, _: ?*anyopaque, _: u32, _: ?*anyopaque, x: i32, y: i32) callconv(.c) void {
    const self = win(data);
    self.pointer_x = fixedToInt(x);
    self.pointer_y = fixedToInt(y);
}
fn ptLeave(_: ?*anyopaque, _: ?*anyopaque, _: u32, _: ?*anyopaque) callconv(.c) void {}
fn ptMotion(data: ?*anyopaque, _: ?*anyopaque, _: u32, x: i32, y: i32) callconv(.c) void {
    const self = win(data);
    self.pointer_x = fixedToInt(x);
    self.pointer_y = fixedToInt(y);
}
fn ptButton(data: ?*anyopaque, _: ?*anyopaque, _: u32, _: u32, button: u32, state: u32) callconv(.c) void {
    const self = win(data);
    if (button == 0x110 and state == 1) {
        if (self.handler) |h| h.click(h.ctx, self.pointer_x, self.pointer_y);
    }
}
fn ptAxis(_: ?*anyopaque, _: ?*anyopaque, _: u32, _: u32, _: i32) callconv(.c) void {}
fn ptFrame(_: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {}
fn ptAxisSource(_: ?*anyopaque, _: ?*anyopaque, _: u32) callconv(.c) void {}
fn ptAxisStop(_: ?*anyopaque, _: ?*anyopaque, _: u32, _: u32) callconv(.c) void {}
fn ptAxisDiscrete(_: ?*anyopaque, _: ?*anyopaque, _: u32, _: i32) callconv(.c) void {}

const pointer_listener = PointerListener{
    .enter = ptEnter,
    .leave = ptLeave,
    .motion = ptMotion,
    .button = ptButton,
    .axis = ptAxis,
    .frame = ptFrame,
    .axis_source = ptAxisSource,
    .axis_stop = ptAxisStop,
    .axis_discrete = ptAxisDiscrete,
};

// ---- xdg shell --------------------------------------------------------------

const WmBaseListener = extern struct {
    ping: *const fn (?*anyopaque, ?*anyopaque, u32) callconv(.c) void,
};
fn wmPing(data: ?*anyopaque, wm: ?*anyopaque, serial: u32) callconv(.c) void {
    _ = data;
    c.azg_xdg_wm_base_pong(wm.?, serial);
}
const wm_base_listener = WmBaseListener{ .ping = wmPing };

const XdgSurfaceListener = extern struct {
    configure: *const fn (?*anyopaque, ?*anyopaque, u32) callconv(.c) void,
};
fn xdgSurfaceConfigure(data: ?*anyopaque, surf: ?*anyopaque, serial: u32) callconv(.c) void {
    const self = win(data);
    c.azg_xdg_surface_ack_configure(surf.?, serial);
    self.configured = true;
    self.needs_redraw = true;
}
const xdg_surface_listener = XdgSurfaceListener{ .configure = xdgSurfaceConfigure };

const XdgToplevelListener = extern struct {
    configure: *const fn (?*anyopaque, ?*anyopaque, i32, i32, ?*anyopaque) callconv(.c) void,
    close: *const fn (?*anyopaque, ?*anyopaque) callconv(.c) void,
    configure_bounds: *const fn (?*anyopaque, ?*anyopaque, i32, i32) callconv(.c) void,
    wm_capabilities: *const fn (?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(.c) void,
};
fn tlConfigure(data: ?*anyopaque, _: ?*anyopaque, w: i32, h: i32, _: ?*anyopaque) callconv(.c) void {
    win(data).resize(w, h);
}
fn tlClose(data: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    const self = win(data);
    if (self.handler) |h| h.closed(h.ctx);
}
fn tlBounds(_: ?*anyopaque, _: ?*anyopaque, _: i32, _: i32) callconv(.c) void {}
fn tlCaps(_: ?*anyopaque, _: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {}
const xdg_toplevel_listener = XdgToplevelListener{
    .configure = tlConfigure,
    .close = tlClose,
    .configure_bounds = tlBounds,
    .wm_capabilities = tlCaps,
};

// ---- layer shell ------------------------------------------------------------

const LayerSurfaceListener = extern struct {
    configure: *const fn (?*anyopaque, ?*anyopaque, u32, u32, u32) callconv(.c) void,
    closed: *const fn (?*anyopaque, ?*anyopaque) callconv(.c) void,
};
fn lsConfigure(data: ?*anyopaque, ls: ?*anyopaque, serial: u32, w: u32, h: u32) callconv(.c) void {
    const self = win(data);
    c.azg_layer_surface_ack_configure(ls.?, serial);
    self.configured = true;
    self.resize(@intCast(w), @intCast(h));
}
fn lsClosed(data: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    const self = win(data);
    if (self.handler) |h| h.closed(h.ctx);
}
const layer_surface_listener = LayerSurfaceListener{ .configure = lsConfigure, .closed = lsClosed };

// ---- buffer -----------------------------------------------------------------

const BufferListener = extern struct {
    release: *const fn (?*anyopaque, ?*anyopaque) callconv(.c) void,
};
fn bufRelease(data: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    const b: *Buffer = @ptrCast(@alignCast(data.?));
    b.busy = false;
}
const buffer_listener = BufferListener{ .release = bufRelease };
