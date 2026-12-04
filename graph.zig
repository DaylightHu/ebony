const std = @import("std");
const text = @import("text.zig");

pub const Position = struct {
    x: i16,
    y: i16,
};

pub const Node = struct {
    neighbors: []const (*const Node) = &.{},
    pos: Position,
    description: std.ArrayList(u8) = .empty,
};

pub const BoundingBox = struct {
    center: Position,
    width: i16,
    height: i16,
};

pub fn getTitle(node: *const Node) []const u8 {
    var iter = std.mem.splitScalar(u8, node.*.description.items, '\n');
    return iter.next() orelse "";
}

pub fn getBoundingBox(node: *const Node) !BoundingBox {
    const width = try text.displayWidth(getTitle(node));
    const boxWidth = (width + 4) | 1;
    if (boxWidth > std.math.maxInt(i16))
        return error.NodeTooWide;
    
    return .{
        .center = node.*.pos,
        .width = @intCast(boxWidth),
        .height = 3,
    };
}

pub fn inBoundingBox(box: BoundingBox, cursor: Position) bool {
    const dx = cursor.x - box.center.x;
    const dy = cursor.y - box.center.y;
    return @abs(dx) <= @abs(@divTrunc(box.width, 2)) and @abs(dy) <= @abs(@divTrunc(box.height, 2));
}

pub fn getNodeAtCursor(nodes: *std.ArrayList(*Node), cursor: Position) !*Node {
    for (nodes.items) |node| {
        const boundingbox = try getBoundingBox(node);
        if (inBoundingBox(boundingbox, cursor)) {
            return node;
        }
    }
    return error.NodeNotFound;
}

fn boxesOverlap(boxa: BoundingBox, boxb: BoundingBox) bool{
    const dx = boxa.center.x - boxb.center.x;
    const dy = boxa.center.y - boxb.center.y;
    return @abs(dx) <= @abs(@divTrunc(boxa.width, 2)) + @abs(@divTrunc(boxb.width, 2)) and
        @abs(dy) <= @abs(@divTrunc(boxa.height, 2)) + @abs(@divTrunc(boxb.height, 2));
}

pub fn createNode(nodes: *std.ArrayList(*Node), allocator: std.mem.Allocator, cursor: Position) !void {
    const node = try allocator.create(Node);
    errdefer allocator.destroy(node);

    node.* = .{
        .pos = cursor,
    };

    errdefer node.description.deinit(allocator);

    try node.description.appendSlice(
        allocator,
        "New Node\nHello, World! This is ur new node\n你好世界,这是你的新节点",
    );

    const box = try getBoundingBox(node);

    for (nodes.items) |other| {
        if (boxesOverlap(box, try getBoundingBox(other))) {
            return error.NodeOverlap;
        }
    }

    try nodes.append(allocator, node);
}