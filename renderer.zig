const std = @import("std");
const graph = @import("graph.zig");
const graphics = @import("graphics.zig");
const mode = @import("mode.zig");
const text = @import("text.zig");

const Position = graph.Position;
const Node = graph.Node;
const Mode = mode.Mode;

pub fn getScreenSize(io: std.Io) !std.posix.winsize {
    var ws: std.posix.winsize = std.mem.zeroes(std.posix.winsize);
    const result = try io.operate(.{
        .device_io_control = .{
            .file = std.Io.File.stdout(),
            .code = std.posix.T.IOCGWINSZ,
            .arg = &ws,  
        },
    });
    if (result.device_io_control < 0)
        return error.GetScreenSizeFailed;
    return ws;
}

fn transform(viewport: Viewport, pos: Position) struct { x: i32, y: i32 } {
    const width = viewport.right - viewport.left + 1;
    const height = viewport.bottom - viewport.top + 1;
    return .{
        .x = viewport.left + @divTrunc(width, 2) + pos.x,
        .y = viewport.top + @divTrunc(height, 2) - pos.y,
    };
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

pub fn clearScreen(writer: *std.Io.Writer) !void {
    try writer.print("\x1b[2J\x1b[H", .{});
}

pub fn clearText(writer: *std.Io.Writer) !void {
    // ED 0 from home clears the text while keeping Kitty image placements.
    try writer.writeAll("\x1b[H\x1b[J");
}

pub const Viewport = struct {
    left: i32,
    right: i32,
    top: i32,
    bottom: i32,
};

fn getViewport(ws: std.posix.winsize, currentMode: Mode) Viewport{
    if (currentMode == .graph) {
        return .{
            .left = 1,
            .right = ws.col,
            .top = 1,
            .bottom = ws.row,
        };
    } else {
        return .{
            .left = 1,
            .right = ws.col / 2,
            .top = 1,
            .bottom = ws.row,
        };
    }
}

pub fn clampGraphCursor(ws: std.posix.winsize, cursor: Position) Position {
    if (ws.col == 0 or ws.row == 0) return cursor;
    
    const viewport = getViewport(ws, .graph);
    const origin = transform(viewport, .{
        .x = 0,
        .y = 0,
    });
    const minX = viewport.left - origin.x;
    const maxX = viewport.right - origin.x;
    const minY = @as(i32, origin.y) - viewport.bottom;
    const maxY = @as(i32, origin.y) - viewport.top;

    return .{
        .x = @intCast(std.math.clamp(@as(i32, cursor.x), minX, maxX)),
        .y = @intCast(std.math.clamp(@as(i32, cursor.y), minY, maxY)),
    };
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
const brightRed = "\x1b[91m";
const defaultForeground = "\x1b[39m";

pub fn drawNodes(ws: std.posix.winsize, writer: *std.Io.Writer, nodes: []const *Node, currentMode: Mode, cursor: Position) !void {
    for (nodes) |node| {
        try drawNode(ws, writer, node, currentMode, cursor);     
    }
}

pub fn drawNode(ws: std.posix.winsize, writer: *std.Io.Writer, node: *const Node, currentMode: Mode, cursor: Position) !void {
    const box = graph.getBoundingBox(node);
    const border = if (graph.inBoundingBox(box, cursor)) heavyBorder else lightBorder;
    try drawBox(getViewport(ws, currentMode), writer, box, node, border, false);
}

pub fn drawMovePreview(ws: std.posix.winsize, writer: *std.Io.Writer, node: *const Node, cursor: Position) !void {
    var box = graph.getBoundingBox(node);
    box.center = cursor;
    try drawBox(getViewport(ws, .graph), writer, box, node, heavyBorder, true);
}

fn visibleBox(viewport: Viewport, box: graph.BoundingBox) ?Viewport {
    const pos = transform(viewport, box.center);
    const halfWidth = @divTrunc(box.width, 2);
    const halfHeight = @divTrunc(box.height, 2);
    const bounds: Viewport = .{
        .left = pos.x - halfWidth,
        .right = pos.x + halfWidth,
        .top = pos.y - halfHeight,
        .bottom = pos.y + halfHeight,
    };
    if (bounds.left < viewport.left or bounds.right > viewport.right or
        bounds.top < viewport.top or bounds.bottom > viewport.bottom) return null;
    return bounds;
}

const CellSize = struct { width: i32, height: i32 };

fn screenBox(viewport: Viewport, node: *const Node, movingNode: ?*const Node, cursor: Position) ?Viewport {
    var box = graph.getBoundingBox(node);
    if (node == movingNode) box.center = cursor;
    return visibleBox(viewport, box);
}

fn boxInPixels(box: Viewport, origin: Viewport, cell: CellSize) graphics.PixelBox {
    const halfWidth = @as(f32, @floatFromInt(cell.width)) / 2;
    const halfHeight = @as(f32, @floatFromInt(cell.height)) / 2;
    return .{
        .left = @as(f32, @floatFromInt((box.left - origin.left) * cell.width)) + halfWidth,
        .right = @as(f32, @floatFromInt((box.right - origin.left) * cell.width)) + halfWidth,
        .top = @as(f32, @floatFromInt((box.top - origin.top) * cell.height)) + halfHeight,
        .bottom = @as(f32, @floatFromInt((box.bottom - origin.top) * cell.height)) + halfHeight,
    };
}

pub const EdgeLayer = struct {
    pixels: std.ArrayList(graphics.Pixel) = .empty,
    compressed: std.Io.Writer.Allocating,
    visible: bool = false,

    pub fn deinit(layer: *EdgeLayer) void {
        layer.pixels.deinit(layer.compressed.allocator);
        layer.compressed.deinit();
    }

    pub fn remove(layer: *EdgeLayer, writer: *std.Io.Writer) !void {
        if (!layer.visible) return;
        try graphics.remove(writer);
        layer.visible = false;
    }

    pub fn draw(
        layer: *EdgeLayer,
        ws: std.posix.winsize,
        writer: *std.Io.Writer,
        nodes: []const *Node,
        currentMode: Mode,
        movingNode: ?*const Node,
        cursor: Position,
    ) !void {
        if (ws.col == 0 or ws.row == 0) return layer.remove(writer);
        const cell: CellSize = .{ .width = ws.xpixel / ws.col, .height = ws.ypixel / ws.row };
        if (cell.width == 0 or cell.height == 0) return layer.remove(writer);

        const viewport = getViewport(ws, currentMode);
        // Crop the upload to the cell rectangle containing the visible endpoints.
        var area: Viewport = .{ .left = viewport.right + 1, .right = 0, .top = viewport.bottom + 1, .bottom = 0 };
        for (nodes) |child| {
            const parent = child.parent orelse continue;
            const a = screenBox(viewport, parent, movingNode, cursor) orelse continue;
            const b = screenBox(viewport, child, movingNode, cursor) orelse continue;
            area.left = @min(area.left, a.left, b.left);
            area.right = @max(area.right, a.right, b.right);
            area.top = @min(area.top, a.top, b.top);
            area.bottom = @max(area.bottom, a.bottom, b.bottom);
        }
        if (area.right == 0) return layer.remove(writer);

        const width: usize = @intCast((area.right - area.left + 1) * cell.width);
        const height: usize = @intCast((area.bottom - area.top + 1) * cell.height);
        const byteLimit = 64 * 1024 * 1024;
        if (width > byteLimit / @sizeOf(graphics.Pixel) / height) return layer.remove(writer);

        try layer.pixels.resize(layer.compressed.allocator, width * height);
        @memset(layer.pixels.items, .{ 0, 0, 0, 0 });
        const image: graphics.Bitmap = .{ .pixels = layer.pixels.items, .width = width, .height = height };
        for (nodes) |child| {
            const parent = child.parent orelse continue;
            const a = screenBox(viewport, parent, movingNode, cursor) orelse continue;
            const b = screenBox(viewport, child, movingNode, cursor) orelse continue;
            const from = boxInPixels(a, area, cell);
            const to = boxInPixels(b, area, cell);
            image.drawLine(from.anchorToward(to.center()), to.anchorToward(from.center()));
        }
        // The node interiors are transparent text cells. Cut them out of the image.
        for (nodes) |node| {
            const box = screenBox(viewport, node, movingNode, cursor) orelse continue;
            image.clearBox(boxInPixels(box, area, cell));
        }

        try graphics.upload(writer, &layer.compressed, std.mem.sliceAsBytes(image.pixels), width, height);
        try graphics.place(writer, area.top, area.left);
        layer.visible = true;
    }
};

fn drawBox(
    viewport: Viewport,
    writer: *std.Io.Writer,
    box: graph.BoundingBox,
    node: *const Node,
    border: Border,
    comptime is_preview: bool,
) !void {
    const bounds = visibleBox(viewport, box) orelse return;
    const left = bounds.left;
    const right = bounds.right;
    const top = bounds.top;
    const bottom = bounds.bottom;

    const inner_width: usize = @intCast(box.width - 2);
    const inner_height: usize = @intCast(box.height - 2);
                               
    if (is_preview) try writer.writeAll(brightRed);
    // 绘制顶框
    // Draw top border
    try writer.print("\x1b[{d};{d}H{s}", .{ top, left, border.top_left });
    for (0..inner_width) |_| {
        try writer.print("{s}", .{border.horizontal});
    }
    try writer.print("{s}", .{border.top_right});
        
    // 绘制侧边框
    // Draw side border
    for (0..inner_height) |i| {
        const offset: i16 = @intCast(i);
        const row = top + 1 + offset;
        try writer.print("\x1b[{d};{d}H{s}", .{ row, left, border.vertical });
        if (is_preview) {
            try writer.writeAll(defaultForeground);
            // Erase the underlying cells before drawing the preview over another box.
            try writer.print("\x1b[{d}X", .{inner_width});
        }
        if (i == inner_height / 2) try writer.print(" {s}", .{graph.getTitle(node)});
        if (is_preview) try writer.writeAll(brightRed);
        try writer.print("\x1b[{d};{d}H{s}", .{ row, right, border.vertical });
    }
        
    // 绘制底框
    // Draw bottom border
    try writer.print("\x1b[{d};{d}H{s}", .{ bottom, left, border.bottom_left });
    for (0..inner_width) |_| {
        try writer.print("{s}", .{border.horizontal});
    }
    try writer.print("{s}", .{border.bottom_right});
    if (is_preview) try writer.writeAll(defaultForeground);
}

fn drawDivider(ws: std.posix.winsize, writer: *std.Io.Writer) !void {
    const col = ws.col / 2 + 1;
    for (0..ws.row) |i| {
        const row = i + 1;
        try writer.print("\x1b[{d};{d}H{s}", .{row, col, heavyBorder.vertical});
    }
}

fn drawContent(ws: std.posix.winsize, writer: *std.Io.Writer, description: []const u8) !void {
    const col: usize = ws.col / 2 + 2;
    if (@as(usize, ws.col) < col + 3) return;
    const maxWidth: usize = @as(usize, ws.col) - col + 1;
    var startRow: usize = 1;
    
    var iter = std.mem.splitScalar(u8, description, '\n');
    while (true) {
        var line = iter.next() orelse break;
        if (line.len == 0) {
            startRow += 1;
            continue;
        }
        while(line.len > 0) {
            const chunk = try text.truncate(line, maxWidth);
            if (chunk.content.len == 0) break;
            try writer.print("\x1b[{d};{d}H{s}", .{startRow, col, chunk.content});
            line = line[chunk.content.len..];
            startRow += 1;
        }
    }
}

fn drawFlag(ws: std.posix.winsize, writer: *std.Io.Writer, currentMode: Mode) !void {
    const col: usize = ws.col / 2 + 2;
    const row: usize = ws.row + 1;
    if (currentMode == .normal){
        try writer.print("\x1b[{d};{d}H --NORMAL--", .{row, col});
    }else { 
        try writer.print("\x1b[{d};{d}H --INSERT--", .{row, col});        
    }
}

pub fn drawEditPane(ws: std.posix.winsize, writer: *std.Io.Writer, description: []const u8, currentMode: Mode) !void {
    try drawDivider(ws, writer); 
    try drawContent(ws, writer, description);
    try drawFlag(ws, writer, currentMode);
}

pub fn drawEditMessage(ws: std.posix.winsize, writer: *std.Io.Writer, message: []const u8) !void {
    const col: usize = ws.col / 2 + 2;
    if (ws.row == 0 or ws.col <= col) return;

    const visible = try text.truncate(message, ws.col - col);
    try writer.print("\x1b[{d};{d}H\x1b[K{s}", .{ ws.row, col, visible.content });
}

pub fn moveCursor(ws: std.posix.winsize, writer: *std.Io.Writer, currentMode: Mode, cursor: Position, textCursor: usize, description: []const u8) !void {
    switch (currentMode) {
        .graph => {
            const viewport = getViewport(ws, currentMode);
            const pos = transform(viewport, cursor);
            try writer.print("\x1b[{d};{d}H", .{ pos.y, pos.x });
        },
        .normal, .insert => {
            const offset = @min(textCursor, description.len);
            const bounds = text.getLineBounds(description, offset);
            
            var row: usize = 1;
            
            for (description[0..bounds.start]) |byte| {
                if (byte == '\n') {
                    row += 1;
                }
            }
            
            // const startCol: usize = @as(usize, ws.col) / 2 + 2;
            // const prefix = description[bounds.start..offset];
            // const width = try text.displayWidth(prefix);
            // const col = startCol + width;     
            const col: usize = @as(usize, ws.col) / 2 + 2 + 
                try text.displayWidth(description[bounds.start..offset]);
            try writer.print("\x1b[{d};{d}H", .{row, col});
        },
    }
}

pub fn setCursorStyle(io: std.Io, style: u8) !void {
    var buffer: [8]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    
    try writer.interface.print("\x1b[{d} q", .{style});
    try writer.flush();
}
