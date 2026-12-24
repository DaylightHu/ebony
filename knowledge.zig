//! Find a small number of relevant passages in an explicitly configured
//! Markdown or text directory. Only the selected documents survive the scan.
const std = @import("std");
const evidence = @import("evidence.zig");

pub const Config = struct {
    directory: ?[]const u8 = null,
    mode: enum { local_first, local_only } = .local_first,
};

pub const max_matches = 2;
const max_file_bytes = 256 * 1024;
const max_entries = 1024;
const max_scan_bytes = 32 * 1024 * 1024;
const max_depth = 12;
const max_terms = 32;

pub const Match = struct {
    path: []const u8,
    document: evidence.Document,
    from: usize,
};

pub const Result = struct {
    matches: []const Match,
    limited: bool,
};

const FileKinds = enum { notes, sources };

const Terms = struct {
    buffer: [max_terms][]const u8 = undefined,
    len: usize = 0,

    fn add(self: *Terms, term: []const u8) void {
        if (self.len == self.buffer.len or term.len > 80) return;
        for (self.buffer[0..self.len]) |prior| {
            if (std.ascii.eqlIgnoreCase(prior, term)) return;
        }
        self.buffer[self.len] = term;
        self.len += 1;
    }

    fn collect(self: *Terms, text: []const u8) void {
        var i: usize = 0;
        var han: ?usize = null;
        while (i < text.len and self.len < self.buffer.len) {
            if (std.ascii.isAlphanumeric(text[i])) {
                han = null;
                const start = i;
                while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '_')) : (i += 1) {}
                const word = text[start..i];
                if (word.len < 3) continue;
                for ([_][]const u8{ "what", "which", "when", "why", "how", "with", "the", "and", "for", "does", "are", "from", "explain", "about", "this", "that", "into" }) |stop| {
                    if (std.ascii.eqlIgnoreCase(stop, word)) break;
                } else self.add(word);
                continue;
            }
            const n = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
            const end = @min(i + n, text.len);
            const cp = std.unicode.utf8Decode(text[i..end]) catch 0;
            if ((cp >= 0x3400 and cp <= 0x9fff) or (cp >= 0x20000 and cp <= 0x323af)) {
                if (han) |previous| self.add(text[previous..end]);
                han = i;
            } else han = null;
            i = end;
        }
    }

    fn count(self: *const Terms, text: []const u8) usize {
        var score: usize = 0;
        for (self.buffer[0..self.len]) |term| {
            if (std.ascii.findIgnoreCase(text, term) != null) score += 1;
        }
        return score;
    }
};

pub fn find(
    io: std.Io,
    arena: std.mem.Allocator,
    allocator: std.mem.Allocator,
    directory: []const u8,
    question: []const u8,
    title: []const u8,
) !Result {
    return findFiles(io, arena, allocator, directory, question, title, .notes);
}

pub fn findSources(
    io: std.Io,
    arena: std.mem.Allocator,
    allocator: std.mem.Allocator,
    directory: []const u8,
    query: []const u8,
) !Result {
    return findFiles(io, arena, allocator, directory, query, "", .sources);
}

fn findFiles(
    io: std.Io,
    arena: std.mem.Allocator,
    allocator: std.mem.Allocator,
    directory: []const u8,
    question: []const u8,
    title: []const u8,
    kinds: FileKinds,
) !Result {
    if (!std.Io.Dir.path.isAbsolute(directory)) return error.KnowledgeDirectoryMustBeAbsolute;
    var terms: Terms = .{};
    terms.collect(title);
    terms.collect(question);
    const root = try std.Io.Dir.openDirAbsolute(io, directory, .{ .iterate = true, .follow_symlinks = false });
    defer root.close(io);
    const matches = try arena.alloc(Match, max_matches);
    var scan: Scan = .{ .io = io, .allocator = allocator, .terms = &terms, .kinds = kinds };
    defer for (scan.matches[0..scan.len]) |entry| entry.deinit(allocator);
    if (terms.len != 0) try scan.visit(root, "", 0);
    for (scan.matches[0..scan.len], matches[0..scan.len]) |ranked, *match| {
        const text = try arena.dupe(u8, ranked.text);
        match.* = .{
            .path = try arena.dupe(u8, ranked.path),
            .document = try evidence.index(arena, text),
            .from = ranked.from,
        };
    }
    return .{ .matches = matches[0..scan.len], .limited = scan.limited };
}

fn supportedFile(name: []const u8, kinds: FileKinds) bool {
    const extension = std.Io.Dir.path.extension(name);
    if (std.ascii.eqlIgnoreCase(extension, ".md") or std.ascii.eqlIgnoreCase(extension, ".txt")) return true;
    if (kinds == .notes) return false;
    for ([_][]const u8{
        ".rst", ".adoc", ".zig", ".c", ".h", ".cpp", ".hpp", ".cc", ".cu", ".cuh",
        ".py", ".rs", ".go", ".js", ".ts", ".jsx", ".tsx", ".java", ".kt", ".swift",
    }) |allowed| {
        if (std.ascii.eqlIgnoreCase(extension, allowed)) return true;
    }
    return false;
}

fn allowedName(name: []const u8) bool {
    if (name.len == 0 or name[0] == '.' or !std.unicode.utf8ValidateSlice(name)) return false;
    for (name) |byte| {
        if (byte < 0x20 or byte == 0x7f) return false;
    }
    return true;
}

pub fn readSource(io: std.Io, arena: std.mem.Allocator, directory: []const u8, path: []const u8) !evidence.Document {
    if (!std.Io.Dir.path.isAbsolute(directory)) return error.KnowledgeDirectoryMustBeAbsolute;
    if (path.len > 4096 or std.mem.findAny(u8, path, "\\:") != null) return error.InvalidSourcePath;
    var parts = std.mem.splitScalar(u8, path, '/');
    var dir = try std.Io.Dir.openDirAbsolute(io, directory, .{ .follow_symlinks = false });
    defer dir.close(io);
    var name = parts.next() orelse return error.InvalidSourcePath;
    while (parts.next()) |next| {
        if (!allowedName(name)) return error.InvalidSourcePath;
        const child = try dir.openDir(io, name, .{ .follow_symlinks = false });
        dir.close(io);
        dir = child;
        name = next;
    }
    if (!allowedName(name) or !supportedFile(name, .sources)) return error.UnsupportedSource;
    const entry = try dir.statFile(io, name, .{ .follow_symlinks = false });
    if (entry.kind != .file or entry.size > max_file_bytes) return error.UnsupportedSource;
    const file = try dir.openFile(io, name, .{ .allow_directory = false, .follow_symlinks = false });
    defer file.close(io);
    const stat = try file.stat(io);
    if (stat.kind != .file or stat.size > max_file_bytes) return error.UnsupportedSource;
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const body = reader.interface.allocRemaining(arena, .limited(max_file_bytes)) catch |err|
        return if (err == error.ReadFailed) reader.err orelse err else err;
    return evidence.index(arena, body);
}

const RankedMatch = struct {
    path: []const u8,
    text: []const u8,
    from: usize,
    score: usize,

    fn deinit(self: RankedMatch, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        allocator.free(self.text);
    }
};

const Scan = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    terms: *const Terms,
    kinds: FileKinds,
    matches: [max_matches]RankedMatch = undefined,
    len: usize = 0,
    entries: usize = 0,
    bytes: usize = 0,
    limited: bool = false,

    fn visit(self: *Scan, dir: std.Io.Dir, prefix: []const u8, depth: usize) !void {
        var iterator = dir.iterate();
        while (try iterator.next(self.io)) |entry| {
            if (self.entries >= max_entries or self.bytes >= max_scan_bytes) {
                self.limited = true;
                return;
            }
            self.entries += 1;
            if (entry.name.len == 0 or entry.name[0] == '.' or !std.unicode.utf8ValidateSlice(entry.name)) continue;
            for (entry.name) |byte| {
                if (byte < 0x20 or byte == 0x7f) break;
            } else {
                switch (entry.kind) {
                    .directory => {
                        if (depth >= max_depth) {
                            self.limited = true;
                            continue;
                        }
                        const child = dir.openDir(self.io, entry.name, .{ .iterate = true, .follow_symlinks = false }) catch |err| switch (err) {
                            error.Canceled => return err,
                            else => continue,
                        };
                        defer child.close(self.io);
                        const path = try self.relativePath(prefix, entry.name);
                        defer self.allocator.free(path);
                        try self.visit(child, path, depth + 1);
                    },
                    .file => {
                        if (!supportedFile(entry.name, self.kinds)) continue;
                        const path = try self.relativePath(prefix, entry.name);
                        defer self.allocator.free(path);
                        try self.consider(dir, entry.name, path);
                    },
                    else => {},
                }
            }
        }
    }

    fn relativePath(self: *const Scan, prefix: []const u8, name: []const u8) ![]const u8 {
        return if (prefix.len == 0)
            self.allocator.dupe(u8, name)
        else
            std.mem.concat(self.allocator, u8, &.{ prefix, "/", name });
    }

    fn consider(self: *Scan, dir: std.Io.Dir, name: []const u8, path: []const u8) !void {
        const file = dir.openFile(self.io, name, .{ .allow_directory = false, .follow_symlinks = false }) catch |err| switch (err) {
            error.Canceled => return err,
            else => return,
        };
        defer file.close(self.io);
        const stat = file.stat(self.io) catch |err| switch (err) {
            error.Canceled => return err,
            else => return,
        };
        if (stat.kind != .file) return;
        if (stat.size > max_file_bytes or stat.size > max_scan_bytes - self.bytes) {
            self.limited = true;
            return;
        }
        var buffer: [4096]u8 = undefined;
        var reader = file.reader(self.io, &buffer);
        const body = reader.interface.allocRemaining(self.allocator, .limited(@min(max_file_bytes, max_scan_bytes - self.bytes))) catch |err| switch (err) {
            error.OutOfMemory => return err,
            error.ReadFailed => {
                if (reader.err) |reason| if (reason == error.Canceled) return error.Canceled;
                return;
            },
            error.StreamTooLong => {
                self.limited = true;
                self.bytes += @min(max_file_bytes, max_scan_bytes - self.bytes);
                return;
            },
        };
        defer self.allocator.free(body);
        self.bytes += body.len;
        const path_score = self.terms.count(path);
        const body_score = self.terms.count(body);
        if (path_score == 0 and body_score == 0) return;
        var document_arena = std.heap.ArenaAllocator.init(self.allocator);
        defer document_arena.deinit();
        const document = evidence.index(document_arena.allocator(), body) catch |err| switch (err) {
            error.InvalidUtf8 => return,
            else => return err,
        };
        if (document.passages.len == 0) return;
        var strongest: usize = 0;
        var from: usize = 1;
        for (1..document.passages.len + 1) |id| {
            const score = self.terms.count(document.resolve(id).?);
            if (score > strongest) {
                strongest = score;
                from = @max(2, id) - 1;
            }
        }
        const score = 3 * strongest + 2 * path_score + body_score;
        var i: usize = 0;
        while (i < self.len and (self.matches[i].score > score or
            (self.matches[i].score == score and std.mem.order(u8, self.matches[i].path, path) == .lt))) : (i += 1)
        {}
        if (i == self.matches.len) return;

        const text = try self.allocator.dupe(u8, body);
        errdefer self.allocator.free(text);
        const owned_path = try self.allocator.dupe(u8, path);
        if (self.len == self.matches.len) {
            self.matches[self.len - 1].deinit(self.allocator);
        } else self.len += 1;
        std.mem.copyBackwards(RankedMatch, self.matches[i + 1 .. self.len], self.matches[i .. self.len - 1]);
        self.matches[i] = .{ .path = owned_path, .text = text, .from = from, .score = score };
    }
};
