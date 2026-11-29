const std = @import("std");

pub const Mode = enum {
    graph,
    normal,
    insert,
};

pub fn changeMode(io: std.Io, currentMode: *Mode, targetMode: Mode) void {
    _ = io;
    currentMode.* = targetMode;
}