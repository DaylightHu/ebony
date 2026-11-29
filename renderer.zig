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

const Border = struct {
    top_left: []const u8,
    top_right: []const u8,
    bottom_left: []const u8,
    bottom_right: []const u8,
    horizontal: []const u8,
    vertical: []const u8,
};

const lightBorder: Border = .{
    .top_left = "\u{250C}",
    .top_right = "\u{2510}",
    .bottom_left = "\u{2514}",
    .bottom_right = "\u{2518}",
    .horizontal = "\u{2500}",
    .vertical = "\u{2502}",
};
const heavyBorder: Border = .{
    .top_left = "\u{250F}",
    .top_right = "\u{2513}",
    .bottom_left = "\u{2517}",
    .bottom_right = "\u{251B}",
    .horizontal = "\u{2501}",
    .vertical = "\u{2503}",
};

pub fn drawNodes(io: std.Io, nodes: []const *Node, cursor: Position) !void {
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
        
                
        const border: Border = if (graph.inBoundingBox(box, cursor))
            heavyBorder
        else
            lightBorder;        
        // 绘制顶框
        // Draw top border
        try writer.interface.print("\x1b[{d};{d}H{s}", .{ top, left, border.top_left });
        for (0..inner_width) |_| {
            try writer.interface.print("{s}", .{border.horizontal});
        }
        try writer.interface.print("{s}", .{border.top_right});
        
        // 绘制侧边框
        // Draw side border
        for (0..inner_height) |i| {
            const offset: i16 = @intCast(i);
            const row = top + 1 + offset;
            if (i == inner_height / 2) {
                try writer.interface.print("\x1b[{d};{d}H{s} {s}", .{ row, left, border.vertical, node.*.name });
            } else {
                try writer.interface.print("\x1b[{d};{d}H{s}", .{ row, left, border.vertical });
            }
            try writer.interface.print("\x1b[{d};{d}H{s}", .{ row, right, border.vertical });
        }
        
        // 绘制底框
        // Draw bottom border
        try writer.interface.print("\x1b[{d};{d}H{s}", .{ bottom, left, border.bottom_left });
        for (0..inner_width) |_| {
            try writer.interface.print("{s}", .{border.horizontal});
        }
        try writer.interface.print("{s}", .{border.bottom_right});
    }
    try writer.flush();
}

pub fn moveCursor(io: std.Io, cursor: Position) !void {
    var buffer: [16]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);

    const pos: Position = transform(cursor);
    try writer.interface.print("\x1b[{d};{d}H", .{ pos.y, pos.x });
    try writer.flush();
}

pub fn setCursorStyle(io: std.Io, style: u8) !void {
    var buffer: [8]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    
    try writer.interface.print("\x1b[{d} q", .{style});
    try writer.flush();
}