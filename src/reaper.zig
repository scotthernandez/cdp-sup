const std = @import("std");
const config = @import("config.zig");
const http = @import("http.zig");
const launcher = @import("launcher.zig");
const script = @import("script.zig");
const time = @import("time.zig");
const watchdog = @import("watchdog.zig");

pub const BrowserStatus = struct {
    name: []const u8,
    listen_port: u16,
    target_port: u16,
    is_healthy: bool = false,
    tab_count: usize = 0,
    non_blank_tab_count: usize = 0,
    active_ws_count: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    last_active_time: i64 = 0,
    request_count: usize = 0,
    error_count: usize = 0,
    challenge_detected: bool = false,
    last_challenge_title: [128]u8 = @splat(0),
    browser_product: [64]u8 = @splat(0),
    user_agent: [128]u8 = @splat(0),
    discovered: bool = false,

    pub fn getProduct(self: *const BrowserStatus) []const u8 {
        const len = std.mem.indexOfScalar(u8, &self.browser_product, 0) orelse self.browser_product.len;
        return self.browser_product[0..len];
    }

    pub fn getUserAgent(self: *const BrowserStatus) []const u8 {
        const len = std.mem.indexOfScalar(u8, &self.user_agent, 0) orelse self.user_agent.len;
        return self.user_agent[0..len];
    }
};

pub const TargetItem = struct {
    id: []const u8 = "",
    type: []const u8 = "",
    title: []const u8 = "",
    url: []const u8 = "",
};

pub const VersionItem = struct {
    Browser: []const u8 = "",
    @"User-Agent": []const u8 = "",
    @"Protocol-Version": []const u8 = "",
    @"V8-Version": []const u8 = "",
};

pub const BlankTab = struct {
    id: [64]u8 = @splat(0),
    id_len: usize = 0,
    first_seen: i64 = 0,
};

pub const ReaperService = struct {
    allocator: std.mem.Allocator,
    cfg: config.Config,
    statuses: []BrowserStatus,
    script_engine: *script.ScriptEngine,
    watchdog_service: ?*watchdog.WatchdogService = null,
    blank_tabs: std.ArrayList(BlankTab),
    running: std.atomic.Value(bool),

    pub fn init(
        allocator: std.mem.Allocator,
        cfg: config.Config,
        w_service: ?*watchdog.WatchdogService,
        s_engine: *script.ScriptEngine,
    ) !ReaperService {
        const statuses = try allocator.alloc(BrowserStatus, cfg.browsers.len);
        for (cfg.browsers, 0..) |b, i| {
            statuses[i] = .{
                .name = b.name,
                .listen_port = b.listen_port,
                .target_port = b.target_port,
            };
        }

        return .{
            .allocator = allocator,
            .cfg = cfg,
            .statuses = statuses,
            .script_engine = s_engine,
            .watchdog_service = w_service,
            .blank_tabs = std.ArrayList(BlankTab).empty,
            .running = std.atomic.Value(bool).init(true),
        };
    }

    pub fn deinit(self: *ReaperService) void {
        self.blank_tabs.deinit(self.allocator);
        self.allocator.free(self.statuses);
    }

    pub fn beginWebSocket(self: *ReaperService, port: u16) void {
        const now = time.getTimestamp();
        for (self.statuses) |*st| {
            if (st.target_port == port) {
                _ = st.active_ws_count.fetchAdd(1, .acq_rel);
                st.last_active_time = now;
                break;
            }
        }
    }

    pub fn endWebSocket(self: *ReaperService, port: u16) void {
        const now = time.getTimestamp();
        for (self.statuses) |*st| {
            if (st.target_port == port) {
                var cur = st.active_ws_count.load(.acquire);
                while (cur > 0) {
                    if (st.active_ws_count.cmpxchgWeak(cur, cur - 1, .acq_rel, .acquire)) |actual| {
                        cur = actual;
                    } else {
                        break;
                    }
                }
                st.last_active_time = now;
                break;
            }
        }
    }

    pub fn activeWebSocketCount(self: *const ReaperService, port: u16) usize {
        for (self.statuses) |*st| {
            if (st.target_port == port) {
                return st.active_ws_count.load(.acquire);
            }
        }
        return 0;
    }

    pub fn canReapBlankTab(
        page_count: usize,
        blank_page_count: usize,
        keep_minimum_tabs: usize,
        age_seconds: i64,
        grace_seconds: i64,
    ) bool {
        return (page_count > keep_minimum_tabs) and (blank_page_count > 1) and (age_seconds >= grace_seconds);
    }

    pub fn shouldCullIdleBrowser(
        idle_timeout_seconds: u32,
        is_healthy: bool,
        tab_count: usize,
        non_blank_tab_count: usize,
        active_ws_count: usize,
        last_active_time: i64,
        now: i64,
    ) bool {
        if (idle_timeout_seconds == 0 or !is_healthy) return false;
        if (active_ws_count > 0 or non_blank_tab_count > 0 or tab_count > 1) return false;
        if (last_active_time <= 0) return false;
        return (now - last_active_time) >= @as(i64, idle_timeout_seconds);
    }

    pub fn start(self: *ReaperService) !void {
        self.adoptRunningBrowsers();
        const thread = try std.Thread.spawn(.{}, runLoop, .{self});
        thread.detach();
    }

    pub fn adoptRunningBrowsers(self: *ReaperService) void {
        for (self.cfg.browsers, 0..) |b, i| {
            if (!b.enabled) continue;
            if (launcher.isProcessAdoptable(self.allocator, b)) {
                self.inspectBrowser(i);
                std.log.info("[ADOPTION] Successfully adopted running {s} on port {d} (tabs: {d})", .{
                    b.name,
                    b.target_port,
                    self.statuses[i].tab_count,
                });
            }
        }
    }

    fn isChallenge(title: []const u8, url: []const u8) bool {
        const title_patterns = [_][]const u8{
            "Just a moment...",
            "Cloudflare",
            "Access Denied",
            "Pardon Our Interruption",
            "Attention Required",
            "Robot or human",
            "Verify you are human",
            "Security Check",
            "Are you a human",
            "Human Verification",
            "Bot Detection",
            "Blocked",
        };

        for (title_patterns) |p| {
            if (std.mem.indexOf(u8, title, p) != null) return true;
        }

        const url_patterns = [_][]const u8{
            "js_challenge=",
            "recaptcha",
            "captcha",
            "datadome",
            "challenge-platform",
            "cf-chl-",
            "arkoselabs",
            "distil_r_captcha",
            "perimeterx",
        };

        for (url_patterns) |p| {
            if (std.mem.indexOf(u8, url, p) != null) return true;
        }

        return false;
    }

    fn identifyChallenge(title: []const u8, url: []const u8) []const u8 {
        if (std.mem.indexOf(u8, url, "datadome") != null or std.mem.indexOf(u8, title, "DataDome") != null) return "datadome";
        if (std.mem.indexOf(u8, url, "cloudflare") != null or std.mem.indexOf(u8, url, "cf-chl-") != null or std.mem.indexOf(u8, title, "Cloudflare") != null or std.mem.indexOf(u8, title, "Just a moment...") != null) return "cloudflare";
        if (std.mem.indexOf(u8, url, "recaptcha") != null or std.mem.indexOf(u8, url, "captcha") != null) return "recaptcha";
        return "generic";
    }

    fn enrichVersion(self: *ReaperService, idx: usize) void {
        const b = self.cfg.browsers[idx];
        var status = &self.statuses[idx];

        var resp = http.get(self.allocator, b.target_host, b.target_port, "/json/version") catch return;
        defer resp.deinit();

        if (resp.status_code != 200 or resp.body.len == 0) return;

        const parsed = std.json.parseFromSlice(VersionItem, self.allocator, resp.body, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch return;
        defer parsed.deinit();

        const v = parsed.value;
        if (v.Browser.len > 0) {
            @memset(&status.browser_product, 0);
            const copy_len = @min(v.Browser.len, 63);
            @memcpy(status.browser_product[0..copy_len], v.Browser[0..copy_len]);
        }
        if (v.@"User-Agent".len > 0) {
            @memset(&status.user_agent, 0);
            const copy_len = @min(v.@"User-Agent".len, 127);
            @memcpy(status.user_agent[0..copy_len], v.@"User-Agent"[0..copy_len]);
        }
        status.discovered = true;
    }

    fn inspectBrowser(self: *ReaperService, idx: usize) void {
        const b = self.cfg.browsers[idx];
        var status = &self.statuses[idx];

        var resp = http.get(self.allocator, b.target_host, b.target_port, "/json/list") catch {
            status.is_healthy = false;
            status.tab_count = 0;
            status.non_blank_tab_count = 0;
            return;
        };
        defer resp.deinit();

        if (resp.status_code != 200 or resp.body.len == 0) {
            status.is_healthy = false;
            status.tab_count = 0;
            status.non_blank_tab_count = 0;
            return;
        }

        status.is_healthy = true;

        if (!status.discovered) {
            self.enrichVersion(idx);
        }

        // Parse JSON array of targets
        const parsed = std.json.parseFromSlice([]TargetItem, self.allocator, resp.body, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch {
            return;
        };
        defer parsed.deinit();

        var page_count: usize = 0;
        var blank_page_count: usize = 0;
        var non_blank_tab_count: usize = 0;
        var has_challenge = false;

        for (parsed.value) |target| {
            if (std.mem.eql(u8, target.type, "page")) {
                page_count += 1;
                if (std.mem.eql(u8, target.url, "about:blank") or std.mem.eql(u8, target.url, "chrome://newtab/")) {
                    blank_page_count += 1;
                } else {
                    non_blank_tab_count += 1;
                }

                if (isChallenge(target.title, target.url)) {
                    has_challenge = true;
                    @memset(&status.last_challenge_title, 0);
                    const copy_len = @min(target.title.len, 127);
                    @memcpy(status.last_challenge_title[0..copy_len], target.title[0..copy_len]);

                    const challenge_kind = identifyChallenge(target.title, target.url);
                    // Dispatch to script sentinel hook
                    const action = self.script_engine.evalChallenge(b.name, target.title, target.url, challenge_kind);
                    switch (action) {
                        .failover => {
                            std.log.warn("[SENTINEL] Anti-bot challenge on {s} ('{s}'). Closing challenged tab and cooling down browser.", .{ b.name, target.title });
                            var close_path_buf: [128]u8 = undefined;
                            const close_path = std.fmt.bufPrint(&close_path_buf, "/json/close/{s}", .{target.id}) catch continue;
                            var close_resp = http.get(self.allocator, b.target_host, b.target_port, close_path) catch continue;
                            close_resp.deinit();

                            if (self.watchdog_service) |wd| {
                                wd.setBrowserCooldown(b.target_port, self.cfg.watchdog.cooldown_seconds);
                            }
                        },
                        .cooldown => |sec| {
                            std.log.warn("[SENTINEL] Anti-bot challenge on {s}. Cooling down browser for {d}s.", .{ b.name, sec });
                            if (self.watchdog_service) |wd| {
                                wd.setBrowserCooldown(b.target_port, sec);
                            }
                        },
                        .notify_only, .ignore => {},
                    }
                }
            }
        }

        status.tab_count = page_count;
        status.non_blank_tab_count = non_blank_tab_count;
        status.challenge_detected = has_challenge;

        // Tab Hygiene: close blank / orphan tabs after grace period
        if (self.cfg.reaper.enabled) {
            const now = time.getTimestamp();
            const grace_seconds: i64 = @as(i64, self.cfg.reaper.blank_tab_grace_seconds);

            for (parsed.value) |target| {
                if (std.mem.eql(u8, target.type, "page")) {
                    const is_blank = std.mem.eql(u8, target.url, "about:blank") or
                        std.mem.eql(u8, target.url, "chrome://newtab/");

                    if (is_blank) {
                        var found_idx: ?usize = null;
                        for (self.blank_tabs.items, 0..) |bt, i| {
                            if (std.mem.eql(u8, bt.id[0..bt.id_len], target.id)) {
                                found_idx = i;
                                break;
                            }
                        }

                        var age_seconds: i64 = 0;
                        if (found_idx) |i| {
                            age_seconds = now - self.blank_tabs.items[i].first_seen;
                        } else {
                            var bt = BlankTab{
                                .id = @splat(0),
                                .id_len = @min(target.id.len, 63),
                                .first_seen = now,
                            };
                            @memcpy(bt.id[0..bt.id_len], target.id[0..bt.id_len]);
                            self.blank_tabs.append(self.allocator, bt) catch {};
                            age_seconds = 0;
                        }

                        const can_reap = canReapBlankTab(
                            page_count,
                            blank_page_count,
                            self.cfg.reaper.keep_minimum_tabs,
                            age_seconds,
                            grace_seconds,
                        );
                        const should_close = self.script_engine.evalShouldReap(is_blank, can_reap);

                        if (should_close and can_reap) {
                            var close_path_buf: [128]u8 = undefined;
                            const close_path = std.fmt.bufPrint(&close_path_buf, "/json/close/{s}", .{target.id}) catch continue;

                            var close_resp = http.get(self.allocator, b.target_host, b.target_port, close_path) catch continue;
                            close_resp.deinit();

                            std.log.info("[REAPER] Reaped idle blank tab ({s}) on {s} (idle {d}s >= {d}s grace)", .{
                                target.id,
                                b.name,
                                age_seconds,
                                grace_seconds,
                            });
                            if (page_count > 0) page_count -= 1;
                            if (blank_page_count > 0) blank_page_count -= 1;
                            if (found_idx) |i| {
                                _ = self.blank_tabs.swapRemove(i);
                            }
                        }
                    } else {
                        // Tab navigated away from blank; untrack if present
                        var i: usize = 0;
                        while (i < self.blank_tabs.items.len) {
                            if (std.mem.eql(u8, self.blank_tabs.items[i].id[0..self.blank_tabs.items[i].id_len], target.id)) {
                                _ = self.blank_tabs.swapRemove(i);
                            } else {
                                i += 1;
                            }
                        }
                    }
                }
            }

            // Prune tracked tabs that no longer exist in target list
            var i: usize = 0;
            while (i < self.blank_tabs.items.len) {
                var exists = false;
                for (parsed.value) |target| {
                    if (std.mem.eql(u8, self.blank_tabs.items[i].id[0..self.blank_tabs.items[i].id_len], target.id)) {
                        exists = true;
                        break;
                    }
                }
                if (!exists) {
                    _ = self.blank_tabs.swapRemove(i);
                } else {
                    i += 1;
                }
            }

            status.tab_count = page_count;
        }

        // Process Hygiene: auto-cull idle browser if idle_timeout_seconds is set
        const cull_now = time.getTimestamp();
        const ws_count = status.active_ws_count.load(.acquire);
        if (shouldCullIdleBrowser(
            self.cfg.watchdog.idle_timeout_seconds,
            status.is_healthy,
            status.tab_count,
            status.non_blank_tab_count,
            ws_count,
            status.last_active_time,
            cull_now,
        )) {
            const idle_limit = @as(i64, self.cfg.watchdog.idle_timeout_seconds);
            if (launcher.stopBrowser(self.allocator, b)) {
                status.is_healthy = false;
                status.tab_count = 0;
                status.non_blank_tab_count = 0;
                std.log.info("[REAPER] Automatically culled idle browser '{s}' (idle for {d}s >= {d}s limit)", .{
                    b.name,
                    cull_now - status.last_active_time,
                    idle_limit,
                });
            }
        }
    }

    fn runLoop(self: *ReaperService) void {
        const interval_us = @as(u32, self.cfg.reaper.interval_seconds) * 1000 * 1000;

        while (self.running.load(.acquire)) {
            for (0..self.cfg.browsers.len) |idx| {
                if (!self.cfg.browsers[idx].enabled) continue;
                self.inspectBrowser(idx);
            }

            time.sleepUs(interval_us);
        }
    }
};
