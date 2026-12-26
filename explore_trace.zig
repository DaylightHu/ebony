const std = @import("std");
const network = @import("agent_network.zig");

pub const Trace = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    config: network.Config,
    run_id: [24]u8,
    content: bool,

    pub fn init(io: std.Io, allocator: std.mem.Allocator, config: network.Config) Trace {
        var id: [12]u8 = @splat(0);
        if (config.agent.trace) io.random(&id);
        return .{
            .io = io,
            .allocator = allocator,
            .config = config,
            .run_id = std.fmt.bytesToHex(id, .lower),
            .content = config.agent.trace and config.agent.trace_content,
        };
    }

    pub fn emit(self: Trace, event: anytype) void {
        if (!self.config.agent.trace) return;
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const mem = arena.allocator();
        const encoded = std.json.Stringify.valueAlloc(mem, event, .{}) catch return;
        var value = std.json.parseFromSliceLeaky(std.json.Value, mem, encoded, .{ .parse_numbers = false }) catch return;
        value.object.put(mem, "run_id", .{ .string = &self.run_id }) catch return;
        redactValue(mem, &value, self.config) catch return;
        network.traceEvent(self.io, value);
    }
};

fn sensitiveName(name: []const u8) bool {
    for ([_][]const u8{
        "authorization", "proxy-authorization", "api_key",         "apikey",               "api-key",   "x-api-key",
        "access_token",  "refresh_token",       "token",           "password",             "passwd",    "client_secret",
        "cookie",        "set-cookie",          "x-amz-signature", "x-amz-security-token", "signature", "sig",
    }) |label| {
        if (std.ascii.eqlIgnoreCase(name, label)) return true;
    }
    return false;
}

fn redactValue(mem: std.mem.Allocator, value: *std.json.Value, config: network.Config) std.mem.Allocator.Error!void {
    switch (value.*) {
        .string => |text| value.* = .{ .string = try redactText(mem, text, config) },
        .array => |array| for (array.items) |*item| try redactValue(mem, item, config),
        .object => |object| {
            var it = object.iterator();
            while (it.next()) |entry| {
                if (sensitiveName(entry.key_ptr.*)) {
                    entry.value_ptr.* = .{ .string = "[REDACTED]" };
                } else try redactValue(mem, entry.value_ptr, config);
            }
        },
        else => {},
    }
}

fn redactText(mem: std.mem.Allocator, raw: []const u8, config: network.Config) std.mem.Allocator.Error![]const u8 {
    const marker = "[REDACTED]";
    var text = raw;
    for (config.providers.map.values()) |provider| {
        const key = provider.api_key;
        if (key.len == 0) continue;
        if (std.mem.find(u8, text, key) != null) text = try std.mem.replaceOwned(u8, mem, text, key, marker);
        if (std.mem.findAny(u8, key, "\"\\") != null) {
            const quoted = try std.json.Stringify.valueAlloc(mem, key, .{});
            const escaped = quoted[1 .. quoted.len - 1];
            if (std.mem.find(u8, text, escaped) != null) text = try std.mem.replaceOwned(u8, mem, text, escaped, marker);
        }
    }

    var out: std.ArrayList(u8) = .empty;
    var start: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        if (!std.ascii.isAlphanumeric(text[i])) {
            i += 1;
            continue;
        }
        const name_start = i;
        while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '_' or text[i] == '-')) : (i += 1) {}
        const name = text[name_start..i];
        var value_start = i;
        if (std.ascii.eqlIgnoreCase(name, "bearer")) {
            if (i == text.len or text[i] != ' ') continue;
        } else {
            if (!sensitiveName(name)) continue;
            while (value_start < text.len and std.mem.findScalar(u8, " \t\"'\\", text[value_start]) != null) : (value_start += 1) {}
            if (value_start == text.len or (text[value_start] != '=' and text[value_start] != ':')) continue;
            value_start += 1;
        }
        while (value_start < text.len and (text[value_start] == ' ' or text[value_start] == '\t')) : (value_start += 1) {}
        if (value_start == text.len) continue;
        var quote: ?u8 = null;
        if (text[value_start] == '\\' and value_start + 1 < text.len and text[value_start + 1] == '"') value_start += 1;
        if (text[value_start] == '"' or text[value_start] == '\'') {
            quote = text[value_start];
            value_start += 1;
        }
        var value_end = value_start;
        if (quote) |delimiter| {
            while (value_end < text.len and text[value_end] != delimiter and text[value_end] != '\r' and text[value_end] != '\n') : (value_end += 1) {}
            if (value_end > value_start and text[value_end - 1] == '\\') value_end -= 1;
        } else {
            const header = std.ascii.eqlIgnoreCase(name, "authorization") or std.ascii.eqlIgnoreCase(name, "proxy-authorization");
            const cookie = std.ascii.eqlIgnoreCase(name, "cookie") or std.ascii.eqlIgnoreCase(name, "set-cookie");
            const delimiters = if (header or cookie) "\r\n\"\\" else " \t\r\n&\"'\\,;}])";
            while (value_end < text.len and std.mem.findScalar(u8, delimiters, text[value_end]) == null) : (value_end += 1) {}
        }
        if (value_end == value_start) continue;
        try out.appendSlice(mem, text[start..value_start]);
        try out.appendSlice(mem, marker);
        start = value_end;
        i = value_end;
    }
    if (start == 0) return text;
    try out.appendSlice(mem, text[start..]);
    return out.items;
}

test "trace redacts configured keys and common credential forms" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const mem = arena.allocator();
    var config: network.Config = .{};
    try config.providers.map.put(mem, "fixture", .{ .api_key = "cfg-key-with-\"quote" });
    const raw = "https://example.org?a=visible&access_token=private-token&b=visible\nAuthorization: Basic hidden-header\n" ++
        "Cookie: session=hidden-cookie; another=hidden-cookie-two\n" ++
        "{\"api_key\":\"private-value\",\"password\":\"private sentence\"} cfg-key-with-\"quote cfg-key-with-\\\"quote";
    const redacted = try redactText(mem, raw, config);
    for ([_][]const u8{ "private-token", "hidden-header", "hidden-cookie", "private-value", "private sentence", "cfg-key-with" }) |secret| {
        try std.testing.expect(std.mem.find(u8, redacted, secret) == null);
    }
    try std.testing.expect(std.mem.find(u8, redacted, "a=visible") != null);
    try std.testing.expect(std.mem.find(u8, redacted, "b=visible") != null);
}
