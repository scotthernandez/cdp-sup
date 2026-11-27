const std = @import("std");
const net_util = @import("net_util.zig");
const builtin = @import("builtin");

fn sockSend(s: std.posix.fd_t, data: []const u8) !void {
    if (comptime builtin.os.tag == .windows) {
        _ = net_util.win_ws2.send(s, data.ptr, @intCast(data.len), 0);
    } else {
        _ = std.c.send(s, data.ptr, data.len, 0);
    }
}

fn sockRecv(s: std.posix.fd_t, buf: []u8) !usize {
    var n: isize = 0;
    if (comptime builtin.os.tag == .windows) {
        n = net_util.win_ws2.recv(s, buf.ptr, @intCast(buf.len), 0);
    } else {
        n = std.c.recv(s, buf.ptr, buf.len, 0);
    }
    if (n < 0) return error.RecvFailed;
    return @intCast(n);
}

test "net_util: connectTcp, listenTcp, acceptTcp, and pipeDirect end-to-end loopback" {
    net_util.initNetworking();

    // 1. Find a free high port on 127.0.0.1
    const port = net_util.findNextAvailablePort(.{ 127, 0, 0, 1 }, 28100, 100) orelse return error.NoPortAvailable;

    // 2. Start a TCP listener
    const listener = try net_util.listenTcp(.{ 127, 0, 0, 1 }, port);
    defer net_util.closeSocket(listener);

    // 3. Connect client socket in a separate thread
    const ClientThread = struct {
        fn run(p: u16) !void {
            const client = try net_util.connectTcp(.{ 127, 0, 0, 1 }, p);
            defer net_util.closeSocket(client);

            const msg = "PING_CDP_LOOPBACK";
            try sockSend(client, msg);

            var buf: [64]u8 = undefined;
            const n = try sockRecv(client, &buf);
            try std.testing.expectEqualStrings("PONG_CDP_LOOPBACK", buf[0..n]);
        }
    };

    const client_handle = try std.Thread.spawn(.{}, ClientThread.run, .{port});

    // 4. Accept connection on server side
    const server_conn = try net_util.acceptTcp(listener);
    defer net_util.closeSocket(server_conn);

    var s_buf: [64]u8 = undefined;
    const n = try sockRecv(server_conn, &s_buf);
    try std.testing.expectEqualStrings("PING_CDP_LOOPBACK", s_buf[0..n]);

    try sockSend(server_conn, "PONG_CDP_LOOPBACK");

    client_handle.join();
}

test "net_util: parseIpv4 handles various formats and invalid inputs" {
    try std.testing.expectEqual([4]u8{ 127, 0, 0, 1 }, net_util.parseIpv4("127.0.0.1"));
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 0 }, net_util.parseIpv4("0.0.0.0"));
    try std.testing.expectEqual([4]u8{ 192, 168, 1, 150 }, net_util.parseIpv4("192.168.1.150"));
    try std.testing.expectEqual([4]u8{ 10, 0, 0, 1 }, net_util.parseIpv4("10.invalid.0.1"));
}

test "net_util: canBindPort returns false on already bound port" {
    net_util.initNetworking();
    const port = net_util.findNextAvailablePort(.{ 127, 0, 0, 1 }, 28200, 100) orelse return error.NoPortAvailable;

    const listener = try net_util.listenTcp(.{ 127, 0, 0, 1 }, port);
    defer net_util.closeSocket(listener);

    // Now attempting to bind to the same port on 127.0.0.1 should return false
    const can_bind = net_util.canBindPort(.{ 127, 0, 0, 1 }, port);
    try std.testing.expect(!can_bind);
}
