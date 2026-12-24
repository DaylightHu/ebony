const std = @import("std");
const agent = @import("agent.zig");
const graph = @import("graph.zig");
const renderer = @import("renderer.zig");
const mode = @import("mode.zig");
const input = @import("input.zig");
const text = @import("text.zig");
const storage = @import("storage.zig");
const chat_history = @import("chat_history.zig");

const Node = graph.Node;
const Canvas = @import("canvas.zig").Canvas;
const Mode = mode.Mode;

const AgentView = struct {
    node: *Node,
    state: *agent.State,
    return_mode: Mode,
};

fn processKeyPress(
    keyBytes: []const u8, 
    nodes: *std.ArrayList(*Node), 
    activeNode: *?*Node, 
    pendingMove: *?*Node,
    currentMode: *Mode, 
    allocator: std.mem.Allocator, 
    canvas: *Canvas,
    textCursor: *usize,
    nextId: *u64,
    editMessage: *[]const u8,
    geometry: *graph.GeometryRevision,
    sessions: *agent.Sessions,
    changes: *agent.Changes,
    agent_view: *?AgentView,
    io: std.Io,
    ws: std.posix.winsize,
    ) !bool {
    const key = keyBytes[0];
    if (key == '\t') {
        if (agent_view.*) |*view| {
            if (view.return_mode == .graph) return false;
            if (currentMode.* == .agent) {
                mode.changeMode(currentMode, view.return_mode);
            } else {
                view.return_mode = currentMode.*;
                mode.changeMode(currentMode, .agent);
            }
        }
        return false;
    }
    if (key == 'g' and (currentMode.* == .graph or currentMode.* == .normal)) {
        const node = if (currentMode.* == .graph)
            graph.getNodeAtCursor(nodes, canvas.cursor) catch return false
        else
            activeNode.* orelse return false;
        agent_view.* = .{
            .node = node,
            .state = try sessions.open(allocator, node, .expand),
            .return_mode = currentMode.*,
        };
        mode.changeMode(currentMode, .agent);
        return false;
    }
    switch (currentMode.*) {
        .graph => {
            switch(key) {
                'h' => canvas.move(-1, 0),
                'l' => canvas.move(1, 0),
                'j' => canvas.move(0, -1),
                'k' => canvas.move(0, 1),
                'H' => canvas.pan(-1, 0),
                'L' => canvas.pan(1, 0),
                'J' => canvas.pan(0, -1),
                'K' => canvas.pan(0, 1),
                '0' => canvas.* = .{},
                'a' => {
                    graph.createNode(nodes, allocator, canvas.cursor, nextId, geometry) catch |err| {
                        if (err == error.NodeOverlap) {} else {
                            return err;
                        }
                    };
                },
                'd' => {
                    const node = graph.removeNodeAtCursor(nodes, canvas.cursor, geometry) catch return false;
                    if (activeNode.* == node) activeNode.* = null;
                    if (pendingMove.* == node) pendingMove.* = null;
                    sessions.remove(io, allocator, node.id);
                    graph.destroyNode(node, allocator);
                },
                'x' => {
                    pendingMove.* = graph.getNodeAtCursor(nodes, canvas.cursor) catch return false;
                },
                'p' => {
                    const node = pendingMove.* orelse return false;
                    graph.moveNode(nodes.items, node, canvas.cursor, geometry) catch |err| {
                        if (err == error.NodeOverlap) return false;
                    };
                    pendingMove.* = null;   
                },
                '\x1b' => pendingMove.* = null,
                '\r', '\n' => {
                    activeNode.* = graph.getNodeAtCursor(nodes, canvas.cursor) catch |err| {
                        if (err == error.NodeNotFound) {
                            return false;
                        } else {
                            return err;
                        }
                    };
                    textCursor.* = 0;
                    mode.changeMode(currentMode, .normal);    
                },
                'q' => return true,
                else => {},
            }
        },
        .normal => {
            const content: []const u8 = if (activeNode.*) |node|
                node.description.items
            else
                "";
        
            switch (key) {
                'i' => {
                    if (currentMode.* == .normal)
                        mode.changeMode(currentMode, .insert);
                },
                '\r', '\n' => {
                    const child = activeNode.* orelse return false;
                    const bounds = text.getLineBounds(content, textCursor.*);
                    if (bounds.start == 0) return false;
                    const line = std.mem.trim(u8, content[bounds.start..bounds.end], "\t\r");
                    if (!std.mem.startsWith(u8, line, "->")) return false;
                    const title = std.mem.trim(u8, line[2..], "\t\r");
                    if (title.len == 0) {
                        editMessage.* = "Expected -> <title>";
                        return false;
                    }
                    graph.setParent(nodes.items, child, title, geometry) catch |err| {
                        editMessage.* = switch (err) {
                            error.ParentNotFound => "Parent title not found",
                            error.AmbiguiousParentTitle => "Duplicate parent title: rename a node",
                            error.ParentAlreadySet => "Node already set",
                            error.ParentCycle => "Link could create a cycle",
                        };
                        return false;
                    };
                    editMessage.* = "Parent linked";            
                },
        
                '\x1b' => {
                    agent_view.* = null;
                    mode.changeMode(currentMode, .graph);
                },
        
                'j', 'k' => {
                    textCursor.* = try text.moveVertical(
                        content,
                        textCursor.*,
                        key == 'j',
                        renderer.editorTextWidth(ws, agent_view.* != null),
                    );
                },
        
                'h' => {
                    if (currentMode.* != .normal)
                        return false;
        
                    const bounds = text.getLineBounds(
                        content, textCursor.*,
                    );
        
                    if (textCursor.* > bounds.start) {
                        textCursor.* -= 1;
        
                        while (textCursor.* > bounds.start and
                            (content[textCursor.*] & 0xc0) == 0x80)
                        {
                            textCursor.* -= 1;
                        }
                    }
                },
        
                'l' => {
                    if (currentMode.* != .normal)
                        return false;
        
                    const bounds = text.getLineBounds(
                        content, textCursor.*,
                    );
        
                    if (textCursor.* < bounds.end) {
                        textCursor.* += 1;
        
                        while (textCursor.* < bounds.end and
                            (content[textCursor.*] & 0xc0) == 0x80)
                        {
                            textCursor.* += 1;
                        }
                    }
                },
        
                else => {},
            }
        },
        .insert => {
            switch(key) {
                '\x1b' => mode.changeMode(currentMode, .normal),
                '\r', '\n', ' '...'~', 0xc2...0xf4 => {
                    const node = activeNode.* orelse return false;
                    const bytes: []const u8 = if (key == '\r') "\n" else keyBytes;
                    
                    graph.insertText(nodes.items, node, allocator, textCursor.*, bytes, geometry) catch |err| {
                        if (err == error.NodeOverlap or err == error.NodeTooWide) {
                            return false;
                        } else {
                            return err;
                        }
                    };
                    
                    textCursor.* += keyBytes.len;
                },
                '\x08', '\x7f' => {
                    const node = activeNode.* orelse return false;
                    textCursor.* = graph.deleteText(nodes.items, node, textCursor.*, geometry) catch |err| {
                        if (err == error.NodeOverlap or err == error.NodeTooWide) {
                            return false;
                        } else {
                            return err;
                        }
                    };
                },
                else => {},
            }            
        },
        .agent => {
            const view = agent_view.*.?;
            const agentState = view.state;
            if (key == 0x05) { // Ctrl+E switches between Expand and Chat.
                const next: agent.PanelMode = if (agentState.mode == .expand) .chat else .expand;
                agent_view.*.?.state = sessions.open(allocator, view.node, next) catch |err| {
                    editMessage.* = @errorName(err);
                    return false;
                };
                return false;
            }
            if (key == 0x07 or key == 0x12) { // Ctrl+G returns; Ctrl+R returns with the typed takeaway.
                if (key == 0x12 and agentState.mode == .chat) return false;
                const parent = @constCast(view.node.parent orelse return false);
                const parent_state = try sessions.open(allocator, parent, agentState.mode);
                if (key == 0x12) {
                    const takeaway = std.mem.trim(u8, agentState.question.items, " \t\r\n");
                    if (takeaway.len == 0) return false;
                    try parent_state.receiveTakeaway(allocator, graph.getTitle(view.node), takeaway);
                    agentState.question.clearRetainingCapacity();
                    changes.expand = true;
                }
                canvas.cursor = parent.pos;
                if (view.return_mode != .graph) {
                    activeNode.* = parent;
                    textCursor.* = 0;
                }
                agent_view.* = .{ .node = parent, .state = parent_state, .return_mode = view.return_mode };
                return false;
            }
            if (agentState.pending != null and key != '\x1b') return false;
            switch (key) {
                '\x1b' => {
                    agent_view.* = null;
                    mode.changeMode(currentMode, view.return_mode);
                },
                '\r' => if (agentState.submit(io, allocator, nodes.items)) {
                    changes.mark(agentState.mode);
                },
                0x10 => agentState.selectTurn(agentState.turn_index -| 1), // Ctrl+P
                0x0e => agentState.selectTurn(@min(agentState.turn_index + 1, agentState.turns.items.len -| 1)), // Ctrl+N
                '\n', 0x0b, 0x04, 0x15 => { // Ctrl+J / Ctrl+K, with Ctrl+D / Ctrl+U as aliases.
                    const turn = agentState.selectedTurn() orelse return false;
                    const reply_text = if (turn.reply) |reply| reply.visibleText() else turn.question;
                    const limit = try renderer.agentReplyLimit(ws, reply_text, view.return_mode == .graph);
                    const top = @min(agentState.reply_scroll, limit);
                    agentState.reply_scroll = if (key == '\n' or key == 0x04) @min(top + 1, limit) else top -| 1;
                },
                '\x08', '\x7f' => {
                    if (agentState.question.items.len == 0) return false;
                    var start = agentState.question.items.len - 1;
                    while (agentState.question.items[start] & 0xc0 == 0x80) start -= 1;
                    agentState.question.shrinkRetainingCapacity(start);
                },
                ' '...'~', 0xc2...0xf4 => try agentState.question.appendSlice(allocator, keyBytes),
                else => {},
            }
        },
    }
    return false;
}

const HistoryPaths = struct { expand: []const u8, chat: []const u8 };

fn saveHistory(
    io: std.Io,
    paths: HistoryPaths,
    nodes: []const *Node,
    next_id: u64,
    sessions: *const agent.Sessions,
    panel_mode: agent.PanelMode,
) !void {
    switch (panel_mode) {
        .expand => try storage.saveFile(io, paths.expand, nodes, next_id),
        .chat => if (sessions.chats) |*chats| try chats.save(io, paths.chat) else |err| return err,
    }
}

fn flushHistory(
    io: std.Io,
    paths: HistoryPaths,
    nodes: []const *Node,
    next_id: u64,
    sessions: *const agent.Sessions,
    changes: *agent.Changes,
    errors: *[2][]const u8,
) bool {
    const pending = changes.*;
    changes.* = .{};
    for ([_]agent.PanelMode{ .expand, .chat }) |panel_mode| {
        if (!switch (panel_mode) {
            .expand => pending.expand,
            .chat => pending.chat,
        }) continue;
        const message = &errors[@intFromEnum(panel_mode)];
        message.* = "";
        saveHistory(io, paths, nodes, next_id, sessions, panel_mode) catch |err| {
            message.* = @errorName(err);
        };
    }
    return pending.expand or pending.chat;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) {
        std.debug.print("Usage: ebony <file.eb>\n", .{});
        return;
    }

    const path = args[1];
    if (!std.mem.eql(u8, std.Io.Dir.path.extension(path), ".eb")) {
        std.debug.print("Ebony files must use the .eb extension.\nUsage: ebony <file.eb>\n", .{});
        std.process.exit(1);
    }

    const fd = std.Io.File.stdin().handle;
    const original = try std.posix.tcgetattr(fd);
    var modified = original;
    modified.lflag.ICANON = false;
    modified.lflag.ECHO = false;
    // Preserve Enter (CR) and Ctrl+J (LF) as distinct input bytes.
    modified.iflag.ICRNL = false;
    modified.iflag.INLCR = false;
    modified.iflag.IGNCR = false;
    modified.cc[@backingInt(std.posix.V.MIN)] = 1;
    modified.cc[@backingInt(std.posix.V.TIME)] = 0;
    try std.posix.tcsetattr(fd, .NOW, modified);
    defer std.posix.tcsetattr(fd, .NOW, original) catch {};

    const io = init.io;
    var buffer_reader: [64]u8 = undefined;
    var reader = std.Io.File.stdin().reader(io, &buffer_reader);
    
    var buffer_writer: [1024]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer_writer);

    const allocator = init.gpa;
    const kittyEdges = std.mem.eql(u8, init.environ_map.get("TERM") orelse "", "xterm-kitty");
    
    const loaded = try storage.loadFile(io, allocator, path);
    var nodes = loaded.nodes;
    defer {
        for (nodes.items) |node| {
            graph.destroyNode(node, allocator);
        }
        nodes.deinit(allocator);
    }
    
    var activeNode: ?*Node = null;
    var pendingMove: ?*Node = null;
    var currentMode: Mode = .graph; 
    var nextId: u64 = loaded.nextId;        
    var canvas: Canvas = .{};
    var textCursor: usize = 0;
    var editMessage: []const u8 = "";
    var utf8Input: input.Utf8Input = .{};
    var sessions: agent.Sessions = .{
        .config = agent.loadConfig(io, init.arena.allocator(), init.environ_map, path),
        .environ = init.environ_map,
    };
    defer sessions.deinit(io, allocator);
    const history_paths: HistoryPaths = .{
        .expand = path,
        .chat = try std.mem.concat(init.arena.allocator(), u8, &.{ path, ".chat.json" }),
    };
    sessions.chats = chat_history.Store.load(io, allocator, history_paths.chat);
    if (sessions.chats) |*chats| nextId = chats.nextNodeId(nextId) else |_| {}
    var agent_view: ?AgentView = null;
    var changes: agent.Changes = .{};
    var save_errors = [_][]const u8{ "", "" };
    var agent_help: [768]u8 = undefined;
               
    try renderer.initScreen(io);
    defer renderer.deinitScreen(io) catch {};

    var geometry: graph.GeometryRevision = .{};
    var display = renderer.RenderState.init(allocator, kittyEdges);
    defer display.deinit();

    var ws = try renderer.getScreenSize();
    while (true) {
        if (currentMode == .graph) {
            canvas.keepVisible(canvas.cursor, ws.col, ws.row);
        }
        var view = canvas;
        if (currentMode == .normal or currentMode == .insert) {
            if (activeNode) |node| view.keepVisible(node.pos, ws.col / 2, ws.row);
        }

        var frame: renderer.Frame = .{
            .nodes = nodes.items,
            .current_mode = currentMode,
            .moving_node = if (currentMode == .graph) pendingMove else null,
            .view = view,
            .description = if (activeNode) |node| node.description.items else "",
            .text_cursor = textCursor,
            .message = editMessage,
            .geometry_revision = geometry.value,
            .agent_sessions = if (agent_view == null) &sessions else null,
        };
        const visible_agent = if (agent_view) |pane| pane.state else null;
        var can_delete_turn = false;
        if (agent_view) |pane| {
            const state = pane.state;
            const turn = state.selectedTurn();
            const reply = if (state.message.len == 0) if (turn) |entry| entry.reply else null else null;
            const turn_count = state.turns.items.len;
            const save_error = save_errors[@intFromEnum(state.mode)];
            const from_child = if (turn) |entry| entry.from_child else null;
            can_delete_turn = currentMode == .agent and state.pending == null and
                state.message.len == 0 and turn != null and from_child == null;
            frame.agent_help = if (editMessage.len != 0 and currentMode == .agent)
                editMessage
            else if (save_error.len != 0)
                std.fmt.bufPrint(&agent_help, "Save failed ({s}).", .{save_error}) catch "Save failed."
            else if (turn_count != 0)
                std.fmt.bufPrint(&agent_help, "{d}/{d} | ^P/^N |", .{ state.turn_index + 1, turn_count }) catch ""
            else "";
            frame.agent_full_width = pane.return_mode == .graph;
            if (!frame.agent_full_width) {
                frame.agent_editor_mode = if (currentMode == .agent) pane.return_mode else currentMode;
            }
            frame.agent_question = state.question.items;
            frame.agent_model = if (state.config) |config| config.agent.model else |_| "";
            frame.agent_mode = state.mode;
            frame.agent_chat_node = if (state.mode == .chat) pane.node.id else null;
            frame.agent_message = if (reply) |result| result.visibleText() else if (state.message.len != 0) state.message else if (turn) |entry| entry.question else "";
            frame.agent_reply_links = if (reply) |result| result.links else &.{};
            frame.agent_reply_scroll = state.reply_scroll;
            frame.agent_reply_revision = state.reply_revision;
        }
        try display.present(&writer.interface, ws, frame);

        const event_key: ?[]const u8 = while (true) {
            var key_bytes = if (reader.interface.bufferedLen() > 0 or try input.waitForInput(fd, 100))
                utf8Input.push(try reader.interface.takeByte())
            else
                null;
            if (currentMode == .agent and key_bytes != null and key_bytes.?[0] == '\x1b') {
                key_bytes = try input.agentEscape(&reader.interface, fd);
            }
            const size = try renderer.getScreenSize();
            const agent_updated = sessions.poll(io, allocator, visible_agent, &changes);
            const archive_updated = flushHistory(io, history_paths, nodes.items, nextId, &sessions, &changes, &save_errors);
            if (key_bytes != null or !std.meta.eql(ws, size) or agent_updated or archive_updated) {
                ws = size;
                break key_bytes;
            }
        };
        const key = event_key orelse continue;

        editMessage = "";
        if (currentMode == .agent and key[0] == 0x18) { // Ctrl+X deletes the displayed turn.
            if (!can_delete_turn) continue;
            const state = agent_view.?.state;
            const turns = state.turns;
            const index = state.turn_index;
            const turn = turns.orderedRemove(index);
            saveHistory(io, history_paths, nodes.items, nextId, &sessions, state.mode) catch {
                turns.insertAssumeCapacity(index, turn);
                editMessage = "Delete failed.";
                continue;
            };
            turn.deinit(allocator);
            state.selectTurn(@min(index, turns.items.len -| 1));
            save_errors[@intFromEnum(state.mode)] = "";
            editMessage = "Turn deleted";
        } else if (currentMode == .graph and key[0] == 's') {
            editMessage = "Saved";
            save_errors[@intFromEnum(agent.PanelMode.expand)] = "";
            storage.saveFile(io, path, nodes.items, nextId) catch |err| {
                editMessage = @errorName(err);
                save_errors[@intFromEnum(agent.PanelMode.expand)] = editMessage;
            };
        } else if (try processKeyPress(
            key,
            &nodes,
            &activeNode,
            &pendingMove,
            &currentMode,
            allocator,
            &canvas,
            &textCursor,
            &nextId,
            &editMessage,
            &geometry,
            &sessions,
            &changes,
            &agent_view,
            io,
            ws,
        )) {
            break;
        }
        _ = flushHistory(io, history_paths, nodes.items, nextId, &sessions, &changes, &save_errors);
    }
}
