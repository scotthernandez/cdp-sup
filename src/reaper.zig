const std = @import("std");
const config = @import("config.zig");
const http = @import("http.zig");
const launcher = @import("launcher.zig");
const script = @import("script.zig");
const sync = @import("sync.zig");
const time = @import("time.zig");
const watchdog = @import("watchdog.zig");

pub const TrackedTab = struct {
    id: [64]u8 = @splat(0),
    id_len: usize = 0,
    first_seen: i64 = 0,
    idle_since: i64 = 0,
};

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
    tracked_tabs: std.ArrayList(TrackedTab) = .empty,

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

pub const ReaperService = struct {
    allocator: std.mem.Allocator,
    cfg: config.Config,
    statuses: []BrowserStatus,
    script_engine: *script.ScriptEngine,
    watchdog_service: ?*watchdog.WatchdogService = null,
    mutex: sync.Mutex = .{},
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
            .running = std.atomic.Value(bool).init(true),
        };
    }

    pub fn deinit(self: *ReaperService) void {
        self.running.store(false, .release);
        for (self.statuses) |*st| {
            st.tracked_tabs.deinit(self.allocator);
        }
        self.allocator.free(self.statuses);
    }

    pub fn isBlankUrl(url: []const u8) bool {
        return url.len == 0 or
            std.mem.eql(u8, url, "about:blank") or
            std.mem.eql(u8, url, "chrome://newtab/") or
            std.mem.eql(u8, url, "chrome://newtab") or
            std.mem.eql(u8, url, "edge://newtab/") or
            std.mem.eql(u8, url, "edge://newtab") or
            std.mem.eql(u8, url, "brave://newtab/") or
            std.mem.eql(u8, url, "brave://newtab");
    }

    pub fn beginWebSocket(self: *ReaperService, port: u16) void {
        const now = time.getTimestamp();
        self.mutex.lock();
        defer self.mutex.unlock();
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
        self.mutex.lock();
        defer self.mutex.unlock();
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

    pub fn recordUsage(self: *ReaperService, port: u16) void {
        const now = time.getTimestamp();
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.statuses) |*st| {
            if (st.target_port == port) {
                st.last_active_time = now;
                st.request_count += 1;
                break;
            }
        }
    }

    pub fn recordError(self: *ReaperService, port: u16) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.statuses) |*st| {
            if (st.target_port == port) {
                st.error_count += 1;
                break;
            }
        }
    }

    pub fn markStopped(self: *ReaperService, idx: usize) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (idx >= self.statuses.len) return;
        self.statuses[idx].is_healthy = false;
        self.statuses[idx].tab_count = 0;
        self.statuses[idx].non_blank_tab_count = 0;
        self.statuses[idx].challenge_detected = false;
        self.statuses[idx].tracked_tabs.clearRetainingCapacity();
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

    pub fn shouldStartOrphanCountdown(is_blank: bool, active_ws_count: usize) bool {
        return !is_blank and active_ws_count == 0;
    }

    pub fn isOrphanTabExpired(idle_since: i64, now: i64, grace_seconds: i64, active_ws_count: usize) bool {
        if (grace_seconds <= 0 or active_ws_count > 0 or idle_since <= 0) return false;
        return (now - idle_since) >= grace_seconds;
    }

    pub fn shouldCullIdleBrowser(
        idle_timeout_seconds: u32,
        is_healthy: bool,
        active_ws_count: usize,
        last_active_time: i64,
        now: i64,
    ) bool {
        if (idle_timeout_seconds == 0 or !is_healthy) return false;
        if (active_ws_count > 0) return false;
        if (last_active_time <= 0) return false;
        return (now - last_active_time) >= @as(i64, idle_timeout_seconds);
    }

    pub fn pruneTrackedTabs(tracked: *std.ArrayList(TrackedTab), active_ids: []const []const u8) void {
        var i: usize = 0;
        while (i < tracked.items.len) {
            var exists = false;
            const cur_id = tracked.items[i].id[0..tracked.items[i].id_len];
            for (active_ids) |aid| {
                if (std.mem.eql(u8, cur_id, aid)) {
                    exists = true;
                    break;
                }
            }
            if (!exists) {
                _ = tracked.swapRemove(i);
            } else {
                i += 1;
            }
        }
    }

    fn removeTrackedTab(tracked: *std.ArrayList(TrackedTab), tab_id: []const u8) void {
        var i: usize = 0;
        while (i < tracked.items.len) {
            if (std.mem.eql(u8, tracked.items[i].id[0..tracked.items[i].id_len], tab_id)) {
                _ = tracked.swapRemove(i);
            } else {
                i += 1;
            }
        }
    }

    pub fn start(self: *ReaperService) !void {
        self.adoptRunningBrowsers();
        const thread = try std.Thread.spawn(.{}, runLoop, .{self});
        thread.detach();
    }

    pub fn adoptRunningBrowsers(self: *ReaperService) void {
        const now = time.getTimestamp();
        for (self.cfg.browsers, 0..) |b, i| {
            if (!b.enabled) continue;
            if (launcher.isProcessAdoptable(self.allocator, b)) {
                self.mutex.lock();
                if (self.statuses[i].last_active_time == 0) {
                    self.statuses[i].last_active_time = now;
                }
                self.mutex.unlock();

                if (self.watchdog_service) |wd| {
                    wd.setBrowserDesired(b.target_port, true);
                }

                self.inspectBrowser(i);

                self.mutex.lock();
                const tabs = self.statuses[i].tab_count;
                self.mutex.unlock();

                std.log.info("[ADOPTION] Successfully adopted running {s} on port {d} (tabs: {d})", .{
                    b.name,
                    b.target_port,
                    tabs,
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
            "Access Blocked",
            "Request Blocked",
            "You have been blocked",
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

        var resp = http.get(self.allocator, b.target_host, b.target_port, "/json/version") catch return;
        defer resp.deinit();

        if (resp.status_code != 200 or resp.body.len == 0) return;

        const parsed = std.json.parseFromSlice(VersionItem, self.allocator, resp.body, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch return;
        defer parsed.deinit();

        const v = parsed.value;
        self.mutex.lock();
        defer self.mutex.unlock();

        var status = &self.statuses[idx];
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

    fn closeTargetTab(allocator: std.mem.Allocator, host: []const u8, port: u16, target_id: []const u8) bool {
        var close_path_buf: [128]u8 = undefined;
        const close_path = std.fmt.bufPrint(&close_path_buf, "/json/close/{s}", .{target_id}) catch return false;
        var close_resp = http.get(allocator, host, port, close_path) catch return false;
        defer close_resp.deinit();
        return close_resp.status_code == 200;
    }

    fn openBlankAnchorTab(allocator: std.mem.Allocator, host: []const u8, port: u16) bool {
        var new_resp = http.request(allocator, host, port, .PUT, "/json/new?about:blank") catch return false;
        defer new_resp.deinit();
        return new_resp.status_code == 200;
    }

    pub fn inspectBrowser(self: *ReaperService, idx: usize) void {
        const b = self.cfg.browsers[idx];
        const status = &self.statuses[idx];

        var resp = http.get(self.allocator, b.target_host, b.target_port, "/json/list") catch {
            self.markStopped(idx);
            return;
        };
        defer resp.deinit();

        if (resp.status_code != 200 or resp.body.len == 0) {
            self.markStopped(idx);
            return;
        }

        // Verify ownership before mutating or closing anything on the browser
        if (!launcher.isProcessAdoptable(self.allocator, b)) {
            self.markStopped(idx);
            return;
        }

        const now = time.getTimestamp();
        var need_version = false;
        self.mutex.lock();
        status.is_healthy = true;
        if (status.last_active_time == 0) {
            status.last_active_time = now;
        }
        need_version = !status.discovered;
        self.mutex.unlock();

        if (need_version) {
            self.enrichVersion(idx);
        }

        const parsed = std.json.parseFromSlice([]TargetItem, self.allocator, resp.body, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch return;
        defer parsed.deinit();

        var page_count: usize = 0;
        var blank_page_count: usize = 0;
        var non_blank_tab_count: usize = 0;
        var has_challenge = false;

        var active_ids = std.ArrayList([]const u8).empty;
        defer active_ids.deinit(self.allocator);

        var first_challenge_action: ?script.ChallengeAction = null;
        var first_challenge_title: []const u8 = "";

        for (parsed.value) |target| {
            if (!std.mem.eql(u8, target.type, "page")) continue;
            page_count += 1;
            active_ids.append(self.allocator, target.id) catch {};

            if (isBlankUrl(target.url)) {
                blank_page_count += 1;
            } else {
                non_blank_tab_count += 1;
            }

            if (isChallenge(target.title, target.url)) {
                has_challenge = true;
                if (first_challenge_action == null) {
                    first_challenge_title = target.title;
                    const challenge_kind = identifyChallenge(target.title, target.url);
                    first_challenge_action = self.script_engine.evalChallenge(b.name, target.title, target.url, challenge_kind);
                }
            }
        }

        if (has_challenge) {
            self.mutex.lock();
            @memset(&status.last_challenge_title, 0);
            const copy_len = @min(first_challenge_title.len, 127);
            @memcpy(status.last_challenge_title[0..copy_len], first_challenge_title[0..copy_len]);
            self.mutex.unlock();

            if (first_challenge_action) |action| {
                switch (action) {
                    .failover => {
                        std.log.warn("[SENTINEL] Anti-bot challenge on {s} ('{s}'). Closing challenged tabs and cooling down browser.", .{ b.name, first_challenge_title });
                        if (self.watchdog_service) |wd| {
                            wd.setBrowserCooldown(b.target_port, self.cfg.watchdog.cooldown_seconds);
                        }
                        for (parsed.value) |target| {
                            if (std.mem.eql(u8, target.type, "page") and isChallenge(target.title, target.url)) {
                                if (blank_page_count == 0 or page_count <= self.cfg.reaper.keep_minimum_tabs) {
                                    if (openBlankAnchorTab(self.allocator, b.target_host, b.target_port)) {
                                        page_count += 1;
                                        blank_page_count += 1;
                                    }
                                }
                                if (page_count > self.cfg.reaper.keep_minimum_tabs) {
                                    if (closeTargetTab(self.allocator, b.target_host, b.target_port, target.id)) {
                                        page_count -= 1;
                                        if (isBlankUrl(target.url)) {
                                            if (blank_page_count > 0) blank_page_count -= 1;
                                        } else {
                                            if (non_blank_tab_count > 0) non_blank_tab_count -= 1;
                                        }
                                        self.mutex.lock();
                                        removeTrackedTab(&status.tracked_tabs, target.id);
                                        self.mutex.unlock();
                                    }
                                }
                            }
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

        self.mutex.lock();
        pruneTrackedTabs(&status.tracked_tabs, active_ids.items);
        status.tab_count = page_count;
        status.non_blank_tab_count = non_blank_tab_count;
        status.challenge_detected = has_challenge;
        self.mutex.unlock();

        // Tab Hygiene: reclaim extra blank tabs AND idle orphaned non-blank tabs on managed browsers
        if (self.cfg.reaper.enabled) {
            const ws_active = status.active_ws_count.load(.acquire);
            const blank_grace: i64 = @as(i64, self.cfg.reaper.blank_tab_grace_seconds);
            const orphan_grace: i64 = @as(i64, self.cfg.reaper.orphan_tab_grace_seconds);

            for (parsed.value) |target| {
                if (!std.mem.eql(u8, target.type, "page")) continue;
                const is_blank = isBlankUrl(target.url);

                var first_seen: i64 = now;
                var idle_since: i64 = 0;

                self.mutex.lock();
                var found_idx: ?usize = null;
                for (status.tracked_tabs.items, 0..) |bt, i| {
                    if (std.mem.eql(u8, bt.id[0..bt.id_len], target.id)) {
                        found_idx = i;
                        break;
                    }
                }
                if (found_idx) |i| {
                    first_seen = status.tracked_tabs.items[i].first_seen;
                    if (is_blank or ws_active > 0) {
                        status.tracked_tabs.items[i].idle_since = 0;
                    } else if (status.tracked_tabs.items[i].idle_since == 0) {
                        status.tracked_tabs.items[i].idle_since = now;
                    }
                    idle_since = status.tracked_tabs.items[i].idle_since;
                } else {
                    var bt = TrackedTab{
                        .id = @splat(0),
                        .id_len = @min(target.id.len, 63),
                        .first_seen = now,
                        .idle_since = if (shouldStartOrphanCountdown(is_blank, ws_active)) now else 0,
                    };
                    @memcpy(bt.id[0..bt.id_len], target.id[0..bt.id_len]);
                    status.tracked_tabs.append(self.allocator, bt) catch {};
                    first_seen = now;
                    idle_since = bt.idle_since;
                }
                self.mutex.unlock();

                if (is_blank) {
                    const age_seconds = now - first_seen;
                    const can_reap = canReapBlankTab(
                        page_count,
                        blank_page_count,
                        self.cfg.reaper.keep_minimum_tabs,
                        age_seconds,
                        blank_grace,
                    );
                    const should_close = self.script_engine.evalShouldReapDetailed(.{
                        .tab = .{
                            .id = target.id,
                            .url = target.url,
                            .title = target.title,
                            .is_blank = true,
                            .is_orphan = false,
                            .age_seconds = age_seconds,
                        },
                        .browser_name = b.name,
                        .tab_count = page_count,
                        .active_ws_count = ws_active,
                        .can_reap = can_reap,
                    });

                    if (should_close and can_reap) {
                        if (closeTargetTab(self.allocator, b.target_host, b.target_port, target.id)) {
                            std.log.info("[REAPER] Reaped idle blank tab ({s}) on {s} (idle {d}s >= {d}s grace)", .{
                                target.id,
                                b.name,
                                age_seconds,
                                blank_grace,
                            });
                            if (page_count > 0) page_count -= 1;
                            if (blank_page_count > 0) blank_page_count -= 1;
                            self.mutex.lock();
                            removeTrackedTab(&status.tracked_tabs, target.id);
                            self.mutex.unlock();
                        }
                    }
                } else if (isOrphanTabExpired(idle_since, now, orphan_grace, ws_active)) {
                    const idle_age = now - idle_since;
                    // Open a clean anchor blank tab before closing the last non-blank tab
                    if (blank_page_count == 0 or page_count <= self.cfg.reaper.keep_minimum_tabs) {
                        if (openBlankAnchorTab(self.allocator, b.target_host, b.target_port)) {
                            page_count += 1;
                            blank_page_count += 1;
                        }
                    }

                    const can_reap = page_count > self.cfg.reaper.keep_minimum_tabs;
                    const should_close = self.script_engine.evalShouldReapDetailed(.{
                        .tab = .{
                            .id = target.id,
                            .url = target.url,
                            .title = target.title,
                            .is_blank = false,
                            .is_orphan = true,
                            .age_seconds = idle_age,
                        },
                        .browser_name = b.name,
                        .tab_count = page_count,
                        .active_ws_count = ws_active,
                        .can_reap = can_reap,
                    });

                    if (should_close and can_reap) {
                        if (closeTargetTab(self.allocator, b.target_host, b.target_port, target.id)) {
                            std.log.info("[REAPER] Reaped orphaned non-blank tab ({s}, url='{s}') on {s} (idle {d}s >= {d}s grace)", .{
                                target.id,
                                target.url,
                                b.name,
                                idle_age,
                                orphan_grace,
                            });
                            if (page_count > 0) page_count -= 1;
                            if (non_blank_tab_count > 0) non_blank_tab_count -= 1;
                            self.mutex.lock();
                            removeTrackedTab(&status.tracked_tabs, target.id);
                            self.mutex.unlock();
                        }
                    }
                }
            }

            self.mutex.lock();
            status.tab_count = page_count;
            status.non_blank_tab_count = non_blank_tab_count;
            self.mutex.unlock();
        }

        // Process Hygiene: auto-cull idle managed browser when no WS/bridge clients are active
        const cull_now = time.getTimestamp();
        const ws_count = status.active_ws_count.load(.acquire);
        self.mutex.lock();
        const healthy_snapshot = status.is_healthy;
        const last_active_snapshot = status.last_active_time;
        self.mutex.unlock();

        if (shouldCullIdleBrowser(
            self.cfg.watchdog.idle_timeout_seconds,
            healthy_snapshot,
            ws_count,
            last_active_snapshot,
            cull_now,
        )) {
            const idle_limit = @as(i64, self.cfg.watchdog.idle_timeout_seconds);
            if (launcher.stopBrowser(self.allocator, b)) {
                self.markStopped(idx);
                if (self.watchdog_service) |wd| {
                    wd.setBrowserDesired(b.target_port, false);
                }
                std.log.info("[REAPER] Automatically culled idle browser '{s}' (idle for {d}s >= {d}s limit)", .{
                    b.name,
                    cull_now - last_active_snapshot,
                    idle_limit,
                });
            }
        }
    }

    fn runLoop(self: *ReaperService) void {
        const interval_us = @as(u32, self.cfg.reaper.interval_seconds) * 1000 * 1000;

        while (self.running.load(.acquire)) {
            for (0..self.cfg.browsers.len) |idx| {
                if (!self.running.load(.acquire)) break;
                if (!self.cfg.browsers[idx].enabled) continue;
                self.inspectBrowser(idx);
            }

            time.sleepUs(interval_us);
        }
    }
};
