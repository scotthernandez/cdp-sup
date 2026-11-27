const std = @import("std");
const httpz = @import("httpz");
const reaper = @import("reaper.zig");
const watchdog = @import("watchdog.zig");
const config = @import("config.zig");
const launcher = @import("launcher.zig");
const http = @import("http.zig");
const script = @import("script.zig");
const bridge = @import("bridge.zig");
const main = @import("main.zig");
const sync = @import("sync.zig");
const time = @import("time.zig");
const net_util = @import("net_util.zig");

pub const MAX_GUID_ENTRIES: usize = 4096;

pub const VersionPayload = struct {
    webSocketDebuggerUrl: []const u8 = "",
};

pub const NewTargetPayload = struct {
    id: []const u8 = "",
    webSocketDebuggerUrl: []const u8 = "",
};

fn extractGuidFromWsUrl(ws_url: []const u8, prefix: []const u8) ?[]const u8 {
    const idx = std.mem.indexOf(u8, ws_url, prefix) orelse return null;
    const s_idx = idx + prefix.len;
    var end = s_idx;
    while (end < ws_url.len and ws_url[end] != '?' and ws_url[end] != '/' and ws_url[end] != '"') : (end += 1) {}
    if (end > s_idx) return ws_url[s_idx..end];
    return null;
}

pub const GuidMap = struct {
    mutex: sync.Mutex = .{},
    map: std.StringHashMap(u16),

    pub fn init(allocator: std.mem.Allocator) GuidMap {
        return .{
            .map = std.StringHashMap(u16).init(allocator),
        };
    }

    pub fn deinit(self: *GuidMap, allocator: std.mem.Allocator) void {
        var it = self.map.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
        }
        self.map.deinit();
    }

    pub fn count(self: *GuidMap) usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.map.count();
    }

    pub fn put(self: *GuidMap, guid: []const u8, port: u16, allocator: std.mem.Allocator) !void {
        if (guid.len == 0) return;
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.map.getPtr(guid)) |existing_port| {
            existing_port.* = port;
            return;
        }

        if (self.map.count() >= MAX_GUID_ENTRIES) {
            var it = self.map.iterator();
            while (it.next()) |entry| {
                allocator.free(entry.key_ptr.*);
            }
            self.map.clearRetainingCapacity();
        }

        const key = try allocator.dupe(u8, guid);
        errdefer allocator.free(key);
        try self.map.put(key, port);
    }

    pub fn get(self: *GuidMap, guid: []const u8) ?u16 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.map.get(guid);
    }

    pub fn prunePort(self: *GuidMap, port: u16, allocator: std.mem.Allocator) void {
        self.mutex.lock();
        defer self.mutex.unlock();

        var to_remove = std.ArrayList([]const u8).empty;
        defer to_remove.deinit(allocator);

        var it = self.map.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* == port) {
                to_remove.append(allocator, entry.key_ptr.*) catch continue;
            }
        }

        for (to_remove.items) |k| {
            if (self.map.fetchRemove(k)) |kv| {
                allocator.free(kv.key);
            }
        }
    }
};

pub const StatusServer = struct {
    allocator: std.mem.Allocator,
    cfg: config.Config,
    reaper_service: *reaper.ReaperService,
    watchdog_service: ?*watchdog.WatchdogService = null,
    script_engine: *script.ScriptEngine,
    start_time: i64,
    guid_map: GuidMap,
    round_robin_counter: std.atomic.Value(usize),
    running: std.atomic.Value(bool),

    pub fn init(
        allocator: std.mem.Allocator,
        cfg: config.Config,
        r_service: *reaper.ReaperService,
        w_service: ?*watchdog.WatchdogService,
        s_engine: *script.ScriptEngine,
    ) StatusServer {
        return .{
            .allocator = allocator,
            .cfg = cfg,
            .reaper_service = r_service,
            .watchdog_service = w_service,
            .script_engine = s_engine,
            .start_time = time.getTimestamp(),
            .guid_map = GuidMap.init(allocator),
            .round_robin_counter = std.atomic.Value(usize).init(0),
            .running = std.atomic.Value(bool).init(true),
        };
    }

    pub fn deinit(self: *StatusServer) void {
        self.running.store(false, .release);
        self.guid_map.deinit(self.allocator);
    }

    pub fn start(self: *StatusServer) !void {
        const thread = try std.Thread.spawn(.{}, runListener, .{self});
        thread.detach();
    }

    fn runListener(self: *StatusServer) void {
        const port = self.cfg.status_port;

        var addr: httpz.Config.Address = undefined;
        if (std.mem.eql(u8, self.cfg.bind_address, "0.0.0.0")) {
            addr = .all(port);
        } else if (std.mem.eql(u8, self.cfg.bind_address, "127.0.0.1")) {
            addr = .localhost(port);
        } else {
            const ip = std.Io.net.IpAddress.parse(self.cfg.bind_address, port) catch |err| {
                std.log.err("[GATEWAY] Failed to parse bind address {s}:{d}: {any}", .{ self.cfg.bind_address, port, err });
                return;
            };
            addr = .{ .ip = ip };
        }

        var server = httpz.Server(*StatusServer).init(main.io, self.allocator, .{
            .address = addr,
            .request = .{
                .max_form_count = 10,
            },
        }, self) catch |err| {
            std.log.err("[GATEWAY] Failed to initialize httpz server on {s}:{d}: {any}", .{ self.cfg.bind_address, port, err });
            return;
        };
        defer server.deinit();

        var router = server.router(.{}) catch |err| {
            std.log.err("[GATEWAY] Failed to initialize router: {any}", .{err});
            return;
        };

        router.get("/health", handleHealth, .{});
        router.get("/status", handleStatus, .{});
        router.get("/", handleStatus, .{});
        router.post("/rotate", handleRotate, .{});
        router.get("/rotate", handleRotate, .{});
        router.post("/cull", handleCull, .{});
        router.get("/cull", handleCull, .{});
        router.post("/sleep", handleCull, .{});
        router.get("/sleep", handleCull, .{});
        router.get("/json/version", handleJsonVersion, .{});
        router.get("/json", handleJsonList, .{});
        router.get("/json/list", handleJsonList, .{});
        router.get("/json/new", handleJsonNew, .{});
        router.put("/json/new", handleJsonNew, .{});
        router.get("/json/activate/:id", handleJsonActivate, .{});
        router.put("/json/activate/:id", handleJsonActivate, .{});
        router.get("/json/close/:id", handleJsonClose, .{});
        router.post("/json/close/:id", handleJsonClose, .{});
        router.put("/json/close/:id", handleJsonClose, .{});
        router.get("/json/protocol", handleJsonProtocol, .{});
        router.get("/devtools/browser/:id", handleWebSocket, .{});
        router.get("/devtools/page/:id", handleWebSocket, .{});

        std.log.info("[GATEWAY] Unified Gateway & Management active on http://{s}:{d} (via httpz)", .{ self.cfg.bind_address, port });

        server.listen() catch |err| {
            std.log.err("[GATEWAY] Server listen error: {any}", .{err});
        };
    }

    pub fn notFound(_: *StatusServer, _: *httpz.Request, res: *httpz.Response) !void {
        res.status = 404;
        res.content_type = .TEXT;
        res.body = "Not Found";
    }

    pub fn uncaughtError(_: *StatusServer, req: *httpz.Request, res: *httpz.Response, err: anyerror) void {
        std.log.err("[GATEWAY] Uncaught error handling {s}: {any}", .{ req.url.path, err });
        res.status = 500;
        res.content_type = .TEXT;
        res.body = "Internal Server Error";
    }

    fn handleHealth(_: *StatusServer, _: *httpz.Request, res: *httpz.Response) !void {
        res.status = 200;
        res.content_type = .TEXT;
        res.body = "OK";
    }

    fn recordUsage(self: *StatusServer, port: u16) void {
        self.reaper_service.recordUsage(port);
        if (self.watchdog_service) |wd| {
            wd.setBrowserDesired(port, true);
        }
    }

    fn recordError(self: *StatusServer, port: u16) void {
        self.reaper_service.recordError(port);
    }

    fn collectMetrics(self: *StatusServer, metrics: *std.ArrayList(script.BrowserMetric)) void {
        self.reaper_service.mutex.lock();
        defer self.reaper_service.mutex.unlock();

        for (self.reaper_service.statuses) |*st| {
            const in_cooldown = if (self.watchdog_service) |wd| wd.isBrowserInCooldown(st.target_port) else false;
            const effective_healthy = st.is_healthy and !in_cooldown;

            metrics.append(self.allocator, .{
                .name = st.name,
                .target_port = st.target_port,
                .is_healthy = effective_healthy,
                .tab_count = st.tab_count,
                .last_active_time = st.last_active_time,
                .request_count = st.request_count,
                .error_count = st.error_count,
            }) catch {};
        }
    }

    fn selectBrowser(self: *StatusServer, domain_hint: ?[]const u8) ?u16 {
        var metrics = std.ArrayList(script.BrowserMetric).empty;
        defer metrics.deinit(self.allocator);
        self.collectMetrics(&metrics);

        const decision = self.script_engine.evalRoute(.{
            .status = .new,
            .request = .{
                .domain = domain_hint,
                .client_ip = "127.0.0.1",
                .path = "/json/version",
            },
            .browsers = metrics.items,
        });

        if (decision.target_port) |port| {
            const in_cooldown = if (self.watchdog_service) |wd| wd.isBrowserInCooldown(port) else false;
            if (!in_cooldown and launcher.isBrowserHealthy(self.allocator, "127.0.0.1", port)) {
                self.recordUsage(port);
                return port;
            }

            self.recordError(port);
            var failed_name: []const u8 = "unknown";
            for (self.cfg.browsers, 0..) |b, i| {
                if (b.target_port == port and b.enabled) {
                    failed_name = b.name;
                    if (!in_cooldown) {
                        launcher.ensureRunning(self.allocator, b, self.script_engine, false) catch {};
                        if (launcher.isBrowserHealthy(self.allocator, "127.0.0.1", port)) {
                            self.reaper_service.mutex.lock();
                            self.reaper_service.statuses[i].is_healthy = true;
                            self.reaper_service.mutex.unlock();
                            self.recordUsage(port);
                            return port;
                        }
                    }
                    break;
                }
            }

            std.log.warn("[GATEWAY] Browser '{s}' (port {d}) is down or cooling down! Running failover hook...", .{ failed_name, port });

            const failover_decision = self.script_engine.evalRoute(.{
                .status = .failover,
                .failed_browser_name = failed_name,
                .fail_reason = if (in_cooldown) .cooldown else .@"unreachable",
                .request = .{
                    .domain = domain_hint,
                    .client_ip = "127.0.0.1",
                    .path = "/json/version",
                },
                .browsers = metrics.items,
            });

            if (failover_decision.target_port) |f_port| {
                const f_in_cooldown = if (self.watchdog_service) |wd| wd.isBrowserInCooldown(f_port) else false;
                if (!f_in_cooldown and launcher.isBrowserHealthy(self.allocator, "127.0.0.1", f_port)) {
                    self.recordUsage(f_port);
                    return f_port;
                }
            }
        }

        // Strategy fallback: least loaded healthy browser not in cooldown
        var best_port: ?u16 = null;
        var best_idx: ?usize = null;
        var min_tabs: usize = std.math.maxInt(usize);
        var max_last_active: i64 = -1;

        self.reaper_service.mutex.lock();
        for (self.reaper_service.statuses, 0..) |*st, i| {
            const in_cooldown = if (self.watchdog_service) |wd| wd.isBrowserInCooldown(st.target_port) else false;
            if (st.is_healthy and !in_cooldown) {
                if (st.tab_count < min_tabs or (st.tab_count == min_tabs and st.last_active_time > max_last_active)) {
                    min_tabs = st.tab_count;
                    max_last_active = st.last_active_time;
                    best_port = st.target_port;
                    best_idx = i;
                }
            }
        }
        self.reaper_service.mutex.unlock();

        if (best_port) |p| {
            if (launcher.isBrowserHealthy(self.allocator, "127.0.0.1", p)) {
                self.recordUsage(p);
                return p;
            }
            if (best_idx) |idx| {
                self.reaper_service.markStopped(idx);
            }
        }

        // Launch first enabled browser not in cooldown
        for (self.cfg.browsers, 0..) |b, i| {
            if (b.enabled) {
                const in_cooldown = if (self.watchdog_service) |wd| wd.isBrowserInCooldown(b.target_port) else false;
                if (in_cooldown) continue;

                launcher.ensureRunning(self.allocator, b, self.script_engine, false) catch {};
                if (launcher.isBrowserHealthy(self.allocator, b.target_host, b.target_port)) {
                    self.reaper_service.mutex.lock();
                    self.reaper_service.statuses[i].is_healthy = true;
                    self.reaper_service.mutex.unlock();
                    self.recordUsage(b.target_port);
                    return b.target_port;
                }
            }
        }

        return null;
    }

    pub fn parseDomainHint(req: []const u8) ?[]const u8 {
        const end_line = std.mem.indexOf(u8, req, "\r\n") orelse req.len;
        const line = req[0..end_line];

        const patterns = [_][]const u8{ "?domain=", "&domain=", "?session=", "&session=" };
        for (patterns) |p| {
            if (std.mem.indexOf(u8, line, p)) |idx| {
                const s_idx = idx + p.len;
                var end = s_idx;
                while (end < line.len and line[end] != ' ' and line[end] != '&') : (end += 1) {}
                if (end > s_idx) return line[s_idx..end];
            }
        }
        return null;
    }

    fn resolvePublicHost(self: *StatusServer, req: *httpz.Request, host_buf: *[128]u8) []const u8 {
        if (req.header("host")) |h| {
            return h;
        } else if (!std.mem.eql(u8, self.cfg.lan_ip, "0.0.0.0") and self.cfg.lan_ip.len > 0) {
            return std.fmt.bufPrint(host_buf, "{s}:{d}", .{ self.cfg.lan_ip, self.cfg.status_port }) catch "127.0.0.1:9220";
        } else {
            return std.fmt.bufPrint(host_buf, "127.0.0.1:{d}", .{self.cfg.status_port}) catch "127.0.0.1:9220";
        }
    }

    fn indexPageTargetsFromList(self: *StatusServer, list_body: []const u8, target_port: u16) ?[]u8 {
        const parsed = std.json.parseFromSlice([]reaper.TargetItem, self.allocator, list_body, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch return null;
        defer parsed.deinit();

        var first_page_id: ?[]u8 = null;
        for (parsed.value) |t| {
            if (std.mem.eql(u8, t.type, "page") and t.id.len > 0) {
                self.guid_map.put(t.id, target_port, self.allocator) catch {};
                if (first_page_id == null) {
                    first_page_id = self.allocator.dupe(u8, t.id) catch null;
                }
            }
        }
        return first_page_id;
    }

    fn handleJsonVersion(self: *StatusServer, req: *httpz.Request, res: *httpz.Response) !void {
        std.log.info("[GATEWAY-HTTP] GET {s} (host: {?s})", .{ req.url.raw, req.header("host") });
        var domain_hint: ?[]const u8 = null;
        if (req.query() catch null) |query| {
            domain_hint = query.get("domain") orelse query.get("session");
        }

        const target_port = self.selectBrowser(domain_hint) orelse {
            res.status = 503;
            res.content_type = .TEXT;
            res.body = "No browsers available";
            return;
        };

        var upstream_resp = http.get(self.allocator, "127.0.0.1", target_port, "/json/version") catch |err| {
            std.log.warn("[GATEWAY] Error querying backend 127.0.0.1:{d}: {any}", .{ target_port, err });
            res.status = 502;
            res.content_type = .TEXT;
            res.body = "Target browser not responding";
            return;
        };
        defer upstream_resp.deinit();

        if (upstream_resp.status_code != 200) {
            res.status = 502;
            res.content_type = .TEXT;
            res.body = "Target browser returned non-200";
            return;
        }

        // Index browser GUID via JSON parser
        if (std.json.parseFromSlice(VersionPayload, self.allocator, upstream_resp.body, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch null) |vp| {
            defer vp.deinit();
            if (extractGuidFromWsUrl(vp.value.webSocketDebuggerUrl, "/devtools/browser/")) |guid| {
                try self.guid_map.put(guid, target_port, self.allocator);
            }
        }

        var host_buf: [128]u8 = undefined;
        const public_host = self.resolvePublicHost(req, &host_buf);

        const ua = req.header("user-agent") orelse "";
        var is_browser_manager = std.mem.startsWith(u8, ua, "Playwright") or
            std.mem.startsWith(u8, ua, "Puppeteer");
        if (req.query() catch null) |query| {
            if (query.get("target")) |t| {
                if (std.mem.eql(u8, t, "browser")) is_browser_manager = true;
                if (std.mem.eql(u8, t, "page")) is_browser_manager = false;
            }
        }

        var owned_page_id: ?[]u8 = null;
        defer if (owned_page_id) |pid| self.allocator.free(pid);

        if (!is_browser_manager) {
            if (http.get(self.allocator, "127.0.0.1", target_port, "/json/list") catch null) |lr| {
                var lr_copy = lr;
                defer lr_copy.deinit();
                if (lr_copy.status_code == 200) {
                    owned_page_id = self.indexPageTargetsFromList(lr_copy.body, target_port);
                }
            }

            if (owned_page_id == null) {
                if (http.request(self.allocator, "127.0.0.1", target_port, .PUT, "/json/new?about:blank") catch null) |nr| {
                    var nr_copy = nr;
                    defer nr_copy.deinit();
                    if (nr_copy.status_code == 200) {
                        if (std.json.parseFromSlice(NewTargetPayload, self.allocator, nr_copy.body, .{
                            .ignore_unknown_fields = true,
                            .allocate = .alloc_always,
                        }) catch null) |np| {
                            defer np.deinit();
                            const page_id = if (np.value.id.len > 0)
                                np.value.id
                            else
                                extractGuidFromWsUrl(np.value.webSocketDebuggerUrl, "/devtools/page/") orelse "";
                            if (page_id.len > 0) {
                                try self.guid_map.put(page_id, target_port, self.allocator);
                                owned_page_id = try self.allocator.dupe(u8, page_id);
                            }
                        }
                    }
                }
            }
        }

        var body_to_rewrite: []const u8 = upstream_resp.body;
        var page_body_opt: ?[]const u8 = null;
        defer if (page_body_opt) |pb| self.allocator.free(pb);

        if (owned_page_id) |pid| {
            if (std.mem.indexOf(u8, upstream_resp.body, "/devtools/browser/")) |b_idx| {
                if (std.mem.indexOfPos(u8, upstream_resp.body, b_idx, "\"")) |b_end| {
                    var pb_list = std.ArrayList(u8).empty;
                    defer pb_list.deinit(self.allocator);
                    try pb_list.appendSlice(self.allocator, upstream_resp.body[0..b_idx]);
                    try pb_list.appendSlice(self.allocator, "/devtools/page/");
                    try pb_list.appendSlice(self.allocator, pid);
                    try pb_list.appendSlice(self.allocator, upstream_resp.body[b_end..]);
                    page_body_opt = try self.allocator.dupe(u8, pb_list.items);
                    body_to_rewrite = page_body_opt.?;
                }
            }
        }

        const modified = try rewriteWebSocketUrls(self.allocator, body_to_rewrite, target_port, public_host);
        defer self.allocator.free(modified);

        res.status = 200;
        res.content_type = .JSON;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, modified);
    }

    fn handleJsonList(self: *StatusServer, req: *httpz.Request, res: *httpz.Response) !void {
        std.log.info("[GATEWAY-HTTP] GET {s} (host: {?s})", .{ req.url.raw, req.header("host") });
        const target_port = self.selectBrowser(null) orelse {
            res.status = 503;
            res.content_type = .TEXT;
            res.body = "No browsers available";
            return;
        };

        var upstream_resp = http.get(self.allocator, "127.0.0.1", target_port, "/json/list") catch |err| {
            std.log.warn("[GATEWAY] Error querying backend list 127.0.0.1:{d}: {any}", .{ target_port, err });
            res.status = 502;
            res.content_type = .TEXT;
            res.body = "Target browser not responding";
            return;
        };
        defer upstream_resp.deinit();

        if (upstream_resp.status_code == 200) {
            if (self.indexPageTargetsFromList(upstream_resp.body, target_port)) |pid| {
                self.allocator.free(pid);
            }
        }

        var host_buf: [128]u8 = undefined;
        const public_host = self.resolvePublicHost(req, &host_buf);

        const modified = try rewriteWebSocketUrls(self.allocator, upstream_resp.body, target_port, public_host);
        defer self.allocator.free(modified);

        res.status = 200;
        res.content_type = .JSON;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, modified);
    }

    fn handleJsonNew(self: *StatusServer, req: *httpz.Request, res: *httpz.Response) !void {
        std.log.info("[GATEWAY-HTTP] {s} {s} (host: {?s})", .{ @tagName(req.method), req.url.raw, req.header("host") });
        const target_port = self.selectBrowser(null) orelse {
            res.status = 503;
            res.content_type = .TEXT;
            res.body = "No browsers available";
            return;
        };

        var path_buf: [1024]u8 = undefined;
        var full_path: []const u8 = "/json/new";
        if (req.url.raw.len >= 9) {
            full_path = try std.fmt.bufPrint(&path_buf, "{s}", .{req.url.raw});
        }

        var upstream_resp = http.request(self.allocator, "127.0.0.1", target_port, .PUT, full_path) catch |err| {
            std.log.warn("[GATEWAY] Error creating new tab on backend 127.0.0.1:{d}: {any}", .{ target_port, err });
            res.status = 502;
            res.content_type = .TEXT;
            res.body = "Target browser not responding";
            return;
        };
        defer upstream_resp.deinit();

        if (upstream_resp.status_code == 200) {
            if (std.json.parseFromSlice(NewTargetPayload, self.allocator, upstream_resp.body, .{
                .ignore_unknown_fields = true,
                .allocate = .alloc_always,
            }) catch null) |np| {
                defer np.deinit();
                const page_id = if (np.value.id.len > 0)
                    np.value.id
                else
                    extractGuidFromWsUrl(np.value.webSocketDebuggerUrl, "/devtools/page/") orelse "";
                if (page_id.len > 0) {
                    try self.guid_map.put(page_id, target_port, self.allocator);
                }
            }
        }

        var host_buf: [128]u8 = undefined;
        const public_host = self.resolvePublicHost(req, &host_buf);

        const modified = try rewriteWebSocketUrls(self.allocator, upstream_resp.body, target_port, public_host);
        defer self.allocator.free(modified);

        res.status = @intCast(upstream_resp.status_code);
        res.content_type = .JSON;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, modified);
    }

    fn handleJsonActivate(self: *StatusServer, req: *httpz.Request, res: *httpz.Response) !void {
        const id = req.param("id") orelse {
            res.status = 400;
            res.body = "Missing target id";
            return;
        };
        const target_port = self.guid_map.get(id) orelse (if (self.cfg.browsers.len > 0) self.cfg.browsers[0].target_port else 0);
        if (target_port == 0) {
            res.status = 404;
            res.body = "Target browser session not found";
            return;
        }

        var path_buf: [256]u8 = undefined;
        const upstream_path = try std.fmt.bufPrint(&path_buf, "/json/activate/{s}", .{id});
        var upstream_resp = http.get(self.allocator, "127.0.0.1", target_port, upstream_path) catch |err| {
            std.log.warn("[GATEWAY] Error activating target {s} on backend 127.0.0.1:{d}: {any}", .{ id, target_port, err });
            res.status = 502;
            res.body = "Target browser not responding";
            return;
        };
        defer upstream_resp.deinit();

        res.status = @intCast(upstream_resp.status_code);
        res.content_type = .TEXT;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, upstream_resp.body);
    }

    fn handleJsonClose(self: *StatusServer, req: *httpz.Request, res: *httpz.Response) !void {
        const id = req.param("id") orelse {
            res.status = 400;
            res.body = "Missing target id";
            return;
        };
        const target_port = self.guid_map.get(id) orelse (if (self.cfg.browsers.len > 0) self.cfg.browsers[0].target_port else 0);
        if (target_port == 0) {
            res.status = 404;
            res.body = "Target browser session not found";
            return;
        }

        var path_buf: [256]u8 = undefined;
        const upstream_path = try std.fmt.bufPrint(&path_buf, "/json/close/{s}", .{id});
        var upstream_resp = http.get(self.allocator, "127.0.0.1", target_port, upstream_path) catch |err| {
            std.log.warn("[GATEWAY] Error closing target {s} on backend 127.0.0.1:{d}: {any}", .{ id, target_port, err });
            res.status = 502;
            res.body = "Target browser not responding";
            return;
        };
        defer upstream_resp.deinit();

        res.status = @intCast(upstream_resp.status_code);
        res.content_type = .TEXT;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, upstream_resp.body);
    }

    fn handleJsonProtocol(self: *StatusServer, _: *httpz.Request, res: *httpz.Response) !void {
        const target_port = self.selectBrowser(null) orelse {
            res.status = 503;
            res.body = "No browsers available";
            return;
        };

        var upstream_resp = http.get(self.allocator, "127.0.0.1", target_port, "/json/protocol") catch |err| {
            std.log.warn("[GATEWAY] Error querying protocol backend 127.0.0.1:{d}: {any}", .{ target_port, err });
            res.status = 502;
            res.body = "Target browser not responding";
            return;
        };
        defer upstream_resp.deinit();

        res.status = 200;
        res.content_type = .JSON;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, upstream_resp.body);
    }

    fn rewriteWebSocketUrls(allocator: std.mem.Allocator, body: []const u8, target_port: u16, public_host: []const u8) ![]const u8 {
        var modified = std.ArrayList(u8).empty;
        defer modified.deinit(allocator);

        var pattern1_buf: [64]u8 = undefined;
        const pat1 = try std.fmt.bufPrint(&pattern1_buf, "ws://127.0.0.1:{d}/", .{target_port});

        var pattern2_buf: [64]u8 = undefined;
        const pat2 = try std.fmt.bufPrint(&pattern2_buf, "ws://localhost:{d}/", .{target_port});

        var repl_buf: [128]u8 = undefined;
        const repl = try std.fmt.bufPrint(&repl_buf, "ws://{s}/", .{public_host});

        var pos: usize = 0;
        while (pos < body.len) {
            const m1 = std.mem.indexOfPos(u8, body, pos, pat1);
            const m2 = std.mem.indexOfPos(u8, body, pos, pat2);

            var next_match: ?usize = null;
            var pat_len: usize = 0;

            if (m1) |idx1| {
                if (m2) |idx2| {
                    if (idx1 <= idx2) {
                        next_match = idx1;
                        pat_len = pat1.len;
                    } else {
                        next_match = idx2;
                        pat_len = pat2.len;
                    }
                } else {
                    next_match = idx1;
                    pat_len = pat1.len;
                }
            } else if (m2) |idx2| {
                next_match = idx2;
                pat_len = pat2.len;
            }

            if (next_match) |match_idx| {
                try modified.appendSlice(allocator, body[pos..match_idx]);
                try modified.appendSlice(allocator, repl);
                pos = match_idx + pat_len;
            } else {
                try modified.appendSlice(allocator, body[pos..]);
                break;
            }
        }

        return try allocator.dupe(u8, modified.items);
    }

    pub const win_ws2 = net_util.win_ws2;
    pub const setBlocking = net_util.setBlocking;
    pub const closeSocket = net_util.closeSocket;

    const WsPumpContext = struct {
        reaper_service: *reaper.ReaperService,
        target_port: u16,
        client_fd: std.posix.fd_t,
        target_fd: std.posix.fd_t,
        id_buf: [128]u8 = @splat(0),
        id_len: usize = 0,
        path_buf: [256]u8 = @splat(0),
        path_len: usize = 0,
    };

    fn runWsPump(ctx: WsPumpContext) void {
        defer closeSocket(ctx.client_fd);
        defer closeSocket(ctx.target_fd);

        ctx.reaper_service.beginWebSocket(ctx.target_port);
        defer ctx.reaper_service.endWebSocket(ctx.target_port);

        const upstream_thread = std.Thread.spawn(.{}, bridge.pipeDirect, .{ ctx.client_fd, ctx.target_fd }) catch |err| {
            std.log.warn("[GATEWAY-WS] Failed to spawn upstream pipe worker: {any}", .{err});
            return;
        };
        bridge.pipeDirect(ctx.target_fd, ctx.client_fd);
        upstream_thread.join();
        std.log.info("[GATEWAY-WS] WS connection ended cleanly for id='{s}', url='{s}'", .{
            ctx.id_buf[0..ctx.id_len],
            ctx.path_buf[0..ctx.path_len],
        });
    }

    fn handleWebSocket(self: *StatusServer, req: *httpz.Request, res: *httpz.Response) !void {
        const id = req.param("id") orelse {
            res.status = 400;
            res.body = "Missing target id";
            return;
        };

        const target_port = self.guid_map.get(id) orelse (if (self.cfg.browsers.len > 0) self.cfg.browsers[0].target_port else 0);
        if (target_port == 0) {
            res.status = 404;
            res.body = "Target browser session not found";
            return;
        }
        std.log.info("[GATEWAY-WS] Connecting WS for id='{s}', url='{s}', routing to upstream port {d}", .{ id, req.url.path, target_port });

        self.recordUsage(target_port);

        // Connect to upstream target browser before disowning HTTP response socket
        const target_fd = net_util.connectTcp(.{ 127, 0, 0, 1 }, target_port) catch |err| {
            std.log.warn("[GATEWAY-WS] Failed to connect upstream 127.0.0.1:{d}: {any}", .{ target_port, err });
            res.status = 502;
            res.body = "Target browser not responding";
            return;
        };
        var handed_off = false;
        defer if (!handed_off) closeSocket(target_fd);

        try res.conn.blockingMode();
        try res.disown();
        const client_fd = res.conn.stream.socket.handle;
        defer if (!handed_off) closeSocket(client_fd);

        setBlocking(client_fd);
        net_util.setSocketTimeouts(client_fd, 0);

        const ua = req.header("user-agent") orelse "";
        var is_browser_manager = std.mem.startsWith(u8, ua, "Playwright") or
            std.mem.startsWith(u8, ua, "Puppeteer");
        if (req.query() catch null) |query| {
            if (query.get("target")) |t| {
                if (std.mem.eql(u8, t, "browser")) is_browser_manager = true;
                if (std.mem.eql(u8, t, "page")) is_browser_manager = false;
            }
        }

        var upstream_path_buf: [256]u8 = undefined;
        var upstream_path: []const u8 = req.url.path;

        if (!is_browser_manager and std.mem.startsWith(u8, req.url.path, "/devtools/browser/")) {
            if (http.get(self.allocator, "127.0.0.1", target_port, "/json/list") catch null) |lr| {
                var lr_copy = lr;
                defer lr_copy.deinit();
                if (lr_copy.status_code == 200) {
                    if (self.indexPageTargetsFromList(lr_copy.body, target_port)) |pid| {
                        defer self.allocator.free(pid);
                        upstream_path = try std.fmt.bufPrint(&upstream_path_buf, "/devtools/page/{s}", .{pid});
                        std.log.info("[GATEWAY-WS] Transparently auto-routing browser WebSocket to active page target '{s}'", .{pid});
                    }
                }
            }
        }

        var req_buf: [1024]u8 = undefined;
        const key = req.header("sec-websocket-key") orelse "dGhlIHNhbXBsZSBub25jZQ==";
        const ver = req.header("sec-websocket-version") orelse "13";
        const upstream_req = try std.fmt.bufPrint(
            &req_buf,
            "GET {s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {s}\r\nSec-WebSocket-Version: {s}\r\n\r\n",
            .{ upstream_path, target_port, key, ver },
        );

        if (!net_util.sendSocket(target_fd, upstream_req)) {
            std.log.warn("[GATEWAY-WS] Failed sending upgrade request to upstream", .{});
            return;
        }

        var resp_buf: [4096]u8 = undefined;
        const resp_n = net_util.recvSocket(target_fd, &resp_buf);
        if (resp_n <= 0) {
            std.log.warn("[GATEWAY-WS] Upstream browser closed connection during handshake", .{});
            return;
        }

        if (!net_util.sendSocket(client_fd, resp_buf[0..@intCast(resp_n)])) {
            std.log.warn("[GATEWAY-WS] Failed forwarding 101 handshake response to client", .{});
            return;
        }

        var pump_ctx = WsPumpContext{
            .reaper_service = self.reaper_service,
            .target_port = target_port,
            .client_fd = client_fd,
            .target_fd = target_fd,
        };
        const id_copy_len = @min(id.len, pump_ctx.id_buf.len);
        @memcpy(pump_ctx.id_buf[0..id_copy_len], id[0..id_copy_len]);
        pump_ctx.id_len = id_copy_len;
        const path_copy_len = @min(req.url.path.len, pump_ctx.path_buf.len);
        @memcpy(pump_ctx.path_buf[0..path_copy_len], req.url.path[0..path_copy_len]);
        pump_ctx.path_len = path_copy_len;

        handed_off = true;
        if (std.Thread.spawn(.{}, runWsPump, .{pump_ctx})) |pump_thread| {
            pump_thread.detach();
        } else |err| {
            std.log.warn("[GATEWAY-WS] Failed to spawn detached WS pump thread ({any}); running inline", .{err});
            runWsPump(pump_ctx);
        }
    }

    fn sendJsonStatus(self: *StatusServer, res: *httpz.Response) !void {
        const uptime = time.getTimestamp() - self.start_time;

        var json_buf = std.ArrayList(u8).empty;
        defer json_buf.deinit(self.allocator);

        self.reaper_service.mutex.lock();
        defer self.reaper_service.mutex.unlock();

        try json_buf.print(self.allocator,
            \\{{
            \\  "service": "cdp-sup",
            \\  "status": "ok",
            \\  "uptime_seconds": {d},
            \\  "lan_ip": "{s}",
            \\  "gateway_port": {d},
            \\  "browsers_count": {d},
            \\  "browsers": [
        , .{ uptime, self.cfg.lan_ip, self.cfg.status_port, self.reaper_service.statuses.len });

        for (self.reaper_service.statuses, 0..) |*st, i| {
            const comma = if (i + 1 < self.reaper_service.statuses.len) "," else "";
            const in_cooldown = if (self.watchdog_service) |wd| wd.isBrowserInCooldown(st.target_port) else false;
            try json_buf.print(self.allocator,
                \\    {{
                \\      "name": "{s}",
                \\      "listen_port": {d},
                \\      "target_port": {d},
                \\      "healthy": {},
                \\      "in_cooldown": {},
                \\      "tab_count": {d},
                \\      "active_ws_count": {d},
                \\      "challenge_detected": {},
                \\      "product": "{s}",
                \\      "user_agent": "{s}"
                \\    }}{s}
            , .{
                st.name,
                st.listen_port,
                st.target_port,
                st.is_healthy,
                in_cooldown,
                st.tab_count,
                st.active_ws_count.load(.acquire),
                st.challenge_detected,
                st.getProduct(),
                st.getUserAgent(),
                comma,
            });
        }

        try json_buf.appendSlice(self.allocator, "\n  ]\n}\n");

        res.status = 200;
        res.content_type = .JSON;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, json_buf.items);
    }

    fn handleStatus(self: *StatusServer, _: *httpz.Request, res: *httpz.Response) !void {
        try self.sendJsonStatus(res);
    }

    fn handleRotate(self: *StatusServer, req: *httpz.Request, res: *httpz.Response) !void {
        const query = req.query() catch null;
        const target_name = if (query) |q| q.get("browser") else null;
        const cooldown_str = if (query) |q| q.get("cooldown") else null;
        const cooldown_seconds: u32 = if (cooldown_str) |s| std.fmt.parseInt(u32, s, 10) catch self.cfg.watchdog.cooldown_seconds else self.cfg.watchdog.cooldown_seconds;
        const restart_str = if (query) |q| q.get("restart") else null;
        const should_restart = restart_str != null and std.mem.eql(u8, restart_str.?, "true");

        var rotated_name: []const u8 = "";
        var rotated_port: u16 = 0;
        var rotated_idx: ?usize = null;

        if (target_name) |tn| {
            for (self.cfg.browsers, 0..) |b, i| {
                if (std.mem.eql(u8, b.name, tn)) {
                    rotated_name = b.name;
                    rotated_port = b.target_port;
                    rotated_idx = i;
                    break;
                }
            }
        } else {
            var max_active: i64 = -1;
            self.reaper_service.mutex.lock();
            for (self.reaper_service.statuses, 0..) |*st, i| {
                if (st.last_active_time > max_active) {
                    max_active = st.last_active_time;
                    rotated_name = st.name;
                    rotated_port = st.target_port;
                    rotated_idx = i;
                }
            }
            self.reaper_service.mutex.unlock();

            if (rotated_port == 0 and self.cfg.browsers.len > 0) {
                rotated_name = self.cfg.browsers[0].name;
                rotated_port = self.cfg.browsers[0].target_port;
                rotated_idx = 0;
            }
        }

        if (rotated_port == 0) {
            res.status = 404;
            res.content_type = .JSON;
            res.body = "{\"status\":\"error\",\"message\":\"No browser available to rotate\"}";
            return;
        }

        if (self.watchdog_service) |wd| {
            wd.setBrowserCooldown(rotated_port, cooldown_seconds);
        }

        if (rotated_idx) |idx| {
            const b = self.cfg.browsers[idx];
            if (should_restart) {
                _ = launcher.stopBrowser(self.allocator, b);
                self.reaper_service.markStopped(idx);
                self.guid_map.prunePort(b.target_port, self.allocator);
            }
        }

        const next_port = self.selectBrowser(null);
        var next_name: ?[]const u8 = null;
        if (next_port) |np| {
            for (self.cfg.browsers) |b| {
                if (b.target_port == np) {
                    next_name = b.name;
                    break;
                }
            }
        }

        var json_buf = std.ArrayList(u8).empty;
        defer json_buf.deinit(self.allocator);

        if (next_name) |nn| {
            try json_buf.print(self.allocator,
                \\{{
                \\  "status": "rotated",
                \\  "rotated_browser": "{s}",
                \\  "cooldown_seconds": {d},
                \\  "next_browser": "{s}",
                \\  "next_port": {d},
                \\  "gateway_port": {d}
                \\}}
            , .{ rotated_name, cooldown_seconds, nn, next_port.?, self.cfg.status_port });
        } else {
            try json_buf.print(self.allocator,
                \\{{
                \\  "status": "warning",
                \\  "rotated_browser": "{s}",
                \\  "cooldown_seconds": {d},
                \\  "next_browser": null,
                \\  "message": "All other browsers are offline or cooling down"
                \\}}
            , .{ rotated_name, cooldown_seconds });
        }

        std.log.info("[GATEWAY] Rotated browser '{s}' (cooldown: {d}s). Next active engine: {s}", .{
            rotated_name,
            cooldown_seconds,
            if (next_name) |n| n else "none",
        });

        res.status = 200;
        res.content_type = .JSON;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, json_buf.items);
    }

    fn handleCull(self: *StatusServer, req: *httpz.Request, res: *httpz.Response) !void {
        const query = req.query() catch null;
        const target_browser = if (query) |q| q.get("browser") else null;
        const force_str = if (query) |q| q.get("force") else null;
        const force = force_str != null and std.mem.eql(u8, force_str.?, "true");
        const idle_seconds_str = if (query) |q| q.get("idle_seconds") else null;
        const idle_threshold: i64 = if (idle_seconds_str) |s| std.fmt.parseInt(i64, s, 10) catch 0 else 0;

        const now = time.getTimestamp();
        var culled_count: usize = 0;

        var json_buf = std.ArrayList(u8).empty;
        defer json_buf.deinit(self.allocator);

        try json_buf.print(self.allocator,
            \\{{
            \\  "status": "ok",
            \\  "culled": [
        , .{});

        var first = true;
        for (self.cfg.browsers, 0..) |b, i| {
            if (target_browser) |tb| {
                if (!std.mem.eql(u8, b.name, tb)) continue;
            }

            self.reaper_service.mutex.lock();
            const st = &self.reaper_service.statuses[i];
            const st_healthy = st.is_healthy;
            const st_tabs = st.tab_count;
            const st_non_blank = st.non_blank_tab_count;
            const st_ws = st.active_ws_count.load(.acquire);
            const st_last_active = st.last_active_time;
            self.reaper_service.mutex.unlock();

            const is_running = st_healthy or launcher.isBrowserHealthy(self.allocator, b.target_host, b.target_port);
            if (!is_running) continue;

            if (!force and (st_tabs > 1 or st_non_blank > 0 or st_ws > 0)) continue;

            if (idle_threshold > 0 and st_last_active > 0 and (now - st_last_active < idle_threshold)) {
                continue;
            }

            if (launcher.stopBrowser(self.allocator, b)) {
                self.reaper_service.markStopped(i);
                self.guid_map.prunePort(b.target_port, self.allocator);
                if (self.watchdog_service) |wd| {
                    wd.setBrowserDesired(b.target_port, false);
                }
                culled_count += 1;

                if (!first) try json_buf.append(self.allocator, ',');
                first = false;
                try json_buf.print(self.allocator, "\"{s}\"", .{b.name});
            }
        }

        try json_buf.print(self.allocator,
            \\],
            \\  "culled_count": {d}
            \\}}
        , .{culled_count});

        res.status = 200;
        res.content_type = .JSON;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, json_buf.items);
    }
};
