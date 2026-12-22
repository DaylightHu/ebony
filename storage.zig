const std = @import("std");
const graph = @import("graph.zig");

const Node = graph.Node;

fn SavedNode(comptime Turn: type) type {
    return struct {
        id: u64,
        parent: ?u64,
        pos: graph.Position,
        description: []const u8,
        explore_turns: []const Turn = &.{},
    };
}

// Earlier patches extended v1. Accept those fields on load and write the
// original v1 shape so either Ebony binary can open the file after saving.
const SavedTurn = struct {
    question: []const u8,
    from_child: ?[]const u8 = null,
    mode: ?enum { expand, research } = null,
    reply: ?SavedReply = null,

    fn clone(self: SavedTurn, allocator: std.mem.Allocator) !graph.ExploreTurn {
        const question = try allocator.dupe(u8, self.question);
        errdefer allocator.free(question);
        const from_child = if (self.from_child) |title| try allocator.dupe(u8, title) else null;
        errdefer if (from_child) |title| allocator.free(title);
        const reply = if (self.reply) |saved|
            try saved.clone(allocator)
        else if (self.mode != null)
            graph.ExploreReply{ .text = try allocator.dupe(u8, "Research was interrupted before a result was saved.") }
        else
            null;
        return .{ .question = question, .from_child = from_child, .reply = reply };
    }
};

const SavedReply = struct {
    text: []const u8,
    links: []graph.ExploreReply.Link = &.{},
    overview: ?graph.ExploreReply = null,
    archive: ?[]const u8 = null,

    fn clone(self: SavedReply, allocator: std.mem.Allocator) !graph.ExploreReply {
        const full: graph.ExploreReply = .{ .text = self.text, .links = self.links };
        if (self.overview == null and self.archive == null) return full.clone(allocator);
        const visible = self.overview orelse full;
        const record: graph.ExploreReply = if (self.overview != null) full else .{ .text = "" };
        const extra = self.archive orelse "";
        const separator = if (record.text.len != 0 and extra.len != 0) "\n\n" else "";
        const text = try std.mem.concat(allocator, u8, &.{ visible.text, graph.ExploreReply.archive_boundary, record.text, separator, extra });
        defer allocator.free(text);
        const links = try allocator.alloc(graph.ExploreReply.Link, visible.links.len + record.links.len);
        defer allocator.free(links);
        for (visible.links, links[0..visible.links.len]) |link, *dest| {
            if (link.end > visible.text.len) return error.InvalidExploreLink;
            dest.* = link;
        }
        const offset = visible.text.len + graph.ExploreReply.archive_boundary.len;
        for (record.links, links[visible.links.len..]) |link, *dest| {
            if (link.start >= link.end or link.end > record.text.len) return error.InvalidExploreLink;
            dest.* = .{ .start = offset + link.start, .end = offset + link.end, .url = link.url };
        }
        return (graph.ExploreReply{ .text = text, .links = links }).clone(allocator);
    }
};

const SavedGraph = struct {
    version: u32,
    nextId: u64,
    nodes: []const SavedNode(SavedTurn),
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
        try json.write(SavedNode(graph.ExploreTurn){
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
