const std = @import("std");

const imageId: u32 = 0x45424f4e;
const encodedChunkSize = 4096;
const rawChunkSize = encodedChunkSize / 4 * 3;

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
            try writer.print("\x1b_Ga=t,i={d},f=32,s={d},v={d},,o=z,,q=2,m={d};", .{imageId, width, height, more});
            first = false;
        } else {
            try writer.print("\x1b_Gq=2,m={d}", .{more});
        }
        var encoded: [encodedChunkSize]u8 = undefined;
        try writer.writeAll(std.base64.standard.Encoder.encode(&encoded, bytes[0..len]));
        try writer.writeAll("\x1b\\");
        bytes = bytes[len..];
    }
}

pub fn place(writer: *std.Io.Writer, row: i32, col: i32) !void {
    try writer.print("\x1b[{d};{d}H\x1b_Ga=p,i={d},p=1,z=1,C=1,q=2;\x1b\\", .{row, col, imageId});
}

pub fn remove(writer: *std.Io.Writer) !void {
    try writer.print("\x1b_Ga=d,d=I,i={d},q=2;\x1b\\", .{imageId});
}