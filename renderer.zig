const std = @import("std");
const graph = @import("graph.zig");

const Position = graph.Position;
const Node = graph.Node;

const COLS: i16 = 159;
const ROWS: i16 = 39;

fn transform(pos: Position) Position {
    var tpos = pos;
    tpos.x += (COLS / 2) + 1;
    tpos.y = (ROWS / 2) - tpos.y + 1;
    return tpos;
}

pub fn initScreen(io: std.Io) !void {
    var buffer: [32]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    try writer.interface.print("\x1b[?1049h\x1b[?25h", .{});
    try writer.flush();
}

pub fn deinitScreen(io: std.Io) !void {
    var buffer: [32]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    try writer.interface.print("\x1b[?25h\x1b[?1049l", .{});
    try writer.flush();
}

pub fn drawNodes(io: std.Io, nodes: []const *Node) !void {
    var buffer: [32]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    for (nodes) |node| {
        const box = graph.getBoundingBox(node);
        const pos = transform(node.pos);

        const left = pos.x - @divTrunc(box.width, 2);
        const right = pos.x + @divTrunc(box.width, 2);
        const top = pos.y - @divTrunc(box.height, 2);
        const bottom = pos.y + @divTrunc(box.height, 2);

        const inner_width: usize = @intCast(box.width - 2);
        const inner_height: usize = @intCast(box.height - 2);
        // 绘制顶框
        // Draw top border
        try writer.interface.print("\x1b[{d};{d}H\u{250C}", .{ top, left });
        for (0..inner_width) |_| {
            try writer.interface.print("\u{2500}", .{});
        }
        try writer.interface.print("\u{2510}", .{});
        
        // 绘制侧边框
        // Draw side border
        for (0..inner_height) |i| {
            const offset: i16 = @intCast(i);
            const row = top + 1 + offset;
            if (i == inner_height / 2) {
                try writer.interface.print("\x1b[{d};{d}H\u{2502} {s}", .{ row, left, node.*.name });
            } else {
                try writer.interface.print("\x1b[{d};{d}H\u{2502}", .{ row, left });
            }
            try writer.interface.print("\x1b[{d};{d}H\u{2502}", .{ row, right });
        }
        
        // 绘制底框
        // Draw bottom border
        try writer.interface.print("\x1b[{d};{d}H\u{2514}", .{ bottom, left });
        for (0..inner_width) |_| {
            try writer.interface.print("\u{2500}", .{});
        }
        try writer.interface.print("\u{2518}", .{});
    }
    try writer.flush();
}

pub fn moveCursor(io: std.Io, cursor: Position) !void {
    var buffer: [32]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);

    const pos: Position = transform(cursor);
    try writer.interface.print("\x1b[{d};{d}H", .{ pos.y, pos.x });
    try writer.flush();
}
