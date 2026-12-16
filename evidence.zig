//! Immutable, one-based passage index. The caller owns the UTF-8 bytes and
//! keeps them alive for the lifetime of the index and its borrowed views.
//! All metadata and windows are allocated from the caller's arena.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const max_passage_bytes = 1600;
pub const Ref = struct { source: usize, passage: usize };
pub const Passage = struct { start: usize, end: usize };
pub const PassageView = struct { id: usize, text: []const u8 };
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

    /// Bound both raw text and JSON overhead for documents with tiny paragraphs.
    pub fn window(self: Document, arena: Allocator, from: usize, budget: usize) !Window {
        if (self.resolve(from) == null) return error.InvalidPassage;
        var views: std.ArrayList(PassageView) = .empty;
        var left = budget;
        var id = from;
        while (self.resolve(id)) |body| : (id += 1) {
            if (body.len > left or views.items.len == 64) break;
            try views.append(arena, .{ .id = id, .text = body });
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

test "CRLF and fenced code preserve exact source slices and section positions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const input = " \r\n# Intro\r\nline  1\r\n中文\r\n \r\n~~~sh\r\n# comment\r\n~~~\r\n## 第二节\nend";
    const doc = try index(arena.allocator(), input);
    try std.testing.expectEqual(5, doc.passages.len);
    try std.testing.expectEqual(2, doc.sections.len);
    try std.testing.expectEqual(4, doc.sections[1].from);
    try std.testing.expectEqualStrings("第二节", doc.sections[1].title);
    try std.testing.expectEqualStrings("line  1\r\n中文", doc.resolve(2).?);
    try std.testing.expect(doc.resolve(2).?.ptr == input.ptr + doc.passages[1].start);
    try std.testing.expect(doc.resolve(0) == null and doc.resolve(6) == null);
    try std.testing.expectEqual(0, (try index(arena.allocator(), " \r\n\t")).passages.len);
    try std.testing.expectError(error.InvalidUtf8, index(arena.allocator(), "\xff"));
}

test "mixed UTF-8 and long unbroken text round trip through bounded windows" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var data: [14401]u8 = undefined;
    data[0] = 'Z';
    for (0..1800) |i| @memcpy(data[1 + i * 8 ..][0..8], "图🌱a");
    const text = data[0..];
    const doc = try index(a, text);
    var offset: usize = 0;
    var next: ?usize = 1;
    while (next) |id| {
        const view = try doc.window(a, id, max_passage_bytes);
        try std.testing.expectEqual(id, view.passages[0].id);
        for (view.passages) |p| {
            try std.testing.expect(p.text.len <= max_passage_bytes and std.unicode.utf8ValidateSlice(p.text));
            try std.testing.expectEqualStrings(text[offset..][0..p.text.len], p.text);
            offset += p.text.len;
        }
        next = view.next;
    }
    try std.testing.expectEqual(text.len, offset);
    try std.testing.expectError(error.InvalidPassage, doc.window(a, 0, 100));
    try std.testing.expectError(error.WindowTooSmall, doc.window(a, 1, 1));
}

test "prefer a sentence end, then word boundaries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var data: [4502]u8 = undefined;
    @memset(data[0..999], 'x');
    @memcpy(data[999..1002], "。");
    for (0..700) |i| @memcpy(data[1002 + i * 5 ..][0..5], "word ");
    const doc = try index(arena.allocator(), &data);
    try std.testing.expectEqual(1002, doc.resolve(1).?.len);
    try std.testing.expect(std.mem.endsWith(u8, doc.resolve(2).?, "word"));
}
