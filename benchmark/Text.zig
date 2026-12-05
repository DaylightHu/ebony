const std = @import("std");
const text = @import("../text.zig");
const Benchmark = @import("Benchmark.zig");

pub fn run(init: std.process.Init) !void {
    const content = try init.gpa.dupe(
        u8, "Hello, Ebony! 你好世界",
    );
    defer init.gpa.free(content);

    try Benchmark.run(
        init.io,
        "text.displayWidth",
        content,
        displayWidth,
    );
}

fn displayWidth(content: []const u8) !void {
    std.mem.doNotOptimizeAway(content);

    const width = try text.displayWidth(content);

    std.mem.doNotOptimizeAway(width);
}