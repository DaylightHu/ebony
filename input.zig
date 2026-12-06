const std = @import("std");

pub const Utf8Input = struct {
    buffer: [4]u8 = undefined,
    len: usize = 0,
    expected: usize = 0,
    
    pub fn push(self: *Utf8Input, byte: u8) ?[]const u8 {
        const isContinuation = ((byte & 0xc0) == 0x80);
        if (!isContinuation) {
            self.*.len = 0;
            self.*.expected = std.unicode.utf8ByteSequenceLength(byte) catch return null;
        } else if (self.*.len == 0){
            return null;
        }
        
        self.buffer[self.len] = byte;
        self.len += 1;
        if (self.len < self.expected) return null;
        
        const bytes = self.buffer[0..self.len];
        self.len = 0;
        return if (std.unicode.utf8ValidateSlice(bytes)) bytes else null;
    }
};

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