const std = @import("std");
const Position = @import("graph.zig").Position;

pub const ScreenPosition = struct { x: i64, y: i64 };

pub const Canvas = struct {
    cursor: Position = .{ .x = 0, .y = 0 },
    // World coordinates at the center of the visible area.
    centerX: i64 = 0,
    centerY: i64 = 0,

    pub fn project(self: Canvas, position: Position, cols: u16, rows: u16) ScreenPosition {
        return .{
            .x = 1 + @as(i64, cols / 2) + position.x - self.centerX,
            .y = 1 + @as(i64, rows / 2) - position.y + self.centerY,
        };
    }

    pub fn move(self: *Canvas, dx: i32, dy: i32) void {
        self.cursor.x +|= dx;
        self.cursor.y +|= dy;
    }

    pub fn pan(self: *Canvas, dx: i32, dy: i32) void {
        const previous = self.cursor;
        self.move(dx, dy);
        // Moving the world cursor by the same amount keeps its terminal cell fixed.
        self.centerX += @as(i64, self.cursor.x) - previous.x;
        self.centerY += @as(i64, self.cursor.y) - previous.y;
    }

    pub fn keepVisible(self: *Canvas, position: Position, cols: u16, rows: u16) void {
        if (cols == 0 or rows == 0) return;
        const cell = self.project(position, cols, rows);
        self.centerX += cell.x - std.math.clamp(cell.x, 1, cols);
        self.centerY -= cell.y - std.math.clamp(cell.y, 1, rows);
    }
};

test "cursor crosses the left boundary and keeps going in world coordinates" {
    var canvas: Canvas = .{};
    canvas.move(-5, 0);
    canvas.keepVisible(canvas.cursor, 10, 6);
    try std.testing.expectEqual(@as(i64, 0), canvas.centerX);
    canvas.move(-1, 0);
    canvas.keepVisible(canvas.cursor, 10, 6);
    try std.testing.expectEqual(@as(i32, -6), canvas.cursor.x);
    try std.testing.expectEqual(@as(i64, -1), canvas.centerX);
    try std.testing.expectEqual(@as(i64, 1), canvas.project(canvas.cursor, 10, 6).x);
}