const std = @import("std");
const agent = @import("agent.zig");
const ReplyLink = agent.Reply.Link;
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

pub fn editorTextWidth(ws: std.posix.winsize, agent_open: bool) usize {
    // Keep a cell for the cursor at the end of a line that fills the editor.
    if (agent_open) {
        const divider = agentDividerColumn(ws, false);
        return (if (divider == 0) ws.col else divider - 1) -| 1;
    }
    return @as(usize, ws.col) -| (@as(usize, graphCols(ws, .normal)) + 2);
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
const LinkIndex = u8;
const Cell = packed struct {
    glyph: u21 = ' ',
    kind: CellKind = .single,
    foreground: Foreground = .default,
    link: LinkIndex = 0,
};

const TextFrame = struct {
    cells: []Cell,
    cols: u16,
    reply_links: []const ReplyLink = &.{},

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
    agent_full_width: bool = false,
    agent_editor_mode: ?Mode = null,
    agent_question: []const u8 = "",
    agent_model: []const u8 = "",
    agent_message: []const u8 = "",
    agent_reply_links: []const ReplyLink = &.{},
    agent_reply_scroll: usize = 0,
    agent_reply_revision: u64 = 0,
    agent_weave: ?struct { sessions: *const agent.Sessions, phase: i64 } = null,

    fn weavePhase(self: Frame, node: *const Node) ?i64 {
        const weave = self.agent_weave orelse return null;
        return if (weave.sessions.isRunning(node.id)) weave.phase else null;
    }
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
const weave_image_base = 0x46000000;
const GridSize = struct { rows: u16, cols: u16 };

pub const RenderState = struct {
    allocator: std.mem.Allocator,
    kitty_edges: bool,
    previous: std.ArrayList(Cell) = .empty,
    next: std.ArrayList(Cell) = .empty,
    size: ?GridSize = null,
    cursor: ?Cursor = null,
    agent_reply_revision: u64 = 0,
    editor_top: usize = 0,
    edge_key: ?EdgeKey = null,
    has_edge_image: bool = false,
    weave_pixels: std.ArrayList(graphics.Pixel) = .empty,
    weave_images: u32 = 0,

    pub fn init(allocator: std.mem.Allocator, kitty_edges: bool) RenderState {
        return .{ .allocator = allocator, .kitty_edges = kitty_edges };
    }

    pub fn deinit(self: *RenderState) void {
        self.previous.deinit(self.allocator);
        self.next.deinit(self.allocator);
        self.weave_pixels.deinit(self.allocator);
    }

    pub fn present(self: *RenderState, writer: *std.Io.Writer, ws: std.posix.winsize, frame: Frame) !void {
        const size: GridSize = .{ .rows = ws.row, .cols = ws.col };
        const reset = !std.meta.eql(self.size, @as(?GridSize, size));
        const count = @as(usize, ws.row) * ws.col;
        try self.next.resize(self.allocator, count);
        @memset(self.next.items, .{});
        const next: TextFrame = .{ .cells = self.next.items, .cols = ws.col, .reply_links = frame.agent_reply_links };
        if (frame.current_mode == .graph) self.editor_top = 0;
        const cursor: ?Cursor = if (count != 0) try drawTextFrame(next, ws, frame, &self.editor_top) else null;

        // If a write fails partway through, the next presentation rebuilds the screen.
        errdefer self.size = null;
        if (reset) {
            try self.previous.resize(self.allocator, count);
            @memset(self.previous.items, .{});
            try writer.writeAll("\x1b[39m");
            try clearScreen(writer);
        }

        const edge_key: ?EdgeKey = if (self.kitty_edges and frame.current_mode != .agent and frame.agent_editor_mode == null) EdgeKey.fromFrame(ws, frame) else null;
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

        const weave_wrote = try self.drawWeaves(writer, next, ws, frame, edge_key);
        const text_wrote = try writeTextDiff(writer, self.previous.items, next, self.agent_reply_revision != frame.agent_reply_revision);
        if (cursor) |value| {
            if (reset or self.cursor == null or self.cursor.?.style != value.style) {
                try writer.print("\x1b[{d} q", .{value.style});
            }
            if (reset or text_wrote or edge_wrote or weave_wrote or !std.meta.eql(self.cursor, cursor)) {
                try writePosition(writer, value.position);
            }
        }
        try writer.flush();
        std.mem.swap(std.ArrayList(Cell), &self.previous, &self.next);
        self.size = size;
        self.cursor = cursor;
        self.agent_reply_revision = frame.agent_reply_revision;
        self.edge_key = edge_key;
        self.has_edge_image = has_edge_image;
    }

    fn drawWeaves(self: *RenderState, writer: *std.Io.Writer, target: TextFrame, ws: std.posix.winsize, frame: Frame, edge_key: ?EdgeKey) !bool {
        var images: u32 = 0;
        if (frame.agent_weave != null and frame.current_mode != .agent and frame.agent_editor_mode == null) {
            const viewport = getViewport(ws, frame.current_mode);
            for (frame.nodes) |node| {
                const phase = frame.weavePhase(node) orelse continue;
                const center = nodeCenter(frame.view, graphCols(ws, frame.current_mode), ws.row, node, frame.moving_node);
                const bounds = screenBox(center, graph.getBoundingBox(node));
                const weave = Weave.init(bounds, phase, node.id);
                const area = viewport.intersect(.{
                    .left = bounds.left - 1, .right = bounds.right + 1,
                    .top = bounds.top - 1, .bottom = bounds.bottom + 1,
                }) orelse continue;
                if (edge_key) |key| {
                    if (key.cell_width >= 2 and key.cell_height >= 4) {
                        const image = try self.weaveBitmap(weave, area, key.cell_width, key.cell_height, false);
                        images += 1;
                        self.weave_images = @max(self.weave_images, images);
                        try writePosition(writer, .{ .x = area.left, .y = area.top });
                        try image.draw(writer, self.allocator, weave_image_base + images, 1);
                        continue;
                    }
                }
                // Text terminals use the ring of empty cells around the box.
                const image = try self.weaveBitmap(weave, area, 2, 4, true);
                drawWeaveText(target, image, area, bounds);
            }
        }

        const wrote = self.weave_images != 0;
        for (images..self.weave_images) |slot| {
            try writer.print("\x1b_Ga=d,d=I,i={d},q=2\x1b\\", .{weave_image_base + slot + 1});
        }
        self.weave_images = images;
        return wrote;
    }

    fn weaveBitmap(self: *RenderState, weave: Weave, area: Viewport, cell_width: u16, cell_height: u16, text_grid: bool) !graphics.Bitmap {
        const width = @as(usize, @intCast(area.right - area.left + 1)) * cell_width;
        const height = @as(usize, @intCast(area.bottom - area.top + 1)) * cell_height;
        try self.weave_pixels.resize(self.allocator, width * height);
        @memset(self.weave_pixels.items, .{ 0, 0, 0, 0 });
        const image: graphics.Bitmap = .{ .pixels = self.weave_pixels.items, .width = width, .height = height };
        weave.paint(image, area, @floatFromInt(cell_width), @floatFromInt(cell_height), text_grid);
        return image;
    }
};

fn writePosition(writer: *std.Io.Writer, position: ScreenPosition) !void {
    try writer.print("\x1b[{d};{d}H", .{ position.y, position.x });
}

fn writeTextDiff(writer: *std.Io.Writer, previous: []const Cell, next: TextFrame, reply_changed: bool) !bool {
    var foreground: Foreground = .default;
    var active_link: LinkIndex = 0;
    var wrote = false;
    var next_column: usize = 0;
    for (previous, next.cells, 0..) |old, cell, index| {
        const col = index % next.cols + 1;
        if (col == 1) next_column = 0;
        if (cell.kind == .continuation) continue;
        if (std.meta.eql(old, cell) and !(reply_changed and cell.link != 0)) continue;

        if (col != next_column) {
            try writePosition(writer, .{ .x = @intCast(col), .y = @intCast(index / next.cols + 1) });
        }
        if (cell.foreground != foreground) {
            foreground = cell.foreground;
            try writer.writeAll(if (foreground == .red) "\x1b[91m" else "\x1b[39m");
        }
        if (cell.link != active_link) {
            active_link = cell.link;
            const url = if (active_link > 0) next.reply_links[active_link - 1].url else "";
            try writer.print("\x1b]8;;{s}\x1b\\", .{url});
        }
        var bytes: [4]u8 = undefined;
        const len = try std.unicode.utf8Encode(cell.glyph, &bytes);
        try writer.writeAll(bytes[0..len]);
        next_column = col + @as(usize, if (cell.kind == .wide) 2 else 1);
        wrote = true;
    }
    if (foreground != .default) try writer.writeAll("\x1b[39m");
    if (active_link != 0) try writer.writeAll("\x1b]8;;\x1b\\");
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

pub const weave_frame_ms = 50;
pub const weave_steps = 240;

const Weave = struct {
    bounds: Viewport,
    time: f32,
    offset: f32,

    fn init(bounds: Viewport, phase: i64, node_id: u64) Weave {
        return .{
            .bounds = bounds,
            .time = @as(f32, @floatFromInt(phase)) / weave_steps,
            .offset = @as(f32, @floatFromInt(node_id % 31)) / 31,
        };
    }

    fn brightness(weave: Weave, progress: f32, lane: f32, right_waves: f32, left_waves: f32) f32 {
        // The waves travel through the fixed grid. Full cycles keep the shimmer
        // continuous across the corner at the start of the perimeter and over time.
        const right = @sin(std.math.tau * (progress * right_waves - 7 * weave.time + weave.offset + 0.17 * lane));
        const left = @sin(std.math.tau * (progress * left_waves + 11 * weave.time - weave.offset - 0.21 * lane));
        const level = std.math.clamp((0.60 * right + 0.40 * left + 0.08) / 0.42, 0, 1);
        return 0.11 + 0.77 * level * level * (3 - 2 * level);
    }

    fn paint(weave: Weave, image: graphics.Bitmap, area: Viewport, cell_width: f32, cell_height: f32, text_grid: bool) void {
        const left = @as(f32, @floatFromInt(weave.bounds.left - area.left)) * cell_width + @floor(cell_width / 2);
        const row_offset: f32 = if (text_grid) 0.5 else 0;
        const top = @as(f32, @floatFromInt(weave.bounds.top - area.top)) * cell_height + @floor(cell_height / 2) + row_offset;
        const width = @as(f32, @floatFromInt(weave.bounds.right - weave.bounds.left)) * cell_width;
        const height = @as(f32, @floatFromInt(weave.bounds.bottom - weave.bounds.top)) * cell_height;
        const perimeter = 2 * (width + height);
        const right_waves = @max(1, @round(perimeter / (8.5 * cell_width)));
        const left_waves = @max(1, @round(perimeter / (3.8 * cell_width)));
        const pitch = @max(1, @min(cell_width * 0.48, cell_height * 0.26));
        const cols: i64 = @intFromFloat(@max(4, @round(width / pitch)));
        // Braille has four dot rows per cell. The outer lane needs at least a
        // two-dot row pitch to reach the neighboring cell past the box glyph.
        const row_pitch = if (text_grid) 2 else pitch;
        const rows: i64 = @intFromFloat(@max(4, @round(height / row_pitch)));
        const step_x = width / @as(f32, @floatFromInt(cols));
        const step_y = height / @as(f32, @floatFromInt(rows));
        const radius = @max(0.65, @min(cell_width * 0.11, cell_height * 0.055));
        const reach = radius + 0.5;

        // Four rows of lattice sites on each side of the box, two inside and
        // two outside. The bands are disjoint so corner dots are drawn once.
        const lanes = 2;
        const bands = [_]Viewport{
            .{ .left = -lanes, .right = cols + lanes - 1, .top = -lanes, .bottom = lanes - 1 },
            .{ .left = -lanes, .right = cols + lanes - 1, .top = rows - lanes, .bottom = rows + lanes - 1 },
            .{ .left = -lanes, .right = lanes - 1, .top = lanes, .bottom = rows - lanes - 1 },
            .{ .left = cols - lanes, .right = cols + lanes - 1, .top = lanes, .bottom = rows - lanes - 1 },
        };
        const clip: Viewport = .{
            .left = @intFromFloat(@ceil((-reach - left) / step_x - 0.5)),
            .right = @intFromFloat(@floor((@as(f32, @floatFromInt(image.width)) + reach - left) / step_x - 0.5)),
            .top = @intFromFloat(@ceil((-reach - top) / step_y - 0.5)),
            .bottom = @intFromFloat(@floor((@as(f32, @floatFromInt(image.height)) + reach - top) / step_y - 0.5)),
        };
        for (bands) |band| {
            const visible = clip.intersect(band) orelse continue;
            var row = visible.top;
            while (row <= visible.bottom) : (row += 1) {
                const y = (@as(f32, @floatFromInt(row)) + 0.5) * step_y;
                var col = visible.left;
                while (col <= visible.right) : (col += 1) {
                    const x = (@as(f32, @floatFromInt(col)) + 0.5) * step_x;
                    const at_top = y < height / 2;
                    const at_left = x < width / 2;
                    const dy = if (at_top) -y else y - height;
                    const dx = if (at_left) -x else x - width;
                    const side_x = std.math.clamp(x, 0, width);
                    const side_y = std.math.clamp(y, 0, height);
                    const horizontal = @abs(dy) <= @abs(dx);
                    const distance = if (horizontal)
                        (if (at_top) side_x else 2 * width + height - side_x)
                    else
                        (if (at_left) perimeter - side_y else width + side_y);
                    const lane = if (horizontal) dy / step_y else dx / step_x;
                    const opacity = weave.brightness(distance / perimeter, lane, right_waves, left_waves);
                    plotWeaveDot(image, left + x, top + y, radius, opacity);
                }
            }
        }
    }
};

fn plotWeaveDot(image: graphics.Bitmap, x: f32, y: f32, radius: f32, opacity: f32) void {
    const reach = radius + 0.5;
    const width: f32 = @floatFromInt(image.width);
    const height: f32 = @floatFromInt(image.height);
    const left: usize = @intFromFloat(std.math.clamp(@floor(x - reach), 0, width));
    const top: usize = @intFromFloat(std.math.clamp(@floor(y - reach), 0, height));
    const right: usize = @intFromFloat(std.math.clamp(@ceil(x + reach), 0, width));
    const bottom: usize = @intFromFloat(std.math.clamp(@ceil(y + reach), 0, height));
    for (top..bottom) |row| {
        for (left..right) |col| {
            const dx = @as(f32, @floatFromInt(col)) + 0.5 - x;
            const dy = @as(f32, @floatFromInt(row)) + 0.5 - y;
            const coverage = std.math.clamp(reach - @sqrt(dx * dx + dy * dy), 0, 1);
            const alpha: u8 = @intFromFloat(255 * opacity * coverage);
            const pixel = &image.pixels[row * image.width + col];
            if (alpha > pixel[3]) pixel.* = .{ 0xb8, 0xc5, 0xd8, alpha };
        }
    }
}

fn drawWeaveText(frame: TextFrame, image: graphics.Bitmap, area: Viewport, bounds: Viewport) void {
    const dot_bits = [4][2]u21{ .{ 1, 8 }, .{ 2, 16 }, .{ 4, 32 }, .{ 64, 128 } };
    for (0..image.height / 4) |row| {
        const screen_row = area.top + @as(i64, @intCast(row));
        const cells = frame.row(screen_row);
        const start: usize = @intCast(area.left - 1);
        for (cells[start..][0 .. image.width / 2], 0..) |*cell, col| {
            const screen_col = area.left + @as(i64, @intCast(col));
            if (screen_row >= bounds.top and screen_row <= bounds.bottom and
                screen_col >= bounds.left and screen_col <= bounds.right) continue;
            if (!std.meta.eql(cell.*, Cell{})) continue;
            var dots: u21 = 0;
            for (dot_bits, 0..) |bits, dy| {
                for (bits, 0..) |bit, dx| {
                    const pixel = image.pixels[(row * 4 + dy) * image.width + col * 2 + dx];
                    if (pixel[3] >= 72) dots |= bit;
                }
            }
            if (dots != 0) cell.glyph = 0x2800 | dots;
        }
    }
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

fn agentDividerColumn(ws: std.posix.winsize, full_width: bool) u16 {
    return if (full_width or ws.col < 72) 0 else graphCols(ws, .normal) + 1;
}

fn drawDivider(target: TextFrame, rows: u16, col: u16) void {
    for (0..rows) |y| target.putGlyph(@intCast(y + 1), col, heavyBorder.vertical, 1, .default);
}

fn drawTextFrame(target: TextFrame, ws: std.posix.winsize, frame: Frame, editor_top: *usize) !Cursor {
    if (frame.current_mode == .agent or frame.agent_editor_mode != null) {
        const divider = agentDividerColumn(ws, frame.agent_full_width);
        const editor_mode = frame.agent_editor_mode orelse .normal;
        const agent_focused = frame.current_mode == .agent;
        if (divider == 0) {
            // Narrow terminals show the focused pane at full width.
            if (agent_focused) return drawAgentPane(target, ws, 1, frame);
            return drawEditorPane(target, ws.row, 1, ws.col, editor_mode, frame, editor_top);
        }

        drawDivider(target, ws.row, divider);
        const editor_cursor = try drawEditorPane(target, ws.row, 1, divider - 1, editor_mode, frame, editor_top);
        const agent_cursor = try drawAgentPane(target, ws, divider + 1, frame);
        return if (agent_focused) agent_cursor else editor_cursor;
    }

    const divider = graphCols(ws, .normal) + 1;
    const pane_col = divider + 1;
    if (frame.current_mode != .graph) drawDivider(target, ws.row, divider);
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
        return drawEditorPane(target, ws.row, pane_col, ws.col, frame.current_mode, frame, editor_top);
    }
    try drawStatus(target, ws.row, pane_col, ws.col, frame.message);
    const position = frame.view.project(frame.view.cursor, ws.col, ws.row);
    return .{
        .position = .{
            .x = std.math.clamp(position.x, 1, ws.col),
            .y = std.math.clamp(position.y, 1, ws.row),
        },
        .style = 2,
    };
}

fn drawEditorPane(target: TextFrame, rows: u16, first_col: u16, last_col: u16, editor_mode: Mode, frame: Frame, editor_top: *usize) !Cursor {
    const pane_width = (@as(usize, last_col) + 1) -| first_col;
    const text_width = pane_width -| 1;
    const caret = try text.visualCursor(frame.description, frame.text_cursor, text_width);
    const body_rows: usize = rows -| 1;
    editor_top.* = @min(editor_top.*, caret.row);
    editor_top.* = @max(editor_top.*, caret.row -| (body_rows -| 1));
    if (pane_width >= 4) try drawContent(target, 1, rows, first_col, text_width, frame.description, editor_top.*, &.{});
    const flag = if (editor_mode == .normal) " --NORMAL--" else " --INSERT--";
    try target.putText(rows, first_col, flag);
    try drawStatus(target, rows, first_col, last_col, frame.message);
    return .{
        .position = .{
            .x = @min(last_col, @as(i64, first_col) + @as(i64, @intCast(caret.col))),
            .y = @intCast(caret.row - editor_top.* + 1),
        },
        .style = if (editor_mode == .insert) 6 else 2,
    };
}

fn drawStatus(target: TextFrame, row: u16, first_col: u16, last_col: u16, message: []const u8) !void {
    if (message.len == 0 or first_col >= last_col) return;
    const visible = try text.truncate(message, last_col - first_col);
    target.clear(row, first_col, last_col);
    try target.putText(row, first_col, visible.content);
}

const agent_input_rows = 3;
const agent_box_height = agent_input_rows + 2;

fn agentReplyRows(ws: std.posix.winsize, width: usize) u16 {
    return if (ws.row > agent_box_height and width >= 12) ws.row - agent_box_height else ws.row -| 1;
}

pub fn agentReplyLimit(ws: std.posix.winsize, reply: []const u8, full_width: bool) !usize {
    const width = ws.col -| agentDividerColumn(ws, full_width);
    var lines = text.VisualLines.init(reply, width);
    var rows: usize = 0;
    while (try lines.next()) |_| rows += 1;
    return rows -| agentReplyRows(ws, width);
}

fn drawAgentPane(target: TextFrame, ws: std.posix.winsize, pane_col: i64, frame: Frame) !Cursor {
    const pane_width: usize = @intCast(ws.col - pane_col + 1);
    const reply_end = agentReplyRows(ws, pane_width) + 1;
    const scroll = if (frame.agent_reply_scroll == 0) 0 else @min(frame.agent_reply_scroll, try agentReplyLimit(ws, frame.agent_message, frame.agent_full_width));
    try drawContent(target, 1, reply_end, pane_col, pane_width, frame.agent_message, scroll, target.reply_links);
    if (reply_end < ws.row) {
        var lines: [agent_input_rows][]const u8 = undefined;
        const top = reply_end;
        const box: Viewport = .{ .left = pane_col + 1, .right = @as(i64, ws.col) - 1, .top = top, .bottom = ws.row };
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

fn drawContent(frame: TextFrame, first_row: u16, rows: u16, col: i64, max_width: usize, description: []const u8, scroll: usize, links: []const ReplyLink) !void {
    if (first_row >= rows or max_width == 0 or description.len == 0) return;
    var lines = text.VisualLines.init(description, max_width);
    for (0..scroll) |_| {
        _ = (try lines.next()) orelse return;
    }
    var row: i64 = first_row;
    while (row < rows) : (row += 1) {
        const line = (try lines.next()) orelse break;
        try frame.putText(row, col, description[line.start..line.end]);
        for (links, 0..) |link, index| {
            if (line.end <= link.start or line.start >= link.end) continue;
            const start = @max(line.start, link.start);
            const skip = try text.displayWidth(description[line.start..start]);
            const end = @min(line.end, link.end);
            const width = @min(max_width -| skip, try text.displayWidth(description[start..end]));
            const first = @as(usize, @intCast(col - 1)) + skip;
            for (frame.row(row)[first..][0..width]) |*cell| cell.link = @intCast(index + 1);
            break;
        }
    }
}

test "an Agent source keeps one hyperlink target across wrapped rows" {
    const ws: std.posix.winsize = .{ .row = 12, .col = 36, .xpixel = 0, .ypixel = 0 };
    const before_link = "Tree\n\nReferences\n[1] Read — Guide\n    ";
    const host = "documentation-and-reference-library.example.org";
    const url = "https://" ++ host ++ "/guide/collective-operations.html";
    const label = host ++ " ↗";
    var display = RenderState.init(std.testing.allocator, false);
    defer display.deinit();
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try display.present(&output.writer, ws, .{
        .nodes = &.{},
        .current_mode = .agent,
        .agent_message = before_link ++ label,
        .agent_reply_links = &.{.{ .start = before_link.len, .end = before_link.len + label.len, .url = url }},
    });

    const rendered: TextFrame = .{ .cells = display.previous.items, .cols = ws.col };
    try std.testing.expectEqual(@as(LinkIndex, 1), rendered.row(5)[4].link);
    try std.testing.expectEqual(@as(LinkIndex, 1), rendered.row(6)[0].link);
    try std.testing.expect(std.mem.find(u8, output.written(), "\x1b]8;;" ++ url ++ "\x1b\\") != null);
}
