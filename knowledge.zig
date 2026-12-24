//! Read-only access to documents and source in the configured knowledge directory.
const std = @import("std");
const evidence = @import("evidence.zig");

pub const Config = struct {
    directory: ?[]const u8 = null,
    mode: enum { local_first, local_only } = .local_first,
};

const max_matches = 2;
const max_file_bytes = 2 * 1024 * 1024;
const max_list_entries = 50;
const max_entries = 1024;
const max_scan_bytes = 32 * 1024 * 1024;
const max_depth = 12;
const max_terms = 32;

pub const Search = struct { query: []const u8, path: []const u8 = "" };
pub const Read = struct {
    path: []const u8,
    from: ?usize = null,
    line: ?usize = null,
    limit: ?usize = null,

    pub fn start(self: Read, document: evidence.Document) !usize {
        if (self.limit) |limit| if (limit == 0 or limit > 64) return error.InvalidPassageLimit;
        if (self.line) |line| {
            if (self.from != null) return error.ConflictingSourceOffsets;
            return document.passageAtLine(line);
        }
        const from = self.from orelse 1;
        if (document.resolve(from) == null) return error.InvalidPassage;
        return from;
    }
};
pub const List = struct { path: []const u8 = "", offset: usize = 0 };

const Match = struct { path: []const u8, line: usize, preview: []const u8 };
pub const SearchResult = struct { matches: []const Match, limited: bool };
pub const ListResult = struct { entries: []const []const u8, next: ?usize };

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

pub fn findSources(
    io: std.Io,
    arena: std.mem.Allocator,
    allocator: std.mem.Allocator,
    directory: []const u8,
    args: Search,
) !SearchResult {
    const query = std.mem.trim(u8, args.query, " \t\r\n");
    if (query.len == 0 or query.len > 512 or std.mem.findAny(u8, query, "\r\n") != null)
        return error.InvalidSearchQuery;
    var terms: Terms = .{};
    terms.collect(query);
    // Also allow short identifiers and literal filenames.
    terms.add(query);
    const prefix = try relativePath(directory, args.path);
    const root = try openDirectory(io, directory, prefix, true);
    defer root.close(io);
    var scan: Scan = .{ .io = io, .allocator = allocator, .terms = &terms };
    defer for (scan.matches[0..scan.len]) |entry| entry.deinit(allocator);
    try scan.visit(root, prefix, 0);
    const matches = try arena.alloc(Match, scan.len);
    for (scan.matches[0..scan.len], matches) |ranked, *match| {
        match.* = .{
            .path = try arena.dupe(u8, ranked.path),
            .preview = try arena.dupe(u8, ranked.preview),
            .line = ranked.line,
        };
    }
    return .{ .matches = matches, .limited = scan.limited };
}

pub fn listSources(io: std.Io, arena: std.mem.Allocator, directory: []const u8, args: List) !ListResult {
    const path = try relativePath(directory, args.path);
    const dir = try openDirectory(io, directory, path, true);
    defer dir.close(io);
    var iterator = dir.iterate();
    var items: std.ArrayList([]const u8) = .empty;
    var seen: usize = 0;
    while (try iterator.next(io)) |entry| {
        if (!allowedName(entry.name)) continue;
        const suffix: []const u8 = switch (entry.kind) {
            .directory => "/",
            .file => if (supportedFile(entry.name)) "" else continue,
            else => continue,
        };
        if (seen >= args.offset) {
            if (items.items.len == max_list_entries) return .{ .entries = items.items, .next = seen };
            const prefix = if (path.len == 0) "" else "/";
            try items.append(arena, try std.mem.concat(arena, u8, &.{ path, prefix, entry.name, suffix }));
        }
        seen += 1;
    }
    return .{ .entries = items.items, .next = null };
}

fn supportedFile(name: []const u8) bool {
    const extension = std.Io.Dir.path.extension(name);
    for ([_][]const u8{ "README", "LICENSE", "Makefile", "Dockerfile", "CMakeLists.txt" }) |basename| {
        if (std.ascii.eqlIgnoreCase(name, basename)) return true;
    }
    for ([_][]const u8{
        ".md",    ".markdown", ".txt", ".rst",  ".adoc", ".html", ".htm",
        ".zig",   ".c",        ".h",   ".cpp",  ".hpp",  ".cc",   ".cxx",
        ".hh",    ".hxx",      ".cu",  ".cuh",  ".py",   ".rs",   ".go",
        ".js",    ".mjs",      ".ts",  ".jsx",  ".tsx",  ".java", ".kt",
        ".swift", ".cs",       ".sh",  ".bash", ".lua",  ".rb",   ".php",
        ".f90",   ".cmake",
    }) |allowed| {
        if (std.ascii.eqlIgnoreCase(extension, allowed)) return true;
    }
    return false;
}

fn allowedName(name: []const u8) bool {
    if (name.len == 0 or name[0] == '.' or std.mem.findAny(u8, name, "\\:") != null or !std.unicode.utf8ValidateSlice(name)) return false;
    for (name) |byte| {
        if (byte < 0x20 or byte == 0x7f) return false;
    }
    return true;
}

pub fn relativePath(directory: []const u8, path: []const u8) ![]const u8 {
    if (!std.Io.Dir.path.isAbsolute(directory)) return error.KnowledgeDirectoryMustBeAbsolute;
    if (path.len > 4096) return error.InvalidSourcePath;
    const root = std.mem.trimEnd(u8, directory, "/");
    var relative = path;
    if (std.Io.Dir.path.isAbsolute(path)) {
        if (std.mem.eql(u8, std.mem.trimEnd(u8, path, "/"), root)) return "";
        if (!std.mem.startsWith(u8, path, root) or path[root.len] != '/') return error.InvalidSourcePath;
        relative = path[root.len + 1 ..];
    }
    relative = std.mem.trimEnd(u8, relative, "/");
    if (relative.len != 0) {
        var parts = std.mem.splitScalar(u8, relative, '/');
        while (parts.next()) |name| if (!allowedName(name)) return error.InvalidSourcePath;
    }
    return relative;
}

fn openDirectory(io: std.Io, directory: []const u8, relative: []const u8, iterate: bool) !std.Io.Dir {
    var dir = try std.Io.Dir.openDirAbsolute(io, directory, .{ .iterate = iterate, .follow_symlinks = false });
    errdefer dir.close(io);
    if (relative.len != 0) {
        var parts = std.mem.splitScalar(u8, relative, '/');
        while (parts.next()) |name| {
            const child = try dir.openDir(io, name, .{ .iterate = iterate, .follow_symlinks = false });
            dir.close(io);
            dir = child;
        }
    }
    return dir;
}

pub fn fileUri(arena: std.mem.Allocator, directory: []const u8, path: []const u8) ![]const u8 {
    const absolute = try std.Io.Dir.path.join(arena, &.{ directory, path });
    defer arena.free(absolute);
    var uri: std.Io.Writer.Allocating = .init(arena);
    defer uri.deinit();
    try uri.writer.writeAll("file://");
    try (std.Uri.Component{ .raw = absolute }).formatPath(&uri.writer);
    return uri.toOwnedSlice();
}

pub fn readSource(io: std.Io, arena: std.mem.Allocator, directory: []const u8, path: []const u8) !evidence.Document {
    const relative = try relativePath(directory, path);
    const name = std.Io.Dir.path.basename(relative);
    if (!supportedFile(name)) return error.UnsupportedSource;
    const dir = try openDirectory(io, directory, std.Io.Dir.path.dirname(relative) orelse "", false);
    defer dir.close(io);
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
    if (std.mem.findScalar(u8, body, 0) != null) return error.UnsupportedSource;
    const doc = try evidence.index(arena, body);
    if (doc.passages.len == 0) return error.EmptySource;
    return doc;
}

const RankedMatch = struct {
    path: []const u8,
    preview: []const u8,
    line: usize,
    score: usize,

    fn deinit(self: RankedMatch, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        allocator.free(self.preview);
    }
};

const Scan = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    terms: *const Terms,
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
            if (!allowedName(entry.name)) continue;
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
                    if (!supportedFile(entry.name)) continue;
                    const path = try self.relativePath(prefix, entry.name);
                    defer self.allocator.free(path);
                    try self.consider(dir, entry.name, path);
                },
                else => {},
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
        const entry = dir.statFile(self.io, name, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.Canceled => return err,
            else => return,
        };
        if (entry.kind != .file) return;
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
        if (std.mem.findScalar(u8, body, 0) != null) return;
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
                from = id;
            }
        }
        const score = 3 * strongest + 2 * path_score + body_score;
        var i: usize = 0;
        while (i < self.len and (self.matches[i].score > score or
            (self.matches[i].score == score and std.mem.order(u8, self.matches[i].path, path) == .lt))) : (i += 1)
        {}
        if (i == self.matches.len) return;

        const excerpt = document.resolve(from).?;
        var end = @min(excerpt.len, 400);
        while (end < excerpt.len and excerpt[end] & 0xc0 == 0x80) end -= 1;
        const preview = try self.allocator.dupe(u8, excerpt[0..end]);
        errdefer self.allocator.free(preview);
        const owned_path = try self.allocator.dupe(u8, path);
        if (self.len == self.matches.len) {
            self.matches[self.len - 1].deinit(self.allocator);
        } else self.len += 1;
        std.mem.copyBackwards(RankedMatch, self.matches[i + 1 .. self.len], self.matches[i .. self.len - 1]);
        self.matches[i] = .{ .path = owned_path, .preview = preview, .line = document.lineOf(from), .score = score };
    }
};
