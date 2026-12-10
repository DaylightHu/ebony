const std = @import("std");
pub const Mode = enum {
    graph,
    normal,
    insert,
    agent,
};

pub fn changeMode(currentMode: *Mode, targetMode: Mode) void {
    currentMode.* = targetMode;
}
