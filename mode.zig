const std = @import("std");
pub const Mode = enum {
    graph,
    normal,
    insert,
};

pub fn changeMode(currentMode: *Mode, targetMode: Mode) !void {
    currentMode.* = targetMode;
}