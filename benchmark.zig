const std = @import("std");

const Renderer = @import("benchmark/Renderer.zig");
const Text = @import("benchmark/Text.zig");
const Graph = @import("benchmark/Graph.zig");

pub fn main(init: std.process.Init) !void {
    std.debug.print("Ebony benchmark\n", .{});

    try Renderer.run(init);
    try Text.run(init);
    try Graph.run(init);
}