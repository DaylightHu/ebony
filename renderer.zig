const std = @import("std");
const graph = @import("graph.zig");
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

fn transform(viewport: Viewport, pos: Position) Position {
    var tpos = pos;   
    const width = viewport.right - viewport.left + 1;
    const height = viewport.bottom - viewport.top + 1;
    
    const cx: i16 = @intCast(viewport.left + @divTrunc(width, 2));
    const cy: i16 = @intCast(viewport.top + @divTrunc(height, 2)); 
       
    tpos.x += cx;
    tpos.y = cy - tpos.y;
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

pub fn clearScreen(writer: *std.Io.Writer) !void {
    try writer.print("\x1b[2J\x1b[H", .{});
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

fn drawBox(viewport: Viewport, writer: *std.Io.Writer, box: graph.BoundingBox, node: *const Node, border: Border, comptime is_preview: bool) !void {
    const bounds = visibleBoxBounds(viewport, box) orelse return;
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

pub fn drawEdges(ws: std.posix.winsize, writer: *std.Io.Writer, nodes: []const *Node, movingNode: ?*const Node, cursor: Position, 
                 allocator: std.mem.Allocator, scratch: *std.ArrayList(u8)) !void {
    const viewport = getViewport(ws, .graph);
    const cols: usize = ws.col;
    const rows: usize = ws.row;
    if (cols == 0 or rows == 0) return;
    
    var cells: []u8 = &.{};
    var inkBounds: Viewport = .{
        .left = viewport.left,
        .right = viewport.right,
        .top = viewport.top,
        .bottom = viewport.bottom,
    };
    
    for (nodes) |child| {
        const parent = child.*.parent orelse continue;
        const from = visibleNodeBounds(viewport, parent, movingNode, cursor) orelse continue;
        const to = visibleNodeBounds(viewport, child, movingNode, cursor) orelse continue; 
        
        if (cells.len == 0) {
            try scratch.resize(allocator, cols * rows);
            cells = scratch.*.items;
            @memset(cells, 0);
        }
        rasterizeEdge(cells, cols, from, to);
        inkBounds.left = @min(inkBounds.left, from.left, to.left);
        inkBounds.right = @max(inkBounds.right, from.left, to.left);
        inkBounds.top = @min(inkBounds.top, from.top, to.top);
        inkBounds.bottom = @max(inkBounds.bottom, from.bottom, to.bottom);
    }
    if (cells.len == 0) return;
    
    // 自然覆盖从中心点到节点框的距离
    // Boxes cover all edge dots, including the spaces around their titles
    for (nodes) |node| {
        const bounds = visibleNodeBounds(viewport, node, movingNode, cursor) orelse continue;
        const left: usize = @intCast(bounds.left - 1);
        const right: usize = @intCast(bounds.right);
        const top: usize = @intCast(bounds.top - 1);
        const bottom: usize = @intCast(bounds.bottom);
        for (top..bottom) |row| {
            const start = row * cols;
            @memset(cells[start + left .. start + right], 0);
        }
    }
    const left: usize = @intCast(inkBounds.left - 1);
    const right: usize = @intCast(inkBounds.right);
    const top: usize = @intCast(inkBounds.top - 1);
    const bottom: usize = @intCast(inkBounds.bottom);
    for (top..bottom) |row| {
        const start = row * cols;
        var inRun = false;
        for (cells[start + left .. start + right], left..) |mask, col| {
            if (mask == 0) {
                inRun = false;
                continue;
            }
            if (!inRun) {
                try writer.print("\x1b[{d};{d}H", .{row + 1, col + 1});
                inRun = true;
            }
            var utf8: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(0x2800 + @as(u21, mask), &utf8) catch unreachable;
            try writer.writeAll(utf8[0..len]);
        }
    }
}

fn visibleNodeBounds(viewport: Viewport, node: *const Node, movingNode: ?*const Node, cursor: Position) ?Viewport {
    var box = graph.getBoundingBox(node);
    if (node == movingNode) box.center = cursor;
    return visibleBoxBounds(viewport, box);
}

fn visibleBoxBounds(viewport: Viewport, box: graph.BoundingBox) ?Viewport {
    const pos = transform(viewport, box.center);
    const left = pos.x - @divTrunc(box.width, 2);
    const right = pos.x + @divTrunc(box.width, 2);
    const top = pos.y - @divTrunc(box.height, 2);
    const bottom = pos.y + @divTrunc(box.height, 2);

    if (left < viewport.left or top < viewport.top or right > viewport.right or bottom > viewport.bottom) return null;
    return .{
        .left = left,
        .right = right,
        .top = top,
        .bottom = bottom,
    };
}

fn rasterizeEdge(cells: []u8, cols: usize, from: Viewport, to: Viewport) void {
    const dotBits = [4][2]u8{
        .{0x01, 0x08},
        .{0x02, 0x10},
        .{0x04, 0x20},
        .{0x40, 0x80},
    };
    
    // 把从 1 开始编号的终端行列，换成从 0 开始编号的盲文点阵坐标
    // Convert 1-based box centers to 0-based positions on the 2-by-4 dot grid
    var x = (@divTrunc(from.left + from.right, 2) - 1) * 2 + 1;
    var y = (@divTrunc(from.top + from.bottom, 2) - 1) * 4 + 2;    
    const endX = (@divTrunc(to.left + to.right, 2) - 1) * 2 + 1;
    const endY = (@divTrunc(to.top + to.bottom, 2) - 1) * 4 + 2;    
    const dx: i32 = @intCast(@abs(endX - x));
    const dy: i32 = -@as(i32, @intCast(@abs(endY - y)));
    const stepX: i32 = if (x < endX) 1 else -1;
    const stepY: i32 = if (y < endY) 1 else -1; 
    var err = dx + dy;
    
    while (true) {
        const dotX: usize = @intCast(x);
        const dotY: usize = @intCast(y);
        cells[dotY / 4 * cols + dotX / 2] |= dotBits[dotY % 4][dotX % 2];
        if (x == endX and y == endY) break;
        
        const doubled = 2 * err;
        if (doubled >= dy) {
            err += dy;
            x += stepX;
        }
        if (doubled <= dx) {
            err += dx;
            y += stepY;
        }
    }
}

pub fn moveCursor(ws: std.posix.winsize, writer: *std.Io.Writer, currentMode: Mode, cursor: Position, textCursor: usize, description: []const u8) !void {
    switch (currentMode) {
        .graph => {
            const viewport = getViewport(ws, currentMode);
            const pos: Position = transform(viewport, cursor);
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
