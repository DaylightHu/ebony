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
const LinkIndex = u32;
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
    agent_help: []const u8 = "",
    agent_model: []const u8 = "",
    agent_message: []const u8 = "",
    agent_reply_links: []const ReplyLink = &.{},
    agent_reply_scroll: usize = 0,
    agent_reply_revision: u64 = 0,
    agent_sessions: ?*const agent.Sessions = null,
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
const robot_badge_width = 6;
const RobotBadge = packed struct { seam: u16, row: u16, width: u16 };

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
    robot_badges: std.ArrayList(RobotBadge) = .empty,
    previous_badges: std.ArrayList(RobotBadge) = .empty,

    pub fn init(allocator: std.mem.Allocator, kitty_edges: bool) RenderState {
        return .{ .allocator = allocator, .kitty_edges = kitty_edges };
    }

    pub fn deinit(self: *RenderState) void {
        self.previous.deinit(self.allocator);
        self.next.deinit(self.allocator);
        self.robot_badges.deinit(self.allocator);
        self.previous_badges.deinit(self.allocator);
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
        const edge_key: ?EdgeKey = if (self.kitty_edges and frame.current_mode != .agent and frame.agent_editor_mode == null) EdgeKey.fromFrame(ws, frame) else null;
        const pixel_badges = if (edge_key) |key| key.cell_width != 0 and key.cell_height != 0 else false;
        self.robot_badges.clearRetainingCapacity();
        try self.drawRobotBadges(next, ws, frame, pixel_badges);

        // If a write fails partway through, the next presentation rebuilds the screen.
        errdefer self.size = null;
        if (reset) {
            try self.previous.resize(self.allocator, count);
            @memset(self.previous.items, .{});
            try writer.writeAll("\x1b[39m");
            try clearScreen(writer);
        }

        var has_edge_image = self.has_edge_image;
        var edge_wrote = false;
        if (reset or !std.meta.eql(self.edge_key, edge_key) or !std.mem.eql(RobotBadge, self.previous_badges.items, self.robot_badges.items)) {
            has_edge_image = if (edge_key != null)
                try drawEdges(ws, writer, frame, self.robot_badges.items, self.allocator)
            else
                false;
            edge_wrote = has_edge_image or self.has_edge_image;
            if (!has_edge_image and self.has_edge_image) {
                try writer.print("\x1b_Ga=d,d=I,i={d},q=2\x1b\\", .{edge_image_id});
            }
        }

        const text_wrote = try writeTextDiff(writer, self.previous.items, next, self.agent_reply_revision != frame.agent_reply_revision);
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
        std.mem.swap(std.ArrayList(RobotBadge), &self.previous_badges, &self.robot_badges);
        self.size = size;
        self.cursor = cursor;
        self.agent_reply_revision = frame.agent_reply_revision;
        self.edge_key = edge_key;
        self.has_edge_image = has_edge_image;
    }

    fn drawRobotBadges(self: *RenderState, target: TextFrame, ws: std.posix.winsize, frame: Frame, use_pixels: bool) !void {
        const sessions = frame.agent_sessions orelse return;
        const viewport = getViewport(ws, frame.current_mode);
        const cols = graphCols(ws, frame.current_mode);
        const preview = if (frame.moving_node) |moving_node|
            screenBox(frame.view.project(frame.view.cursor, cols, ws.row), graph.getBoundingBox(moving_node))
        else
            null;
        for (frame.nodes) |node| {
            if (!sessions.isRunning(node.id)) continue;
            const moving = node == frame.moving_node;
            const box = graph.getBoundingBox(node);
            const center = nodeCenter(frame.view, cols, ws.row, node, frame.moving_node);
            const bounds = screenBox(center, box);
            const outside: Viewport = .{
                .left = bounds.right, .right = bounds.right + robot_badge_width,
                .top = bounds.top, .bottom = bounds.bottom,
            };
            const heavy = moving or graph.inBoundingBox(box, frame.view.cursor);
            var border = if (heavy) heavyBorder else lightBorder;
            const color: Foreground = if (moving) .red else .default;
            const inside = !robotBadgeFits(target, viewport, outside);
            const area = if (inside) blk: {
                var visible = viewport.intersect(bounds) orelse continue;
                if (preview) |cover| {
                    if (!moving and visible.intersect(cover) != null) {
                        if (cover.right < visible.right) {
                            visible.left = cover.right + 1;
                        } else {
                            visible.right = cover.left - 1;
                        }
                        if (visible.left > visible.right) continue;
                    }
                }
                if (visible.right - visible.left < 2 or visible.top != bounds.top or visible.bottom != bounds.bottom) {
                    const row = std.math.clamp(center.y, visible.top, visible.bottom);
                    const col = @max(visible.left, visible.right - 1);
                    target.putGlyph(row, col, robot_mark, 1, color);
                    continue;
                }
                const left = @max(visible.left, visible.right - robot_badge_width);
                // Clearing the title through TextFrame also clears any wide glyph across the divider.
                target.clear(center.y, left, visible.right);
                target.putGlyph(center.y, left, border.vertical, 1, color);
                break :blk Viewport{ .left = left, .right = visible.right, .top = visible.top, .bottom = visible.bottom };
            } else blk: {
                const seam: usize = @intCast(outside.left - 1);
                if (target.row(outside.top)[seam].glyph != border.top_right or
                    target.row(outside.bottom)[seam].glyph != border.bottom_right) continue;
                break :blk outside;
            };

            if (area.left != bounds.left) {
                border.top_left = if (heavy) '┳' else '┬';
                border.bottom_left = if (heavy) '┻' else '┴';
            }
            drawHorizontal(target, area.top, area, area, border, true, color);
            drawHorizontal(target, area.bottom, area, area, border, false, color);
            target.putGlyph(center.y, area.right, border.vertical, 1, color);

            const width: u16 = @intCast(area.right - area.left);
            if (use_pixels) {
                try self.robot_badges.append(self.allocator, .{ .seam = @intCast(area.left), .row = @intCast(center.y), .width = width });
            } else if (width == robot_badge_width) {
                try target.putText(center.y, area.left + 1, robot_text);
            } else {
                target.putGlyph(center.y, area.left + width / 2, robot_mark, 1, color);
            }
        }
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

fn graphBitmap(allocator: std.mem.Allocator, width: usize, height: usize) !graphics.Bitmap {
    const pixels = try allocator.alloc(graphics.Pixel, width * height);
    @memset(pixels, .{ 0, 0, 0, 0 });
    return .{ .pixels = pixels, .width = width, .height = height };
}

fn drawEdges(
    ws: std.posix.winsize,
    writer: *std.Io.Writer,
    frame: Frame,
    robot_badges: []const RobotBadge,
    allocator: std.mem.Allocator,
) !bool {
    const cols = graphCols(ws, frame.current_mode);
    if (cols == 0 or ws.row == 0) return false;
    const cellWidth: i32 = ws.xpixel / ws.col;
    const cellHeight: i32 = ws.ypixel / ws.row;
    if (cellWidth == 0 or cellHeight == 0) return false;

    const width: usize = @intCast(@as(i32, cols) * cellWidth);
    const height: usize = @intCast(@as(i32, ws.row) * cellHeight);
    var bitmap: ?graphics.Bitmap = if (robot_badges.len == 0) null else try graphBitmap(allocator, width, height);
    defer if (bitmap) |image| allocator.free(image.pixels);

    for (frame.nodes) |node| {
        const edge = graph.getEdge(node) orelse continue;
        const from = pixelPosition(nodeCenter(frame.view, cols, ws.row, edge.parent, frame.moving_node), cellWidth, cellHeight);
        const to = pixelPosition(nodeCenter(frame.view, cols, ws.row, edge.child, frame.moving_node), cellWidth, cellHeight);
        const line = clipLine(from, to, @intCast(width), @intCast(height)) orelse continue;

        if (bitmap == null) bitmap = try graphBitmap(allocator, width, height);
        bitmap.?.drawLine(line.from, line.to);
    }

    const image = bitmap orelse return false;
    const viewport = getViewport(ws, frame.current_mode);
    for (frame.nodes) |node| {
        const bounds = screenBox(nodeCenter(frame.view, cols, ws.row, node, frame.moving_node), graph.getBoundingBox(node));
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

    for (robot_badges) |badge| drawRobot(image, badge, cellWidth, cellHeight);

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

const robot_sprite = [_][]const u8{
    "..............###..............",
    ".............#...#.............",
    "..............###..............",
    "...............#...............",
    "...............#...............",
    "...............#...............",
    ".........#############.........",
    ".......#...............#.......",
    "......#.................#......",
    ".....#...................#.....",
    ".....#...####.....####...#.....",
    "..####...#..#.....#..#...####..",
    ".#...#...#.##.....#.##...#...#.",
    ".#...#...#..#.....#..#...#...#.",
    ".#...#...####.....####...#...#.",
    ".#...#...................#...#.",
    ".#...#...................#...#.",
    "..####....###########....####..",
    ".....#...#..#..#..#..#...#.....",
    ".....#...#..#..#..#..#...#.....",
    ".....#....###########....#.....",
    "......#.................#......",
    "........###############........",
};
const robot_text = "⠰⣪⣉⣕⠆";
const robot_mark = '⠿';

fn robotBadgeFits(frame: TextFrame, viewport: Viewport, area: Viewport) bool {
    if (area.left < viewport.left or area.right > viewport.right or
        area.top < viewport.top or area.bottom > viewport.bottom) return false;
    const first: usize = @intCast(area.left);
    const end: usize = @intCast(area.right);
    var row = area.top;
    while (row <= area.bottom) : (row += 1) {
        for (frame.row(row)[first..end]) |cell| {
            if (!std.meta.eql(cell, Cell{})) return false;
        }
    }
    return true;
}

fn drawRobot(image: graphics.Bitmap, badge: RobotBadge, cell_width: i32, cell_height: i32) void {
    const seam = pixelPosition(.{ .x = badge.seam, .y = badge.row }, cell_width, cell_height);
    const left: i32 = @intCast(seam.x);
    const right = left + @as(i32, badge.width) * cell_width;
    const center_y: i32 = @intCast(seam.y);
    const top = center_y - cell_height;
    const bottom = center_y + cell_height;
    image.clearBox(.{ .x = left, .y = top }, .{ .x = right, .y = bottom });

    const width: f32 = robot_sprite[0].len;
    const height: f32 = robot_sprite.len;
    const scale = 0.91 * @min(@as(f32, @floatFromInt(right - left)) / width, @as(f32, @floatFromInt(bottom - top)) / height);
    const x_origin = (@as(f32, @floatFromInt(left + right)) - (width - 1) * scale) / 2;
    const y_origin = @as(f32, @floatFromInt(center_y)) - (height - 1) * scale / 2;
    const radius = @max(0.55, 0.34 * scale);
    for (robot_sprite, 0..) |row, dy| {
        const y = y_origin + @as(f32, @floatFromInt(dy)) * scale;
        for (row, 0..) |dot, dx| {
            if (dot == '.') continue;
            const x = x_origin + @as(f32, @floatFromInt(dx)) * scale;
            const reach = radius + 0.5;
            const first_x: i32 = @intFromFloat(@floor(x - reach));
            const first_y: i32 = @intFromFloat(@floor(y - reach));
            const last_x: i32 = @intFromFloat(@ceil(x + reach));
            const last_y: i32 = @intFromFloat(@ceil(y + reach));
            var py = @max(top + 1, first_y);
            while (py < @min(bottom, last_y)) : (py += 1) {
                var px = @max(left + 1, first_x);
                while (px < @min(right, last_x)) : (px += 1) {
                    const offset_x = @as(f32, @floatFromInt(px)) - x;
                    const offset_y = @as(f32, @floatFromInt(py)) - y;
                    const alpha: u8 = @intFromFloat(255 * std.math.clamp(reach - @sqrt(offset_x * offset_x + offset_y * offset_y), 0, 1));
                    const pixel = &image.pixels[@as(usize, @intCast(py)) * image.width + @as(usize, @intCast(px))];
                    if (alpha > pixel[3]) pixel.* = .{ 0xc5, 0xd0, 0xdf, alpha };
                }
            }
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

        if (frame.agent_help.len != 0) {
            const inner_width: usize = @intCast(box.right - box.left - 3);
            const help = try text.clipColumns(frame.agent_help, 0, inner_width);
            target.clear(box.bottom, box.left + 1, box.left + 2 + @as(i64, @intCast(try text.displayWidth(help.content))));
            try target.putText(box.bottom, box.left + 2, help.content);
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

test "an Agent source is still clickable beyond 255 links" {
    const last_url = "https://example.org/last";
    var description: [513]u8 = undefined;
    var links: [257]ReplyLink = undefined;
    for (&links, 0..) |*link, index| {
        link.* = .{ .start = index * 2, .end = index * 2 + 1, .url = "https://example.org/first" };
    }
    for (0..256) |index| description[index * 2 ..][0..2].* = "A\n".*;
    description[512] = 'B';
    links[256].url = last_url;
    const ws: std.posix.winsize = .{ .row = 12, .col = 36, .xpixel = 0, .ypixel = 0 };
    var display = RenderState.init(std.testing.allocator, false);
    defer display.deinit();
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try display.present(&output.writer, ws, .{
        .nodes = &.{},
        .current_mode = .agent,
        .agent_message = &description,
        .agent_reply_links = &links,
        .agent_reply_scroll = 256,
    });
    try std.testing.expect(std.mem.find(u8, output.written(), "\x1b]8;;" ++ last_url ++ "\x1b\\") != null);
}
