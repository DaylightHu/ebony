const std = @import("std");

pub const Position = struct {
    x: i16,
    y: i16,
};

pub const Description = struct {
    title: []const u8 = "",
    content: []const u8 = "",
};

pub const Node = struct {
    name: []const u8,
    neighbors: []const (*const Node) = &.{},
    pos: Position,
    description: Description = .{},
};

pub const BoundingBox = struct {
    center: Position,
    width: i16,
    height: i16,
};

pub fn getBoundingBox(node: *const Node) BoundingBox {
    var width: i16 = @intCast(node.*.name.len + 4);
    // width should be a odd number.
    if (@mod(width, 2) == 0) {
        width += 1;
    }
    
    return .{
        .center = node.*.pos,
        .width = width,
        .height = 3,
    };
}

pub fn inBoundingBox(box: BoundingBox,cursor: Position) bool {
    const dx = cursor.x - box.center.x;
    const dy = cursor.y - box.center.y;
    return @abs(dx) <= @abs(@divTrunc(box.width, 2)) and @abs(dy) <= @abs(@divTrunc(box.height, 2));
}

pub fn createNode(nodes: *std.ArrayList(*Node), allocator: std.mem.Allocator, cursor: Position) !void {
    const node = try allocator.create(Node);
    node.* = .{
        .name = "New Node",
        .pos = cursor,
    };
    try nodes.append(allocator, node);
}