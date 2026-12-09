const std = @import("std");
const graph = @import("../graph.zig");
const Canvas = @import("../canvas.zig").Canvas;
const Mode = @import("../mode.zig").Mode;
const renderer = @import("../renderer.zig");
const Benchmark = @import("Benchmark.zig");

const iterations = 4_000;
const ws: std.posix.winsize = .{ .row = 40, .col = 120, .xpixel = 0, .ypixel = 0 };

const Frame = struct {
    buffer: []u8,
    nodes: []const *graph.Node,
    mode: Mode = .graph,
    canvas: Canvas = .{},
    description: []const u8 = "",
    text_cursor: usize = 0,
};

pub fn run(init: std.process.Init) !void {
    const buffer = try init.gpa.alloc(u8, 32 * 1024);
    defer init.gpa.free(buffer);

    var description_buffer = ("Node 你好\n" ++
        "Ebony 编辑面板 wraps a mixed UTF-8 paragraph at the edge of the viewport. " ++
        "再加一句中文来覆盖换行。\n\nLast line.").*;
    const description_bytes = description_buffer[0..description_buffer.len];
    var description = std.ArrayList(u8).initBuffer(description_bytes);
    description.items = description_bytes;
    var nodes: [64]graph.Node = undefined;
    var pointers: [64]*graph.Node = undefined;
    for (&nodes, &pointers, 0..) |*node, *pointer, index| {
        const col: i16 = @intCast(index % 8);
        const row: i16 = @intCast(index / 8);
        node.* = try graph.initNode(
            .{ .x = col * 14 - 49, .y = row * 4 - 14 },
            description,
            @intCast(index + 1),
        );
        pointer.* = node;
    }

    inline for (.{ 1, 16, 64 }) |count| {
        const frame: Frame = .{
            .buffer = buffer,
            .nodes = pointers[0..count],
            .canvas = .{ .cursor = nodes[0].pos },
        };
        try runFrame(init.io, std.fmt.comptimePrint("renderer/graph_frame/{d}_visible/120x40", .{count}), frame);
    }

    const editor: Frame = .{
        .buffer = buffer,
        .nodes = pointers[2..3],
        .mode = .normal,
        .canvas = .{ .cursor = nodes[2].pos },
        .description = description.items,
        .text_cursor = "Node 你好\nEbony 编辑".len,
    };
    try runFrame(init.io, "renderer/edit_frame/mixed_wrapped/120x40", editor);
}

fn runFrame(io: std.Io, name: []const u8, frame: Frame) !void {
    const length = (try renderFrame(frame)).len;
    try Benchmark.run(io, name, iterations, frame, step);
    std.debug.print("  {d} bytes/frame\n", .{length});
}

fn renderFrame(frame: Frame) ![]const u8 {
    var writer = std.Io.Writer.fixed(frame.buffer);
    try renderer.clearScreen(&writer);
    try renderer.drawNodes(ws, &writer, frame.nodes, frame.mode, frame.canvas);
    if (frame.mode != .graph) {
        try renderer.drawEditPane(ws, &writer, frame.description, frame.mode);
    }
    try renderer.moveCursor(ws, &writer, frame.mode, frame.canvas, frame.text_cursor, frame.description);
    return writer.buffered();
}

fn step(frame: Frame) !void {
    const output = try renderFrame(frame);
    std.mem.doNotOptimizeAway(output.ptr);
    std.mem.doNotOptimizeAway(output.len);
}
