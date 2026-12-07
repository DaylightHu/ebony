const std = @import("std");
const graph = @import("graph.zig");
const renderer = @import("renderer.zig");
const mode = @import("mode.zig");
const input = @import("input.zig");
const text = @import("text.zig");

const Node = graph.Node;
const Position = graph.Position;
const Mode = mode.Mode;

fn processKeyPress(
    keyBytes: []const u8, 
    nodes: *std.ArrayList(*Node), 
    activeNode: *?*Node, 
    pendingMove: *?*Node,
    currentMode: *Mode, 
    allocator: std.mem.Allocator, 
    cursor: *Position, 
    textCursor: *usize,
    editMessage: *[]const u8,
    ) !bool {
    const key = keyBytes[0];
    switch (currentMode.*) {
        .graph => {
            switch(key) {
                'h' => cursor.*.x -= 1,
                'l' => cursor.*.x += 1,
                'j' => cursor.*.y -= 1,
                'k' => cursor.*.y += 1,
                'a' => {
                    graph.createNode(nodes, allocator, cursor.*) catch |err| {
                        if (err == error.NodeOverlap) {} else {
                            return err;
                        }
                    };
                },
                'd' => {
                    const node = graph.removeNodeAtCursor(nodes, cursor.*) catch return false;
                    if (activeNode.* == node) activeNode.* = null;
                    if (pendingMove.* == node) pendingMove.* = null;
                    graph.destroyNode(node, allocator);
                },
                'x' => {
                    pendingMove.* = graph.getNodeAtCursor(nodes, cursor.*) catch return false;
                },
                'p' => {
                    const node = pendingMove.* orelse return false;
                    graph.moveNode(nodes.items, node, cursor.*) catch |err| {
                        if (err == error.NodeOverlap) return false;
                    };
                    pendingMove.* = null;   
                },
                '\x1b' => pendingMove.* = null,
                '\r', '\n' => {
                    activeNode.* = graph.getNodeAtCursor(nodes, cursor.*) catch |err| {
                        if (err == error.NodeNotFound) {
                            return false;
                        } else {
                            return err;
                        }
                    };
                    textCursor.* = 0;
                    mode.changeMode(currentMode, .normal);    
                },
                'q' => return true,
                else => {},
            }
        },
        .normal => {
            const content: []const u8 = if (activeNode.*) |node|
                node.description.items
            else
                "";
        
            switch (key) {
                'i' => {
                    if (currentMode.* == .normal)
                        mode.changeMode(currentMode, .insert);
                },
                '\r', '\n' => {
                    const child = activeNode.* orelse return false;
                    const bounds = text.getLineBounds(content, textCursor.*);
                    if (bounds.start == 0) return false;
                    const line = std.mem.trim(u8, content[bounds.start..bounds.end], "\t\r");
                    if (!std.mem.startsWith(u8, line, "->")) return false;
                    const title = std.mem.trim(u8, line[2..], "\t\r");
                    if (title.len == 0) {
                        editMessage.* = "Expected -> <title>";
                        return false;
                    }
                    graph.setParent(nodes.items, child, title) catch |err| {
                        editMessage.* = switch (err) {
                            error.ParentNotFound => "Parent title not found",
                            error.AmbiguiousParentTitle => "Duplicate parent title: rename a node",
                            error.ParentAlreadySet => "Node already set",
                            error.ParentCycle => "Link could create a cycle",
                        };
                        return false;
                    };
                    editMessage.* = "Parent linked";            
                },
        
                '\x1b' => {
                    mode.changeMode(
                        currentMode,
                        if (currentMode.* == .insert)
                            .normal
                        else
                            .graph,
                    );
                },
        
                'j', 'k' => {
                    textCursor.* = try text.moveVertical(
                        content,
                        textCursor.*,
                        key == 'j',
                    );
                },
        
                'h' => {
                    if (currentMode.* != .normal)
                        return false;
        
                    const bounds = text.getLineBounds(
                        content, textCursor.*,
                    );
        
                    if (textCursor.* > bounds.start) {
                        textCursor.* -= 1;
        
                        while (textCursor.* > bounds.start and
                            (content[textCursor.*] & 0xc0) == 0x80)
                        {
                            textCursor.* -= 1;
                        }
                    }
                },
        
                'l' => {
                    if (currentMode.* != .normal)
                        return false;
        
                    const bounds = text.getLineBounds(
                        content, textCursor.*,
                    );
        
                    if (textCursor.* < bounds.end) {
                        textCursor.* += 1;
        
                        while (textCursor.* < bounds.end and
                            (content[textCursor.*] & 0xc0) == 0x80)
                        {
                            textCursor.* += 1;
                        }
                    }
                },
        
                else => {},
            }
        },
        .insert => {
            switch(key) {
                '\x1b' => mode.changeMode(currentMode, .normal),
                '\r', '\n', ' '...'~', 0xc2...0xf4 => {
                    const node = activeNode.* orelse return false;
                    const bytes: []const u8 = if (key == '\r') "\n" else keyBytes;
                    
                    graph.insertText(nodes.items, node, allocator, textCursor.*, bytes) catch |err| {
                        if (err == error.NodeOverlap or err == error.NodeTooWide) {
                            return false;
                        } else {
                            return err;
                        }
                    };
                    
                    textCursor.* += keyBytes.len;
                },
                '\x08', '\x7f' => {
                    const node = activeNode.* orelse return false;
                    textCursor.* = graph.deleteText(nodes.items, node,textCursor.*) catch |err| {                       
                        if (err == error.NodeOverlap or err == error.NodeTooWide) {
                            return false;
                        } else {
                            return err;
                        }
                    };
                },
                else => {},
            }            
        }
    }
    return false;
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
    var buffer_reader: [64]u8 = undefined;
    var reader = std.Io.File.stdin().reader(io, &buffer_reader);
    
    var buffer_writer: [1024]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer_writer);
    
    const allocator = init.gpa;
    var nodes: std.ArrayList(*Node) = .empty;
    defer {
        for (nodes.items) |node| {
            graph.destroyNode(node, allocator);
        }
        nodes.deinit(allocator);
    }
    
    var activeNode: ?*Node = null;
    var pendingMove: ?*Node = null;
    var currentMode: Mode = .graph; 
            
    var cursor: graph.Position = .{ .x = 0, .y = 0 };
    var textCursor: usize = 0;
    var editMessage: []const u8 = "";
    var utf8Input: input.Utf8Input = .{};
               
    try renderer.initScreen(io);
    defer renderer.deinitScreen(io) catch {};

    const kittyGraphics = std.mem.eql(u8, init.environ_map.get("TERM") orelse "", "xterm-kitty");
    var edges: renderer.EdgeLayer = .{ .compressed = .init(allocator) };
    defer {
        edges.remove(&writer.interface) catch {};
        writer.flush() catch {};
        edges.deinit();
    }
    var edgesDirty = true;

    var dirty = true;
    
    var previousWs: ?std.posix.winsize = null;
    
    while (true) {
        const ws = try renderer.getScreenSize(io);
        const resized = if (previousWs) |previous|
            previous.row != ws.row or previous.col != ws.col
        else
            true;
        const pixelsResized = if (previousWs) |previous|
            previous.xpixel != ws.xpixel or previous.ypixel != ws.ypixel
        else
            true;
        if (resized and currentMode == .graph) {
            cursor = renderer.clampGraphCursor(ws, cursor);
        }
        if (dirty or resized or (kittyGraphics and pixelsResized)) {
            if (edges.visible) {
                try renderer.clearText(&writer.interface);
            } else {
                try renderer.clearScreen(&writer.interface);
            }
            const movingNode = if (currentMode == .graph) pendingMove else null;

            for (nodes.items) |node| {
                if (node == movingNode) continue;
                try renderer.drawNode(ws, &writer.interface, node, currentMode, cursor);
            }

            if (movingNode) |node| {
                try renderer.drawMovePreview(ws, &writer.interface, node, cursor);
            }
            
            const description = if (activeNode) |node| node.description.items else "";
            if (currentMode == .normal or currentMode == .insert) {
                try renderer.drawEditPane(ws, &writer.interface, description, currentMode);
                if (editMessage.len != 0) {
                    try renderer.drawEditMessage(ws, &writer.interface, editMessage);
                }
            }
            if (kittyGraphics and (edgesDirty or resized or pixelsResized)) {
                try edges.draw(ws, &writer.interface, nodes.items, currentMode, movingNode, cursor);
                edgesDirty = false;
            }
            try renderer.moveCursor(ws, &writer.interface, currentMode, cursor, textCursor, description);
            
            try writer.flush();
            dirty = false;
            previousWs = ws;
        }
        if (reader.interface.bufferedLen() > 0 or try input.waitForInput(fd, 100)){
            const byte = try reader.interface.takeByte();
            const keyBytes = utf8Input.push(byte) orelse continue;
            const previousCursor = cursor;
            const previousTextCursor = textCursor;
            const previousMode = currentMode;
            const previousPendingMove = pendingMove;
            const previousNodeCount = nodes.items.len;
            const previousParent = if (activeNode) |node| node.parent else null;
            const previousBoxWidth = if (activeNode) |node| node.boxWidth else 0;
            const previousEditMessage = editMessage;
            editMessage = "";
            
            if (try processKeyPress(keyBytes, &nodes, &activeNode, &pendingMove, &currentMode, allocator, &cursor, &textCursor, &editMessage)) break;
            if (currentMode == .graph) cursor = renderer.clampGraphCursor(ws, cursor);
            if ((currentMode != previousMode) and (previousMode == .insert or currentMode == .insert)) {
                const style: u8 = if (currentMode == .insert) 6 else 2;
                try renderer.setCursorStyle(io, style);
            }
            edgesDirty = nodes.items.len != previousNodeCount or
                (currentMode == .graph) != (previousMode == .graph) or
                pendingMove != previousPendingMove or
                (pendingMove != null and !std.meta.eql(cursor, previousCursor)) or
                (if (activeNode) |node| node.parent else null) != previousParent or
                (if (activeNode) |node| node.boxWidth else 0) != previousBoxWidth;
            dirty = edgesDirty or
                !std.meta.eql(cursor, previousCursor) or
                textCursor != previousTextCursor or 
                currentMode != previousMode or
                pendingMove != previousPendingMove or
                !std.mem.eql(u8, editMessage, previousEditMessage);
        }
    }
}
