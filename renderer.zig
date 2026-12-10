const std = @import("std");
const graph = @import("graph.zig");
const graphics = @import("graphics.zig");
const mode = @import("mode.zig");
const text = @import("text.zig");

const canvasModel = @import("canvas.zig");
const Canvas = canvasModel.Canvas;
const ScreenPosition = canvasModel.ScreenPosition;
const Node = graph.Node;
const Mode = mode.Mode;

extern "c" fn ebony_get_screen_size(fd: c_int, size: *std.posix.winsize) c_int;

pub fn getScreenSize() !std.posix.winsize {
    var ws: std.posix.winsize = std.mem.zeroes(std.posix.winsize);
    const errno = ebony_get_screen_size(std.Io.File.stdout().handle, &ws);
    if (errno != 0) {
        std.debug.print("TIOCGWINSZ stdout errno={d}\n", .{errno});
        return error.GetScreenSizeFailed;
    }
    return ws;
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

pub const Viewport = struct {
    left: i64,
    right: i64,
    top: i64,
    bottom: i64,

    fn intersect(self: Viewport, other: Viewport) ?Viewport {
        const visible: Viewport = .{
            .left = @max(self.left, other.left),
            .right = @min(self.right, other.right),
            .top = @max(self.top, other.top),
            .bottom = @min(self.bottom, other.bottom),
        };
        if (visible.left > visible.right or visible.top > visible.bottom) return null;
        return visible;
    }
};

fn graphCols(ws: std.posix.winsize, currentMode: Mode) u16 {
    return if (currentMode == .graph) ws.col else ws.col / 2;
}

fn getViewport(ws: std.posix.winsize, currentMode: Mode) Viewport {
    return .{ .left = 1, .right = graphCols(ws, currentMode), .top = 1, .bottom = ws.row };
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

pub fn drawNodes(ws: std.posix.winsize, writer: *std.Io.Writer, nodes: []const *Node, currentMode: Mode, canvas: Canvas) !void {
    for (nodes) |node| {
        try drawNode(ws, writer, node, currentMode, canvas);
    }
}

pub fn drawNode(ws: std.posix.winsize, writer: *std.Io.Writer, node: *const Node, currentMode: Mode, canvas: Canvas) !void {
    const box = graph.getBoundingBox(node);
    const border = if (graph.inBoundingBox(box, canvas.cursor)) heavyBorder else lightBorder;
    const center = canvas.project(box.center, graphCols(ws, currentMode), ws.row);
    try drawBox(getViewport(ws, currentMode), writer, screenBox(center, box), node, border, false);
}

pub fn drawMovePreview(ws: std.posix.winsize, writer: *std.Io.Writer, node: *const Node, canvas: Canvas) !void {
    const center = canvas.project(canvas.cursor, ws.col, ws.row);
    try drawBox(getViewport(ws, .graph), writer, screenBox(center, graph.getBoundingBox(node)), node, heavyBorder, true);
}

fn screenBox(center: ScreenPosition, box: graph.BoundingBox) Viewport {
    const halfWidth = @divTrunc(box.width, 2);
    const halfHeight = @divTrunc(box.height, 2);
    return .{
        .left = center.x - halfWidth,
        .right = center.x + halfWidth,
        .top = center.y - halfHeight,
        .bottom = center.y + halfHeight,
    };
}

fn nodeCenter(canvas: Canvas, cols: u16, rows: u16, node: *const Node, movingNode: ?*const Node) ScreenPosition {
    return canvas.project(if (node == movingNode) canvas.cursor else node.pos, cols, rows);
}

fn pixelPosition(cell: ScreenPosition, cellWidth: i32, cellHeight: i32) ScreenPosition {
    return .{
        .x = (cell.x - 1) * cellWidth + @divTrunc(cellWidth, 2),
        .y = (cell.y - 1) * cellHeight + @divTrunc(cellHeight, 2),
    };
}

const Line = struct { from: graphics.Point, to: graphics.Point };

fn clipAxis(origin: i64, delta: i64, last: i64, enter: *f64, leave: *f64) bool {
    if (delta == 0) return origin >= 0 and origin <= last;
    const scale: f64 = @floatFromInt(delta);
    const a = @as(f64, @floatFromInt(-origin)) / scale;
    const b = @as(f64, @floatFromInt(last - origin)) / scale;
    enter.* = @max(enter.*, @min(a, b));
    leave.* = @min(leave.*, @max(a, b));
    return enter.* <= leave.*;
}

fn linePoint(from: ScreenPosition, delta: ScreenPosition, t: f64) graphics.Point {
    return .{
        .x = @intFromFloat(@round(@as(f64, @floatFromInt(from.x)) + t * @as(f64, @floatFromInt(delta.x)))),
        .y = @intFromFloat(@round(@as(f64, @floatFromInt(from.y)) + t * @as(f64, @floatFromInt(delta.y)))),
    };
}

fn clipLine(from: ScreenPosition, to: ScreenPosition, width: i64, height: i64) ?Line {
    // Find the part of the segment inside the bitmap before rasterizing it.
    const delta: ScreenPosition = .{ .x = to.x - from.x, .y = to.y - from.y };
    var enter: f64 = 0;
    var leave: f64 = 1;
    if (!clipAxis(from.x, delta.x, width - 1, &enter, &leave)) return null;
    if (!clipAxis(from.y, delta.y, height - 1, &enter, &leave)) return null;
    return .{ .from = linePoint(from, delta, enter), .to = linePoint(from, delta, leave) };
}

pub fn drawEdges(
    ws: std.posix.winsize,
    writer: *std.Io.Writer,
    nodes: []const *Node,
    currentMode: Mode,
    movingNode: ?*const Node,
    canvas: Canvas,
    allocator: std.mem.Allocator,
) !void {
    const cols = graphCols(ws, currentMode);
    if (cols == 0 or ws.row == 0) return;
    const cellWidth: i32 = ws.xpixel / ws.col;
    const cellHeight: i32 = ws.ypixel / ws.row;
    if (cellWidth == 0 or cellHeight == 0) return;

    const width: usize = @intCast(@as(i32, cols) * cellWidth);
    const height: usize = @intCast(@as(i32, ws.row) * cellHeight);
    var bitmap: ?graphics.Bitmap = null;
    defer if (bitmap) |image| allocator.free(image.pixels);

    for (nodes) |node| {
        const edge = graph.getEdge(node) orelse continue;
        const from = pixelPosition(nodeCenter(canvas, cols, ws.row, edge.parent, movingNode), cellWidth, cellHeight);
        const to = pixelPosition(nodeCenter(canvas, cols, ws.row, edge.child, movingNode), cellWidth, cellHeight);
        const line = clipLine(from, to, @intCast(width), @intCast(height)) orelse continue;

        if (bitmap == null) {
            const pixels = try allocator.alloc(graphics.Pixel, width * height);
            @memset(pixels, .{ 0, 0, 0, 0 });
            bitmap = .{ .pixels = pixels, .width = width, .height = height };
        }
        bitmap.?.drawLine(line.from, line.to);
    }

    const image = bitmap orelse return;
    const viewport = getViewport(ws, currentMode);
    for (nodes) |node| {
        const bounds = screenBox(nodeCenter(canvas, cols, ws.row, node, movingNode), graph.getBoundingBox(node));
        _ = viewport.intersect(bounds) orelse continue;
        const topLeft = pixelPosition(.{ .x = bounds.left, .y = bounds.top }, cellWidth, cellHeight);
        const bottomRight = pixelPosition(.{ .x = bounds.right, .y = bounds.bottom }, cellWidth, cellHeight);
        const left = @max(-1, topLeft.x);
        const top = @max(-1, topLeft.y);
        const right = @min(@as(i64, @intCast(width)), bottomRight.x);
        const bottom = @min(@as(i64, @intCast(height)), bottomRight.y);
        if (left + 1 >= right or top + 1 >= bottom) continue;
        image.clearBox(.{ .x = @intCast(left), .y = @intCast(top) }, .{ .x = @intCast(right), .y = @intCast(bottom) });
    }

    try writer.writeAll("\x1b[1;1H");
    try image.draw(writer, allocator);
}

fn drawHorizontal(writer: *std.Io.Writer, row: i64, visible: Viewport, bounds: Viewport, border: Border, top: bool) !void {
    try writer.print("\x1b[{d};{d}H", .{ row, visible.left });
    if (visible.left == bounds.left) try writer.writeAll(if (top) border.top_left else border.bottom_left);
    const start = @max(visible.left, bounds.left + 1);
    const end = @min(visible.right, bounds.right - 1);
    if (start <= end) {
        try writer.splatBytesAll(border.horizontal, @intCast(end - start + 1));
    }
    if (visible.right == bounds.right) try writer.writeAll(if (top) border.top_right else border.bottom_right);
}

fn drawTitle(writer: *std.Io.Writer, node: *const Node, row: i64, bounds: Viewport, visible: Viewport) !void {
    const titleCol = bounds.left + 2;
    const start = @max(visible.left, titleCol);
    const end = @min(visible.right, bounds.right - 1);
    if (start > end) return;
    const title = graph.getTitle(node);
    if (title.len == 0) return;
    if (visible.left == bounds.left and visible.right == bounds.right) {
        try writer.print(" {s}", .{title});
        return;
    }
    const clipped = try text.clipColumns(title, @intCast(start - titleCol), @intCast(end - start + 1));
    if (clipped.content.len != 0) {
        try writer.print("\x1b[{d};{d}H{s}", .{ row, start + @as(i64, @intCast(clipped.offset)), clipped.content });
    }
}

fn drawBox(
    viewport: Viewport,
    writer: *std.Io.Writer,
    bounds: Viewport,
    node: *const Node,
    border: Border,
    comptime is_preview: bool,
) !void {
    const visible = viewport.intersect(bounds) orelse return;
    if (is_preview) try writer.writeAll(brightRed);
    if (visible.top == bounds.top) try drawHorizontal(writer, bounds.top, visible, bounds, border, true);

    var row = @max(visible.top, bounds.top + 1);
    while (row <= @min(visible.bottom, bounds.bottom - 1)) : (row += 1) {
        if (visible.left == bounds.left) try writer.print("\x1b[{d};{d}H{s}", .{ row, bounds.left, border.vertical });
        if (is_preview) {
            try writer.writeAll(defaultForeground);
            // Erase only the visible interior when the preview overlaps a node.
            const start = @max(visible.left, bounds.left + 1);
            const end = @min(visible.right, bounds.right - 1);
            if (start <= end) try writer.print("\x1b[{d};{d}H\x1b[{d}X", .{ row, start, end - start + 1 });
        }
        if (row == bounds.top + @divTrunc(bounds.bottom - bounds.top, 2)) {
            try drawTitle(writer, node, row, bounds, visible);
        }
        if (is_preview) try writer.writeAll(brightRed);
        if (visible.right == bounds.right) try writer.print("\x1b[{d};{d}H{s}", .{ row, bounds.right, border.vertical });
    }

    if (visible.bottom == bounds.bottom) try drawHorizontal(writer, bounds.bottom, visible, bounds, border, false);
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

pub fn moveCursor(ws: std.posix.winsize, writer: *std.Io.Writer, currentMode: Mode, canvas: Canvas, textCursor: usize, description: []const u8) !void {
    switch (currentMode) {
        .graph => {
            if (ws.col == 0 or ws.row == 0) return;
            const pos = canvas.project(canvas.cursor, ws.col, ws.row);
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