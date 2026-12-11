const std = @import("std");
const text = @import("../text.zig");
const Benchmark = @import("Benchmark.zig");

const mixed_line = "Zig 中文测试";
const mixed_line_columns = text.displayWidth(mixed_line) catch unreachable;
const mixed_64 = repeat(mixed_line, 8);
const mixed_1024 = repeat(mixed_line, 128);
const ascii_64 = repeat("New Node", 8);
const iterations = 20_000;

fn repeat(comptime pattern: []const u8, comptime count: usize) [pattern.len * count]u8 {
    var bytes: [pattern.len * count]u8 = undefined;
    for (0..count) |index| {
        @memcpy(bytes[index * pattern.len ..][0..pattern.len], pattern);
    }
    return bytes;
}

pub fn run(init: std.process.Init) !void {
    try Benchmark.run(init.io, "text/display_width/ascii/64cp", iterations, @as([]const u8, &ascii_64), displayWidth);
    try Benchmark.run(init.io, "text/display_width/mixed/64cp", iterations, @as([]const u8, &mixed_64), displayWidth);
    try Benchmark.run(init.io, "text/display_width/mixed/1024cp", iterations, @as([]const u8, &mixed_1024), displayWidth);
    try Benchmark.run(init.io, "text/truncate/mixed/1024cp/39cols", iterations, @as([]const u8, &mixed_1024), truncate);
    try Benchmark.run(init.io, "text/move_vertical/mixed", iterations, @as([]const u8, mixed_line ++ "\n" ++ mixed_line), moveVertical);
}

fn displayWidth(content: []const u8) !void {
    std.mem.doNotOptimizeAway(content);
    const width = try text.displayWidth(content);
    std.mem.doNotOptimizeAway(width);
}

fn truncate(content: []const u8) !void {
    std.mem.doNotOptimizeAway(content);
    const result = try text.truncate(content, 39);
    std.mem.doNotOptimizeAway(result);
}

fn moveVertical(content: []const u8) !void {
    std.mem.doNotOptimizeAway(content);
    const offset = try text.moveVertical(content, "Zig 中文".len, true, mixed_line_columns);
    std.mem.doNotOptimizeAway(offset);
}
