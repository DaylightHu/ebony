const std = @import("std");
const graph = @import("../graph.zig");
const renderer = @import("../renderer.zig");
const Benchmark = @import("Benchmark.zig");

const iterations = 4_000;
const ws: std.posix.winsize = .{ .row = 40, .col = 120, .xpixel = 1200, .ypixel = 800 };

const Frames = struct {
    buffer: []u8,
    display: *renderer.RenderState,
    next: renderer.Frame,
    alternate: renderer.Frame,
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
        const frame: renderer.Frame = .{
            .nodes = pointers[0..count],
            .view = .{ .cursor = nodes[0].pos },
        };
        var alternate = frame;
        alternate.view.move(1, 0);
        try runFrames(init, std.fmt.comptimePrint("renderer/graph_cursor/{d}_nodes/120x40", .{count}), buffer, frame, alternate, false);
    }

    const editor: renderer.Frame = .{
        .nodes = pointers[2..3],
        .current_mode = .normal,
        .view = .{ .cursor = nodes[2].pos },
        .description = description.items,
        .text_cursor = "Node 你好\nEbony 编辑".len,
    };
    var editor_alternate = editor;
    editor_alternate.text_cursor = "Node 你好\nEbony 编辑面".len;
    try runFrames(init, "renderer/edit_cursor/mixed_wrapped/120x40", buffer, editor, editor_alternate, false);

    nodes[8].parent = &nodes[0];
    const linked: renderer.Frame = .{
        .nodes = pointers[0..9],
        .view = .{ .cursor = nodes[0].pos },
    };
    var linked_alternate = linked;
    linked_alternate.view.move(1, 0);
    try runFrames(init, "renderer/graph_cursor/one_visible_edge/120x40", buffer, linked, linked_alternate, true);
}

fn runFrames(init: std.process.Init, name: []const u8, buffer: []u8, first: renderer.Frame, second: renderer.Frame, kitty_edges: bool) !void {
    var display = renderer.RenderState.init(init.gpa, kitty_edges);
    defer display.deinit();
    var frames: Frames = .{ .buffer = buffer, .display = &display, .next = first, .alternate = second };
    const initial_bytes = (try renderFrame(&frames)).len;
    const changed_bytes = (try renderFrame(&frames)).len;
    try Benchmark.run(init.io, name, iterations, &frames, step);
    std.debug.print("  {d} bytes on first frame, {d} bytes on cursor update\n", .{initial_bytes, changed_bytes});
}

fn renderFrame(frames: *Frames) ![]const u8 {
    var writer = std.Io.Writer.fixed(frames.buffer);
    try frames.display.present(&writer, ws, frames.next);
    std.mem.swap(renderer.Frame, &frames.next, &frames.alternate);
    return writer.buffered();
}

fn step(frames: *Frames) !void {
    const output = try renderFrame(frames);
    std.mem.doNotOptimizeAway(output.ptr);
    std.mem.doNotOptimizeAway(output.len);
}
