const std = @import("std");
const builtin = @import("builtin");
const config = @import("config.zig");
const http = @import("http.zig");
const main = @import("main.zig");
const net_util = @import("net_util.zig");
const reaper = @import("reaper.zig");
const script = @import("script.zig");
const status = @import("status.zig");
const sync = @import("sync.zig");
const time = @import("time.zig");
const testing = std.testing;

const MockUpstream = struct {
    allocator: std.mem.Allocator,
    port: u16,
    prefix: []const u8,
    browser_guid: []const u8,
    listener: std.posix.fd_t = undefined,
    accept_thread: ?std.Thread = null,
    running: std.atomic.Value(bool) = std.atomic.Value(bool).init(true),
    active_handlers: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),

    mutex: sync.Mutex = .{},
    targets: std.ArrayList([]u8) = .empty,

    version_hits: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    list_hits: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    put_new_hits: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    get_new_rejected_405: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    close_hits: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    activate_hits: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    ws_browser_upgrades: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    ws_page_upgrades: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    next_seq: std.atomic.Value(usize) = std.atomic.Value(usize).init(1),

    fn init(allocator: std.mem.Allocator, start_port: u16, prefix: []const u8, browser_guid: []const u8) !*MockUpstream {
        net_util.initNetworking();
        const port = net_util.findNextAvailablePort(.{ 127, 0, 0, 1 }, start_port, 300) orelse return error.NoPortAvailable;
        const listener = try net_util.listenTcp(.{ 127, 0, 0, 1 }, port);
        errdefer net_util.closeSocket(listener);

        const self = try allocator.create(MockUpstream);
        self.* = .{
            .allocator = allocator,
            .port = port,
            .prefix = prefix,
            .browser_guid = browser_guid,
            .listener = listener,
        };
        self.accept_thread = try std.Thread.spawn(.{}, acceptLoop, .{self});
        return self;
    }

    fn seedTarget(self: *MockUpstream, id: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.targets.items) |existing| {
            if (std.mem.eql(u8, existing, id)) return;
        }
        const dup = try self.allocator.dupe(u8, id);
        try self.targets.append(self.allocator, dup);
    }

    fn hasTarget(self: *MockUpstream, id: []const u8) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.targets.items) |existing| {
            if (std.mem.eql(u8, existing, id)) return true;
        }
        return false;
    }

    fn removeTarget(self: *MockUpstream, id: []const u8) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.targets.items, 0..) |existing, i| {
            if (std.mem.eql(u8, existing, id)) {
                const removed = self.targets.orderedRemove(i);
                self.allocator.free(removed);
                return true;
            }
        }
        return false;
    }

    fn targetCount(self: *MockUpstream) usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.targets.items.len;
    }

    fn deinit(self: *MockUpstream) void {
        self.running.store(false, .release);
        if (comptime builtin.os.tag == .windows) {
            _ = net_util.win_ws2.shutdown(self.listener, 2);
        } else {
            _ = std.c.shutdown(self.listener, 2);
        }
        // Wake blocking accept() cleanly via loopback connection
        if (net_util.connectTcp(.{ 127, 0, 0, 1 }, self.port) catch null) |wake_fd| {
            net_util.closeSocket(wake_fd);
        }
        net_util.closeSocket(self.listener);
        if (self.accept_thread) |t| {
            t.join();
            self.accept_thread = null;
        }

        // Wait briefly for active handlers to finish cleanly
        var spins: usize = 0;
        while (self.active_handlers.load(.acquire) > 0 and spins < 200) : (spins += 1) {
            time.sleepMs(10);
        }

        self.mutex.lock();
        for (self.targets.items) |t| {
            self.allocator.free(t);
        }
        self.targets.deinit(self.allocator);
        self.mutex.unlock();

        self.allocator.destroy(self);
    }

    fn acceptLoop(self: *MockUpstream) void {
        while (self.running.load(.acquire)) {
            const conn = net_util.acceptTcp(self.listener) catch {
                if (!self.running.load(.acquire)) break;
                continue;
            };
            if (!self.running.load(.acquire)) {
                net_util.closeSocket(conn);
                break;
            }
            _ = self.active_handlers.fetchAdd(1, .acq_rel);
            const t = std.Thread.spawn(.{}, handleClient, .{ self, conn }) catch {
                net_util.closeSocket(conn);
                _ = self.active_handlers.fetchSub(1, .acq_rel);
                continue;
            };
            t.detach();
        }
    }

    fn sendHttpResponse(fd: std.posix.fd_t, status_line: []const u8, content_type: []const u8, body: []const u8) void {
        var hdr_buf: [512]u8 = undefined;
        const hdr = std.fmt.bufPrint(
            &hdr_buf,
            "HTTP/1.1 {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n",
            .{ status_line, content_type, body.len },
        ) catch return;
        _ = net_util.sendSocket(fd, hdr);
        if (body.len > 0) {
            _ = net_util.sendSocket(fd, body);
        }
    }

    fn handleClient(self: *MockUpstream, fd: std.posix.fd_t) void {
        defer _ = self.active_handlers.fetchSub(1, .acq_rel);
        defer net_util.closeSocket(fd);

        net_util.setSocketTimeouts(fd, 2000);

        var req_buf: [4096]u8 = undefined;
        var total: usize = 0;
        while (total < req_buf.len) {
            const n = net_util.recvSocket(fd, req_buf[total..]);
            if (n <= 0) break;
            total += @intCast(n);
            if (std.mem.indexOf(u8, req_buf[0..total], "\r\n\r\n") != null) break;
        }
        if (total == 0) return;

        const raw = req_buf[0..total];
        const line_end = std.mem.indexOf(u8, raw, "\r\n") orelse raw.len;
        const req_line = raw[0..line_end];

        var parts = std.mem.splitScalar(u8, req_line, ' ');
        const method = parts.next() orelse return;
        const target = parts.next() orelse return;
        const q_idx = std.mem.indexOfScalar(u8, target, '?');
        const path = if (q_idx) |qi| target[0..qi] else target;

        if (std.mem.startsWith(u8, path, "/devtools/browser/") or std.mem.startsWith(u8, path, "/devtools/page/")) {
            var valid_ws = false;
            if (std.mem.startsWith(u8, path, "/devtools/browser/")) {
                const id = path["/devtools/browser/".len..];
                if (std.mem.eql(u8, id, self.browser_guid)) {
                    _ = self.ws_browser_upgrades.fetchAdd(1, .acq_rel);
                    valid_ws = true;
                }
            } else {
                const id = path["/devtools/page/".len..];
                if (self.hasTarget(id)) {
                    _ = self.ws_page_upgrades.fetchAdd(1, .acq_rel);
                    valid_ws = true;
                }
            }

            if (!valid_ws) {
                sendHttpResponse(fd, "404 Not Found", "text/plain", "Not Found");
                return;
            }

            const handshake =
                "HTTP/1.1 101 Switching Protocols\r\n" ++
                "Upgrade: websocket\r\n" ++
                "Connection: Upgrade\r\n" ++
                "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n";
            if (!net_util.sendSocket(fd, handshake)) return;

            net_util.setSocketTimeouts(fd, 500);
            var echo_buf: [1024]u8 = undefined;
            while (self.running.load(.acquire)) {
                const rn = net_util.recvSocket(fd, &echo_buf);
                if (rn <= 0) {
                    if (rn < 0 and self.running.load(.acquire)) continue;
                    break;
                }
                if (!net_util.sendSocket(fd, echo_buf[0..@intCast(rn)])) break;
            }
            return;
        }

        if (std.mem.eql(u8, path, "/json/version")) {
            _ = self.version_hits.fetchAdd(1, .acq_rel);
            var body_buf: [1024]u8 = undefined;
            const body = std.fmt.bufPrint(&body_buf,
                \\{{"Browser":"MockChrome/132.0","Protocol-Version":"1.3","User-Agent":"MockBrowser","V8-Version":"13.2","webSocketDebuggerUrl":"ws://127.0.0.1:{d}/devtools/browser/{s}"}}
            , .{ self.port, self.browser_guid }) catch return;
            sendHttpResponse(fd, "200 OK", "application/json", body);
            return;
        }

        if (std.mem.eql(u8, path, "/json") or std.mem.eql(u8, path, "/json/list")) {
            _ = self.list_hits.fetchAdd(1, .acq_rel);
            var list_json = std.ArrayList(u8).empty;
            defer list_json.deinit(self.allocator);
            list_json.appendSlice(self.allocator, "[") catch return;

            self.mutex.lock();
            for (self.targets.items, 0..) |tid, i| {
                if (i > 0) list_json.appendSlice(self.allocator, ",") catch break;
                list_json.print(self.allocator,
                    \\{{"description":"","devtoolsFrontendUrl":"/devtools/inspector.html?ws=127.0.0.1:{d}/devtools/page/{s}","id":"{s}","title":"Tab {s}","type":"page","url":"about:blank","webSocketDebuggerUrl":"ws://127.0.0.1:{d}/devtools/page/{s}"}}
                , .{ self.port, tid, tid, tid, self.port, tid }) catch break;
            }
            self.mutex.unlock();

            list_json.appendSlice(self.allocator, "]") catch return;
            sendHttpResponse(fd, "200 OK", "application/json", list_json.items);
            return;
        }

        if (std.mem.eql(u8, path, "/json/new")) {
            if (!std.mem.eql(u8, method, "PUT")) {
                _ = self.get_new_rejected_405.fetchAdd(1, .acq_rel);
                sendHttpResponse(fd, "405 Method Not Allowed", "text/plain", "Only PUT is supported");
                return;
            }
            _ = self.put_new_hits.fetchAdd(1, .acq_rel);
            const seq = self.next_seq.fetchAdd(1, .acq_rel);
            var tid_buf: [64]u8 = undefined;
            const tid = std.fmt.bufPrint(&tid_buf, "{s}_PAGE_{d}", .{ self.prefix, seq }) catch return;
            self.seedTarget(tid) catch return;

            const nav_url = if (q_idx) |qi| target[qi + 1 ..] else "about:blank";
            var new_buf: [1024]u8 = undefined;
            const new_body = std.fmt.bufPrint(&new_buf,
                \\{{"description":"","devtoolsFrontendUrl":"/devtools/inspector.html?ws=127.0.0.1:{d}/devtools/page/{s}","id":"{s}","title":"","type":"page","url":"{s}","webSocketDebuggerUrl":"ws://127.0.0.1:{d}/devtools/page/{s}"}}
            , .{ self.port, tid, tid, nav_url, self.port, tid }) catch return;
            sendHttpResponse(fd, "200 OK", "application/json", new_body);
            return;
        }

        if (std.mem.startsWith(u8, path, "/json/activate/")) {
            const tid = path["/json/activate/".len..];
            if (self.hasTarget(tid)) {
                _ = self.activate_hits.fetchAdd(1, .acq_rel);
                sendHttpResponse(fd, "200 OK", "text/plain", "Target activated");
            } else {
                sendHttpResponse(fd, "404 Not Found", "text/plain", "No such target id");
            }
            return;
        }

        if (std.mem.startsWith(u8, path, "/json/close/")) {
            const tid = path["/json/close/".len..];
            if (self.removeTarget(tid)) {
                _ = self.close_hits.fetchAdd(1, .acq_rel);
                sendHttpResponse(fd, "200 OK", "text/plain", "Target is closing");
            } else {
                sendHttpResponse(fd, "404 Not Found", "text/plain", "No such target id");
            }
            return;
        }

        if (std.mem.eql(u8, path, "/json/protocol")) {
            var big = std.ArrayList(u8).empty;
            defer big.deinit(self.allocator);
            big.appendSlice(self.allocator, "{\"version\":{\"major\":\"1\",\"minor\":\"3\"},\"padding\":\"") catch return;
            big.appendNTimes(self.allocator, 'x', 105 * 1024) catch return;
            big.appendSlice(self.allocator, "\"}") catch return;
            sendHttpResponse(fd, "200 OK", "application/json", big.items);
            return;
        }

        sendHttpResponse(fd, "404 Not Found", "text/plain", "Unknown endpoint");
    }
};

const RawHttpResponse = struct {
    status_code: u16,
    raw: []u8,
    body: []const u8,
    allocator: std.mem.Allocator,

    fn deinit(self: *RawHttpResponse) void {
        self.allocator.free(self.raw);
    }
};

fn rawHttpRequest(
    allocator: std.mem.Allocator,
    port: u16,
    method: []const u8,
    path: []const u8,
    extra_headers: []const u8,
) !RawHttpResponse {
    const fd = try net_util.connectTcp(.{ 127, 0, 0, 1 }, port);
    defer net_util.closeSocket(fd);
    net_util.setSocketTimeouts(fd, 4000);

    var req_buf: [2048]u8 = undefined;
    const req = try std.fmt.bufPrint(
        &req_buf,
        "{s} {s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nConnection: close\r\n{s}\r\n",
        .{ method, path, port, extra_headers },
    );
    if (!net_util.sendSocket(fd, req)) return error.HttpSendFailed;

    var raw = std.ArrayList(u8).empty;
    errdefer raw.deinit(allocator);
    var buf: [16384]u8 = undefined;
    while (true) {
        const n = net_util.recvSocket(fd, &buf);
        if (n < 0) return error.HttpRecvFailed;
        if (n == 0) break;
        try raw.appendSlice(allocator, buf[0..@intCast(n)]);
    }

    const owned = try raw.toOwnedSlice(allocator);
    const parsed = http.parseResponse(owned);
    return .{
        .status_code = parsed.status_code,
        .raw = owned,
        .body = parsed.body,
        .allocator = allocator,
    };
}

fn openRawWs(port: u16, path: []const u8, extra_headers: []const u8) !std.posix.fd_t {
    const fd = try net_util.connectTcp(.{ 127, 0, 0, 1 }, port);
    errdefer net_util.closeSocket(fd);
    net_util.setSocketTimeouts(fd, 4000);

    var req_buf: [2048]u8 = undefined;
    const req = try std.fmt.bufPrint(
        &req_buf,
        "GET {s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n{s}\r\n",
        .{ path, port, extra_headers },
    );
    if (!net_util.sendSocket(fd, req)) return error.WsSendFailed;

    var resp_buf: [4096]u8 = undefined;
    var total: usize = 0;
    while (total < resp_buf.len) {
        const n = net_util.recvSocket(fd, resp_buf[total..]);
        if (n <= 0) break;
        total += @intCast(n);
        if (std.mem.indexOf(u8, resp_buf[0..total], "\r\n\r\n") != null) break;
    }
    if (total < 12 or !std.mem.startsWith(u8, resp_buf[0..total], "HTTP/1.1 101")) {
        return error.WsHandshakeFailed;
    }
    return fd;
}

const GatewayHarness = struct {
    allocator: std.mem.Allocator,
    gw_port: u16,
    mock_a: *MockUpstream,
    mock_b: *MockUpstream,
    cfg: config.Config,
    script_engine: script.ScriptEngine,
    reaper_service: reaper.ReaperService,
    server: status.StatusServer,

    fn init(allocator: std.mem.Allocator) !*GatewayHarness {
        main.io = testing.io;
        net_util.initNetworking();

        const mock_a = try MockUpstream.init(allocator, 28400, "A", "BR-GUID-A");
        errdefer mock_a.deinit();
        const mock_b = try MockUpstream.init(allocator, mock_a.port + 1, "B", "BR-GUID-B");
        errdefer mock_b.deinit();

        const gw_port = net_util.findNextAvailablePort(.{ 127, 0, 0, 1 }, mock_b.port + 1, 300) orelse return error.NoPortAvailable;

        const browsers = try allocator.alloc(config.BrowserConfig, 2);
        browsers[0] = .{
            .name = "browser_a",
            .target_port = mock_a.port,
            .listen_port = mock_a.port,
            .target_host = "127.0.0.1",
            .enabled = true,
        };
        browsers[1] = .{
            .name = "browser_b",
            .target_port = mock_b.port,
            .listen_port = mock_b.port,
            .target_host = "127.0.0.1",
            .enabled = true,
        };

        var cfg = config.Config{
            .bind_address = "127.0.0.1",
            .lan_ip = "127.0.0.1",
            .base_port = mock_a.port,
            .status_port = gw_port,
            .browsers = browsers,
        };
        errdefer cfg.deinit(allocator);

        const self = try allocator.create(GatewayHarness);
        errdefer allocator.destroy(self);

        self.allocator = allocator;
        self.gw_port = gw_port;
        self.mock_a = mock_a;
        self.mock_b = mock_b;
        self.cfg = cfg;
        self.script_engine = try script.ScriptEngine.init(allocator, "");
        errdefer self.script_engine.deinit();

        self.reaper_service = try reaper.ReaperService.init(allocator, self.cfg, null, &self.script_engine);
        errdefer self.reaper_service.deinit();
        self.reaper_service.statuses[0].is_healthy = true;
        self.reaper_service.statuses[1].is_healthy = true;

        self.server = status.StatusServer.init(
            allocator,
            self.cfg,
            &self.reaper_service,
            null,
            &self.script_engine,
        );
        try self.server.start();
        return self;
    }

    fn deinit(self: *GatewayHarness) void {
        self.server.deinit();
        self.reaper_service.deinit();
        self.script_engine.deinit();
        self.cfg.deinit(self.allocator);
        self.mock_b.deinit();
        self.mock_a.deinit();
        self.allocator.destroy(self);
    }
};

test "CDP Compliance: GET /json/version always returns /devtools/browser/<guid> without mutating tabs" {
    const h = try GatewayHarness.init(testing.allocator);
    defer h.deinit();

    try h.mock_a.seedTarget("A_INIT");
    const uas = [_][]const u8{
        "",
        "User-Agent: curl/8.7.1\r\n",
        "User-Agent: node\r\n",
        "User-Agent: Python-urllib/3.12\r\n",
        "User-Agent: Go-http-client/1.1\r\n",
        "User-Agent: Playwright/1.51.0\r\n",
    };

    var expected_buf: [128]u8 = undefined;
    const expected_ws = try std.fmt.bufPrint(&expected_buf, "ws://127.0.0.1:{d}/devtools/browser/BR-GUID-A", .{h.gw_port});

    for (uas) |ua_hdr| {
        var resp = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/json/version", ua_hdr);
        defer resp.deinit();

        try testing.expectEqual(@as(u16, 200), resp.status_code);
        try testing.expect(std.mem.indexOf(u8, resp.raw, "Access-Control-Allow-Origin: *") != null);
        try testing.expect(std.mem.indexOf(u8, resp.body, expected_ws) != null);
        try testing.expect(std.mem.indexOf(u8, resp.body, "/devtools/page/") == null);
    }

    // Spec-compliant GET /json/version never queries /json/list or mutates tabs via PUT /json/new
    try testing.expectEqual(@as(usize, 0), h.mock_a.list_hits.load(.acquire));
    try testing.expectEqual(@as(usize, 0), h.mock_a.put_new_hits.load(.acquire));
}

test "CDP Compliance: GET /json/version?target=page opt-in returns /devtools/page/<id>" {
    const h = try GatewayHarness.init(testing.allocator);
    defer h.deinit();

    try h.mock_a.seedTarget("A_EXISTING");
    var resp = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/json/version?target=page", "User-Agent: curl/8.7.1\r\n");
    defer resp.deinit();

    var expected_buf: [128]u8 = undefined;
    const expected_ws = try std.fmt.bufPrint(&expected_buf, "ws://127.0.0.1:{d}/devtools/page/A_EXISTING", .{h.gw_port});

    try testing.expectEqual(@as(u16, 200), resp.status_code);
    try testing.expect(std.mem.indexOf(u8, resp.body, expected_ws) != null);
}

test "CDP Compliance: devtools_http_handler parity (/json/list, GET|PUT /json/new, /json/protocol)" {
    const h = try GatewayHarness.init(testing.allocator);
    defer h.deinit();

    // 1. GET /json/new translates to upstream PUT (mock returns 405 on GET)
    var r_get_new = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/json/new?https://example.org", "");
    defer r_get_new.deinit();
    try testing.expectEqual(@as(u16, 200), r_get_new.status_code);
    try testing.expect(std.mem.indexOf(u8, r_get_new.body, "/devtools/page/A_PAGE_1") != null);
    try testing.expect(std.mem.indexOf(u8, r_get_new.body, "https://example.org") != null);
    try testing.expectEqual(@as(usize, 0), h.mock_a.get_new_rejected_405.load(.acquire));
    try testing.expectEqual(@as(usize, 1), h.mock_a.put_new_hits.load(.acquire));

    // 2. PUT /json/new?domain=... strips gateway hint while routing cleanly
    var r_put_new = try rawHttpRequest(testing.allocator, h.gw_port, "PUT", "/json/new?domain=example.net", "");
    defer r_put_new.deinit();
    try testing.expectEqual(@as(u16, 200), r_put_new.status_code);
    try testing.expect(std.mem.indexOf(u8, r_put_new.body, "domain=example.net") == null);

    // 3. GET /json and GET /json/list rewrite both ws:// and ws= devtoolsFrontendUrl
    var r_list = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/json", "");
    defer r_list.deinit();
    try testing.expectEqual(@as(u16, 200), r_list.status_code);
    var expect_ws_buf: [96]u8 = undefined;
    var expect_eq_buf: [96]u8 = undefined;
    const expect_ws = try std.fmt.bufPrint(&expect_ws_buf, "ws://127.0.0.1:{d}/devtools/page/", .{h.gw_port});
    const expect_eq = try std.fmt.bufPrint(&expect_eq_buf, "ws=127.0.0.1:{d}/devtools/page/", .{h.gw_port});
    try testing.expect(std.mem.indexOf(u8, r_list.body, expect_ws) != null);
    try testing.expect(std.mem.indexOf(u8, r_list.body, expect_eq) != null);

    // 4. GET /json/protocol passes >100 KiB schema intact
    var r_proto = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/json/protocol", "");
    defer r_proto.deinit();
    try testing.expectEqual(@as(u16, 200), r_proto.status_code);
    try testing.expect(r_proto.body.len > 100 * 1024);
}

test "CDP Compliance: resolveTargetPort locates uncached secondary-browser targets" {
    const h = try GatewayHarness.init(testing.allocator);
    defer h.deinit();

    // Seed target strictly on browser_b without populating StatusServer.guid_map first
    try h.mock_b.seedTarget("ONLY_ON_B_TAB");

    var r_act = try rawHttpRequest(testing.allocator, h.gw_port, "PUT", "/json/activate/ONLY_ON_B_TAB", "");
    defer r_act.deinit();
    try testing.expectEqual(@as(u16, 200), r_act.status_code);
    try testing.expectEqual(@as(usize, 1), h.mock_b.activate_hits.load(.acquire));

    const ws_fd = try openRawWs(h.gw_port, "/devtools/page/ONLY_ON_B_TAB", "");
    net_util.closeSocket(ws_fd);
    var spins: usize = 0;
    while (h.reaper_service.activeWebSocketCount(h.mock_b.port) > 0 and spins < 100) : (spins += 1) {
        time.sleepMs(10);
    }
    time.sleepMs(15);
    try testing.expectEqual(@as(usize, 1), h.mock_b.ws_page_upgrades.load(.acquire));

    var r_close = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/json/close/ONLY_ON_B_TAB", "");
    defer r_close.deinit();
    try testing.expectEqual(@as(u16, 200), r_close.status_code);
    try testing.expectEqual(@as(usize, 1), h.mock_b.close_hits.load(.acquire));

    var r_missing = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/json/close/DOES_NOT_EXIST", "");
    defer r_missing.deinit();
    try testing.expectEqual(@as(u16, 404), r_missing.status_code);
}

test "CDP Compliance: WebSocket /devtools/browser/<guid> is never hijacked by User-Agent" {
    const h = try GatewayHarness.init(testing.allocator);
    defer h.deinit();

    try h.mock_a.seedTarget("A_DUMMY_TAB");

    // Connect with non-Playwright UA ("node") directly to /devtools/browser/BR-GUID-A
    const ws_fd = try openRawWs(h.gw_port, "/devtools/browser/BR-GUID-A", "User-Agent: node\r\n");
    const msg = "PING_BROWSER_TARGET";
    try testing.expect(net_util.sendSocket(ws_fd, msg));
    var recv_buf: [64]u8 = undefined;
    const n = net_util.recvSocket(ws_fd, &recv_buf);
    try testing.expect(n > 0);
    try testing.expectEqualStrings(msg, recv_buf[0..@intCast(n)]);
    net_util.closeSocket(ws_fd);

    // Wait briefly for detached runWsPump cleanup before harness deinit
    var spins: usize = 0;
    while (h.reaper_service.activeWebSocketCount(h.mock_a.port) > 0 and spins < 100) : (spins += 1) {
        time.sleepMs(10);
    }
    time.sleepMs(15);

    try testing.expectEqual(@as(usize, 1), h.mock_a.ws_browser_upgrades.load(.acquire));
    try testing.expectEqual(@as(usize, 0), h.mock_a.ws_page_upgrades.load(.acquire));
}

test "CDP Compliance: concurrent /devtools/page/new creates isolated auto-closing tabs (?keep=1 preserves)" {
    const h = try GatewayHarness.init(testing.allocator);
    defer h.deinit();

    const ws1 = try openRawWs(h.gw_port, "/devtools/page/new", "");
    const ws2 = try openRawWs(h.gw_port, "/devtools/page/new", "");

    // Wait until both pump threads register beginWebSocket
    var spins: usize = 0;
    while (h.reaper_service.activeWebSocketCount(h.mock_a.port) < 2 and spins < 100) : (spins += 1) {
        time.sleepMs(10);
    }
    try testing.expectEqual(@as(usize, 2), h.reaper_service.activeWebSocketCount(h.mock_a.port));
    try testing.expectEqual(@as(usize, 2), h.mock_a.put_new_hits.load(.acquire));
    try testing.expectEqual(@as(usize, 2), h.mock_a.ws_page_upgrades.load(.acquire));
    try testing.expectEqual(@as(usize, 2), h.mock_a.targetCount());

    // Verify bidirectional echo on both independent WebSocket streams
    try testing.expect(net_util.sendSocket(ws1, "FRAME_1"));
    var b1: [32]u8 = undefined;
    const n1 = net_util.recvSocket(ws1, &b1);
    try testing.expectEqualStrings("FRAME_1", b1[0..@intCast(n1)]);

    try testing.expect(net_util.sendSocket(ws2, "FRAME_2"));
    var b2: [32]u8 = undefined;
    const n2 = net_util.recvSocket(ws2, &b2);
    try testing.expectEqualStrings("FRAME_2", b2[0..@intCast(n2)]);

    // Close both ephemeral sockets -> both auto-created tabs close immediately
    net_util.closeSocket(ws1);
    net_util.closeSocket(ws2);

    spins = 0;
    while ((h.reaper_service.activeWebSocketCount(h.mock_a.port) > 0 or h.mock_a.close_hits.load(.acquire) < 2) and spins < 150) : (spins += 1) {
        time.sleepMs(10);
    }
    try testing.expectEqual(@as(usize, 0), h.reaper_service.activeWebSocketCount(h.mock_a.port));
    try testing.expectEqual(@as(usize, 2), h.mock_a.close_hits.load(.acquire));
    try testing.expectEqual(@as(usize, 0), h.mock_a.targetCount());

    // ?keep=1 creates an isolated tab but preserves it after WS disconnect
    const ws_keep = try openRawWs(h.gw_port, "/devtools/page/new?keep=1", "");
    net_util.closeSocket(ws_keep);

    spins = 0;
    while (h.reaper_service.activeWebSocketCount(h.mock_a.port) > 0 and spins < 100) : (spins += 1) {
        time.sleepMs(10);
    }
    time.sleepMs(20);
    try testing.expectEqual(@as(usize, 1), h.mock_a.targetCount());
    try testing.expectEqual(@as(usize, 2), h.mock_a.close_hits.load(.acquire));
}


test "CDP Compliance: /challenge triggers await_human hold, /resolve clears, and /metrics reports counters" {
    const h = try GatewayHarness.init(testing.allocator);
    defer h.deinit();

    try h.mock_a.seedTarget("CHAL_TAB_1");

    var r_chal = try rawHttpRequest(
        testing.allocator,
        h.gw_port,
        "POST",
        "/challenge?browser=browser_a&tab_id=CHAL_TAB_1&title=Security%20Check&url=https://example.com",
        "",
    );
    defer r_chal.deinit();
    try testing.expectEqual(@as(u16, 200), r_chal.status_code);
    try testing.expect(std.mem.indexOf(u8, r_chal.body, "\"browser\":\"browser_a\"") != null);
    try testing.expectEqual(@as(usize, 1), h.reaper_service.statuses[0].challenge_count);

    var r_metrics = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/metrics", "");
    defer r_metrics.deinit();
    try testing.expectEqual(@as(u16, 200), r_metrics.status_code);
    try testing.expect(std.mem.indexOf(u8, r_metrics.body, "cdp_sup_browser_challenges_total{browser=\"browser_a\"") != null);

    var r_blocked_json = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/blocked.json", "");
    defer r_blocked_json.deinit();
    try testing.expectEqual(@as(u16, 200), r_blocked_json.status_code);
    try testing.expect(std.mem.indexOf(u8, r_blocked_json.body, "\"blocked_count\": 1") != null);
    try testing.expect(std.mem.indexOf(u8, r_blocked_json.body, "\"tab_id\": \"CHAL_TAB_1\"") != null);

    var r_blocked_html = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/blocked", "");
    defer r_blocked_html.deinit();
    try testing.expectEqual(@as(u16, 200), r_blocked_html.status_code);
    try testing.expect(std.mem.indexOf(u8, r_blocked_html.body, "Active Blocked Tabs") != null);
    try testing.expect(std.mem.indexOf(u8, r_blocked_html.body, "Security Check") != null);
    try testing.expect(std.mem.indexOf(u8, r_blocked_html.body, "apiUrl('blocked.json')") != null);
    try testing.expect(std.mem.indexOf(u8, r_blocked_html.body, "href=\"status\"") != null);

    var r_challenges_alias = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/challenges?format=json", "");
    defer r_challenges_alias.deinit();
    try testing.expectEqual(@as(u16, 200), r_challenges_alias.status_code);
    try testing.expect(std.mem.indexOf(u8, r_challenges_alias.body, "\"tab_id\": \"CHAL_TAB_1\"") != null);

    var r_res = try rawHttpRequest(testing.allocator, h.gw_port, "POST", "/resolve?browser=browser_a", "");
    defer r_res.deinit();
    try testing.expectEqual(@as(u16, 200), r_res.status_code);
    try testing.expect(std.mem.indexOf(u8, r_res.body, "\"cleared_count\":1") != null);
    try testing.expect(!h.reaper_service.statuses[0].challenge_detected);

    var r_blocked_after = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/blocked.json", "");
    defer r_blocked_after.deinit();
    try testing.expectEqual(@as(u16, 200), r_blocked_after.status_code);
    try testing.expect(std.mem.indexOf(u8, r_blocked_after.body, "\"blocked_count\": 0") != null);
}

test "CDP Compliance: round_robin and first_healthy routing strategies and real request context" {
    const h = try GatewayHarness.init(testing.allocator);
    defer h.deinit();

    // 1. round_robin alternates across healthy browsers and passes real path/client_ip
    try testing.expect(h.script_engine.evalRaw(
        \\globalThis.__seenPaths = [];
        \\globalThis.__seenIps = [];
        \\function route(ctx) {
        \\  globalThis.__seenPaths.push(ctx.request.path);
        \\  globalThis.__seenIps.push(ctx.request.client_ip);
        \\  return ctx.strategy.round_robin;
        \\}
        \\true;
    ));

    var r1 = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/json/version", "");
    defer r1.deinit();
    var r2 = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/json/list", "");
    defer r2.deinit();

    try testing.expect(std.mem.indexOf(u8, r1.body, "BR-GUID-A") != null);
    try testing.expectEqual(@as(usize, 1), h.mock_b.list_hits.load(.acquire));
    try testing.expect(h.script_engine.evalRaw(
        \\globalThis.__seenPaths[0] === '/json/version' &&
        \\globalThis.__seenPaths[1] === '/json/list' &&
        \\globalThis.__seenIps[0] === '127.0.0.1' &&
        \\globalThis.__seenIps[1] === '127.0.0.1'
    ));

    // 2. first_healthy always selects browser_a even when browser_a has more tabs than browser_b
    h.reaper_service.statuses[0].tab_count = 5;
    h.reaper_service.statuses[1].tab_count = 0;
    try testing.expect(h.script_engine.evalRaw(
        \\function route(ctx) {
        \\  return ctx.strategy.first_healthy;
        \\}
        \\true;
    ));

    var r3 = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/json/version", "");
    defer r3.deinit();
    var r4 = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/json/version", "");
    defer r4.deinit();
    try testing.expect(std.mem.indexOf(u8, r3.body, "BR-GUID-A") != null);
    try testing.expect(std.mem.indexOf(u8, r4.body, "BR-GUID-A") != null);
}

test "CDP Compliance: resolveTargetPort ignores unmanaged backends on cache hit and miss" {
    const h = try GatewayHarness.init(testing.allocator);
    defer h.deinit();

    try h.mock_b.seedTarget("UNMANAGED_B_TAB");
    h.reaper_service.statuses[1].is_unmanaged = true;

    // Cache miss must not scan or return target on unmanaged browser_b
    var r_miss = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/json/activate/UNMANAGED_B_TAB", "");
    defer r_miss.deinit();
    try testing.expectEqual(@as(u16, 404), r_miss.status_code);
    try testing.expectEqual(@as(usize, 0), h.mock_b.activate_hits.load(.acquire));

    // Even if previously cached in GuidMap, unmanaged flag blocks routing
    try h.server.guid_map.put("UNMANAGED_B_TAB", h.mock_b.port, testing.allocator);
    var r_hit = try rawHttpRequest(testing.allocator, h.gw_port, "GET", "/json/activate/UNMANAGED_B_TAB", "");
    defer r_hit.deinit();
    try testing.expectEqual(@as(u16, 404), r_hit.status_code);
    try testing.expectEqual(@as(usize, 0), h.mock_b.activate_hits.load(.acquire));
}
