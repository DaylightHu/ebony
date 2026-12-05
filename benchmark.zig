const std = @import("std");
const renderer = @import("renderer.zig");
const graph = @import("graph.zig");

const Node = graph.Node;
const Position = graph.Position;

pub fn main(init: std.process.Init) !void {
    std.debug.print("Ebony benchmark\n", .{});

    const io = init.io;
    var buffer: [1024]u8 = undefined;
    var writer: std.Io.Writer = undefined;
    var ws = std.mem.zeroes(std.posix.winsize);
    ws.col = 80;
    ws.row = 24;
    
    const cursor: Position = .{
        .x = 0,
        .y = 0,
    };
    const textCursor: usize = 0;
        
    var node: Node = .{
        .pos = .{
            .x = 0,
            .y = 0,
        }
    };
    defer node.description.deinit(init.gpa);
    try node.description.appendSlice(init.gpa, "Hello, Ebony!\nThis is a new node");
    
    const nodes = [_]*Node{&node};
    
    var bytesWriten: usize = 0;
    
    const iters = 100_000;
    const start = std.Io.Clock.awake.now(io);
    for (0..iters) |_| {    
        writer = std.Io.Writer.fixed(&buffer);
        try renderer.clearScreen(&writer);
        try renderer.drawNodes(ws, &writer, &nodes, .graph, cursor);
        try renderer.moveCursor(ws, &writer, .graph, cursor, textCursor, node.description.items);
        
        std.mem.doNotOptimizeAway(&buffer);
        
        bytesWriten += writer.buffered().len;
    }
    const end = std.Io.Clock.awake.now(io);
    
    const elapsed = start.durationTo(end).toNanoseconds();
    const average = @divTrunc(elapsed, iters);    
    std.debug.print("Bytes writen: {d}\n", .{bytesWriten});
    std.debug.print("Elapsed: {d} ns\n", .{elapsed});
    std.debug.print("Average: {d} ns\n", .{average});
}