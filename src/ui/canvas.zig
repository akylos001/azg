//! Software canvas over an XRGB8888 wl_shm buffer, with FreeType text and a bitmap fallback.
const std = @import("std");

const text_c = struct {
    extern "c" fn azg_font_create() ?*anyopaque;
    extern "c" fn azg_font_destroy(f: ?*anyopaque) void;
    extern "c" fn azg_font_glyph(f: ?*anyopaque, cp: c_ulong, px: c_int, buf: *?[*]const u8, w: *c_int, h: *c_int, pitch: *c_int, left: *c_int, top: *c_int, advance: *c_int, mono: *c_int) c_int;
    extern "c" fn azg_font_advance(f: ?*anyopaque, cp: c_ulong, px: c_int) c_int;
    extern "c" fn azg_font_ascender(f: ?*anyopaque, px: c_int) c_int;
};

pub const Color = u32;

pub fn rgb(r: u8, g: u8, b: u8) Color {
    return (@as(u32, r) << 16) | (@as(u32, g) << 8) | @as(u32, b);
}

pub const Rect = struct {
    x: i32,
    y: i32,
    w: i32,
    h: i32,

    pub fn contains(self: Rect, px: i32, py: i32) bool {
        return px >= self.x and py >= self.y and px < self.x + self.w and py < self.y + self.h;
    }
};

fn blend(dst: Color, src: Color, alpha: u32) Color {
    if (alpha >= 255) return src;
    if (alpha == 0) return dst;
    const ia = 255 - alpha;
    const r = (((src >> 16) & 0xff) * alpha + ((dst >> 16) & 0xff) * ia) / 255;
    const g = (((src >> 8) & 0xff) * alpha + ((dst >> 8) & 0xff) * ia) / 255;
    const b = ((src & 0xff) * alpha + (dst & 0xff) * ia) / 255;
    return (r << 16) | (g << 8) | b;
}

pub const Font = struct {
    handle: ?*anyopaque,

    pub fn init() Font {
        return .{ .handle = text_c.azg_font_create() };
    }

    pub fn deinit(self: *Font) void {
        text_c.azg_font_destroy(self.handle);
        self.handle = null;
    }

    pub fn available(self: *const Font) bool {
        return self.handle != null;
    }
};

pub const Canvas = struct {
    pixels: []u32,
    width: i32,
    height: i32,
    stride: i32, // in pixels
    font: *Font,

    pub fn putPixel(self: *Canvas, x: i32, y: i32, color: Color, alpha: u32) void {
        if (x < 0 or y < 0 or x >= self.width or y >= self.height) return;
        const idx: usize = @intCast(y * self.stride + x);
        self.pixels[idx] = blend(self.pixels[idx], color, alpha);
    }

    pub fn clear(self: *Canvas, color: Color) void {
        self.fillRect(.{ .x = 0, .y = 0, .w = self.width, .h = self.height }, color);
    }

    pub fn fillRect(self: *Canvas, r: Rect, color: Color) void {
        const x0 = @max(r.x, 0);
        const y0 = @max(r.y, 0);
        const x1 = @min(r.x + r.w, self.width);
        const y1 = @min(r.y + r.h, self.height);
        var y = y0;
        while (y < y1) : (y += 1) {
            var x = x0;
            while (x < x1) : (x += 1) {
                self.pixels[@intCast(y * self.stride + x)] = color;
            }
        }
    }

    /// Filled rounded rectangle (corner radius clamped to half the smaller side).
    pub fn fillRoundRect(self: *Canvas, r: Rect, radius_in: i32, color: Color) void {
        const radius = @max(0, @min(radius_in, @divTrunc(@min(r.w, r.h), 2)));
        if (radius == 0) return self.fillRect(r, color);
        var y: i32 = 0;
        while (y < r.h) : (y += 1) {
            var inset: i32 = 0;
            const dy: i32 = if (y < radius) radius - y - 1 else if (y >= r.h - radius) y - (r.h - radius) else -1;
            if (dy >= 0) {
                const rr: f64 = @floatFromInt(radius);
                const d: f64 = @floatFromInt(dy);
                const dx = @sqrt(@max(0.0, rr * rr - d * d));
                inset = radius - @as(i32, @intFromFloat(@round(dx)));
            }
            self.fillRect(.{ .x = r.x + inset, .y = r.y + y, .w = r.w - 2 * inset, .h = 1 }, color);
        }
    }

    pub fn strokeRoundRect(self: *Canvas, r: Rect, radius: i32, thickness: i32, color: Color, fill: Color) void {
        self.fillRoundRect(r, radius, color);
        self.fillRoundRect(.{ .x = r.x + thickness, .y = r.y + thickness, .w = r.w - 2 * thickness, .h = r.h - 2 * thickness }, @max(radius - thickness, 0), fill);
    }

    /// Filled rounded rectangle blended with the given alpha (0..255).
    pub fn fillRoundRectAlpha(self: *Canvas, r: Rect, radius_in: i32, color: Color, alpha: u32) void {
        const radius = @max(0, @min(radius_in, @divTrunc(@min(r.w, r.h), 2)));
        var y: i32 = 0;
        while (y < r.h) : (y += 1) {
            var inset: i32 = 0;
            const dy: i32 = if (y < radius) radius - y - 1 else if (y >= r.h - radius) y - (r.h - radius) else -1;
            if (dy >= 0) {
                const rr: f64 = @floatFromInt(radius);
                const d: f64 = @floatFromInt(dy);
                const dx = @sqrt(@max(0.0, rr * rr - d * d));
                inset = radius - @as(i32, @intFromFloat(@round(dx)));
            }
            var x = r.x + inset;
            while (x < r.x + r.w - inset) : (x += 1) self.putPixel(x, r.y + y, color, alpha);
        }
    }

    /// Draws a 1px outline of a rounded rectangle in color (no fill change).
    pub fn strokeRoundRectOutline(self: *Canvas, r: Rect, radius_in: i32, color: Color) void {
        const radius = @max(0, @min(radius_in, @divTrunc(@min(r.w, r.h), 2)));
        var y: i32 = 0;
        while (y < r.h) : (y += 1) {
            var inset: i32 = 0;
            const dy: i32 = if (y < radius) radius - y - 1 else if (y >= r.h - radius) y - (r.h - radius) else -1;
            if (dy >= 0) {
                const rr: f64 = @floatFromInt(radius);
                const d: f64 = @floatFromInt(dy);
                const dx = @sqrt(@max(0.0, rr * rr - d * d));
                inset = radius - @as(i32, @intFromFloat(@round(dx)));
            }
            if (y == 0 or y == r.h - 1 or dy >= 0) {
                self.fillRect(.{ .x = r.x + inset, .y = r.y + y, .w = r.w - 2 * inset, .h = 1 }, color);
            } else {
                self.putPixel(r.x, r.y + y, color, 255);
                self.putPixel(r.x + r.w - 1, r.y + y, color, 255);
            }
        }
    }

    pub fn fillCircle(self: *Canvas, cx: i32, cy: i32, radius: i32, color: Color) void {
        var y = -radius;
        while (y <= radius) : (y += 1) {
            var x = -radius;
            while (x <= radius) : (x += 1) {
                const d2 = x * x + y * y;
                if (d2 <= radius * radius) {
                    const edge = radius * radius - d2;
                    const alpha: u32 = if (edge < radius * 2) 140 else 255;
                    self.putPixel(cx + x, cy + y, color, alpha);
                }
            }
        }
    }

    // ---- text -------------------------------------------------------------

    pub fn textWidth(self: *Canvas, text: []const u8, px: i32) i32 {
        var w: i32 = 0;
        var it = Utf8Iterator{ .bytes = text };
        while (it.next()) |cp| w += self.glyphAdvance(cp, px);
        return w;
    }

    fn glyphAdvance(self: *Canvas, cp: u21, px: i32) i32 {
        if (self.font.handle) |h| return text_c.azg_font_advance(h, cp, px);
        return bitmapAdvance(px);
    }

    pub fn ascender(self: *Canvas, px: i32) i32 {
        if (self.font.handle) |h| return text_c.azg_font_ascender(h, px);
        return @divTrunc(px * 7, 8);
    }

    /// Draw text with (x, baseline) origin. Returns advance width.
    pub fn drawText(self: *Canvas, x: i32, baseline: i32, text: []const u8, px: i32, color: Color) i32 {
        var pen = x;
        var it = Utf8Iterator{ .bytes = text };
        while (it.next()) |cp| {
            if (self.font.handle) |h| {
                var buf: ?[*]const u8 = null;
                var w: c_int = 0;
                var hh: c_int = 0;
                var pitch: c_int = 0;
                var left: c_int = 0;
                var top: c_int = 0;
                var adv: c_int = 0;
                var mono: c_int = 0;
                if (text_c.azg_font_glyph(h, cp, px, &buf, &w, &hh, &pitch, &left, &top, &adv, &mono) == 0) {
                    if (buf) |b| {
                        var gy: i32 = 0;
                        while (gy < hh) : (gy += 1) {
                            var gx: i32 = 0;
                            while (gx < w) : (gx += 1) {
                                const row: usize = @intCast(gy * pitch);
                                const a: u32 = if (mono != 0)
                                    (if ((b[row + @as(usize, @intCast(gx >> 3))] & (@as(u8, 0x80) >> @intCast(gx & 7))) != 0) 255 else 0)
                                else
                                    b[row + @as(usize, @intCast(gx))];
                                self.putPixel(pen + left + gx, baseline - top + gy, color, a);
                            }
                        }
                    }
                    pen += adv;
                    continue;
                }
            }
            pen += self.drawBitmapGlyph(pen, baseline, cp, px, color);
        }
        return pen - x;
    }

    pub fn drawTextCentered(self: *Canvas, cx: i32, baseline: i32, text: []const u8, px: i32, color: Color) void {
        const w = self.textWidth(text, px);
        _ = self.drawText(cx - @divTrunc(w, 2), baseline, text, px, color);
    }

    fn drawBitmapGlyph(self: *Canvas, x: i32, baseline: i32, cp: u21, px: i32, color: Color) i32 {
        const scale = @max(1, @divTrunc(px, 8));
        const glyph = bitmapGlyph(cp);
        const top = baseline - 7 * scale;
        for (glyph, 0..) |row, ry| {
            var col: u3 = 0;
            while (true) : (col += 1) {
                if ((row >> @intCast(4 - col)) & 1 != 0) {
                    self.fillRect(.{ .x = x + @as(i32, col) * scale, .y = top + @as(i32, @intCast(ry)) * scale, .w = scale, .h = scale }, color);
                }
                if (col == 4) break;
            }
        }
        return bitmapAdvance(px);
    }
};

fn bitmapAdvance(px: i32) i32 {
    return @max(1, @divTrunc(px, 8)) * 6;
}

pub const Utf8Iterator = struct {
    bytes: []const u8,
    i: usize = 0,

    pub fn next(self: *Utf8Iterator) ?u21 {
        if (self.i >= self.bytes.len) return null;
        const len = std.unicode.utf8ByteSequenceLength(self.bytes[self.i]) catch {
            self.i += 1;
            return 0xfffd;
        };
        if (self.i + len > self.bytes.len) {
            self.i = self.bytes.len;
            return 0xfffd;
        }
        const cp = std.unicode.utf8Decode(self.bytes[self.i..][0..len]) catch {
            self.i += 1;
            return 0xfffd;
        };
        self.i += len;
        return cp;
    }
};

// Minimal 5x7 bitmap font for ASCII 0x20..0x7e (fallback when FreeType is unavailable).
const bitmap_font = [95][7]u8{
    .{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 }, // space
    .{ 0x04, 0x04, 0x04, 0x04, 0x04, 0x00, 0x04 }, // !
    .{ 0x0a, 0x0a, 0x0a, 0x00, 0x00, 0x00, 0x00 }, // "
    .{ 0x0a, 0x0a, 0x1f, 0x0a, 0x1f, 0x0a, 0x0a }, // #
    .{ 0x04, 0x0f, 0x14, 0x0e, 0x05, 0x1e, 0x04 }, // $
    .{ 0x18, 0x19, 0x02, 0x04, 0x08, 0x13, 0x03 }, // %
    .{ 0x0c, 0x12, 0x14, 0x08, 0x15, 0x12, 0x0d }, // &
    .{ 0x04, 0x04, 0x08, 0x00, 0x00, 0x00, 0x00 }, // '
    .{ 0x02, 0x04, 0x08, 0x08, 0x08, 0x04, 0x02 }, // (
    .{ 0x08, 0x04, 0x02, 0x02, 0x02, 0x04, 0x08 }, // )
    .{ 0x00, 0x04, 0x15, 0x0e, 0x15, 0x04, 0x00 }, // *
    .{ 0x00, 0x04, 0x04, 0x1f, 0x04, 0x04, 0x00 }, // +
    .{ 0x00, 0x00, 0x00, 0x00, 0x0c, 0x04, 0x08 }, // ,
    .{ 0x00, 0x00, 0x00, 0x1f, 0x00, 0x00, 0x00 }, // -
    .{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x0c, 0x0c }, // .
    .{ 0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x00 }, // /
    .{ 0x0e, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0e }, // 0
    .{ 0x04, 0x0c, 0x04, 0x04, 0x04, 0x04, 0x0e }, // 1
    .{ 0x0e, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1f }, // 2
    .{ 0x1f, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0e }, // 3
    .{ 0x02, 0x06, 0x0a, 0x12, 0x1f, 0x02, 0x02 }, // 4
    .{ 0x1f, 0x10, 0x1e, 0x01, 0x01, 0x11, 0x0e }, // 5
    .{ 0x06, 0x08, 0x10, 0x1e, 0x11, 0x11, 0x0e }, // 6
    .{ 0x1f, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08 }, // 7
    .{ 0x0e, 0x11, 0x11, 0x0e, 0x11, 0x11, 0x0e }, // 8
    .{ 0x0e, 0x11, 0x11, 0x0f, 0x01, 0x02, 0x0c }, // 9
    .{ 0x00, 0x0c, 0x0c, 0x00, 0x0c, 0x0c, 0x00 }, // :
    .{ 0x00, 0x0c, 0x0c, 0x00, 0x0c, 0x04, 0x08 }, // ;
    .{ 0x02, 0x04, 0x08, 0x10, 0x08, 0x04, 0x02 }, // <
    .{ 0x00, 0x00, 0x1f, 0x00, 0x1f, 0x00, 0x00 }, // =
    .{ 0x08, 0x04, 0x02, 0x01, 0x02, 0x04, 0x08 }, // >
    .{ 0x0e, 0x11, 0x01, 0x02, 0x04, 0x00, 0x04 }, // ?
    .{ 0x0e, 0x11, 0x17, 0x15, 0x17, 0x10, 0x0e }, // @
    .{ 0x0e, 0x11, 0x11, 0x1f, 0x11, 0x11, 0x11 }, // A
    .{ 0x1e, 0x11, 0x11, 0x1e, 0x11, 0x11, 0x1e }, // B
    .{ 0x0e, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0e }, // C
    .{ 0x1c, 0x12, 0x11, 0x11, 0x11, 0x12, 0x1c }, // D
    .{ 0x1f, 0x10, 0x10, 0x1e, 0x10, 0x10, 0x1f }, // E
    .{ 0x1f, 0x10, 0x10, 0x1e, 0x10, 0x10, 0x10 }, // F
    .{ 0x0e, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0f }, // G
    .{ 0x11, 0x11, 0x11, 0x1f, 0x11, 0x11, 0x11 }, // H
    .{ 0x0e, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0e }, // I
    .{ 0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0c }, // J
    .{ 0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11 }, // K
    .{ 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1f }, // L
    .{ 0x11, 0x1b, 0x15, 0x15, 0x11, 0x11, 0x11 }, // M
    .{ 0x11, 0x11, 0x19, 0x15, 0x13, 0x11, 0x11 }, // N
    .{ 0x0e, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0e }, // O
    .{ 0x1e, 0x11, 0x11, 0x1e, 0x10, 0x10, 0x10 }, // P
    .{ 0x0e, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0d }, // Q
    .{ 0x1e, 0x11, 0x11, 0x1e, 0x14, 0x12, 0x11 }, // R
    .{ 0x0f, 0x10, 0x10, 0x0e, 0x01, 0x01, 0x1e }, // S
    .{ 0x1f, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04 }, // T
    .{ 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0e }, // U
    .{ 0x11, 0x11, 0x11, 0x11, 0x11, 0x0a, 0x04 }, // V
    .{ 0x11, 0x11, 0x11, 0x15, 0x15, 0x15, 0x0a }, // W
    .{ 0x11, 0x11, 0x0a, 0x04, 0x0a, 0x11, 0x11 }, // X
    .{ 0x11, 0x11, 0x11, 0x0a, 0x04, 0x04, 0x04 }, // Y
    .{ 0x1f, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1f }, // Z
    .{ 0x0e, 0x08, 0x08, 0x08, 0x08, 0x08, 0x0e }, // [
    .{ 0x00, 0x10, 0x08, 0x04, 0x02, 0x01, 0x00 }, // backslash
    .{ 0x0e, 0x02, 0x02, 0x02, 0x02, 0x02, 0x0e }, // ]
    .{ 0x04, 0x0a, 0x11, 0x00, 0x00, 0x00, 0x00 }, // ^
    .{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1f }, // _
    .{ 0x08, 0x04, 0x02, 0x00, 0x00, 0x00, 0x00 }, // `
    .{ 0x00, 0x00, 0x0e, 0x01, 0x0f, 0x11, 0x0f }, // a
    .{ 0x10, 0x10, 0x16, 0x19, 0x11, 0x11, 0x1e }, // b
    .{ 0x00, 0x00, 0x0e, 0x10, 0x10, 0x11, 0x0e }, // c
    .{ 0x01, 0x01, 0x0d, 0x13, 0x11, 0x11, 0x0f }, // d
    .{ 0x00, 0x00, 0x0e, 0x11, 0x1f, 0x10, 0x0e }, // e
    .{ 0x06, 0x09, 0x08, 0x1c, 0x08, 0x08, 0x08 }, // f
    .{ 0x00, 0x0f, 0x11, 0x11, 0x0f, 0x01, 0x0e }, // g
    .{ 0x10, 0x10, 0x16, 0x19, 0x11, 0x11, 0x11 }, // h
    .{ 0x04, 0x00, 0x0c, 0x04, 0x04, 0x04, 0x0e }, // i
    .{ 0x02, 0x00, 0x06, 0x02, 0x02, 0x12, 0x0c }, // j
    .{ 0x10, 0x10, 0x12, 0x14, 0x18, 0x14, 0x12 }, // k
    .{ 0x0c, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0e }, // l
    .{ 0x00, 0x00, 0x1a, 0x15, 0x15, 0x11, 0x11 }, // m
    .{ 0x00, 0x00, 0x16, 0x19, 0x11, 0x11, 0x11 }, // n
    .{ 0x00, 0x00, 0x0e, 0x11, 0x11, 0x11, 0x0e }, // o
    .{ 0x00, 0x00, 0x1e, 0x11, 0x1e, 0x10, 0x10 }, // p
    .{ 0x00, 0x00, 0x0d, 0x13, 0x0f, 0x01, 0x01 }, // q
    .{ 0x00, 0x00, 0x16, 0x19, 0x10, 0x10, 0x10 }, // r
    .{ 0x00, 0x00, 0x0e, 0x10, 0x0e, 0x01, 0x1e }, // s
    .{ 0x08, 0x08, 0x1c, 0x08, 0x08, 0x09, 0x06 }, // t
    .{ 0x00, 0x00, 0x11, 0x11, 0x11, 0x13, 0x0d }, // u
    .{ 0x00, 0x00, 0x11, 0x11, 0x11, 0x0a, 0x04 }, // v
    .{ 0x00, 0x00, 0x11, 0x11, 0x15, 0x15, 0x0a }, // w
    .{ 0x00, 0x00, 0x11, 0x0a, 0x04, 0x0a, 0x11 }, // x
    .{ 0x00, 0x00, 0x11, 0x11, 0x0f, 0x01, 0x0e }, // y
    .{ 0x00, 0x00, 0x1f, 0x02, 0x04, 0x08, 0x1f }, // z
    .{ 0x02, 0x04, 0x04, 0x08, 0x04, 0x04, 0x02 }, // {
    .{ 0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04 }, // |
    .{ 0x08, 0x04, 0x04, 0x02, 0x04, 0x04, 0x08 }, // }
    .{ 0x00, 0x00, 0x08, 0x15, 0x02, 0x00, 0x00 }, // ~
};

fn bitmapGlyph(cp: u21) [7]u8 {
    if (cp >= 0x20 and cp <= 0x7e) return bitmap_font[cp - 0x20];
    return .{ 0x1f, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1f }; // box for non-ASCII
}

test "utf8 iterator" {
    var it = Utf8Iterator{ .bytes = "a\xc3\xa9\xe4\xb8\xad" };
    try std.testing.expectEqual(@as(u21, 'a'), it.next().?);
    try std.testing.expectEqual(@as(u21, 0xe9), it.next().?);
    try std.testing.expectEqual(@as(u21, 0x4e2d), it.next().?);
    try std.testing.expect(it.next() == null);
}

test "canvas drawing stays in bounds" {
    const gpa = std.testing.allocator;
    const px = try gpa.alloc(u32, 32 * 32);
    defer gpa.free(px);
    var font = Font{ .handle = null };
    var cv = Canvas{ .pixels = px, .width = 32, .height = 32, .stride = 32, .font = &font };
    cv.clear(rgb(0, 0, 0));
    cv.fillRoundRect(.{ .x = -5, .y = -5, .w = 20, .h = 20 }, 4, rgb(255, 0, 0));
    cv.fillCircle(30, 30, 10, rgb(0, 255, 0));
    _ = cv.drawText(0, 20, "Azg!", 16, rgb(255, 255, 255));
    try std.testing.expectEqual(rgb(255, 0, 0), px[10 * 32 + 10]);
}
