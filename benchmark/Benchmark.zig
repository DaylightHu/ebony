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

test "run executes the warmup and every timed iteration" {
    const Step = struct {
        fn count(calls: *usize) !void {
            calls.* += 1;
        }
    };
    const iterations = 20;
    var calls: usize = 0;
    try run(std.testing.io, "count operations", iterations, &calls, Step.count);
    try std.testing.expectEqual(iterations / 10 + sample_count * iterations, calls);
}

test "batch median sorts samples before averaging the middle pair" {
    var samples: [sample_count]f64 = .{ 6, 100, 2, 4, 1, 9, 7, 8, 5, 3 };
    try std.testing.expectEqual(@as(f64, 5.5), batchMedian(&samples));
}
