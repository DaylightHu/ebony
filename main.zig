const std = @import("std");
const graph = @import("graph.zig");
const renderer = @import("renderer.zig");
const mode = @import("mode.zig");
const input = @import("input.zig");

const Node = graph.Node;
const Position = graph.Position;
const Mode = mode.Mode;

fn processKeyPress(key: u8, nodes: *std.ArrayList(*Node), 
                   activeNode: *?*Node, currentMode: *Mode, 
                   allocator: std.mem.Allocator, cursor: *Position) !bool {
    switch (key) {
        'h' => cursor.*.x -= 1,
        'l' => cursor.*.x += 1,
        'j' => cursor.*.y -= 1,
        'k' => cursor.*.y += 1,
        'x' => {
            graph.createNode(nodes, allocator, cursor.*) catch |err| {
                if (err == error.NodeOverlap) {} else {
                    return err;
                }
            };
        },
        '\r', '\n' => {
            if (currentMode.* != .graph) return false;
            activeNode.* = graph.getNodeAtCursor(nodes, cursor.*) catch |err| {
                if (err == error.NodeNotFound) {
                    return false;
                } else {
                    return err;
                }
            };
            try mode.changeMode(currentMode, .normal);    
        },
        'i' => {
            if (currentMode.* != .normal) return false;
            try mode.changeMode(currentMode, .insert);
        },
        '\x1b' => {
            if (currentMode.* == .normal) {
                try mode.changeMode(currentMode, .graph);
            } else if (currentMode.* == .insert) {
                try mode.changeMode(currentMode, .normal);
            } else {
                return false;
            }
        },   
        'q' => return true,
        else => {},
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
            node.description.deinit(allocator);
            allocator.destroy(node);
        }
        nodes.deinit(allocator);
    }
    
    var activeNode: ?*Node = null;
    var currentMode: Mode = .graph; 
            
    var cursor: graph.Position = .{ .x = 0, .y = 0 };
    try renderer.initScreen(io);
    defer renderer.deinitScreen(io) catch {};

    var dirty = true;
    
    var previousWs: ?std.posix.winsize = null;
    
    while (true) {
        const ws = try renderer.getScreenSize(io);
        const resized = if (previousWs) |previous|
            previous.row != ws.row or previous.col != ws.col
        else
            true;
        
        if (dirty or resized) {
            try renderer.clearScreen(&writer.interface);
            try renderer.drawNodes(ws, &writer.interface, nodes.items, currentMode, cursor);
            
            if (currentMode == .normal or currentMode == .insert) {
                const title = if (activeNode) |node| node.name else "";
                const description = if (activeNode) |node| node.description.items else "";
                try renderer.drawEditPane(ws, &writer.interface, title, description);
            }
            
            try renderer.moveCursor(ws, &writer.interface, currentMode, cursor);
            
            try writer.flush();
            dirty = false;
            previousWs = ws;
        }
        if (reader.interface.bufferedLen() > 0 or try input.waitForInput(fd, 100)){
            const key = try reader.interface.takeByte();
            const previousCursor = cursor;
            const previousMode = currentMode;
            const previousNodeCount = nodes.items.len;
            if (try processKeyPress(key, &nodes, &activeNode, &currentMode, allocator, &cursor)) break;
            dirty = nodes.items.len != previousNodeCount or
                !std.meta.eql(cursor, previousCursor) or currentMode != previousMode;
        }
    }
}