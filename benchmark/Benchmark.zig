const std = @import("std");
pub fn run(io: std.Io, name: []const u8, context: anytype, comptime step: anytype,
) !void {
    const iters = 100_000;

    const start = std.Io.Clock.awake.now(io);

    for (0..iters) |_| {
        try step(context);
    }

    const end = std.Io.Clock.awake.now(io);
    const elapsed = start.durationTo(end).toNanoseconds();
    const average = @divTrunc(elapsed, iters);

    std.debug.print("{s}: {d} ns/op\n", .{
        name, average,
    });
}