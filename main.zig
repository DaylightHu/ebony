const std = @import("std");
const graph = @import("graph.zig");
const renderer = @import("renderer.zig");
const mode = @import("mode.zig");
const input = @import("input.zig");
const text = @import("text.zig");
const storage = @import("storage.zig");

const Node = graph.Node;
const Canvas = @import("canvas.zig").Canvas;
const Mode = mode.Mode;

fn processKeyPress(
    keyBytes: []const u8, 
    nodes: *std.ArrayList(*Node), 
    activeNode: *?*Node, 
    pendingMove: *?*Node,
    currentMode: *Mode, 
    allocator: std.mem.Allocator, 
    canvas: *Canvas,
    textCursor: *usize,
    nextId: *u64,
    editMessage: *[]const u8,
    ) !bool {
    const key = keyBytes[0];
    switch (currentMode.*) {
        .graph => {
            switch(key) {
                'h' => canvas.move(-1, 0),
                'l' => canvas.move(1, 0),
                'j' => canvas.move(0, -1),
                'k' => canvas.move(0, 1),
                'H' => canvas.pan(-1, 0),
                'L' => canvas.pan(1, 0),
                'J' => canvas.pan(0, -1),
                'K' => canvas.pan(0, 1),
                '0' => canvas.* = .{},
                'a' => {
                    graph.createNode(nodes, allocator, canvas.cursor, nextId) catch |err| {
                        if (err == error.NodeOverlap) {} else {
                            return err;
                        }
                    };
                },
                'd' => {
                    const node = graph.removeNodeAtCursor(nodes, canvas.cursor) catch return false;
                    if (activeNode.* == node) activeNode.* = null;
                    if (pendingMove.* == node) pendingMove.* = null;
                    graph.destroyNode(node, allocator);
                },
                'x' => {
                    pendingMove.* = graph.getNodeAtCursor(nodes, canvas.cursor) catch return false;
                },
                'p' => {
                    const node = pendingMove.* orelse return false;
                    graph.moveNode(nodes.items, node, canvas.cursor) catch |err| {
                        if (err == error.NodeOverlap) return false;
                    };
                    pendingMove.* = null;   
                },
                '\x1b' => pendingMove.* = null,
                '\r', '\n' => {
                    activeNode.* = graph.getNodeAtCursor(nodes, canvas.cursor) catch |err| {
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
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) {
        std.debug.print("Usage: ebony <file.eb>\n", .{});
        return;
    }

    const path = args[1];
    if (!std.mem.eql(u8, std.Io.Dir.path.extension(path), ".eb")) {
        std.debug.print("Ebony files must use the .eb extension.\nUsage: ebony <file.eb>\n", .{});
        std.process.exit(1);
    }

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
    const kittyEdges = std.mem.eql(u8, init.environ_map.get("TERM") orelse "", "xterm-kitty");
    
    const loaded = try storage.loadFile(io, allocator, path);
    var nodes = loaded.nodes;
    defer {
        for (nodes.items) |node| {
            graph.destroyNode(node, allocator);
        }
        nodes.deinit(allocator);
    }
    
    var activeNode: ?*Node = null;
    var pendingMove: ?*Node = null;
    var currentMode: Mode = .graph; 
    var nextId: u64 = loaded.nextId;        
    var canvas: Canvas = .{};
    var textCursor: usize = 0;
    var editMessage: []const u8 = "";
    var utf8Input: input.Utf8Input = .{};
               
    try renderer.initScreen(io);
    defer renderer.deinitScreen(io) catch {};

    var dirty = true;
    
    var previousWs: ?std.posix.winsize = null;
    
    while (true) {
        const ws = try renderer.getScreenSize(io);
        const resized = if (previousWs) |previous|
            previous.row != ws.row or previous.col != ws.col or
            previous.xpixel != ws.xpixel or previous.ypixel != ws.ypixel
        else
            true;
        if (resized and currentMode == .graph) {
            canvas.keepVisible(canvas.cursor, ws.col, ws.row);
        }
        if (dirty or resized) {
            try renderer.clearScreen(&writer.interface);
            const movingNode = if (currentMode == .graph) pendingMove else null;
            var view = canvas;
            if (currentMode != .graph) {
                if (activeNode) |node| view.keepVisible(node.pos, ws.col / 2, ws.row);
            }
            if (kittyEdges) {
                try renderer.drawEdges(ws, &writer.interface, nodes.items, currentMode, movingNode, view, allocator);
            }

            for (nodes.items) |node| {
                if (node == movingNode) continue;
                try renderer.drawNode(ws, &writer.interface, node, currentMode, view);
            }

            if (movingNode) |node| {
                try renderer.drawMovePreview(ws, &writer.interface, node, view);
            }
            
            const description = if (activeNode) |node| node.description.items else "";
            if (currentMode == .normal or currentMode == .insert) {
                try renderer.drawEditPane(ws, &writer.interface, description, currentMode);
            }
            if (editMessage.len != 0) {
                try renderer.drawEditMessage(ws, &writer.interface, editMessage);
            }
            
            try renderer.moveCursor(ws, &writer.interface, currentMode, view, textCursor, description);
            
            try writer.flush();
            dirty = false;
            previousWs = ws;
        }
        if (reader.interface.bufferedLen() > 0 or try input.waitForInput(fd, 100)){
            const byte = try reader.interface.takeByte();
            const keyBytes = utf8Input.push(byte) orelse continue;
            const previousCanvas = canvas;
            const previousTextCursor = textCursor;
            const previousMode = currentMode;
            const previousPendingMove = pendingMove;
            const previousNodeCount = nodes.items.len;
            const previousEditMessage = editMessage;
            editMessage = "";

            if (currentMode == .graph and keyBytes[0] == 's') {
                editMessage = "Saved";
                storage.saveFile(io, path, nodes.items, nextId) catch |err| {
                    editMessage = @errorName(err);
                };
            } else {
                if (try processKeyPress(keyBytes, &nodes, &activeNode, &pendingMove, &currentMode, allocator, &canvas, &textCursor, &nextId, &editMessage)) break;
            }            
            if (currentMode == .graph) canvas.keepVisible(canvas.cursor, ws.col, ws.row);
            if ((currentMode != previousMode) and (previousMode == .insert or currentMode == .insert)) {
                const style: u8 = if (currentMode == .insert) 6 else 2;
                try renderer.setCursorStyle(io, style);
            }
            
            dirty = nodes.items.len != previousNodeCount or
                !std.meta.eql(canvas, previousCanvas) or
                textCursor != previousTextCursor or 
                currentMode != previousMode or
                pendingMove != previousPendingMove or
                !std.mem.eql(u8, editMessage, previousEditMessage);
        }
    }
}
