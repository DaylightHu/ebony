const std = @import("std");
const graph = @import("graph.zig");

pub const Turns = std.ArrayList(graph.ExploreTurn);
const Session = struct { node: u64, turns: []const graph.ExploreTurn };
const Saved = struct { version: u32, sessions: []const Session };

pub const Store = struct {
    by_node: std.AutoHashMapUnmanaged(u64, *Turns) = .empty,

    pub fn open(self: *Store, allocator: std.mem.Allocator, node: u64) !*Turns {
        if (self.by_node.get(node)) |turns| return turns;
        const turns = try allocator.create(Turns);
        errdefer allocator.destroy(turns);
        turns.* = .empty;
        try self.by_node.put(allocator, node, turns);
        return turns;
    }

    pub fn nextNodeId(self: *const Store, next_id: u64) u64 {
        var next = next_id;
        var keys = self.by_node.keyIterator();
        while (keys.next()) |id| next = @max(next, id.* + 1);
        return next;
    }

    pub fn deinit(self: *Store, allocator: std.mem.Allocator) void {
        var entries = self.by_node.valueIterator();
        while (entries.next()) |entry| {
            const turns = entry.*;
            for (turns.items) |turn| turn.deinit(allocator);
            turns.deinit(allocator);
            allocator.destroy(turns);
        }
        self.by_node.deinit(allocator);
    }

    pub fn load(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !Store {
        const content = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited) catch |err| switch (err) {
            error.FileNotFound => return .{},
            else => return err,
        };
        defer allocator.free(content);
        const parsed = try std.json.parseFromSlice(Saved, allocator, content, .{});
        defer parsed.deinit();
        if (parsed.value.version != 1) return error.UnsupportedChatHistoryVersion;

        var store: Store = .{};
        errdefer store.deinit(allocator);
        for (parsed.value.sessions) |session| {
            if (session.node == 0 or session.node == std.math.maxInt(u64) or store.by_node.contains(session.node))
                return error.InvalidChatHistoryNode;
            const turns = try store.open(allocator, session.node);
            try turns.ensureTotalCapacity(allocator, session.turns.len);
            for (session.turns) |turn| turns.appendAssumeCapacity(try turn.clone(allocator));
        }
        return store;
    }

    pub fn save(self: *const Store, io: std.Io, path: []const u8) !void {
        var file = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true, .permissions = .fromMode(0o600) });
        defer file.deinit(io);
        var buffer: [4096]u8 = undefined;
        var writer = file.file.writer(io, &buffer);
        var json: std.json.Stringify = .{ .writer = &writer.interface, .options = .{ .whitespace = .indent_2 } };
        try json.beginObject();
        try json.objectField("version");
        try json.write(@as(u32, 1));
        try json.objectField("sessions");
        try json.beginArray();
        var entries = self.by_node.iterator();
        while (entries.next()) |entry| {
            if (entry.value_ptr.*.items.len != 0)
                try json.write(Session{ .node = entry.key_ptr.*, .turns = entry.value_ptr.*.items });
        }
        try json.endArray();
        try json.endObject();
        try writer.interface.writeByte('\n');
        try writer.interface.flush();
        try file.file.sync(io);
        try file.replace(io);
    }
};
