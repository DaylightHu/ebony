const std = @import("std");
const knowledge = @import("knowledge.zig");

const Provider = struct {
    api_key: []const u8 = "",
    base_url: ?[]const u8 = null,
};

pub const ProviderConnection = struct {
    base: []const u8,
    bearer: []const u8,

    pub fn init(allocator: std.mem.Allocator, config: Config, id: []const u8) !ProviderConnection {
        const provider = config.providers.map.get(id) orelse return error.MissingProviderConfig;
        if (provider.api_key.len == 0) return error.MissingApiKey;
        for (provider.api_key) |byte| {
            if (byte < 0x21 or byte > 0x7e) return error.InvalidApiKey;
        }

        const base_url = provider.base_url orelse if (std.mem.eql(u8, id, "deepseek"))
            "https://api.deepseek.com"
        else
            return error.MissingBaseUrl;
        const base = std.mem.trimEnd(u8, base_url, "/");
        const uri = try std.Uri.parse(base);
        const host = try (uri.host orelse return error.InvalidBaseUrl).toRawMaybeAlloc(allocator);
        if (uri.user != null or uri.password != null or uri.query != null or uri.fragment != null) return error.InvalidBaseUrl;
        if (!std.mem.eql(u8, uri.scheme, "https") and
            !(std.mem.eql(u8, uri.scheme, "http") and std.mem.eql(u8, host, "127.0.0.1"))) return error.InvalidBaseUrl;
        return .{ .base = base, .bearer = try std.fmt.allocPrint(allocator, "Bearer {s}", .{provider.api_key}) };
    }
};

const FetchProvider = enum { deepseek, lightpanda };

pub const Config = struct {
    agent: struct {
        level: u8 = 0,
        model: []const u8 = "",
        models: []const []const u8 = &.{},
        max_output_tokens: u32 = default_max_output_tokens,
        model_output_limits: std.json.ArrayHashMap(u32) = .{},
        trace: bool = false,
        trace_content: bool = false,
    } = .{},
    knowledge: knowledge.Config = .{},
    websearch: struct {
        provider: ?[]const u8 = null,
    } = .{},
    webfetch: struct {
        provider: FetchProvider = .deepseek,
        executable: []const u8 = "lightpanda",
    } = .{},
    providers: std.json.ArrayHashMap(Provider) = .{},
};

pub fn loadConfig(io: std.Io, arena: std.mem.Allocator, env: *const std.process.Environ.Map, document_path: []const u8) !Config {
    var config = try loadGlobalConfig(io, arena, env);
    if (config.knowledge.directory == null) {
        const parent = std.Io.Dir.path.dirname(document_path) orelse ".";
        config.knowledge.directory = std.Io.Dir.cwd().realPathFileAlloc(io, parent, arena) catch |err| switch (err) {
            error.OutOfMemory, error.Canceled => return err,
            else => null,
        };
    }
    return config;
}

fn loadGlobalConfig(io: std.Io, arena: std.mem.Allocator, env: *const std.process.Environ.Map) !Config {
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

const default_max_output_tokens = 32_000;

pub fn toolUri(allocator: std.mem.Allocator, connection: ProviderConnection, tool: []const u8) !std.Uri {
    const version = if (std.mem.endsWith(u8, connection.base, "/v1")) "" else "/v1";
    return std.Uri.parse(try std.fmt.allocPrint(allocator, "{s}{s}/tools/{s}", .{ connection.base, version, tool }));
}

const FetchedPage = struct {
    title: []const u8 = "",
    content: []const u8,
};

pub const FetchTrace = struct {
    http_status: ?u16 = null,
    reported_http_status: ?u16 = null,
    failure_stage: ?enum { navigation, http, decode, blocked, extraction } = null,
    stdout_bytes: ?usize = null,
    parse_error: ?[]const u8 = null,
    parse_offset: ?u64 = null,
    stdout_prefix: ?[]const u8 = null,
    capture_invalid_stdout: bool = false,
    resolved_url: ?[]const u8 = null,
    content_type: ?[]const u8 = null,
    exit_code: ?u8 = null,
    error_message: ?[]const u8 = null,
    stderr: ?[]const u8 = null,
    body_limit: ?usize = null,
    truncated: ?bool = null,
};

pub const FetchBackend = union(FetchProvider) {
    deepseek: struct { uri: std.Uri, bearer: []const u8 },
    lightpanda: Lightpanda,

    pub fn init(allocator: std.mem.Allocator, config: Config, environ: *const std.process.Environ.Map) !FetchBackend {
        switch (config.webfetch.provider) {
            .deepseek => {
                const connection = try ProviderConnection.init(allocator, config, "deepseek");
                return .{ .deepseek = .{ .uri = try toolUri(allocator, connection, "fetch"), .bearer = connection.bearer } };
            },
            .lightpanda => {
                const executable = config.webfetch.executable;
                if (executable.len == 0 or std.mem.findScalar(u8, executable, 0) != null)
                    return error.InvalidLightpandaExecutable;
                var child_environ: std.process.Environ.Map = .init(allocator);
                // Preserve network settings without passing unrelated environment variables to the browser.
                for ([_][]const u8{
                    "PATH",         "http_proxy",     "https_proxy", "all_proxy", "no_proxy",
                    "HTTP_PROXY",   "HTTPS_PROXY",    "ALL_PROXY",   "NO_PROXY",  "SSL_CERT_FILE",
                    "SSL_CERT_DIR", "CURL_CA_BUNDLE",
                }) |key| {
                    if (environ.get(key)) |value| try child_environ.put(key, value);
                }
                try child_environ.put("LIGHTPANDA_DISABLE_TELEMETRY", "true");
                return .{ .lightpanda = .{ .executable = executable, .environ = child_environ } };
            },
        }
    }

    pub fn read(
        backend: FetchBackend,
        allocator: std.mem.Allocator,
        client: *std.http.Client,
        url: []const u8,
        response_buffer: []u8,
        trace: *FetchTrace,
    ) !FetchedPage {
        switch (backend) {
            .deepseek => |connection| {
                const payload = try std.json.Stringify.valueAlloc(allocator, .{ .url = url }, .{});
                var response: HttpResponse = .{};
                const body = postJson(client, connection.uri, connection.bearer, payload, response_buffer, &response) catch |err| {
                    if (response.status) |status| trace.http_status = @backingInt(status);
                    trace.failure_stage = if (response.status != null) .http else .navigation;
                    const ApiError = struct { @"error": ?struct { message: ?[]const u8 = null } = null };
                    const api_error = std.json.parseFromSliceLeaky(ApiError, allocator, response.error_body, .{
                        .ignore_unknown_fields = true,
                        .allocate = .alloc_always,
                    }) catch ApiError{};
                    if (api_error.@"error") |detail| trace.error_message = detail.message;
                    return err;
                };
                if (response.status) |status| trace.http_status = @backingInt(status);
                return std.json.parseFromSliceLeaky(FetchedPage, allocator, body, .{
                    .ignore_unknown_fields = true,
                    .allocate = .alloc_always,
                }) catch |err| {
                    if (err == error.OutOfMemory) return err;
                    trace.failure_stage = .decode;
                    trace.parse_error = @errorName(err);
                    return error.InvalidFetchResponse;
                };
            },
            .lightpanda => |browser| return readLightpanda(allocator, client.allocator, client.io, browser, url, trace),
        }
    }
};

const Lightpanda = struct {
    executable: []const u8,
    environ: std.process.Environ.Map,
};

const lightpanda_body_limit = 262144;

fn readLightpanda(
    allocator: std.mem.Allocator,
    gpa: std.mem.Allocator,
    io: std.Io,
    browser: Lightpanda,
    url: []const u8,
    trace: *FetchTrace,
) !FetchedPage {
    trace.body_limit = lightpanda_body_limit;
    const output = std.process.run(gpa, io, .{
        .argv = &.{
            browser.executable,     "fetch",
            "--obey-robots",        "--block-private-networks",
            "--dump",               "markdown",
            "--strip-mode",         "clutter",
            "--fail-on-http-error", "--json",
            "--dump-max-bytes",     std.fmt.comptimePrint("{d}", .{lightpanda_body_limit}),
            url,
        },
        .environ_map = &browser.environ,
        .stdout_limit = .limited(2 * 1024 * 1024),
        .stderr_limit = .limited(64 * 1024),
        .timeout = (std.Io.Timeout{ .duration = .{ .clock = .awake, .raw = .fromSeconds(20) } }).toDeadline(io),
    }) catch |err| {
        trace.failure_stage = .navigation;
        return switch (err) {
            error.FileNotFound => error.LightpandaNotFound,
            error.Timeout => error.LightpandaTimedOut,
            else => err,
        };
    };
    defer gpa.free(output.stdout);
    defer gpa.free(output.stderr);

    if (output.stderr.len != 0) {
        const preview = utf8Prefix(output.stderr, 4096);
        if (std.unicode.utf8ValidateSlice(preview)) trace.stderr = try allocator.dupe(u8, preview);
    }
    const exit_code = switch (output.term) {
        .exited => |code| code,
        else => {
            trace.failure_stage = .navigation;
            return error.LightpandaTerminated;
        },
    };
    return parseLightpandaResult(allocator, output.stdout, exit_code, trace);
}

// Crawl4AI's CrawlResult keeps transport status, browser failure and parsed
// content separate. Preserve those distinctions in the Lightpanda adapter.
fn parseLightpandaResult(allocator: std.mem.Allocator, stdout: []const u8, exit_code: u8, trace: *FetchTrace) !FetchedPage {
    trace.exit_code = exit_code;
    trace.stdout_bytes = stdout.len;
    const Response = struct {
        title: ?[]const u8 = null,
        content: ?[]const u8 = null,
        url: ?[]const u8 = null,
        http_status: ?u16 = null,
        headers: []const struct { name: []const u8, value: []const u8 } = &.{},
        @"error": ?[]const u8 = null,
        terminated: bool = false,
        truncated: ?bool = null,
        bot_challenge: ?std.json.Value = null,
    };
    var scanner = std.json.Scanner.initCompleteInput(allocator, stdout);
    defer scanner.deinit();
    var diagnostics: std.json.Diagnostics = .{};
    scanner.enableDiagnostics(&diagnostics);
    const page = std.json.parseFromTokenSourceLeaky(Response, allocator, &scanner, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch |err| {
        if (err == error.OutOfMemory) return err;
        trace.failure_stage = .decode;
        trace.parse_error = @errorName(err);
        trace.parse_offset = diagnostics.getByteOffset();
        if (trace.capture_invalid_stdout) {
            const prefix = utf8Prefix(stdout, 4096);
            if (std.unicode.utf8ValidateSlice(prefix)) trace.stdout_prefix = try allocator.dupe(u8, prefix);
        }
        return if (exit_code != 0) error.LightpandaFailed else error.InvalidFetchResponse;
    };
    // Lightpanda reports 0 when navigation did not get an HTTP response.
    trace.http_status = if (page.http_status == 0) null else page.http_status;
    trace.reported_http_status = page.http_status;
    trace.resolved_url = page.url;
    trace.truncated = page.truncated;
    trace.error_message = page.@"error";
    for (page.headers) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "content-type")) {
            trace.content_type = header.value;
            break;
        }
    }
    if (trace.http_status) |status| {
        if (status >= 400) {
            trace.failure_stage = .http;
            return error.FetchHttpError;
        }
    }
    if (page.bot_challenge != null) {
        trace.failure_stage = .blocked;
        return error.LightpandaPageBlocked;
    }
    if (exit_code != 0 or page.@"error" != null or page.terminated or trace.http_status == null) {
        trace.failure_stage = .navigation;
        return error.LightpandaFailed;
    }
    const status = trace.http_status.?;
    if (status < 200 or status >= 300) {
        trace.failure_stage = .http;
        return error.FetchHttpError;
    }
    const body = page.content orelse "";
    if (std.mem.trim(u8, body, " \t\r\n").len == 0) {
        trace.failure_stage = .extraction;
        return error.EmptyContent;
    }
    return .{ .title = page.title orelse "", .content = body };
}

test "a crawler response separates navigation, decoding, HTTP, and empty extraction" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const mem = arena.allocator();
    var trace: FetchTrace = .{};
    try std.testing.expectError(error.InvalidFetchResponse, parseLightpandaResult(mem, "not JSON", 0, &trace));
    try std.testing.expect(trace.failure_stage == .decode and trace.parse_error != null and trace.parse_offset != null and trace.stdout_bytes == 8);
    try std.testing.expect(trace.stdout_prefix == null);
    trace = .{ .capture_invalid_stdout = true };
    try std.testing.expectError(error.InvalidFetchResponse, parseLightpandaResult(mem, "not JSON", 0, &trace));
    try std.testing.expectEqualStrings("not JSON", trace.stdout_prefix.?);
    trace = .{};
    try std.testing.expectError(error.LightpandaFailed, parseLightpandaResult(mem, "{\"http_status\":0,\"error\":\"CouldntConnect\"}", 0, &trace));
    try std.testing.expect(trace.failure_stage == .navigation and trace.reported_http_status == 0 and trace.http_status == null);
    trace = .{};
    try std.testing.expectError(error.FetchHttpError, parseLightpandaResult(mem, "{\"http_status\":404}", 1, &trace));
    try std.testing.expect(trace.failure_stage == .http and trace.http_status == 404);
    trace = .{};
    try std.testing.expectError(error.EmptyContent, parseLightpandaResult(mem, "{\"http_status\":200,\"content\":\"  \"}", 0, &trace));
    try std.testing.expect(trace.failure_stage == .extraction and trace.http_status == 200);
}

pub fn traceEvent(io: std.Io, event: anytype) void {
    var buffer: [4096]u8 = undefined;
    const stderr = io.lockStderr(&buffer, null) catch return;
    defer io.unlockStderr();
    const writer = &stderr.file_writer.interface;
    std.json.Stringify.value(event, .{}, writer) catch return;
    writer.writeByte('\n') catch return;
    writer.flush() catch {};
}

pub const HttpResponse = struct {
    status: ?std.http.Status = null,
    error_body: []const u8 = "",
};

pub fn postJson(
    client: *std.http.Client,
    uri: std.Uri,
    bearer: []const u8,
    payload: []const u8,
    response_buffer: []u8,
    trace_response: ?*HttpResponse,
) ![]const u8 {
    var body = std.Io.Writer.fixed(response_buffer);
    const response = try client.fetch(.{
        .location = .{ .uri = uri },
        .payload = payload,
        .redirect_behavior = .unhandled,
        .keep_alive = false,
        .headers = .{
            .authorization = .{ .override = bearer },
            .content_type = .{ .override = "application/json" },
        },
        .response_writer = &body,
    });
    if (trace_response) |metadata| {
        metadata.status = response.status;
        if (response.status != .ok) metadata.error_body = body.buffered();
    }
    switch (response.status) {
        .ok => return body.buffered(),
        .unauthorized => return error.ApiKeyRejected,
        .forbidden => return error.ApiAccessDenied,
        .payment_required => return error.InsufficientApiBalance,
        .not_found => return error.ApiEndpointNotFound,
        .request_timeout, .gateway_timeout => return error.ApiRequestTimedOut,
        .too_many_requests => return error.ApiRateLimited,
        else => return error.ApiRequestFailed,
    }
}

pub fn utf8Prefix(bytes: []const u8, limit: usize) []const u8 {
    var end = @min(bytes.len, limit);
    while (end < bytes.len and end > 0 and (bytes[end] & 0xc0) == 0x80) end -= 1;
    return bytes[0..end];
}

pub fn isMissingPage(title: []const u8, content: []const u8) bool {
    const first_line = std.mem.sliceTo(content, '\n');
    for ([_][]const u8{ title, first_line }) |line| {
        const heading = std.mem.trim(u8, line, " #\t\r\n");
        for ([_][]const u8{ "404", "404 Not Found", "Page Not Found", "404 - Page Not Found" }) |missing| {
            if (std.ascii.eqlIgnoreCase(heading, missing)) return true;
        }
    }
    return false;
}
