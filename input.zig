const std = @import("std");

pub fn waitForInput(fd: std.posix.fd_t, timeout: i32) !bool {
    var fds = [_]std.posix.pollfd{
        .{
            .fd = fd,
            .events = std.posix.POLL.IN,
            .revents = 0,
        },
    };
    const ready = try std.posix.poll(&fds, timeout);
    if (ready == 0) return false;
    return (fds[0].revents & std.posix.POLL.IN) != 0;
}