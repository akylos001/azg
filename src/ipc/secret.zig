//! Fixed-size password buffer that is wiped with secureZero on clear.
const std = @import("std");

pub const max_len = 512;

pub const Secret = struct {
    buf: [max_len]u8 = @splat(0),
    len: usize = 0,

    pub fn slice(self: *const Secret) []const u8 {
        return self.buf[0..self.len];
    }

    pub fn appendByte(self: *Secret, b: u8) bool {
        if (self.len >= max_len) return false;
        self.buf[self.len] = b;
        self.len += 1;
        return true;
    }

    pub fn appendSlice(self: *Secret, s: []const u8) bool {
        for (s) |b| if (!self.appendByte(b)) return false;
        return true;
    }

    /// Delete the last UTF-8 code point.
    pub fn backspace(self: *Secret) void {
        if (self.len == 0) return;
        var i = self.len - 1;
        while (i > 0 and (self.buf[i] & 0xc0) == 0x80) i -= 1;
        std.crypto.secureZero(u8, self.buf[i..self.len]);
        self.len = i;
    }

    pub fn clear(self: *Secret) void {
        std.crypto.secureZero(u8, &self.buf);
        self.len = 0;
    }

    pub fn isZeroed(self: *const Secret) bool {
        for (self.buf) |b| if (b != 0) return false;
        return self.len == 0;
    }
};

test "secret clear zeroes whole buffer" {
    var s: Secret = .{};
    try std.testing.expect(s.appendSlice("hunter2"));
    s.backspace();
    try std.testing.expectEqualStrings("hunter", s.slice());
    s.clear();
    try std.testing.expect(s.isZeroed());
}
