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
    try writer.interface.print("\x1b[0 q\x1b[?25h\x1b[?1049l", .{});
    try writer.flush();
}

fn clearScreen(writer: *std.Io.Writer) !void {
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
    top_left: u21,
    top_right: u21,
    bottom_left: u21,
    bottom_right: u21,
    horizontal: u21,
    vertical: u21,
};

const lightBorder: Border = .{
    .top_left = 0x250c, .top_right = 0x2510,
    .bottom_left = 0x2514, .bottom_right = 0x2518,
    .horizontal = 0x2500, .vertical = 0x2502,
};
const heavyBorder: Border = .{
    .top_left = 0x250f, .top_right = 0x2513,
    .bottom_left = 0x2517, .bottom_right = 0x251b,
    .horizontal = 0x2501, .vertical = 0x2503,
};
const inputBorder: Border = .{
    .top_left = '+', .top_right = '+',
    .bottom_left = '+', .bottom_right = '+',
    .horizontal = '-', .vertical = '|',
};

const Foreground = enum(u1) { default, red };
const CellKind = enum(u2) { single, wide, continuation };
const Cell = packed struct {
    glyph: u21 = ' ',
    kind: CellKind = .single,
    foreground: Foreground = .default,
};

const TextFrame = struct {
    cells: []Cell,
    cols: u16,

    // Coordinates are 1-based, like CUP and the graph viewport.
    fn row(self: TextFrame, y: i64) []Cell {
        const start = @as(usize, @intCast(y - 1)) * self.cols;
        return self.cells[start..][0..self.cols];
    }

    fn clear(self: TextFrame, y: i64, first: i64, last: i64) void {
        if (first > last) return;
        const cells = self.row(y);
        const start: usize = @intCast(first - 1);
        const end: usize = @intCast(last - 1);
        if (cells[start].kind == .continuation) cells[start - 1] = .{};
        if (cells[end].kind == .wide) cells[end + 1] = .{};
        @memset(cells[start .. end + 1], .{});
    }

    fn putGlyph(self: TextFrame, y: i64, x: i64, glyph: u21, width: usize, foreground: Foreground) void {
        const last = x + @as(i64, @intCast(width)) - 1;
        if (last > self.cols) return;
        self.clear(y, x, last);
        const cells = self.row(y);
        const index: usize = @intCast(x - 1);
        cells[index] = .{
            .glyph = glyph,
            .kind = if (width == 2) .wide else .single,
            .foreground = foreground,
        };
        if (width == 2) cells[index + 1] = .{ .kind = .continuation };
    }

    fn putText(self: TextFrame, y: i64, first: i64, content: []const u8) !void {
        const view = try std.unicode.Utf8View.init(content);
        var iter = view.iterator();
        var col = first;
        while (iter.nextCodepoint()) |glyph| {
            const width = text.codepointWidth(glyph);
            // Embedded control characters must not move the physical cursor.
            const printable = if (glyph < 0x20 or (glyph >= 0x7f and glyph < 0xa0)) ' ' else glyph;
            self.putGlyph(y, col, printable, width, .default);
            col += @intCast(width);
        }
    }
};

pub const Frame = struct {
    nodes: []const *Node,
    current_mode: Mode = .graph,
    moving_node: ?*const Node = null,
    view: Canvas = .{},
    description: []const u8 = "",
    text_cursor: usize = 0,
    message: []const u8 = "",
    geometry_revision: u64 = 0,
    agent_question: []const u8 = "",
    agent_model: []const u8 = "",
    agent_message: []const u8 = "",
};

const Cursor = struct {
    position: ScreenPosition,
    style: u8,
};

const EdgeKey = struct {
    revision: u64,
    rows: u16,
    cols: u16,
    cell_width: u16,
    cell_height: u16,
    center_x: i64,
    center_y: i64,
    preview: ?struct { id: u64, pos: graph.Position },

    fn fromFrame(ws: std.posix.winsize, frame: Frame) EdgeKey {
        return .{
            .revision = frame.geometry_revision,
            .rows = ws.row,
            .cols = graphCols(ws, frame.current_mode),
            .cell_width = if (ws.col != 0) ws.xpixel / ws.col else 0,
            .cell_height = if (ws.row != 0) ws.ypixel / ws.row else 0,
            .center_x = frame.view.centerX,
            .center_y = frame.view.centerY,
            .preview = if (frame.moving_node) |node| .{ .id = node.id, .pos = frame.view.cursor } else null,
        };
    }
};

const edge_image_id = 0x45424f4e;
const edge_placement_id = 1;
const GridSize = struct { rows: u16, cols: u16 };

pub const RenderState = struct {
    allocator: std.mem.Allocator,
    kitty_edges: bool,
    previous: std.ArrayList(Cell) = .empty,
    next: std.ArrayList(Cell) = .empty,
    size: ?GridSize = null,
    cursor: ?Cursor = null,
    edge_key: ?EdgeKey = null,
    has_edge_image: bool = false,

    pub fn init(allocator: std.mem.Allocator, kitty_edges: bool) RenderState {
        return .{ .allocator = allocator, .kitty_edges = kitty_edges };
    }

    pub fn deinit(self: *RenderState) void {
        self.previous.deinit(self.allocator);
        self.next.deinit(self.allocator);
    }

    pub fn present(self: *RenderState, writer: *std.Io.Writer, ws: std.posix.winsize, frame: Frame) !void {
        const size: GridSize = .{ .rows = ws.row, .cols = ws.col };
        const reset = !std.meta.eql(self.size, @as(?GridSize, size));
        const count = @as(usize, ws.row) * ws.col;
        try self.next.resize(self.allocator, count);
        @memset(self.next.items, .{});
        const next: TextFrame = .{ .cells = self.next.items, .cols = ws.col };
        const cursor: ?Cursor = if (count != 0) try drawTextFrame(next, ws, frame) else null;

        // If a write fails partway through, the next presentation rebuilds the screen.
        errdefer self.size = null;
        if (reset) {
            try self.previous.resize(self.allocator, count);
            @memset(self.previous.items, .{});
            try writer.writeAll("\x1b[39m");
            try clearScreen(writer);
        }

        const edge_key: ?EdgeKey = if (self.kitty_edges and frame.current_mode != .agent) EdgeKey.fromFrame(ws, frame) else null;
        var has_edge_image = self.has_edge_image;
        var edge_wrote = false;
        if (reset or !std.meta.eql(self.edge_key, edge_key)) {
            has_edge_image = if (edge_key != null)
                try drawEdges(ws, writer, frame.nodes, frame.current_mode, frame.moving_node, frame.view, self.allocator)
            else
                false;
            edge_wrote = has_edge_image or self.has_edge_image;
            if (!has_edge_image and self.has_edge_image) {
                try writer.print("\x1b_Ga=d,d=I,i={d},q=2\x1b\\", .{edge_image_id});
            }
        }

        const text_wrote = try writeTextDiff(writer, self.previous.items, next);
        if (cursor) |value| {
            if (reset or self.cursor == null or self.cursor.?.style != value.style) {
                try writer.print("\x1b[{d} q", .{value.style});
            }
            if (reset or text_wrote or edge_wrote or !std.meta.eql(self.cursor, cursor)) {
                try writePosition(writer, value.position);
            }
        }
        try writer.flush();
        std.mem.swap(std.ArrayList(Cell), &self.previous, &self.next);
        self.size = size;
        self.cursor = cursor;
        self.edge_key = edge_key;
        self.has_edge_image = has_edge_image;
    }
};

fn writePosition(writer: *std.Io.Writer, position: ScreenPosition) !void {
    try writer.print("\x1b[{d};{d}H", .{ position.y, position.x });
}

fn writeTextDiff(writer: *std.Io.Writer, previous: []const Cell, next: TextFrame) !bool {
    var foreground: Foreground = .default;
    var wrote = false;
    var next_column: usize = 0;
    for (previous, next.cells, 0..) |old, cell, index| {
        const col = index % next.cols + 1;
        if (col == 1) next_column = 0;
        if (cell.kind == .continuation or std.meta.eql(old, cell)) continue;

        if (col != next_column) {
            try writePosition(writer, .{ .x = @intCast(col), .y = @intCast(index / next.cols + 1) });
        }
        if (cell.foreground != foreground) {
            foreground = cell.foreground;
            try writer.writeAll(if (foreground == .red) "\x1b[91m" else "\x1b[39m");
        }
        var bytes: [4]u8 = undefined;
        const len = try std.unicode.utf8Encode(cell.glyph, &bytes);
        try writer.writeAll(bytes[0..len]);
        next_column = col + @as(usize, if (cell.kind == .wide) 2 else 1);
        wrote = true;
    }
    if (foreground != .default) try writer.writeAll("\x1b[39m");
    return wrote;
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

fn drawEdges(
    ws: std.posix.winsize,
    writer: *std.Io.Writer,
    nodes: []const *Node,
    currentMode: Mode,
    movingNode: ?*const Node,
    canvas: Canvas,
    allocator: std.mem.Allocator,
) !bool {
    const cols = graphCols(ws, currentMode);
    if (cols == 0 or ws.row == 0) return false;
    const cellWidth: i32 = ws.xpixel / ws.col;
    const cellHeight: i32 = ws.ypixel / ws.row;
    if (cellWidth == 0 or cellHeight == 0) return false;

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

    const image = bitmap orelse return false;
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
    try image.draw(writer, allocator, edge_image_id, edge_placement_id);
    return true;
}

fn drawHorizontal(frame: TextFrame, row: i64, visible: Viewport, bounds: Viewport, border: Border, top: bool, color: Foreground) void {
    if (visible.left == bounds.left) frame.putGlyph(row, bounds.left, if (top) border.top_left else border.bottom_left, 1, color);
    const start = @max(visible.left, bounds.left + 1);
    const end = @min(visible.right, bounds.right - 1);
    var col = start;
    while (col <= end) : (col += 1) frame.putGlyph(row, col, border.horizontal, 1, color);
    if (visible.right == bounds.right) frame.putGlyph(row, bounds.right, if (top) border.top_right else border.bottom_right, 1, color);
}

fn drawTitle(frame: TextFrame, node: *const Node, row: i64, bounds: Viewport, visible: Viewport) !void {
    const titleCol = bounds.left + 2;
    const start = @max(visible.left, titleCol);
    const end = @min(visible.right, bounds.right - 1);
    if (start > end) return;
    const title = graph.getTitle(node);
    const clipped = try text.clipColumns(title, @intCast(start - titleCol), @intCast(end - start + 1));
    try frame.putText(row, start + @as(i64, @intCast(clipped.offset)), clipped.content);
}

fn drawBox(
    viewport: Viewport,
    frame: TextFrame,
    bounds: Viewport,
    node: *const Node,
    border: Border,
    is_preview: bool,
) !void {
    const visible = viewport.intersect(bounds) orelse return;
    const color: Foreground = if (is_preview) .red else .default;
    if (visible.top == bounds.top) drawHorizontal(frame, bounds.top, visible, bounds, border, true, color);

    var row = @max(visible.top, bounds.top + 1);
    while (row <= @min(visible.bottom, bounds.bottom - 1)) : (row += 1) {
        if (is_preview) {
            // The preview covers underlying node text, including wide glyphs crossing its edge.
            frame.clear(row, @max(visible.left, bounds.left + 1), @min(visible.right, bounds.right - 1));
        }
        if (visible.left == bounds.left) frame.putGlyph(row, bounds.left, border.vertical, 1, color);
        if (row == bounds.top + @divTrunc(bounds.bottom - bounds.top, 2)) {
            try drawTitle(frame, node, row, bounds, visible);
        }
        if (visible.right == bounds.right) frame.putGlyph(row, bounds.right, border.vertical, 1, color);
    }
    if (visible.bottom == bounds.bottom) drawHorizontal(frame, bounds.bottom, visible, bounds, border, false, color);
}

fn drawTextFrame(target: TextFrame, ws: std.posix.winsize, frame: Frame) !Cursor {
    const divider_col: i64 = if (frame.current_mode == .agent and ws.col < 72) 0 else ws.col / 2 + 1;
    const pane_col = divider_col + 1;
    if (frame.current_mode != .graph and divider_col > 0) {
        for (0..ws.row) |y| target.putGlyph(@intCast(y + 1), divider_col, heavyBorder.vertical, 1, .default);
    }
    if (frame.current_mode == .agent) {
        if (divider_col > 0) try drawContent(target, 1, ws.row, 1, @intCast(divider_col - 1), frame.description);
        return drawAgentPane(target, ws, pane_col, frame);
    }

    const viewport = getViewport(ws, frame.current_mode);
    for (frame.nodes) |node| {
        if (node == frame.moving_node) continue;
        const box = graph.getBoundingBox(node);
        const border = if (graph.inBoundingBox(box, frame.view.cursor)) heavyBorder else lightBorder;
        const center = frame.view.project(box.center, graphCols(ws, frame.current_mode), ws.row);
        try drawBox(viewport, target, screenBox(center, box), node, border, false);
    }
    if (frame.moving_node) |node| {
        const center = frame.view.project(frame.view.cursor, ws.col, ws.row);
        try drawBox(viewport, target, screenBox(center, graph.getBoundingBox(node)), node, heavyBorder, true);
    }

    if (frame.current_mode != .graph) {
        const pane_width = ws.col - divider_col;
        if (pane_width >= 4) try drawContent(target, 1, ws.row, pane_col, @intCast(pane_width), frame.description);
        const flag = if (frame.current_mode == .normal) " --NORMAL--" else " --INSERT--";
        try target.putText(ws.row, pane_col, flag);
    }
    if (frame.message.len != 0 and pane_col < ws.col) {
        const visible = try text.truncate(frame.message, @intCast(ws.col - pane_col));
        target.clear(ws.row, pane_col, ws.col);
        try target.putText(ws.row, pane_col, visible.content);
    }
    return frameCursor(ws, frame);
}

fn drawAgentPane(target: TextFrame, ws: std.posix.winsize, pane_col: i64, frame: Frame) !Cursor {
    const pane_width: usize = @intCast(ws.col - pane_col + 1);
    var lines: [3][]const u8 = undefined;
    const box_height: u16 = lines.len + 2;
    if (ws.row > box_height and pane_width >= 12) {
        const top = ws.row - box_height + 1;
        const box: Viewport = .{ .left = pane_col + 1, .right = @as(i64, ws.col) - 1, .top = top, .bottom = ws.row };
        try drawContent(target, 1, @intCast(box.top), pane_col, pane_width, frame.agent_message);
        drawHorizontal(target, box.top, box, box, inputBorder, true, .default);
        drawHorizontal(target, box.bottom, box, box, inputBorder, false, .default);
        for (0..lines.len) |line| {
            const row = box.top + 1 + @as(i64, @intCast(line));
            target.putGlyph(row, box.left, inputBorder.vertical, 1, .default);
            target.putGlyph(row, box.right, inputBorder.vertical, 1, .default);
        }

        const label_width: i64 = @intCast(try text.displayWidth(frame.agent_model));
        if (label_width > 0 and label_width + 4 <= box.right - box.left + 1) {
            const label_col = box.left + @divTrunc(box.right - box.left + 1 - label_width, 2);
            target.clear(box.top, label_col - 1, label_col + label_width);
            try target.putText(box.top, label_col, frame.agent_model);
        }

        const input_row = box.top + 1;
        const input_col = box.left + 4;
        const input_width: usize = @intCast(box.right - input_col - 1);
        try target.putText(input_row, box.left + 2, ">");

        const question = frame.agent_question;
        const view = try std.unicode.Utf8View.init(question);
        var iter = view.iterator();
        var line_start: usize = 0;
        var line_count: usize = 0;
        var line_width: usize = 0;
        // Keep the last three wrapped lines. Each line boundary is a whole code point.
        while (true) {
            const byte_start = iter.i;
            const cp = iter.nextCodepoint() orelse break;
            const width = text.codepointWidth(cp);
            if (line_width + width > input_width) {
                lines[line_count % lines.len] = question[line_start..byte_start];
                line_count += 1;
                line_start = byte_start;
                line_width = 0;
            }
            line_width += width;
        }
        lines[line_count % lines.len] = question[line_start..];
        line_count += 1;
        if (line_width == input_width) {
            lines[line_count % lines.len] = "";
            line_count += 1;
            line_width = 0;
        }
        const visible_lines = @min(line_count, lines.len);
        const first_line = line_count - visible_lines;
        for (0..visible_lines) |line| {
            const row = input_row + @as(i64, @intCast(line));
            try target.putText(row, input_col, lines[(first_line + line) % lines.len]);
        }
        return .{
            .position = .{ .x = input_col + @as(i64, @intCast(line_width)), .y = input_row + @as(i64, @intCast(visible_lines - 1)) },
            .style = 6,
        };
    }

    try drawContent(target, 1, ws.row, pane_col, pane_width, frame.agent_message);
    const prompt: []const u8 = if (ws.col >= pane_col + 2) "> " else "";
    try target.putText(ws.row, pane_col, prompt);
    const input_col = pane_col + @as(i64, @intCast(prompt.len));
    // Keep one cell for the cursor at the end of the visible input.
    const visible_width: usize = @intCast(ws.col - input_col);
    const width = try text.displayWidth(frame.agent_question);
    const skip = width -| visible_width;
    const visible = try text.clipColumns(frame.agent_question, skip, visible_width);
    try target.putText(ws.row, input_col + @as(i64, @intCast(visible.offset)), visible.content);

    return .{ .position = .{ .x = input_col + @as(i64, @intCast(width - skip)), .y = ws.row }, .style = 6 };
}

fn drawContent(frame: TextFrame, first_row: u16, rows: u16, col: i64, max_width: usize, description: []const u8) !void {
    var row: i64 = first_row;
    var iter = std.mem.splitScalar(u8, description, '\n');
    while (row < rows) {
        var line = iter.next() orelse break;
        if (line.len == 0) {
            row += 1;
            continue;
        }
        while (row < rows and line.len != 0) {
            const chunk = try text.truncate(line, max_width);
            if (chunk.content.len == 0) break;
            try frame.putText(row, col, chunk.content);
            line = line[chunk.content.len..];
            row += 1;
        }
    }
}

fn frameCursor(ws: std.posix.winsize, frame: Frame) !Cursor {
    const position = if (frame.current_mode == .graph) frame.view.project(frame.view.cursor, ws.col, ws.row) else blk: {
        const offset = @min(frame.text_cursor, frame.description.len);
        const bounds = text.getLineBounds(frame.description, offset);
        const row = std.mem.count(u8, frame.description[0..bounds.start], "\n") + 1;
        const col = @as(usize, ws.col) / 2 + 2 + try text.displayWidth(frame.description[bounds.start..offset]);
        break :blk ScreenPosition{ .x = @intCast(col), .y = @intCast(row) };
    };
    return .{
        .position = .{
            .x = std.math.clamp(position.x, 1, ws.col),
            .y = std.math.clamp(position.y, 1, ws.row),
        },
        .style = if (frame.current_mode == .insert) 6 else 2,
    };
}

test "replacing a wide glyph erases its second terminal cell" {
    const old = [_]Cell{ .{ .glyph = '你', .kind = .wide }, .{ .kind = .continuation } };
    var cells = [_]Cell{ .{ .glyph = 'a' }, .{} };
    var buffer: [32]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);

    try std.testing.expect(try writeTextDiff(&writer, &old, .{ .cells = &cells, .cols = 2 }));
    try std.testing.expectEqualStrings("\x1b[1;1Ha ", writer.buffered());
}

test "cursor movement keeps Kitty edges and removing the last edge deletes the image" {
    const ws: std.posix.winsize = .{ .row = 10, .col = 20, .xpixel = 200, .ypixel = 200 };
    const allocator = std.testing.allocator;
    var display = RenderState.init(allocator, true);
    defer display.deinit();
    var output: std.Io.Writer.Allocating = .init(allocator);
    defer output.deinit();

    var parent = try graph.initNode(.{ .x = 0, .y = 3 }, .empty, 1);
    var child = try graph.initNode(.{ .x = 0, .y = -3 }, .empty, 2);
    child.parent = &parent;
    const nodes = [_]*Node{ &parent, &child };
    var frame: Frame = .{ .nodes = &nodes };
    try display.present(&output.writer, ws, frame);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "\x1b_Ga=T,") != null);

    output.writer.end = 0;
    frame.view.move(1, 0);
    try display.present(&output.writer, ws, frame);
    try std.testing.expectEqualStrings("\x1b[6;12H", output.written());

    output.writer.end = 0;
    try display.present(&output.writer, ws, frame);
    try std.testing.expectEqual(@as(usize, 0), output.written().len);

    output.writer.end = 0;
    frame.view.pan(1, 0);
    try display.present(&output.writer, ws, frame);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "\x1b_Ga=T,") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "\x1b[2J") == null);

    output.writer.end = 0;
    child.parent = null;
    frame.geometry_revision += 1;
    try display.present(&output.writer, ws, frame);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "\x1b_Ga=d,d=I,") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "\x1b_Ga=T,") == null);
}
