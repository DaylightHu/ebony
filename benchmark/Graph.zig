const std = @import("std");
const graph = @import("../graph.zig");
const Benchmark = @import("Benchmark.zig");

const iterations = 4_000;
const spacing = 16;

const Lookup = struct {
    nodes: *std.ArrayList(*graph.Node),
    cursor: graph.Position,
};

pub fn run(init: std.process.Init) !void {
    const allocator = init.gpa;
    const nodes = try allocator.alloc(graph.Node, 1024);
    defer allocator.free(nodes);
    const pointers = try allocator.alloc(*graph.Node, nodes.len);
    defer allocator.free(pointers);

    var title_buffer = "Node 你好".*;
    const title_bytes = title_buffer[0..title_buffer.len];
    var title = std.ArrayList(u8).initBuffer(title_bytes);
    title.items = title_bytes;
    for (nodes, pointers, 0..) |*node, *pointer, index| {
        node.* = try graph.initNode(.{
            .x = @intCast(index * spacing),
            .y = 0,
        },
        title,
        @intCast(index + 1),
        );
        pointer.* = node;
    }

    inline for (.{ 16, 128, 1024 }) |count| {
        const selected = pointers[0..count];
        var view = std.ArrayList(*graph.Node).initBuffer(selected);
        view.items = selected;
        try Benchmark.run(init.io, std.fmt.comptimePrint("graph/lookup/{d}/hit_last", .{count}), iterations, Lookup{
            .nodes = &view,
            .cursor = nodes[count - 1].pos,
        }, hit);
        try Benchmark.run(init.io, std.fmt.comptimePrint("graph/lookup/{d}/miss", .{count}), iterations, Lookup{
            .nodes = &view,
            .cursor = .{ .x = 0, .y = 2 },
        }, miss);
    }
}

fn hit(context: Lookup) !void {
    std.mem.doNotOptimizeAway(context);
    const node = try graph.getNodeAtCursor(context.nodes, context.cursor);
    std.mem.doNotOptimizeAway(node);
}

fn miss(context: Lookup) !void {
    std.mem.doNotOptimizeAway(context);
    const node = graph.getNodeAtCursor(context.nodes, context.cursor) catch |err| switch (err) {
        error.NodeNotFound => return,
    };
    std.mem.doNotOptimizeAway(node);
    return error.UnexpectedNodeHit;
}
