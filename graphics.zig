const std = @import("std");

pub const Pixel = [4]u8;

pub const Point = struct {
    x: i32,
    y: i32,
};

pub const Bitmap = struct {
    pixels: []Pixel,
    width: usize,
    height: usize,

    pub fn drawLine(bitmap: Bitmap, from: Point, to: Point) void {
        // Walk the longer axis so neighboring samples are at most one pixel apart.
        const steep = @abs(to.y - from.y) > @abs(to.x - from.x);
        const a: Point = if (steep) .{ .x = from.y, .y = from.x } else from;
        const b: Point = if (steep) .{ .x = to.y, .y = to.x } else to;
        if (a.x == b.x) return;

        const slope = @as(f32, @floatFromInt(b.y - a.y)) / @as(f32, @floatFromInt(b.x - a.x));
        const scale = @sqrt(1 + slope * slope);
        var major = @min(a.x, b.x);
        while (major <= @max(a.x, b.x)) : (major += 1) {
            const y = @as(f32, @floatFromInt(a.y)) + @as(f32, @floatFromInt(major - a.x)) * slope;
            const middle: i32 = @intFromFloat(@floor(y));
            var minor = middle - 1;
            while (minor <= middle + 2) : (minor += 1) {
                const col = if (steep) minor else major;
                const row = if (steep) major else minor;
                if (col < 0 or row < 0) continue;
                const x: usize = @intCast(col);
                const r: usize = @intCast(row);
                if (x >= bitmap.width or r >= bitmap.height) continue;

                // Fade the pixels at the edge of the stroke for anti-aliasing.
                const distance = @abs(@as(f32, @floatFromInt(minor)) - y) / scale;
                const alpha: u8 = @intFromFloat(std.math.clamp(1.25 - distance, 0, 1) * 255);
                const pixel = &bitmap.pixels[r * bitmap.width + x];
                if (alpha > pixel[3]) pixel.* = .{ 0x8b, 0x94, 0xa3, alpha };
            }
        }
    }

    pub fn clearBox(bitmap: Bitmap, topLeft: Point, bottomRight: Point) void {
        // Keep the line at the border centers, but erase everything inside.
        const left: usize = @intCast(topLeft.x + 1);
        const right: usize = @intCast(bottomRight.x);
        const top: usize = @intCast(topLeft.y + 1);
        const bottom: usize = @intCast(bottomRight.y);
        for (top..bottom) |row| {
            @memset(bitmap.pixels[row * bitmap.width + left .. row * bitmap.width + right], .{ 0, 0, 0, 0 });
        }
    }

    pub fn draw(bitmap: Bitmap, writer: *std.Io.Writer, allocator: std.mem.Allocator, image_id: u32, placement_id: u32) !void {
        var compressed: std.Io.Writer.Allocating = .init(allocator);
        defer compressed.deinit();
        try compressed.ensureUnusedCapacity(16);
        var history: [std.compress.flate.max_window_len]u8 = undefined;
        var compressor = try std.compress.flate.Compress.init(&compressed.writer, &history, .zlib, .fastest);
        try compressor.writer.writeAll(std.mem.sliceAsBytes(bitmap.pixels));
        try compressor.finish();

        // 3072 raw bytes become at most 4096 Base64 bytes.
        var bytes = compressed.written();
        var first = true;
        while (bytes.len != 0) {
            const len = @min(bytes.len, 3072);
            const more: u8 = if (len < bytes.len) 1 else 0;
            if (first) {
                try writer.print("\x1b_Ga=T,i={d},p={d},f=32,s={d},v={d},o=z,z=-1,C=1,q=2,m={d};", .{ image_id, placement_id, bitmap.width, bitmap.height, more });
                first = false;
            } else {
                try writer.print("\x1b_Gm={d},q=2;", .{more});
            }
            var encoded: [4096]u8 = undefined;
            try writer.writeAll(std.base64.standard.Encoder.encode(&encoded, bytes[0..len]));
            try writer.writeAll("\x1b\\");
            bytes = bytes[len..];
        }
    }
};
