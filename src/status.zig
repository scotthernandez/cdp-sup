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

fn isSafeHeaderValue(val: []const u8) bool {
    if (val.len == 0 or val.len > 512) return false;
    for (val) |c| {
        if (c == '\r' or c == '\n' or c == 0) return false;
    }
    return true;
}

fn isSafePathValue(val: []const u8) bool {
    if (val.len == 0 or val.len > 512) return false;
    for (val) |c| {
        if (c == '\r' or c == '\n' or c == 0 or c == ' ' or c == '\t') return false;
    }
    return true;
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

    pub fn remove(self: *GuidMap, guid: []const u8, allocator: std.mem.Allocator) void {
        if (guid.len == 0) return;
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.map.fetchRemove(guid)) |kv| {
            allocator.free(kv.key);
        }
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
    http_server_ptr: ?*anyopaque = null,
    http_stop_fn: ?*const fn (ptr: *anyopaque, allocator: std.mem.Allocator, thrd: ?std.Thread) void = null,
    listen_thread: ?std.Thread = null,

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

    pub fn stop(self: *StatusServer) void {
        self.running.store(false, .release);
        if (self.http_server_ptr) |ptr| {
            const stop_fn = self.http_stop_fn.?;
            const thrd = self.listen_thread;
            self.http_server_ptr = null;
            self.http_stop_fn = null;
            self.listen_thread = null;
            stop_fn(ptr, self.allocator, thrd);
        }
    }

    pub fn deinit(self: *StatusServer) void {
        self.stop();
        self.guid_map.deinit(self.allocator);
    }

    pub fn start(self: *StatusServer) !void {
        const port = self.cfg.status_port;

        var addr: httpz.Config.Address = undefined;
        if (std.mem.eql(u8, self.cfg.bind_address, "0.0.0.0")) {
            addr = .all(port);
        } else if (std.mem.eql(u8, self.cfg.bind_address, "127.0.0.1")) {
            addr = .localhost(port);
        } else {
            const ip = std.Io.net.IpAddress.parse(self.cfg.bind_address, port) catch |err| {
                std.log.err("[GATEWAY] Failed to parse bind address {s}:{d}: {any}", .{ self.cfg.bind_address, port, err });
                return err;
            };
            addr = .{ .ip = ip };
        }

        const Srv = httpz.Server(*StatusServer);
        const StopHelper = struct {
            fn destroy(ptr: *anyopaque, alloc: std.mem.Allocator, thrd_opt: ?std.Thread) void {
                const s: *Srv = @ptrCast(@alignCast(ptr));
                s.stop();
                if (thrd_opt) |t| t.join();
                s.deinit();
                alloc.destroy(s);
            }
        };

        const srv = try self.allocator.create(Srv);
        errdefer self.allocator.destroy(srv);

        srv.* = try Srv.init(main.io, self.allocator, .{
            .address = addr,
            .request = .{
                .max_form_count = 10,
            },
        }, self);
        errdefer srv.deinit();

        var router = try srv.router(.{});
        router.get("/health", handleHealth, .{});
        router.get("/status", handleStatus, .{});
        router.get("/", handleStatus, .{});
        router.post("/rotate", handleRotate, .{});
        router.get("/rotate", handleRotate, .{});
        router.post("/cull", handleCull, .{});
        router.get("/cull", handleCull, .{});
        router.post("/sleep", handleCull, .{});
        router.get("/sleep", handleCull, .{});
        router.post("/resolve", handleResolve, .{});
        router.get("/resolve", handleResolve, .{});
        router.post("/challenge", handleChallengeReport, .{});
        router.get("/challenge", handleChallengeReport, .{});
        router.get("/metrics", handleMetrics, .{});
        router.get("/json/version", handleJsonVersion, .{});
        router.get("/json", handleJsonList, .{});
        router.get("/json/list", handleJsonList, .{});
        router.get("/json/new", handleJsonNew, .{});
        router.put("/json/new", handleJsonNew, .{});
        router.post("/json/new", handleJsonNew, .{});
        router.get("/json/activate/:id", handleJsonActivate, .{});
        router.put("/json/activate/:id", handleJsonActivate, .{});
        router.get("/json/close/:id", handleJsonClose, .{});
        router.post("/json/close/:id", handleJsonClose, .{});
        router.put("/json/close/:id", handleJsonClose, .{});
        router.get("/json/protocol", handleJsonProtocol, .{});
        router.get("/devtools/browser/:id", handleWebSocket, .{});
        router.get("/devtools/page/:id", handleWebSocket, .{});

        const thrd = try srv.listenInNewThread();
        self.http_server_ptr = srv;
        self.http_stop_fn = &StopHelper.destroy;
        self.listen_thread = thrd;

        std.log.info("[GATEWAY] Unified Gateway & Management active on http://{s}:{d} (via httpz)", .{ self.cfg.bind_address, port });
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

    /// A browser is routable only if it is reachable AND not flagged unmanaged by the reaper
    /// (i.e. lacks a cdp-sup.pid anchor). Routing to unmanaged browsers leaks tabs because
    /// the reaper refuses to touch them.
    fn isRoutable(self: *StatusServer, port: u16) bool {
        var unmanaged = false;
        self.reaper_service.mutex.lock();
        for (self.reaper_service.statuses) |*st| {
            if (st.target_port == port) {
                unmanaged = st.is_unmanaged;
                break;
            }
        }
        self.reaper_service.mutex.unlock();
        if (unmanaged) {
            std.log.warn("[GATEWAY] Refusing to route to unmanaged browser on port {d} (no cdp-sup.pid anchor)", .{port});
            return false;
        }
        return launcher.isBrowserHealthy(self.allocator, "127.0.0.1", port);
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
            if (!in_cooldown and self.isRoutable(port)) {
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
                        if (self.isRoutable(port)) {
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
                if (!f_in_cooldown and self.isRoutable(f_port)) {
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
            if (self.isRoutable(p)) {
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
                if (self.isRoutable(b.target_port)) {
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

    fn extractDomainHint(req: *httpz.Request) ?[]const u8 {
        if (req.query() catch null) |query| {
            return query.get("domain") orelse query.get("session");
        }
        return null;
    }

    pub fn buildUpstreamNewTabPath(raw_url: []const u8, buf: []u8) []const u8 {
        const q_idx = std.mem.indexOfScalar(u8, raw_url, '?') orelse return "/json/new";
        const query = raw_url[q_idx + 1 ..];
        if (query.len == 0) return "/json/new";

        const is_gateway_query = std.mem.startsWith(u8, query, "domain=") or
            std.mem.startsWith(u8, query, "session=") or
            std.mem.startsWith(u8, query, "url=");

        if (!is_gateway_query) {
            return std.fmt.bufPrint(buf, "/json/new?{s}", .{query}) catch "/json/new";
        }

        var parts = std.mem.splitScalar(u8, query, '&');
        while (parts.next()) |part| {
            if (std.mem.startsWith(u8, part, "url=")) {
                const target_url = part[4..];
                if (target_url.len > 0 and isSafePathValue(target_url)) {
                    return std.fmt.bufPrint(buf, "/json/new?{s}", .{target_url}) catch "/json/new";
                }
            }
        }
        return "/json/new";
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
            if (t.id.len > 0) {
                self.guid_map.put(t.id, target_port, self.allocator) catch {};
                if (first_page_id == null and std.mem.eql(u8, t.type, "page")) {
                    first_page_id = self.allocator.dupe(u8, t.id) catch null;
                }
            }
        }
        return first_page_id;
    }

    fn resolveTargetPort(self: *StatusServer, id: []const u8, is_browser_guid: bool) ?u16 {
        if (id.len == 0) return null;
        if (self.guid_map.get(id)) |p| return p;

        // Cache miss: lazily scan healthy enabled backends so targets created
        // after failover or directly over browser CDP still route to their owner.
        for (self.cfg.browsers) |b| {
            if (!b.enabled) continue;
            if (is_browser_guid) {
                if (http.get(self.allocator, "127.0.0.1", b.target_port, "/json/version") catch null) |vr| {
                    var vr_copy = vr;
                    defer vr_copy.deinit();
                    if (vr_copy.status_code == 200) {
                        if (std.json.parseFromSlice(VersionPayload, self.allocator, vr_copy.body, .{
                            .ignore_unknown_fields = true,
                            .allocate = .alloc_always,
                        }) catch null) |vp| {
                            defer vp.deinit();
                            if (extractGuidFromWsUrl(vp.value.webSocketDebuggerUrl, "/devtools/browser/")) |guid| {
                                self.guid_map.put(guid, b.target_port, self.allocator) catch {};
                                if (std.mem.eql(u8, guid, id)) {
                                    return b.target_port;
                                }
                            }
                        }
                    }
                }
            } else {
                if (http.get(self.allocator, "127.0.0.1", b.target_port, "/json/list") catch null) |lr| {
                    var lr_copy = lr;
                    defer lr_copy.deinit();
                    if (lr_copy.status_code == 200) {
                        if (self.indexPageTargetsFromList(lr_copy.body, b.target_port)) |pid| {
                            self.allocator.free(pid);
                        }
                        if (self.guid_map.get(id)) |found_port| {
                            return found_port;
                        }
                    }
                }
            }
        }

        return null;
    }

    fn handleJsonVersion(self: *StatusServer, req: *httpz.Request, res: *httpz.Response) !void {
        std.log.info("[GATEWAY-HTTP] GET {s} (host: {?s})", .{ req.url.raw, req.header("host") });
        const domain_hint = extractDomainHint(req);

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

        // Spec-compliant default: always return the browser-level multiplexer target
        // (/devtools/browser/<guid>) unless ?target=page is explicitly requested.
        var want_page_target = false;
        if (req.query() catch null) |query| {
            if (query.get("target")) |t| {
                if (std.mem.eql(u8, t, "page")) want_page_target = true;
            }
        }

        var owned_page_id: ?[]u8 = null;
        defer if (owned_page_id) |pid| self.allocator.free(pid);

        if (want_page_target) {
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
        const domain_hint = extractDomainHint(req);
        const target_port = self.selectBrowser(domain_hint) orelse {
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

        if (upstream_resp.status_code != 200) {
            res.status = 502;
            res.content_type = .TEXT;
            res.body = "Target browser returned non-200";
            return;
        }

        if (self.indexPageTargetsFromList(upstream_resp.body, target_port)) |pid| {
            self.allocator.free(pid);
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
        const domain_hint = extractDomainHint(req);
        const target_port = self.selectBrowser(domain_hint) orelse {
            res.status = 503;
            res.content_type = .TEXT;
            res.body = "No browsers available";
            return;
        };

        var path_buf: [1024]u8 = undefined;
        const full_path = buildUpstreamNewTabPath(req.url.raw, &path_buf);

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
        res.content_type = if (upstream_resp.status_code == 200) .JSON else .TEXT;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, modified);
    }

    fn handleJsonActivate(self: *StatusServer, req: *httpz.Request, res: *httpz.Response) !void {
        const id = req.param("id") orelse {
            res.status = 400;
            res.body = "Missing target id";
            return;
        };
        const target_port = self.resolveTargetPort(id, false) orelse {
            res.status = 404;
            res.content_type = .TEXT;
            res.body = "Target browser session not found";
            return;
        };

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
        const target_port = self.resolveTargetPort(id, false) orelse {
            res.status = 404;
            res.content_type = .TEXT;
            res.body = "Target browser session not found";
            return;
        };

        var path_buf: [256]u8 = undefined;
        const upstream_path = try std.fmt.bufPrint(&path_buf, "/json/close/{s}", .{id});
        var upstream_resp = http.get(self.allocator, "127.0.0.1", target_port, upstream_path) catch |err| {
            std.log.warn("[GATEWAY] Error closing target {s} on backend 127.0.0.1:{d}: {any}", .{ id, target_port, err });
            res.status = 502;
            res.body = "Target browser not responding";
            return;
        };
        defer upstream_resp.deinit();

        if (upstream_resp.status_code == 200) {
            self.guid_map.remove(id, self.allocator);
        }

        res.status = @intCast(upstream_resp.status_code);
        res.content_type = .TEXT;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, upstream_resp.body);
    }

    fn handleJsonProtocol(self: *StatusServer, req: *httpz.Request, res: *httpz.Response) !void {
        const domain_hint = extractDomainHint(req);
        const target_port = self.selectBrowser(domain_hint) orelse {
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

        if (upstream_resp.status_code != 200) {
            res.status = 502;
            res.content_type = .TEXT;
            res.body = "Target browser returned non-200";
            return;
        }

        res.status = 200;
        res.content_type = .JSON;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, upstream_resp.body);
    }

    pub fn rewriteWebSocketUrls(allocator: std.mem.Allocator, body: []const u8, target_port: u16, public_host: []const u8) ![]const u8 {
        var modified = std.ArrayList(u8).empty;
        defer modified.deinit(allocator);

        var p_buf1: [64]u8 = undefined;
        const pat_ws1 = try std.fmt.bufPrint(&p_buf1, "ws://127.0.0.1:{d}/", .{target_port});
        var p_buf2: [64]u8 = undefined;
        const pat_ws2 = try std.fmt.bufPrint(&p_buf2, "ws://localhost:{d}/", .{target_port});
        var p_buf3: [64]u8 = undefined;
        const pat_eq1 = try std.fmt.bufPrint(&p_buf3, "ws=127.0.0.1:{d}/", .{target_port});
        var p_buf4: [64]u8 = undefined;
        const pat_eq2 = try std.fmt.bufPrint(&p_buf4, "ws=localhost:{d}/", .{target_port});

        var repl_ws_buf: [144]u8 = undefined;
        const repl_ws = try std.fmt.bufPrint(&repl_ws_buf, "ws://{s}/", .{public_host});
        var repl_eq_buf: [144]u8 = undefined;
        const repl_eq = try std.fmt.bufPrint(&repl_eq_buf, "ws={s}/", .{public_host});

        const patterns = [_]struct { pat: []const u8, repl: []const u8 }{
            .{ .pat = pat_ws1, .repl = repl_ws },
            .{ .pat = pat_ws2, .repl = repl_ws },
            .{ .pat = pat_eq1, .repl = repl_eq },
            .{ .pat = pat_eq2, .repl = repl_eq },
        };

        var pos: usize = 0;
        while (pos < body.len) {
            var next_match: ?usize = null;
            var best_pat_len: usize = 0;
            var best_repl: []const u8 = "";

            for (patterns) |entry| {
                if (std.mem.indexOfPos(u8, body, pos, entry.pat)) |idx| {
                    if (next_match == null or idx < next_match.?) {
                        next_match = idx;
                        best_pat_len = entry.pat.len;
                        best_repl = entry.repl;
                    }
                }
            }

            if (next_match) |match_idx| {
                try modified.appendSlice(allocator, body[pos..match_idx]);
                try modified.appendSlice(allocator, best_repl);
                pos = match_idx + best_pat_len;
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
        allocator: std.mem.Allocator,
        reaper_service: *reaper.ReaperService,
        guid_map: *GuidMap,
        target_port: u16,
        client_fd: std.posix.fd_t,
        target_fd: std.posix.fd_t,
        ephemeral_close_on_exit: bool = false,
        id_buf: [128]u8 = @splat(0),
        id_len: usize = 0,
        path_buf: [256]u8 = @splat(0),
        path_len: usize = 0,
    };

    fn closeUpstreamPage(allocator: std.mem.Allocator, guid_map: *GuidMap, port: u16, page_id: []const u8) void {
        if (page_id.len == 0) return;
        var close_path_buf: [256]u8 = undefined;
        if (std.fmt.bufPrint(&close_path_buf, "/json/close/{s}", .{page_id}) catch null) |close_path| {
            if (http.get(allocator, "127.0.0.1", port, close_path) catch null) |cr| {
                var cr_mut = cr;
                cr_mut.deinit();
            } else {
                std.log.warn("[GATEWAY-WS] Failed closing ephemeral page target '{s}' on port {d}", .{ page_id, port });
            }
        }
        guid_map.remove(page_id, allocator);
    }

    fn runWsPump(ctx: WsPumpContext) void {
        ctx.reaper_service.beginWebSocket(ctx.target_port);
        defer ctx.reaper_service.endWebSocket(ctx.target_port);
        defer if (ctx.ephemeral_close_on_exit and ctx.id_len > 0) {
            closeUpstreamPage(ctx.allocator, ctx.guid_map, ctx.target_port, ctx.id_buf[0..ctx.id_len]);
        };

        {
            defer closeSocket(ctx.client_fd);
            defer closeSocket(ctx.target_fd);

            const upstream_thread = std.Thread.spawn(.{}, bridge.pipeDirect, .{ ctx.client_fd, ctx.target_fd }) catch |err| {
                std.log.warn("[GATEWAY-WS] Failed to spawn upstream pipe worker: {any}", .{err});
                return;
            };
            bridge.pipeDirect(ctx.target_fd, ctx.client_fd);
            upstream_thread.join();
        }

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

        const is_ephemeral_req = std.mem.eql(u8, req.url.path, "/devtools/page/new");
        var owned_ephemeral_id: ?[]u8 = null;
        defer if (owned_ephemeral_id) |eid| self.allocator.free(eid);

        var ephemeral_close_on_exit = false;
        var target_port: u16 = 0;
        var target_id: []const u8 = id;
        var upstream_path_buf: [256]u8 = undefined;
        var upstream_path: []const u8 = req.url.path;

        if (is_ephemeral_req) {
            var domain_hint: ?[]const u8 = null;
            var keep_open = false;
            var initial_url: ?[]const u8 = null;

            if (req.query() catch null) |query| {
                domain_hint = query.get("domain") orelse query.get("session");
                if (query.get("keep")) |k| {
                    if (std.mem.eql(u8, k, "1") or std.mem.eql(u8, k, "true")) keep_open = true;
                }
                if (query.get("ephemeral")) |eph| {
                    if (std.mem.eql(u8, eph, "0") or std.mem.eql(u8, eph, "false")) keep_open = true;
                }
                if (query.get("url")) |u| {
                    if (isSafePathValue(u)) {
                        initial_url = u;
                    }
                }
            }

            target_port = self.selectBrowser(domain_hint) orelse {
                res.status = 503;
                res.content_type = .TEXT;
                res.body = "No browsers available";
                return;
            };

            var new_path_buf: [600]u8 = undefined;
            const new_tab_path = if (initial_url) |u|
                std.fmt.bufPrint(&new_path_buf, "/json/new?{s}", .{u}) catch "/json/new?about:blank"
            else
                "/json/new?about:blank";

            var nr = http.request(self.allocator, "127.0.0.1", target_port, .PUT, new_tab_path) catch |err| {
                std.log.warn("[GATEWAY-WS] Failed creating ephemeral tab on 127.0.0.1:{d}: {any}", .{ target_port, err });
                res.status = 502;
                res.content_type = .TEXT;
                res.body = "Failed to open new page target";
                return;
            };
            defer nr.deinit();

            if (nr.status_code != 200) {
                res.status = 502;
                res.content_type = .TEXT;
                res.body = "Upstream browser failed to create page target";
                return;
            }

            const np = std.json.parseFromSlice(NewTargetPayload, self.allocator, nr.body, .{
                .ignore_unknown_fields = true,
                .allocate = .alloc_always,
            }) catch {
                res.status = 502;
                res.content_type = .TEXT;
                res.body = "Invalid response from /json/new";
                return;
            };
            defer np.deinit();

            const page_id = if (np.value.id.len > 0)
                np.value.id
            else
                extractGuidFromWsUrl(np.value.webSocketDebuggerUrl, "/devtools/page/") orelse "";

            if (page_id.len == 0) {
                res.status = 502;
                res.content_type = .TEXT;
                res.body = "Missing target id from /json/new";
                return;
            }

            try self.guid_map.put(page_id, target_port, self.allocator);
            owned_ephemeral_id = try self.allocator.dupe(u8, page_id);
            target_id = owned_ephemeral_id.?;
            ephemeral_close_on_exit = !keep_open;
            upstream_path = try std.fmt.bufPrint(&upstream_path_buf, "/devtools/page/{s}", .{target_id});
            std.log.info("[GATEWAY-WS] Allocated ephemeral page '{s}' on port {d} (auto_close={})", .{
                target_id,
                target_port,
                ephemeral_close_on_exit,
            });
        } else {
            const is_browser_path = std.mem.startsWith(u8, req.url.path, "/devtools/browser/");
            target_port = self.resolveTargetPort(id, is_browser_path) orelse {
                res.status = 404;
                res.content_type = .TEXT;
                res.body = "Target browser session not found";
                return;
            };
            std.log.info("[GATEWAY-WS] Connecting WS for id='{s}', url='{s}', routing to upstream port {d}", .{ id, req.url.path, target_port });
            self.recordUsage(target_port);
        }

        var handed_off = false;
        defer if (!handed_off and ephemeral_close_on_exit) {
            closeUpstreamPage(self.allocator, &self.guid_map, target_port, target_id);
        };

        // Connect to upstream target browser before disowning HTTP response socket
        const target_fd = net_util.connectTcp(.{ 127, 0, 0, 1 }, target_port) catch |err| {
            std.log.warn("[GATEWAY-WS] Failed to connect upstream 127.0.0.1:{d}: {any}", .{ target_port, err });
            res.status = 502;
            res.content_type = .TEXT;
            res.body = "Target browser not responding";
            return;
        };
        defer if (!handed_off) closeSocket(target_fd);

        try res.conn.blockingMode();
        try res.disown();
        const client_fd = res.conn.stream.socket.handle;
        defer if (!handed_off) closeSocket(client_fd);

        setBlocking(client_fd);
        net_util.setSocketTimeouts(client_fd, 0);
        net_util.setSocketTimeouts(target_fd, 5000);

        var req_buf: [2048]u8 = undefined;
        var req_len: usize = 0;
        const key = req.header("sec-websocket-key") orelse "dGhlIHNhbXBsZSBub25jZQ==";
        const ver = req.header("sec-websocket-version") orelse "13";
        const head_slice = try std.fmt.bufPrint(
            &req_buf,
            "GET {s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {s}\r\nSec-WebSocket-Version: {s}\r\n",
            .{ upstream_path, target_port, key, ver },
        );
        req_len = head_slice.len;

        if (req.header("sec-websocket-protocol")) |proto| {
            if (isSafeHeaderValue(proto)) {
                const extra = std.fmt.bufPrint(req_buf[req_len..], "Sec-WebSocket-Protocol: {s}\r\n", .{proto}) catch "";
                req_len += extra.len;
            }
        }
        if (req.header("sec-websocket-extensions")) |ext| {
            if (isSafeHeaderValue(ext)) {
                const extra = std.fmt.bufPrint(req_buf[req_len..], "Sec-WebSocket-Extensions: {s}\r\n", .{ext}) catch "";
                req_len += extra.len;
            }
        }
        if (req_len + 2 > req_buf.len) return;
        @memcpy(req_buf[req_len .. req_len + 2], "\r\n");
        req_len += 2;

        if (!net_util.sendSocket(target_fd, req_buf[0..req_len])) {
            std.log.warn("[GATEWAY-WS] Failed sending upgrade request to upstream", .{});
            return;
        }

        var resp_buf: [8192]u8 = undefined;
        var total_n: usize = 0;
        var header_done = false;
        while (total_n < resp_buf.len) {
            const n = net_util.recvSocket(target_fd, resp_buf[total_n..]);
            if (n <= 0) break;
            total_n += @intCast(n);
            if (std.mem.indexOf(u8, resp_buf[0..total_n], "\r\n\r\n") != null) {
                header_done = true;
                break;
            }
        }

        if (total_n == 0) {
            std.log.warn("[GATEWAY-WS] Upstream browser closed connection during handshake", .{});
            return;
        }

        if (!net_util.sendSocket(client_fd, resp_buf[0..total_n])) {
            std.log.warn("[GATEWAY-WS] Failed forwarding handshake response to client", .{});
            return;
        }

        const is_switching_protocols = header_done and
            total_n >= 12 and
            std.mem.startsWith(u8, resp_buf[0..total_n], "HTTP/1.") and
            std.mem.startsWith(u8, resp_buf[9..12], "101");

        if (!is_switching_protocols) {
            std.log.warn("[GATEWAY-WS] Upstream rejected WS upgrade (url='{s}')", .{upstream_path});
            return;
        }

        net_util.setSocketTimeouts(target_fd, 0);

        var pump_ctx = WsPumpContext{
            .allocator = self.allocator,
            .reaper_service = self.reaper_service,
            .guid_map = &self.guid_map,
            .target_port = target_port,
            .client_fd = client_fd,
            .target_fd = target_fd,
            .ephemeral_close_on_exit = ephemeral_close_on_exit,
        };
        const id_copy_len = @min(target_id.len, pump_ctx.id_buf.len);
        @memcpy(pump_ctx.id_buf[0..id_copy_len], target_id[0..id_copy_len]);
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
        const now = time.getTimestamp();
        const uptime = now - self.start_time;

        var pids: [64]u32 = @splat(0);
        const max_p = @min(self.cfg.browsers.len, pids.len);
        for (self.cfg.browsers[0..max_p], 0..) |b, bi| {
            pids[bi] = launcher.getSupervisedPid(self.allocator, b);
        }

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
            const awaiting_human = now < st.human_hold_until;
            const hold_rem: i64 = if (awaiting_human) (st.human_hold_until - now) else 0;
            const pid_val: u32 = if (i < pids.len) pids[i] else 0;
            const spawns = launcher.getSpawnCount(st.target_port);

            try json_buf.print(self.allocator,
                \\    {{
                \\      "name": "{s}",
                \\      "listen_port": {d},
                \\      "target_port": {d},
                \\      "pid": {d},
                \\      "healthy": {},
                \\      "in_cooldown": {},
                \\      "awaiting_human": {},
                \\      "human_hold_remaining_seconds": {d},
                \\      "tab_count": {d},
                \\      "active_ws_count": {d},
                \\      "challenge_detected": {},
                \\      "spawn_count": {d},
                \\      "cull_count": {d},
                \\      "challenge_count": {d},
                \\      "request_count": {d},
                \\      "error_count": {d},
                \\      "product": "{s}",
                \\      "user_agent": "{s}"
                \\    }}{s}
            , .{
                st.name,
                st.listen_port,
                st.target_port,
                pid_val,
                st.is_healthy,
                in_cooldown,
                awaiting_human,
                hold_rem,
                st.tab_count,
                st.active_ws_count.load(.acquire),
                st.challenge_detected,
                spawns,
                st.cull_count,
                st.challenge_count,
                st.request_count,
                st.error_count,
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

    fn handleMetrics(self: *StatusServer, _: *httpz.Request, res: *httpz.Response) !void {
        const now = time.getTimestamp();
        const uptime = now - self.start_time;

        var buf = std.ArrayList(u8).empty;
        defer buf.deinit(self.allocator);

        try buf.print(self.allocator, "cdp_sup_uptime_seconds {d}\n", .{uptime});

        self.reaper_service.mutex.lock();
        defer self.reaper_service.mutex.unlock();

        for (self.reaper_service.statuses) |*st| {
            const in_cooldown = if (self.watchdog_service) |wd| wd.isBrowserInCooldown(st.target_port) else false;
            const awaiting_human = now < st.human_hold_until;
            const spawns = launcher.getSpawnCount(st.target_port);
            const ws = st.active_ws_count.load(.acquire);
            try buf.print(self.allocator,
                \\cdp_sup_browser_healthy{{browser="{s}",port="{d}"}} {d}
                \\cdp_sup_browser_in_cooldown{{browser="{s}",port="{d}"}} {d}
                \\cdp_sup_browser_awaiting_human{{browser="{s}",port="{d}"}} {d}
                \\cdp_sup_browser_tabs{{browser="{s}",port="{d}"}} {d}
                \\cdp_sup_browser_active_ws{{browser="{s}",port="{d}"}} {d}
                \\cdp_sup_browser_spawns_total{{browser="{s}",port="{d}"}} {d}
                \\cdp_sup_browser_culls_total{{browser="{s}",port="{d}"}} {d}
                \\cdp_sup_browser_challenges_total{{browser="{s}",port="{d}"}} {d}
                \\cdp_sup_browser_requests_total{{browser="{s}",port="{d}"}} {d}
                \\cdp_sup_browser_errors_total{{browser="{s}",port="{d}"}} {d}
                \\
            , .{
                st.name, st.target_port, @as(u8, if (st.is_healthy) 1 else 0),
                st.name, st.target_port, @as(u8, if (in_cooldown) 1 else 0),
                st.name, st.target_port, @as(u8, if (awaiting_human) 1 else 0),
                st.name, st.target_port, st.tab_count,
                st.name, st.target_port, ws,
                st.name, st.target_port, spawns,
                st.name, st.target_port, st.cull_count,
                st.name, st.target_port, st.challenge_count,
                st.name, st.target_port, st.request_count,
                st.name, st.target_port, st.error_count,
            });
        }

        res.status = 200;
        res.content_type = .TEXT;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, buf.items);
    }

    fn handleResolve(self: *StatusServer, req: *httpz.Request, res: *httpz.Response) !void {
        const query = req.query() catch null;
        const target_name = if (query) |q| q.get("browser") else null;

        const cleared = self.reaper_service.clearChallengeHold(target_name);
        var json_buf = std.ArrayList(u8).empty;
        defer json_buf.deinit(self.allocator);
        try json_buf.print(self.allocator,
            \\{{"status":"resolved","cleared_count":{d}}}
        , .{cleared});

        res.status = 200;
        res.content_type = .JSON;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, json_buf.items);
    }

    fn handleChallengeReport(self: *StatusServer, req: *httpz.Request, res: *httpz.Response) !void {
        const query = req.query() catch null;
        const target_name = if (query) |q| q.get("browser") else null;
        const tab_id = if (query) |q| (q.get("tab_id") orelse "") else "";
        const kind = if (query) |q| (q.get("challenge") orelse q.get("reason")) else null;
        const title = if (query) |q| (q.get("title") orelse (kind orelse "Challenge Reported")) else "Challenge Reported";
        const url = if (query) |q| (q.get("url") orelse "") else "";

        var chosen_idx: ?usize = null;
        if (target_name) |tn| {
            for (self.cfg.browsers, 0..) |b, i| {
                if (std.mem.eql(u8, b.name, tn)) {
                    chosen_idx = i;
                    break;
                }
            }
        } else if (self.reaper_service.statuses.len > 0) {
            var best_idx: usize = 0;
            var best_active: i64 = -1;
            self.reaper_service.mutex.lock();
            for (self.reaper_service.statuses, 0..) |*st, i| {
                if (st.is_healthy and st.last_active_time >= best_active) {
                    best_active = st.last_active_time;
                    best_idx = i;
                }
            }
            self.reaper_service.mutex.unlock();
            chosen_idx = best_idx;
        }

        const idx = chosen_idx orelse {
            res.status = 404;
            res.content_type = .JSON;
            res.body = "{\"status\":\"error\",\"message\":\"No matching browser\"}";
            return;
        };

        const action = self.reaper_service.recordChallengeEvent(idx, tab_id, title, url);
        const now = time.getTimestamp();
        self.reaper_service.mutex.lock();
        const awaiting_human = now < self.reaper_service.statuses[idx].human_hold_until;
        const b_name = self.reaper_service.statuses[idx].name;
        self.reaper_service.mutex.unlock();

        var json_buf = std.ArrayList(u8).empty;
        defer json_buf.deinit(self.allocator);
        try json_buf.print(self.allocator,
            \\{{"status":"ok","browser":"{s}","action":"{s}","awaiting_human":{}}}
        , .{ b_name, @tagName(action), awaiting_human });

        res.status = 200;
        res.content_type = .JSON;
        res.headers.add("Access-Control-Allow-Origin", "*");
        res.body = try res.arena.dupe(u8, json_buf.items);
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
            const st_human_hold = st.human_hold_until;
            self.reaper_service.mutex.unlock();

            const is_running = st_healthy or launcher.isBrowserHealthy(self.allocator, b.target_host, b.target_port);
            if (!is_running) continue;

            if (!force and (st_tabs > 1 or st_non_blank > 0 or st_ws > 0 or now < st_human_hold)) continue;

            if (idle_threshold > 0 and st_last_active > 0 and (now - st_last_active < idle_threshold)) {
                continue;
            }

            if (self.watchdog_service) |wd| wd.setBrowserDesired(b.target_port, false);
            if (launcher.stopBrowser(self.allocator, b)) {
                self.reaper_service.mutex.lock();
                self.reaper_service.statuses[i].cull_count += 1;
                self.reaper_service.mutex.unlock();
                self.reaper_service.markStopped(i);
                self.guid_map.prunePort(b.target_port, self.allocator);
                culled_count += 1;

                if (!first) try json_buf.append(self.allocator, ',');
                first = false;
                try json_buf.print(self.allocator, "\"{s}\"", .{b.name});
            } else if (self.watchdog_service) |wd| {
                wd.setBrowserDesired(b.target_port, true);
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
