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

fn peekEscapeByte(reader: *std.Io.Reader, fd: std.posix.fd_t) !?u8 {
    if (reader.bufferedLen() == 0 and !try waitForInput(fd, 40)) return null;
    return try reader.peekByte();
}

// The initial ESC has already been consumed. Only a standalone ESC exits Agent.
// Translate arrows and wheel reports to the existing Ctrl+K / Ctrl+J bindings.
pub fn agentEscape(reader: *std.Io.Reader, fd: std.posix.fd_t) !?[]const u8 {
    const prefix = try peekEscapeByte(reader, fd) orelse return "\x1b";
    if (prefix != '[' and prefix != 'O') return "\x1b";
    reader.toss(1);

    var params: [32]u8 = undefined;
    for (0..params.len + 1) |i| {
        const byte = try peekEscapeByte(reader, fd) orelse return null;
        if (byte < 0x20 or byte > 0x7e) return null;
        reader.toss(1);
        if (byte < 0x40) {
            if (i == params.len) return null;
            params[i] = byte;
            continue;
        }
        switch (byte) {
            'A' => return "\x0b",
            'B' => return "\n",
            'M' => {
                if (prefix != '[') return null;
                const button = if (i == 0) blk: {
                    // X10 reports carry three bytes after CSI M.
                    for (params[0..3]) |*field| {
                        field.* = try peekEscapeByte(reader, fd) orelse return null;
                        if (field.* < 32) return null;
                        reader.toss(1);
                    }
                    break :blk params[0] - 32;
                } else blk: {
                    // SGR uses <button;x;y, urxvt uses button+32;x;y.
                    const sgr = params[0] == '<';
                    const field = std.mem.sliceTo(params[@intFromBool(sgr)..i], ';');
                    const code = std.fmt.parseInt(u8, field, 10) catch return null;
                    break :blk if (sgr) code else code -| 32;
                };
                return switch (button & ~@as(u8, 28)) { // Ignore Shift, Alt and Ctrl.
                    64 => "\x0b",
                    65 => "\n",
                    else => null,
                };
            },
            else => return null,
        }
    }
    return null;
}
