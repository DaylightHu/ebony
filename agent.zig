const std = @import("std");

const Provider = struct {
    api_key: []const u8 = "",
    base_url: ?[]const u8 = null,
};

pub const Config = struct {
    agent: struct {
        level: u8 = 0,
        model: []const u8 = "",
        models: []const []const u8 = &.{},
    } = .{},
    providers: std.json.ArrayHashMap(Provider) = .{},
};

pub fn loadConfig(io: std.Io, arena: std.mem.Allocator, env: *const std.process.Environ.Map) !Config {
    const xdg = env.get("XDG_CONFIG_HOME") orelse "";
    const config_dir = if (std.Io.Dir.path.isAbsolute(xdg)) xdg else blk: {
        const home = env.get("HOME") orelse return .{};
        if (!std.Io.Dir.path.isAbsolute(home)) return .{};
        break :blk try std.Io.Dir.path.join(arena, &.{ home, ".config" });
    };
    const config_path = try std.Io.Dir.path.join(arena, &.{ config_dir, "ebony", "config.json" });
    const json = std.Io.Dir.cwd().readFileAlloc(io, config_path, arena, .limited(64 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return .{},
        else => return err,
    };
    var config = try std.json.parseFromSliceLeaky(Config, arena, json, .{ .ignore_unknown_fields = true });
    if (config.agent.model.len == 0 and config.agent.models.len > 0) {
        config.agent.model = config.agent.models[0];
    }
    return config;
}

pub const State = struct {
    config: anyerror!Config,
    question: std.ArrayList(u8) = .empty,
    message: []const u8 = "",
    result: ?[]u8 = null,
    pending: ?std.Io.Future(anyerror![]u8) = null,
    finished: std.Io.Event = .unset,

    pub fn submit(self: *State, io: std.Io, allocator: std.mem.Allocator) void {
        const question = std.mem.trim(u8, self.question.items, " \t\r\n");
        if (question.len == 0 or self.pending != null) return;
        const config = self.config catch |err| {
            self.message = @errorName(err);
            return;
        };
        if (config.agent.level != 1) {
            self.message = if (config.agent.level == 0) "Agent is off (level 0)" else "Only Agent level 1 is available";
            return;
        }
        self.finished.reset();
        self.pending = io.concurrent(rewriteQuery, .{ io, allocator, config, question, &self.finished }) catch |err| {
            self.message = @errorName(err);
            return;
        };
        self.message = "Rewriting query...";
    }

    pub fn poll(self: *State, io: std.Io, allocator: std.mem.Allocator) bool {
        const pending = if (self.pending) |*future| future else return false;
        if (!self.finished.isSet()) return false;
        const result = pending.await(io);
        self.pending = null;
        if (self.result) |previous| allocator.free(previous);
        self.result = null;
        if (result) |query| {
            self.result = query;
            self.message = "";
        } else |err| {
            self.message = @errorName(err);
        }
        return true;
    }

    pub fn clear(self: *State, io: std.Io, allocator: std.mem.Allocator) void {
        if (self.pending) |*pending| {
            if (pending.cancel(io)) |query| allocator.free(query) else |_| {}
            self.pending = null;
        }
        if (self.result) |query| allocator.free(query);
        self.result = null;
        self.message = "";
        self.question.clearRetainingCapacity();
    }
};

fn rewriteQuery(
    io: std.Io,
    allocator: std.mem.Allocator,
    config: Config,
    question: []const u8,
    finished: *std.Io.Event,
) anyerror![]u8 {
    defer finished.set(io);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const temp = arena.allocator();

    const selected = config.agent.model;
    const slash = std.mem.findScalar(u8, selected, '/') orelse return error.ExpectedProviderAndModel;
    const provider_id = selected[0..slash];
    const model_id = selected[slash + 1 ..];
    if (provider_id.len == 0 or model_id.len == 0) return error.ExpectedProviderAndModel;
    const provider = config.providers.map.get(provider_id) orelse return error.MissingProviderConfig;
    const key = provider.api_key;
    if (key.len == 0 or std.mem.eql(u8, key, "你的key")) return error.MissingApiKey;
    for (key) |byte| {
        if (byte < 0x21 or byte > 0x7e) return error.InvalidApiKey;
    }

    const base_url = provider.base_url orelse if (std.mem.eql(u8, provider_id, "deepseek"))
        "https://api.deepseek.com"
    else
        return error.MissingBaseUrl;
    const endpoint = try std.fmt.allocPrint(temp, "{s}/chat/completions", .{std.mem.trimEnd(u8, base_url, "/")});
    const uri = try std.Uri.parse(endpoint);
    const host = try (uri.host orelse return error.InvalidBaseUrl).toRawMaybeAlloc(temp);
    if (uri.user != null or uri.password != null or uri.query != null or uri.fragment != null) return error.InvalidBaseUrl;
    if (!std.mem.eql(u8, uri.scheme, "https") and
        !(std.mem.eql(u8, uri.scheme, "http") and std.mem.eql(u8, host, "127.0.0.1"))) return error.InvalidBaseUrl;

    const payload = try std.json.Stringify.valueAlloc(temp, .{
        .model = model_id,
        .messages = .{
            .{ .role = "system", .content = "Rewrite the user's question as a concise web search query for relevant documentation. Return only the query on one line, without code, URLs, or Markdown." },
            .{ .role = "user", .content = question },
        },
        .stream = false,
        .max_tokens = 2048,
    }, .{});
    const bearer = try std.fmt.allocPrint(temp, "Bearer {s}", .{key});
    var client: std.http.Client = .{ .allocator = allocator, .io = io };
    defer client.deinit();
    var response_body = std.Io.Writer.fixed(try temp.alloc(u8, 128 * 1024));
    const response = try client.fetch(.{
        .location = .{ .uri = uri },
        .payload = payload,
        .redirect_behavior = .unhandled,
        .keep_alive = false,
        .headers = .{
            .authorization = .{ .override = bearer },
            .content_type = .{ .override = "application/json" },
        },
        .response_writer = &response_body,
    });
    switch (response.status) {
        .ok => {},
        .unauthorized, .forbidden => return error.ApiKeyRejected,
        .payment_required => return error.InsufficientApiBalance,
        .too_many_requests => return error.ApiRateLimited,
        else => return error.ApiRequestFailed,
    }

    const Response = struct {
        choices: []const struct { message: struct { content: ?[]const u8 = null } },
    };
    const parsed = try std.json.parseFromSliceLeaky(Response, temp, response_body.buffered(), .{ .ignore_unknown_fields = true });
    if (parsed.choices.len == 0) return error.EmptyModelResponse;
    const content = parsed.choices[0].message.content orelse return error.EmptyModelResponse;
    const trimmed = std.mem.trim(u8, content, " \t\r\n");
    const query = trimmed[0 .. std.mem.findAny(u8, trimmed, "\r\n") orelse trimmed.len];
    if (query.len == 0 or !std.unicode.utf8ValidateSlice(query)) return error.InvalidModelResponse;
    return allocator.dupe(u8, query);
}
