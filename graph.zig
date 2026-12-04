const std = @import("std");

pub const Position = struct {
    x: i16,
    y: i16,
};

pub const Node = struct {
    name: []const u8 = "",
    neighbors: []const (*const Node) = &.{},
    pos: Position,
    description: std.ArrayList(u8) = .empty,
};

pub const BoundingBox = struct {
    center: Position,
    width: i16,
    height: i16,
};

pub fn getBoundingBox(node: *const Node) BoundingBox {
    var width: i16 = @intCast(node.*.name.len + 4);
    // 宽度必须是奇数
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

pub fn inBoundingBox(box: BoundingBox, cursor: Position) bool {
    const dx = cursor.x - box.center.x;
    const dy = cursor.y - box.center.y;
    return @abs(dx) <= @abs(@divTrunc(box.width, 2)) and @abs(dy) <= @abs(@divTrunc(box.height, 2));
}

pub fn getNodeAtCursor(nodes: *std.ArrayList(*Node), cursor: Position) !*Node {
    for (nodes.items) |node| {
        const boundingbox = getBoundingBox(node);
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
    // 临时创建一个节点用于检测边框是否重合
    // Create a temporary node to check for border overlap.
    const tempNode: Node = .{
        .name = "New Node",
        .pos = cursor,
    };
    
    const tempBoundingBox = getBoundingBox(&tempNode);
    for (nodes.items) |node| {
        const boundingBox = getBoundingBox(node);
        if (boxesOverlap(tempBoundingBox, boundingBox)){
            return error.NodeOverlap;
        }
    }

    const node = try allocator.create(Node);
    errdefer allocator.destroy(node);
    
    node.* = tempNode;
    
    errdefer node.*.description.deinit(allocator);
    
    try node.description.appendSlice(allocator, "Hello, World! This is ur new node\n你好世界,这是你的新节点");
    try nodes.append(allocator, node);
}