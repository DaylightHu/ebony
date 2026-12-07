const std = @import("std");

const imageId: u32 = 0x45424f4e;
const encodedChunkSize = 4096;
const rawChunkSize = encodedChunkSize / 4 * 3;

pub const Pixel = [4]u8;

pub const Point = struct {
    x: f32,
    y: f32,
    fn swapped(point: Point) Point {
        return .{
            .x = point.y,
            .y = point.x,
        };
    }    
};

pub const PixelBox = struct {
    left: f32,
    right: f32,
    top: f32,
    bottom: f32,
    
    pub fn center(box: PixelBox) Point {
        return .{
            .x = (box.left + box.right) / 2,
            .y = (box.top + box.bottom) / 2,
        };
    }
    
    pub fn anchorToward(box: PixelBox, target: Point) Point {
        const origin = box.center();
        const dx = target.x - origin.x;
        const dy = target.y - origin.y;
        const scale = @max(@abs(dx) / (box.right - origin.x), @abs(dy) / (box.bottom - origin.y));
        if (scale == 0) return origin;
        return .{
            .x = origin.x + dx / scale,
            .y = origin.y + dy / scale,
        };
    }
};

pub const Bitmap = struct {
    pixels: []Pixel,
    width: usize,
    height:usize,
    
    pub fn drawLine(bitmap: Bitmap, from: Point, to: Point) void {
        const steep = @abs(to.y - from.y) > @abs(to.x - from.x);
        const a = if (steep) from.swapped() else from;
        const b = if (steep) to.swapped() else to;
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        if (dx == 0) return;
        const lengthSquared = dx * dx + dy * dy;
        const majorLimit = if (steep) bitmap.height else bitmap.width;
        const minorLimit = if (steep) bitmap.width else bitmap.height;
        
        // 沿线段跨度较大的轴逐步扫描，每一步只检查线附近的几个像素
        // 这样即使斜线很长，计算量也大致随线长增长
        // Scan along the major axis so work follows line length, even on long diagonals
        const first: i32 = @intFromFloat(@floor(@min(a.x, b.x) - 2));
        const last: i32 = @intFromFloat(@ceil(@max(a.x, b.x) + 2));
        
        var major = @max(0, first);
        while (major < @min(@as(i32, @intCast(majorLimit)), last)): (major += 1) {
            const x = @as(f32, @floatFromInt(major)) + 0.5 - a.x;
            const along = std.math.clamp(x / dx, 0, 1);
            const middle: i32 = @intFromFloat(@floor(a.y + along * dy));
            var minor = @max(0, middle - 2);
            while (minor < @min(@as(i32, @intCast(minorLimit)), middle + 3)): (minor += 1) {
                const y = @as(f32, @floatFromInt(minor)) + 0.5 - a.y;
                const t = std.math.clamp((x * dx + y * dy) / lengthSquared, 0, 1);
                const offsetX = x - t * dx;
                const offsetY = y - t * dy;
                const distance = @sqrt(offsetX * offsetX + offsetY * offsetY);
                const alpha: u8 = @intFromFloat(std.math.clamp(1.25 - distance, 0, 1) * 224);
                const row: usize = @intCast(if (steep) major else minor);
                const col: usize = @intCast(if (steep) minor else major);
                const pixel = &bitmap.pixels[row * bitmap.width + col];
                if (alpha > pixel[3]) pixel.* = .{0x8b, 0x94, 0xa3, alpha};               
            }
        }
    }
    
    pub fn clearBox(bitmap: Bitmap, box: PixelBox) void {
        const width: f32 = @floatFromInt(bitmap.width);
        const height: f32 = @floatFromInt(bitmap.height);
        const left: usize = @intFromFloat(@max(0, @ceil(box.left)));
        const right: usize = @intFromFloat(std.math.clamp(@floor(box.right), 0, width));
        const top: usize = @intFromFloat(@max(0, @ceil(box.top)));
        const bottom: usize = @intFromFloat(std.math.clamp(@floor(box.bottom), 0, height));
        if (left >= right or top >= bottom) return;
        for (top..bottom) |row| {
            @memset(bitmap.pixels[row * bitmap.width + left .. row * bitmap.width + right], .{0, 0, 0, 0});
        }
    }
};

pub fn upload(writer: *std.Io.Writer, compressed: *std.Io.Writer.Allocating, rgba: []const u8, width: usize, height: usize) !void {
    compressed.clearRetainingCapacity();
    try compressed.*.ensureUnusedCapacity(16);
    var history: [std.compress.flate.max_window_len]u8 = undefined;
    var compressor = try std.compress.flate.Compress.init(&compressed.*.writer, &history, .zlib, .fastest);
    try compressor.writer.writeAll(rgba);
    try compressor.finish();
    
    var bytes = compressed.*.written();
    var first = true;
    while (bytes.len != 0) {
        const len = @min(bytes.len, rawChunkSize);
        const more: u8 = if (len < bytes.len) 1 else 0;
        if (first) {
            try writer.print("\x1b_Ga=t,i={d},f=32,s={d},v={d},o=z,q=2,m={d};", .{imageId, width, height, more});
            first = false;
        } else {
            try writer.print("\x1b_Gq=2,m={d};", .{more});
        }
        var encoded: [encodedChunkSize]u8 = undefined;
        try writer.writeAll(std.base64.standard.Encoder.encode(&encoded, bytes[0..len]));
        try writer.writeAll("\x1b\\");
        bytes = bytes[len..];
    }
}

pub fn place(writer: *std.Io.Writer, row: i32, col: i32) !void {
    try writer.print("\x1b[{d};{d}H\x1b_Ga=p,i={d},p=1,z=-1,C=1,q=2;\x1b\\", .{row, col, imageId});
}

pub fn remove(writer: *std.Io.Writer) !void {
    try writer.print("\x1b_Ga=d,d=I,i={d},q=2;\x1b\\", .{imageId});
}