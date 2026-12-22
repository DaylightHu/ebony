const std = @import("std");
const text = @import("text.zig");

pub const Position = struct {
    x: i32,
    y: i32,
};

pub const GeometryRevision = struct {
    value: u64 = 0,

    fn advance(self: *GeometryRevision) void {
        self.value +%= 1;
    }
};

pub const ExploreReply = struct {
    pub const Link = struct { start: usize, end: usize, url: []const u8 };

    pub const Content = struct {
        text: []const u8,
        links: []Link = &.{},

        pub fn deinit(self: Content, allocator: std.mem.Allocator) void {
            for (self.links) |link| allocator.free(link.url);
            allocator.free(self.links);
            allocator.free(self.text);
        }

        fn clone(self: Content, allocator: std.mem.Allocator) !Content {
            const text_copy = try allocator.dupe(u8, self.text);
            errdefer allocator.free(text_copy);
            const links = try allocator.alloc(Link, self.links.len);
            errdefer allocator.free(links);
            var copied: usize = 0;
            errdefer for (links[0..copied]) |link| allocator.free(link.url);
            for (self.links, links) |link, *dest| {
                if (link.start >= link.end or link.end > self.text.len or
                    std.mem.findAny(u8, link.url, "\x1b\x07\r\n") != null)
                    return error.InvalidExploreLink;
                dest.* = .{ .start = link.start, .end = link.end, .url = try allocator.dupe(u8, link.url) };
                copied += 1;
            }
            return .{ .text = text_copy, .links = links };
        }
    };

    text: []const u8,
    links: []Link = &.{},
    overview: ?Content = null,

    fn details(self: ExploreReply) Content {
        return .{ .text = self.text, .links = self.links };
    }

    pub fn displayContent(self: ExploreReply) Content {
        // New replies always save an overview or an error. Older replies only have details.
        return self.overview orelse self.details();
    }

    pub fn deinit(self: ExploreReply, allocator: std.mem.Allocator) void {
        self.details().deinit(allocator);
        if (self.overview) |overview| overview.deinit(allocator);
    }

    pub fn clone(self: ExploreReply, allocator: std.mem.Allocator) !ExploreReply {
        const full = try self.details().clone(allocator);
        errdefer full.deinit(allocator);
        return .{
            .text = full.text,
            .links = full.links,
            .overview = if (self.overview) |overview| try overview.clone(allocator) else null,
        };
    }
};

pub const ExploreTurn = struct {
    question: []const u8,
    reply: ?ExploreReply = null,
    from_child: ?[]const u8 = null,

    pub fn deinit(self: ExploreTurn, allocator: std.mem.Allocator) void {
        allocator.free(self.question);
        if (self.reply) |reply| reply.deinit(allocator);
        if (self.from_child) |title| allocator.free(title);
    }

    pub fn clone(self: ExploreTurn, allocator: std.mem.Allocator) !ExploreTurn {
        const question = try allocator.dupe(u8, self.question);
        errdefer allocator.free(question);
        const from_child = if (self.from_child) |title| try allocator.dupe(u8, title) else null;
        errdefer if (from_child) |title| allocator.free(title);
        return .{
            .question = question,
            .from_child = from_child,
            .reply = if (self.reply) |reply| try reply.clone(allocator) else null,
        };
    }
};

pub const Node = struct {
    id: u64,
    parent: ?*const Node = null,
    pos: Position,
    description: std.ArrayList(u8) = .empty,
    boxWidth: i16,
    explore_turns: std.ArrayList(ExploreTurn) = .empty,
};

pub const Edge = struct {
    parent: *const Node,
    child: *const Node,
};

pub const BoundingBox = struct {
    center: Position,
    width: i16,
    height: i16,
};

pub fn getEdge(child: *const Node) ?Edge {
    const parent = child.parent orelse return null;
    return .{
        .parent = parent,
        .child = child,
    };
}

fn titleOf(description: []const u8) []const u8 {
    var lines = std.mem.splitScalar(u8, description, '\n');
    return lines.next() orelse "";
}

pub fn getTitle(node: *const Node) []const u8 {
    return titleOf(node.description.items);
}

fn boxWidthForTitle(title: []const u8) !i16 {
    const titleWidth = try text.displayWidth(title);
    const maxBoxWidth: usize = @intCast(std.math.maxInt(i16));
    if (titleWidth > maxBoxWidth - 4) return error.NodeTooWide;
    return @intCast((titleWidth + 4) | 1);
}

fn updateTitleBox(nodes: []const *Node, node: *Node, geometry: *GeometryRevision) !void {
    var candidate = getBoundingBox(node);
    candidate.width = try boxWidthForTitle(getTitle(node));
    if (candidate.width == node.boxWidth) return;

    if (candidate.width > node.boxWidth) {
        for (nodes) |other| {
            if (other == node) continue;
            if (boxesOverlap(candidate, getBoundingBox(other))) {
                return error.NodeOverlap;
            }
        }
    }

    node.boxWidth = candidate.width;
    geometry.advance();
}

pub fn initNode(pos: Position, description: std.ArrayList(u8), id: u64) !Node {
    return .{
        .id = id,
        .pos = pos,
        .description = description,
        .boxWidth = try boxWidthForTitle(titleOf(description.items)),
    };
}

pub fn createNode(nodes: *std.ArrayList(*Node), allocator: std.mem.Allocator, cursor: Position, nextId: *u64, geometry: *GeometryRevision) !void {
    if (nextId.* == std.math.maxInt(u64))
        return error.NodeIdExhausted;

    var description: std.ArrayList(u8) = .empty;
    errdefer description.deinit(allocator);

    try description.appendSlice(
        allocator,
        "New Node",
    );

    const node = try allocator.create(Node);
    errdefer allocator.destroy(node);

    node.* = try initNode(cursor, description, nextId.*);

    const box = getBoundingBox(node);
    for (nodes.items) |other| {
        if (boxesOverlap(box, getBoundingBox(other))) {
            return error.NodeOverlap;
        }
    }

    try nodes.append(allocator, node);
    nextId.* += 1;
    geometry.advance();
}

pub fn moveNode(nodes: []const *Node, node: *Node, destination: Position, geometry: *GeometryRevision) !void {
    var destinationBox = getBoundingBox(node);
    destinationBox.center = destination;

    for (nodes) |other| {
        if (other == node) continue;
        if (boxesOverlap(destinationBox, getBoundingBox(other))) {
            return error.NodeOverlap;
        }
    }

    if (!std.meta.eql(node.pos, destination)) {
        node.pos = destination;
        geometry.advance();
    }
}

pub fn getBoundingBox(node: *const Node) BoundingBox {
    return .{
        .center = node.*.pos,
        .width = node.*.boxWidth,
        .height = 3,
    };
}

pub fn inBoundingBox(box: BoundingBox, cursor: Position) bool {
    const dx = @as(i64, cursor.x) - box.center.x;
    const dy = @as(i64, cursor.y) - box.center.y;
    return @abs(dx) <= @abs(@divTrunc(box.width, 2)) and @abs(dy) <= @abs(@divTrunc(box.height, 2));
}

pub fn getNodeAtCursor(nodes: *std.ArrayList(*Node), cursor: Position) !*Node {
    const index = try getNodeIndexAtCursor(nodes.items, cursor);
    return nodes.items[index];
}

// Transfers ownership of the removed node to the caller.
pub fn removeNodeAtCursor(nodes: *std.ArrayList(*Node), cursor: Position, geometry: *GeometryRevision) error{NodeNotFound}!*Node {
    const index = try getNodeIndexAtCursor(nodes.items, cursor);
    const removed = nodes.orderedRemove(index);
    for (nodes.items) |node| {
        if (node.parent == removed) node.parent = null;
    }
    geometry.advance();
    return removed;
}

pub fn destroyNode(node: *Node, allocator: std.mem.Allocator) void {
    for (node.explore_turns.items) |turn| turn.deinit(allocator);
    node.explore_turns.deinit(allocator);
    node.description.deinit(allocator);
    allocator.destroy(node);
}

fn getNodeIndexAtCursor(nodes: []const *Node, cursor: Position) error{NodeNotFound}!usize {
    for (nodes, 0..) |node, index| {
        if (inBoundingBox(getBoundingBox(node), cursor)) return index;
    }
    return error.NodeNotFound;
}

fn boxesOverlap(boxa: BoundingBox, boxb: BoundingBox) bool{
    const dx = @as(i64, boxa.center.x) - boxb.center.x;
    const dy = @as(i64, boxa.center.y) - boxb.center.y;
    return @abs(dx) <= @abs(@divTrunc(boxa.width, 2)) + @abs(@divTrunc(boxb.width, 2)) and
        @abs(dy) <= @abs(@divTrunc(boxa.height, 2)) + @abs(@divTrunc(boxb.height, 2));
}

pub fn insertText(nodes: []const *Node, node: *Node, allocator: std.mem.Allocator, offset: usize, bytes: []const u8, geometry: *GeometryRevision) !void {
    if (offset > node.*.description.items.len) return error.InvalidTextOffset;
    
    const editsTitle = (offset <= getTitle(node).len);
    
    try node.*.description.insertSlice(allocator, offset, bytes);
    errdefer node.*.description.replaceRangeAssumeCapacity(offset, bytes.len, "");
    
    if (editsTitle) {
        try updateTitleBox(nodes, node, geometry);
    }
}

pub fn deleteText(nodes: []const *Node, node: *Node, offset: usize, geometry: *GeometryRevision) !usize {
    const content = node.*.description.items;
    if (offset > content.len or (offset < content.len and (content[offset] & 0xc0) == 0x80))
        return error.InvaildTextOffset;
    if (offset == 0) return 0;
    
    var start = offset - 1;
    while (start > 0 and (content[start] & 0xc0) == 0x80) {
        start -= 1;
    } 
    
    const editsTitle = start <= getTitle(node).len;
    const removedLen = offset - start;
    
    var saved: [4]u8 = undefined;
    if (removedLen > saved.len) return error.InvalidUtf8;
    @memcpy(saved[0..removedLen], content[start..offset]);

    node.description.replaceRangeAssumeCapacity(start, removedLen, "");
    errdefer node.description.insertSliceAssumeCapacity(start, saved[0..removedLen]);

    if (editsTitle) {
        try updateTitleBox(nodes, node, geometry);
    }
    return start;
}

pub fn setParent(nodes: []const *Node, child: *Node, title: []const u8, geometry: *GeometryRevision) error {
    ParentNotFound, AmbiguiousParentTitle, ParentAlreadySet, ParentCycle,
} !void {
    var match: ?*const Node = null;
    for (nodes) |node| {
        if (!std.mem.eql(u8, getTitle(node), title)) continue;
        if (match != null) return error.AmbiguiousParentTitle;
        match = node;
    }
    const parent = match orelse return error.ParentNotFound;
    if (child.parent == parent) return;
    if (child.parent != null) return error.ParentAlreadySet;
    
    var ancestor: ?*const Node = parent;
    while (ancestor) |node|: (ancestor = node.parent) {
        if (node == child) return error.ParentCycle;
    }
    child.parent = parent;
    geometry.advance();
}
