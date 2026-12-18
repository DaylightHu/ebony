const std = @import("std");
const graph = @import("graph.zig");

const Node = graph.Node;

// 保存的结构体和普通的不一样所以索性重新定义了
const SavedNode = struct {
    id: u64,
    parent: ?u64,
    pos: graph.Position,
    description: []const u8,
    explore_turns: []const graph.ExploreTurn = &.{},
};

const SavedGraph = struct {
    version: u32,
    nextId: u64,
    nodes: []const SavedNode,
};

pub const LoadedGraph = struct {
    nextId: u64,
    nodes: std.ArrayList(*Node),
};

const Entry = struct {
    node: *Node,
    state: enum { unvisited, visiting, done } = .unvisited,
};

pub fn save(writer: *std.Io.Writer, nodes: []const *Node, nextId: u64) !void {
    var json: std.json.Stringify = .{
        .writer = writer,
        .options = .{ .whitespace = .indent_2 },
    };

    try json.beginObject();

    try json.objectField("version");
    try json.write(@as(u32, 1));

    try json.objectField("nextId");
    try json.write(nextId);

    try json.objectField("nodes");
    try json.beginArray();

    for (nodes) |node| {
        try json.write(SavedNode{
            .id = node.id,
            .parent = if (node.parent) |parent| parent.id else null,
            .pos = node.pos,
            .description = node.description.items,
            .explore_turns = node.explore_turns.items,
        });
    }

    try json.endArray();
    try json.endObject();
    try writer.writeByte('\n');
}

pub fn load(
    allocator: std.mem.Allocator,
    content: []const u8,
) !LoadedGraph {
    const parsed = try std.json.parseFromSlice(
        SavedGraph, allocator, content, .{},
    );
    defer parsed.deinit();

    const saved = parsed.value;

    if (saved.version != 1)
        return error.UnsupportedVersion;

    if (saved.nextId == 0)
        return error.InvalidNodeId;

    var nodes: std.ArrayList(*Node) = .empty;
    errdefer {
        for (nodes.items) |node| {
            graph.destroyNode(node, allocator);
        }
        nodes.deinit(allocator);
    }

    var nodeMap: std.AutoHashMapUnmanaged(u64, Entry) = .empty;
    defer nodeMap.deinit(allocator);

    try nodes.ensureTotalCapacity(allocator, saved.nodes.len);

    // Create nodes.
    for (saved.nodes) |item| {
        if (item.id == 0 or item.id >= saved.nextId)
            return error.InvalidNodeId;

        const entry = try nodeMap.getOrPut(allocator, item.id);
        if (entry.found_existing)
            return error.DuplicateNodeId;

        var description: std.ArrayList(u8) = .empty;
        errdefer description.deinit(allocator);

        try description.appendSlice(allocator, item.description);

        const node = try allocator.create(Node);
        errdefer allocator.destroy(node);

        node.* = try graph.initNode(
            item.pos, description, item.id,
        );

        nodes.appendAssumeCapacity(node);
        entry.value_ptr.* = .{ .node = node };
    }

    for (saved.nodes, nodes.items) |item, node| {
        try node.explore_turns.ensureTotalCapacity(allocator, item.explore_turns.len);
        for (item.explore_turns) |turn| {
            node.explore_turns.appendAssumeCapacity(try turn.clone(allocator));
        }
    }

    // Restore parent pointers.
    for (saved.nodes, nodes.items) |item, node| {
        if (item.parent) |parentId| {
            const parent = nodeMap.get(parentId) orelse
                return error.InvalidParent;

            node.parent = parent.node;
        }
    }

    // Check for cycles.
    for (nodes.items) |node| {
        var ancestor: ?*const Node = node;

        while (ancestor) |parent| : (ancestor = parent.parent) {
            const entry = nodeMap.getPtr(parent.id).?;

            if (entry.state == .done) break;
            if (entry.state == .visiting)
                return error.ParentCycle;

            entry.state = .visiting;
        }

        ancestor = node;

        while (ancestor) |parent| : (ancestor = parent.parent) {
            const entry = nodeMap.getPtr(parent.id).?;

            if (entry.state == .done) break;

            entry.state = .done;
        }
    }

    return .{
        .nextId = saved.nextId,
        .nodes = nodes,
    };
}

pub fn saveFile(io: std.Io, path: []const u8, nodes: []const *Node, nextId: u64) !void {
    var file = std.Io.Dir.cwd().createFileAtomic(
        io, path, .{ .replace = true },
    ) catch |err| {
        std.log.err("saving \"{f}\": creating temporary file: {s}", .{ std.zig.fmtString(path), @errorName(err) });
        return err;
    };
    defer file.deinit(io);

    var buffer: [4096]u8 = undefined;
    var writer = file.file.writer(io, &buffer);

    save(&writer.interface, nodes, nextId) catch |err| {
        std.log.err("saving \"{f}\": writing data: {s}", .{ std.zig.fmtString(path), @errorName(writer.err orelse err) });
        return err;
    };
    writer.flush() catch |err| {
        std.log.err("saving \"{f}\": flushing data: {s}", .{ std.zig.fmtString(path), @errorName(writer.err orelse err) });
        return err;
    };
    file.file.sync(io) catch |err| {
        std.log.err("saving \"{f}\": syncing temporary file: {s}", .{ std.zig.fmtString(path), @errorName(err) });
        return err;
    };
    file.replace(io) catch |err| {
        std.log.err("saving \"{f}\": replacing destination file: {s}", .{ std.zig.fmtString(path), @errorName(err) });
        return err;
    };
}

pub fn loadFile(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !LoadedGraph {
    const content = std.Io.Dir.cwd().readFileAlloc(
        io, path, allocator, .unlimited,
    ) catch |err| switch (err) {
        error.FileNotFound => return .{
            .nextId = 1,
            .nodes = .empty,
        },
        else => return err,
    };
    defer allocator.free(content);

    return load(allocator, content);
}