const std = @import("std");
const Allocator = std.mem.Allocator;

pub const max_passage_bytes = 1600;
pub const Ref = struct { source: usize, passage: usize };
pub const Passage = struct { start: usize, end: usize };
pub const PassageView = struct { id: usize, text: []const u8, line: ?usize = null };
pub const Section = struct { title: []const u8, from: usize };
pub const Window = struct { passages: []const PassageView, next: ?usize };

pub const Document = struct {
    text: []const u8,
    passages: []const Passage,
    sections: []const Section,

    pub fn resolve(self: Document, id: usize) ?[]const u8 {
        if (id == 0 or id > self.passages.len) return null;
        const p = self.passages[id - 1];
        return self.text[p.start..p.end];
    }

    pub fn lineOf(self: Document, id: usize) usize {
        return 1 + std.mem.count(u8, self.text[0..self.passages[id - 1].start], "\n");
    }

    pub fn passageAtLine(self: Document, line: usize) !usize {
        if (line == 0) return error.InvalidSourceLine;
        var offset: usize = 0;
        for (1..line) |_| {
            const newline = std.mem.findScalarPos(u8, self.text, offset, '\n') orelse return error.InvalidSourceLine;
            offset = newline + 1;
        }
        for (self.passages, 1..) |passage, id| {
            if (passage.end > offset) return id;
        }
        return error.InvalidSourceLine;
    }

    /// Bound both raw text and JSON overhead for documents with tiny paragraphs.
    pub fn window(self: Document, arena: Allocator, from: usize, budget: usize, options: struct {
        max_passages: usize = 64,
        line_numbers: bool = false,
    }) !Window {
        if (self.resolve(from) == null) return error.InvalidPassage;
        var views: std.ArrayList(PassageView) = .empty;
        var left = budget;
        var id = from;
        var line = if (options.line_numbers) self.lineOf(from) else 0;
        var previous_start = self.passages[from - 1].start;
        while (self.resolve(id)) |body| : (id += 1) {
            if (body.len > left or views.items.len == options.max_passages) break;
            if (options.line_numbers) {
                const start = self.passages[id - 1].start;
                line += std.mem.count(u8, self.text[previous_start..start], "\n");
                previous_start = start;
            }
            try views.append(arena, .{ .id = id, .text = body, .line = if (options.line_numbers) line else null });
            left -= body.len;
        }
        if (views.items.len == 0) return error.WindowTooSmall;
        return .{ .passages = views.items, .next = if (id <= self.passages.len) id else null };
    }
};

fn cut(text: []const u8) usize {
    if (text.len <= max_passage_bytes) return text.len;
    var end: usize = max_passage_bytes;
    while ((text[end] & 0xc0) == 0x80) end -= 1;
    var space: ?usize = null;
    var i = end;
    while (i > max_passage_bytes / 2) : (i -= 1) {
        if (std.ascii.isWhitespace(text[i]) and space == null) space = i;
        if (std.ascii.isWhitespace(text[i]) and std.mem.findScalar(u8, ".?!", text[i - 1]) != null) return i;
        for ([_][]const u8{ "。", "！", "？" }) |mark| {
            if (std.mem.endsWith(u8, text[0..i], mark)) return i;
        }
    }
    return space orelse end;
}

const Builder = struct {
    arena: Allocator,
    text: []const u8,
    passages: std.ArrayList(Passage) = .empty,
    sections: std.ArrayList(Section) = .empty,

    fn add(self: *Builder, start: usize, end: usize) !void {
        var pos = start;
        while (pos < end) {
            const next = pos + cut(self.text[pos..end]);
            const chunk = self.text[pos..next];
            const left = std.mem.trimStart(u8, chunk, " \t\r\n");
            const body = std.mem.trimEnd(u8, left, " \t\r\n");
            if (body.len != 0) {
                const first = next - left.len;
                try self.passages.append(self.arena, .{ .start = first, .end = first + body.len });
            }
            pos = next;
        }
    }
};

/// Index blank-line paragraphs and ATX headings, excluding headings in fenced code.
pub fn index(arena: Allocator, text: []const u8) !Document {
    if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidUtf8;
    var b: Builder = .{ .arena = arena, .text = text };
    var start: usize = 0;
    var pos: usize = 0;
    var fence: ?[]const u8 = null;
    while (pos < text.len) {
        const end = std.mem.findScalarPos(u8, text, pos, '\n') orelse text.len;
        const next = if (end == text.len) end else end + 1;
        const line = std.mem.trim(u8, text[pos..end], " \t\r");
        if (line.len == 0) {
            try b.add(start, pos);
            start = next;
        } else if (fence) |open| {
            if (std.mem.startsWith(u8, line, open) and std.mem.trimStart(u8, line, open[0..1]).len == 0) fence = null;
        } else if (std.mem.startsWith(u8, line, "```") or std.mem.startsWith(u8, line, "~~~")) {
            fence = line[0 .. line.len - std.mem.trimStart(u8, line, line[0..1]).len];
        } else {
            const rest = std.mem.trimStart(u8, line, "#");
            const level = line.len - rest.len;
            if (level > 0 and level <= 6 and rest.len != 0 and (rest[0] == ' ' or rest[0] == '\t')) {
                try b.add(start, pos);
                try b.sections.append(arena, .{ .title = std.mem.trimStart(u8, rest, " \t"), .from = b.passages.items.len + 1 });
                try b.add(pos, end);
                start = next;
            }
        }
        pos = next;
    }
    try b.add(start, text.len);
    return .{ .text = text, .passages = b.passages.items, .sections = b.sections.items };
}
