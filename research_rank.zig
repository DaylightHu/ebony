// SPDX-License-Identifier: Apache-2.0
// Zig adaptation of GPT Researcher's context/lexical.py at 972de01,
// https://github.com/assafelovic/gpt-researcher/blob/972de01cdb27dd5008f165d54cf813189b2a2d2e/gpt_researcher/context/lexical.py
// Ebony supplies its indexed passages so ranking never changes citation IDs.
// The upstream license is reproduced in LICENSE-gpt-researcher.txt.
const std = @import("std");
const evidence = @import("evidence.zig");

pub const relative_threshold = 0.5;
pub const max_results = 25;

pub const Chunk = struct { first: usize, last: usize, text: []const u8 };

// The upstream compressor uses 1000-character chunks with 10% overlap. Keep
// the same grouping/overlap over Ebony's existing paragraph boundaries so that
// a heading and its code block can rank together without changing citations.
pub fn chunks(arena: std.mem.Allocator, document: evidence.Document) ![]Chunk {
    const size = 1000;
    const overlap = size / 10;
    var result: std.ArrayList(Chunk) = .empty;
    var first: usize = 0;
    while (first < document.passages.len) {
        var end = first;
        const start_byte = document.passages[first].start;
        while (end + 1 < document.passages.len) {
            const trial = document.text[start_byte..document.passages[end + 1].end];
            if ((try std.unicode.utf8CountCodepoints(trial)) > size) break;
            end += 1;
        }
        const end_byte = document.passages[end].end;
        try result.append(arena, .{ .first = first + 1, .last = end + 1, .text = document.text[start_byte..end_byte] });
        if (end + 1 == document.passages.len) break;
        var next = end + 1;
        while (next > first + 1) {
            const tail = document.text[document.passages[next - 1].start..end_byte];
            if ((try std.unicode.utf8CountCodepoints(tail)) > overlap) break;
            next -= 1;
        }
        first = next;
    }
    return result.items;
}

const stop_words =
    " a about above after again against all am an and any are as at be because been before being below" ++
    " between both but by can could did do does doing down during each few for from further had has have" ++
    " having he her here hers herself him himself his how i if in into is it its itself just me more most" ++
    " my myself no nor not now of off on once only or other our ours ourselves out over own same she should" ++
    " so some such than that the their theirs them themselves then there these they this those through to" ++
    " too under until up very was we were what when where which while who whom why will with would you your" ++
    " yours yourself yourselves ";

fn isCjk(cp: u21) bool {
    return switch (cp) {
        0x1100...0x11ff,
        0x3005...0x3007,
        0x3040...0x30ff,
        0x3130...0x318f,
        0x31f0...0x31ff,
        0x3400...0x4dbf,
        0x4e00...0x9fff,
        0xac00...0xd7af,
        0xf900...0xfaff,
        0xff66...0xff9f,
        0x20000...0x323af,
        => true,
        else => false,
    };
}

const Char = struct {
    cp: u21,
    bytes: usize,

    fn at(text: []const u8, offset: usize) ?Char {
        if (offset == text.len) return null;
        const size = std.unicode.utf8ByteSequenceLength(text[offset]) catch return .{ .cp = ' ', .bytes = 1 };
        if (size > text.len - offset) return .{ .cp = ' ', .bytes = 1 };
        return .{ .cp = std.unicode.utf8Decode(text[offset..][0..size]) catch ' ', .bytes = size };
    }

    fn word(self: Char) bool {
        if (self.cp < 128) return std.ascii.isAlphanumeric(@intCast(self.cp)) or self.cp == '_';
        return switch (self.cp) {
            0x85, 0xa0, 0x1680, 0x2000...0x206f, 0x3000...0x303f, 0xff00...0xff65 => false,
            else => !isCjk(self.cp),
        };
    }
};

const Tokens = struct {
    text: []const u8,
    offset: usize = 0,
    cjk_tail: bool = false,
    scratch: [1602]u8 = undefined,

    fn next(self: *Tokens) ?[]const u8 {
        while (Char.at(self.text, self.offset)) |first| {
            const start = self.offset;
            self.offset += first.bytes;
            if (isCjk(first.cp)) {
                if (Char.at(self.text, self.offset)) |second| {
                    if (isCjk(second.cp)) {
                        self.cjk_tail = true;
                        return self.text[start .. self.offset + second.bytes];
                    }
                }
                // The last character of a multi-character run has already
                // appeared in the last bigram.
                if (!self.cjk_tail) return self.text[start..self.offset];
                self.cjk_tail = false;
                continue;
            }
            self.cjk_tail = false;
            if (!first.word()) continue;
            while (Char.at(self.text, self.offset)) |c| {
                if (!c.word()) break;
                self.offset += c.bytes;
            }
            const raw = self.text[start..self.offset];
            if (raw.len == first.bytes) continue;
            if (raw.len > self.scratch.len - 2) return raw;
            const word = self.scratch[1 .. 1 + raw.len];
            for (raw, word) |c, *dest| dest.* = std.ascii.toLower(c);
            self.scratch[0] = ' ';
            self.scratch[raw.len + 1] = ' ';
            if (std.mem.find(u8, stop_words, self.scratch[0 .. raw.len + 2]) != null) continue;
            if (word.len <= 4 or std.mem.endsWith(u8, word, "ss")) return word;
            if (std.mem.endsWith(u8, word, "ies")) {
                word[word.len - 3] = 'y';
                return word[0 .. word.len - 2];
            }
            for ([_][]const u8{ "sses", "xes", "zes", "ches", "shes" }) |suffix| {
                if (std.mem.endsWith(u8, word, suffix)) return word[0 .. word.len - 2];
            }
            if (std.mem.endsWith(u8, word, "s")) return word[0 .. word.len - 1];
            return word;
        }
        return null;
    }
};

pub fn scores(arena: std.mem.Allocator, query: []const u8, documents: []const []const u8) ![]f64 {
    const result = try arena.alloc(f64, documents.len);
    @memset(result, 0);
    if (documents.len == 0) return result;
    var terms: std.StringHashMapUnmanaged(usize) = .empty;
    var query_tokens: Tokens = .{ .text = query };
    while (query_tokens.next()) |token| {
        if (terms.contains(token)) continue;
        try terms.put(arena, try arena.dupe(u8, token), terms.count());
    }
    const count = terms.count();
    if (count == 0) return result;
    const frequencies = try arena.alloc(usize, count * documents.len);
    @memset(frequencies, 0);
    const lengths = try arena.alloc(usize, documents.len);
    const df = try arena.alloc(usize, count);
    @memset(df, 0);
    var total: usize = 0;
    for (documents, lengths, 0..) |text, *length, i| {
        var tokens: Tokens = .{ .text = text };
        const row = frequencies[i * count ..][0..count];
        length.* = 0;
        while (tokens.next()) |token| {
            length.* += 1;
            if (terms.get(token)) |term| {
                if (row[term] == 0) df[term] += 1;
                row[term] += 1;
            }
        }
        total += length.*;
    }
    const n: f64 = @floatFromInt(documents.len);
    const average: f64 = if (total == 0) 1 else @as(f64, @floatFromInt(total)) / n;
    const idf = try arena.alloc(f64, count);
    for (df, idf) |found, *weight| {
        const hits: f64 = @floatFromInt(found);
        weight.* = @log((n - hits + 0.5) / (hits + 0.5) + 1);
    }
    for (lengths, result, 0..) |length, *score, i| {
        const scale = 1.5 * (1 - 0.75 + 0.75 * @as(f64, @floatFromInt(length)) / average);
        for (frequencies[i * count ..][0..count], idf) |matches, weight| {
            if (matches == 0) continue;
            const tf: f64 = @floatFromInt(matches);
            score.* += weight * tf * 2.5 / (tf + scale);
        }
    }
    return result;
}

pub fn select(arena: std.mem.Allocator, query: []const u8, documents: []const []const u8, limit: usize) ![]usize {
    const weights = try scores(arena, query, documents);
    const ranked = try arena.alloc(usize, weights.len);
    for (ranked, 0..) |*index, i| index.* = i;
    const top = @min(limit, weights.len);
    if (top == 0) return ranked[0..0];
    const compare = struct {
        fn less(values: []const f64, a: usize, b: usize) bool {
            if (values[a] == values[b]) return a < b;
            return values[a] > values[b];
        }
    }.less;
    std.mem.sort(usize, ranked, @as([]const f64, weights), compare);
    const cutoff = weights[ranked[0]] * relative_threshold;
    for (ranked[0..top], 0..) |index, i| {
        if (weights[index] < cutoff) return ranked[0..i];
    }
    return ranked[0..top];
}

test "upstream lexical ranking, threshold, and no-overlap fallback" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const passages = [_][]const u8{
        "Solid-state batteries cost about $400 per kWh in 2026, roughly three times lithium-ion cells.",
        "The weather in Paris is mild.",
        "Battery chemistry",
    };
    const weights = try scores(alloc, "battery cost per kWh", &passages);
    // Compare against the pinned upstream Python bm25_scores on the same inputs.
    try std.testing.expectApproxEqAbs(@as(f64, 2.2091085648155837), weights[0], 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0.6790926962485914), weights[2], 1e-12);
    try std.testing.expect(weights[0] > weights[2] and weights[2] > weights[1] and weights[1] == 0);
    try std.testing.expectEqualSlices(usize, &.{0}, try select(alloc, "solid-state battery cost", &passages, 3));
    try std.testing.expectEqualSlices(usize, &.{ 0, 1 }, try select(alloc, "quantum chromodynamics", &passages, 2));
}

test "upstream tokenization keeps plurals, CJK, and other non-English words searchable" {
    var english: Tokens = .{ .text = "The costs of the batteries" };
    try std.testing.expectEqualStrings("cost", english.next().?);
    try std.testing.expectEqualStrings("battery", english.next().?);
    try std.testing.expect(english.next() == null);
    var chinese: Tokens = .{ .text = "编译器" };
    try std.testing.expectEqualStrings("编译", chinese.next().?);
    try std.testing.expectEqualStrings("译器", chinese.next().?);
    try std.testing.expect(chinese.next() == null);
    var russian: Tokens = .{ .text = "Стоимость батареи" };
    _ = russian.next();
    try std.testing.expectEqualStrings("батареи", russian.next().?);
}

test "a heading ranks with its following command and retains both passage IDs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const mem = arena.allocator();
    var input: std.ArrayList(u8) = .empty;
    try input.appendSlice(mem, "## 编译与运行\n\nmcc program.mu -lmusart -o program\n\n");
    const tail = try mem.alloc(u8, 1100);
    @memset(tail, 'x');
    try input.appendSlice(mem, tail);
    const document = try evidence.index(mem, input.items);
    const grouped = try chunks(mem, document);
    try std.testing.expectEqual(@as(usize, 1), grouped[0].first);
    try std.testing.expectEqual(@as(usize, 2), grouped[0].last);
    try std.testing.expect(std.mem.find(u8, grouped[0].text, "mcc program.mu") != null);
}
