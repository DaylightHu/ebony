const std = @import("std");

const sample_count = 10;

pub fn run(io: std.Io, name: []const u8, iterations: usize, context: anytype, comptime step: anytype) !void {
    for (0..iterations / 10) |_| {
        try step(context);
    }

    var samples: [sample_count]f64 = undefined;
    for (&samples) |*sample| {
        const start = std.Io.Clock.awake.now(io);
        for (0..iterations) |_| {
            try step(context);
        }
        const end = std.Io.Clock.awake.now(io);
        const elapsed = start.durationTo(end).toNanoseconds();
        sample.* = @as(f64, @floatFromInt(elapsed)) / @as(f64, @floatFromInt(iterations));
    }

    std.debug.print("{s}: {d:.1} ns/op median ({d} batches x {d} ops)\n", .{
        name, batchMedian(&samples), samples.len, iterations,
    });
}

fn batchMedian(samples: *[sample_count]f64) f64 {
    std.mem.sort(f64, samples, {}, comptime std.sort.asc(f64));
    const middle = sample_count / 2;
    return (samples[middle - 1] + samples[middle]) / 2;
}
