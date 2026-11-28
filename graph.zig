const std = @import("std");

const COLS: i16 = 159;
const ROWS: i16 = 39;

const Position = struct {
    x: i16,
    y: i16,
};

fn transform(pos: Position) Position {
    var tpos = pos;
    tpos.x += (COLS / 2) + 1;
    tpos.y = (ROWS / 2) - tpos.y + 1;
    return tpos;
}

const Description = struct {
    title: []const u8 = "",
    content: []const u8 = "",
};

const Node = struct {
    name: []const u8,
    neighbors: []const (*const Node) = &.{},
    pos: Position,
    description: Description = .{},
};

const BoundingBox = struct {
    center: Position,
    width: i16,
    height: i16,
};

fn getBoundingBox(node: *const Node) BoundingBox {
    var width: i16 = @intCast(node.*.name.len + 4);
    // width should be a odd number.
    if (@mod(width, 2) == 0) {
        width += 1;
    }
    
    return .{
        .center = node.*.pos,
        .width = width,
        .height = 3,
    };
}

fn inBoundingBox(box: BoundingBox,cursor: Position) bool {
    const dx = cursor.x - box.center.x;
    const dy = cursor.y - box.center.y;
    return @abs(dx) <= @abs(@divTrunc(box.width, 2)) and @abs(dy) <= @abs(@divTrunc(box.height, 2));
}

const Renderer = struct {
    fn initScreen(io: std.Io) !void {
        var buffer: [32]u8 = undefined;
        var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
        try writer.interface.print("\x1b[?1049h\x1b[?25h", .{});
        // try writer.interface.print("\x1b[2J\x1b[H", .{});
        try writer.flush();
    }

    fn deinitScreen(io: std.Io) !void {
        var buffer: [32]u8 = undefined;
        var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
        try writer.interface.print("\x1b[?25h\x1b[?1049l", .{});
        try writer.flush();
    }

    fn drawNodes(io: std.Io, nodes: []const *Node) !void {
        var buffer: [32]u8 = undefined;
        var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
        for (nodes) |node| {
            const box= getBoundingBox(node);
            const pos = transform(node.pos);
            
            const left = pos.x - @divTrunc(box.width, 2); 
            const right = pos.x + @divTrunc(box.width, 2);        
            const top = pos.y - @divTrunc(box.height, 2);
            const bottom = pos.y + @divTrunc(box.height, 2);
            
            const inner_width: usize = @intCast(box.width - 2);
            const inner_height: usize = @intCast(box.height - 2);
            
            // Draw top border
            try writer.interface.print("\x1b[{d};{d}H\u{250C}", .{top, left});
            for (0..inner_width) |_| {
                try writer.interface.print("\u{2500}", .{});
            }
            try writer.interface.print("\u{2510}", .{});
            
            // Draw side border
            for (0..inner_height) |i| {
                const offset: i16 = @intCast(i);
                const row = top + 1 + offset;
                if (i == inner_height / 2) {
                    try writer.interface.print("\x1b[{d};{d}H\u{2502} {s}", .{row, left, node.*.name});                        
                }
                else {
                    try writer.interface.print("\x1b[{d};{d}H\u{2502}", .{row, left});                
                }                             
                try writer.interface.print("\x1b[{d};{d}H\u{2502}", .{row, right}); 
            }
            
            // Draw bottom border
            try writer.interface.print("\x1b[{d};{d}H\u{2514}", .{bottom, left});
            for (0..inner_width) |_| {
                try writer.interface.print("\u{2500}", .{});
            }
            try writer.interface.print("\u{2518}", .{});
        }
        try writer.flush();
    }
};

fn createNode(nodes: *std.ArrayList(*Node), allocator: std.mem.Allocator, cursor: Position) !void {
    const node = try allocator.create(Node);
    node.* = .{
        .name = "New Node",
        .pos = cursor,
    };
    try nodes.append(allocator, node);
}

fn processKeyPress(key: u8, nodes: *std.ArrayList(*Node), allocator: std.mem.Allocator, cursor: *Position) !bool {
    switch (key) {
        'h' => cursor.*.x -= 1,
        'l' => cursor.*.x += 1,
        'j' => cursor.*.y -= 1,
        'k' => cursor.*.y += 1,
        'x' => try createNode(nodes, allocator, cursor.*),
        'q' => return true,
        else => {},
    }
    return false;
}

fn moveCursor(io: std.Io, cursor: Position) !void {
    var buffer: [32]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);

    const pos: Position = transform(cursor);
    try writer.interface.print("\x1b[{d};{d}H", .{ pos.y, pos.x });
    try writer.flush();
}

pub fn main(init: std.process.Init) !void {
    const fd = std.Io.File.stdin().handle;
    const original = try std.posix.tcgetattr(fd);
    var modified = original;
    modified.lflag.ICANON = false;
    modified.lflag.ECHO = false;
    modified.cc[@backingInt(std.posix.V.MIN)] = 1;
    modified.cc[@backingInt(std.posix.V.TIME)] = 0;
    try std.posix.tcsetattr(fd, .NOW, modified);
    defer std.posix.tcsetattr(fd, .NOW, original) catch {};

    const io = init.io;
    var buffer: [64]u8 = undefined;
    var reader = std.Io.File.stdin().reader(io, &buffer);

    const allocator = init.gpa;
    var nodes: std.ArrayList(*Node) = .empty;
    defer {
        for (nodes.items) |node| {
            allocator.destroy(node);
        }
        nodes.deinit(allocator);
    }

    var cursor: Position = .{ .x = 0, .y = 0 };
    try Renderer.initScreen(io);
    defer Renderer.deinitScreen(io) catch {};

    while (true) {
        try Renderer.drawNodes(io, nodes.items);
        try moveCursor(io, cursor);
        const key = try reader.interface.takeByte();
        if (try processKeyPress(key, &nodes, allocator, &cursor)) break;
    }
}
