const std = @import("std");
pub fn run(io: std.Io, name: []const u8, iterations: usize, context: anytype, comptime step: anytype) !void {
    for (0..iterations / 10) |_| {
        try step(context);
    }
    
    var samples: [10]f64 = undefined;
    
    for (&samples) |*sample| {
        const start = std.Io.Clock.awake.now(io);
        for (0..iterations / 10) |_|{
            try step(context);
        }
        const end = std.Io.Clock.awake.now(io);
        const elapsed = start.durationTo(end).toNanoseconds();
        sample.* = @as(f64, @floatFromInt(elapsed)) / @as(f64, @floatFromInt(iterations));
    }
    const mid = samples.len / 2;
    const median = (samples[mid - 1] + samples[mid]) / 2;
    
    std.mem.sort(f64, &samples, {}, comptime std.sort.asc(f64));
    std.debug.print("{s}: {d:.1} ns/op median ({d} batches x {d} ops)\n", .{name, median, samples.len, iterations});    
}