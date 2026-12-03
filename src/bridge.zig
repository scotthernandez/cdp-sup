const std = @import("std");
const config = @import("config.zig");
const launcher = @import("launcher.zig");
const net_util = @import("net_util.zig");
const reaper = @import("reaper.zig");
const script = @import("script.zig");
const watchdog = @import("watchdog.zig");

pub const pipeDirect = net_util.pipeDirect;
pub const setBlocking = net_util.setBlocking;
pub const closeSocket = net_util.closeSocket;
pub const win_ws2 = net_util.win_ws2;

pub const BridgeServer = struct {
    allocator: std.mem.Allocator,
    browser: config.BrowserConfig,
    bind_address: []const u8,
    running: std.atomic.Value(bool),
    script_engine: ?*script.ScriptEngine = null,
    reaper_service: ?*reaper.ReaperService = null,
    watchdog_service: ?*watchdog.WatchdogService = null,

    pub fn init(allocator: std.mem.Allocator, bind_address: []const u8, browser: config.BrowserConfig, s_engine: ?*script.ScriptEngine) BridgeServer {
        return .{
            .allocator = allocator,
            .browser = browser,
            .bind_address = bind_address,
            .running = std.atomic.Value(bool).init(true),
            .script_engine = s_engine,
        };
    }

    pub fn start(self: *BridgeServer) !void {
        const thread = try std.Thread.spawn(.{}, runListener, .{self});
        thread.detach();
    }

    fn runListener(self: *BridgeServer) void {
        const port = self.browser.listen_port;
        if (port == 0 or port == self.browser.target_port) {
            std.log.info("[BRIDGE] Direct access configured for {s} on port {d} (bridge proxy bypassed to prevent loop)", .{
                self.browser.name,
                self.browser.target_port,
            });
            return;
        }

        const bind_ip = net_util.parseIpv4(self.bind_address);

        const listener = net_util.listenTcp(bind_ip, port) catch |err| {
            std.log.err("[BRIDGE] Failed to listen on {s}:{d}: {any}", .{ self.bind_address, port, err });
            return;
        };
        defer net_util.closeSocket(listener);

        std.log.info("[BRIDGE] Listening on {s}:{d} -> forwarding to {s}:{d} ({s})", .{
            self.bind_address,
            port,
            self.browser.target_host,
            self.browser.target_port,
            self.browser.name,
        });

        while (self.running.load(.acquire)) {
            const client_fd = net_util.acceptTcp(listener) catch |err| {
                if (!self.running.load(.acquire)) break;
                std.log.warn("[BRIDGE] Accept error on port {d}: {any}", .{ port, err });
                continue;
            };

            const handler_thread = std.Thread.spawn(.{}, handleConnection, .{ self, client_fd }) catch |err| {
                std.log.err("[BRIDGE] Failed to spawn handler thread: {any}", .{err});
                net_util.closeSocket(client_fd);
                continue;
            };
            handler_thread.detach();
        }
    }

    fn handleConnection(self: *BridgeServer, client_fd: std.posix.fd_t) void {
        defer net_util.closeSocket(client_fd);

        if (self.browser.target_port == self.browser.listen_port) {
            std.log.err("[BRIDGE] Fatal recursion loop prevented: target_port {d} equals listen_port {d}!", .{ self.browser.target_port, self.browser.listen_port });
            return;
        }

        if (self.watchdog_service) |wd| {
            wd.setBrowserDesired(self.browser.target_port, true);
        }

        launcher.ensureRunning(self.allocator, self.browser, self.script_engine, false) catch |err| {
            if (err == error.PortOccupiedByUnmanagedProcess) {
                if (self.watchdog_service) |wd| {
                    wd.setBrowserDesired(self.browser.target_port, false);
                }
                std.log.warn("[BRIDGE] Refusing connection to unmanaged browser on port {d} ({s})", .{ self.browser.target_port, self.browser.name });
                return;
            }
            std.log.warn("[BRIDGE] Could not ensure {s} is running: {any}", .{ self.browser.name, err });
        };

        const target_fd = net_util.connectTcp(.{ 127, 0, 0, 1 }, self.browser.target_port) catch |err| {
            std.log.warn("[BRIDGE] Failed to connect to backend 127.0.0.1:{d} ({s}): {any}", .{ self.browser.target_port, self.browser.name, err });
            return;
        };
        defer net_util.closeSocket(target_fd);

        if (self.reaper_service) |rs| {
            rs.beginWebSocket(self.browser.target_port);
        }
        defer if (self.reaper_service) |rs| {
            rs.endWebSocket(self.browser.target_port);
        };

        const upstream_thread = std.Thread.spawn(.{}, net_util.pipeDirect, .{ client_fd, target_fd }) catch |err| {
            std.log.err("[BRIDGE] Failed to spawn pipe worker: {any}", .{err});
            return;
        };

        net_util.pipeDirect(target_fd, client_fd);
        upstream_thread.join();
    }
};
