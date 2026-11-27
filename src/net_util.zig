const std = @import("std");
const builtin = @import("builtin");

pub const SockAddrIn = extern struct {
    sin_family: u16 = 2, // AF_INET
    sin_port: u16,
    sin_addr: [4]u8,
    sin_zero: [8]u8 = @splat(0),
};

pub const win_ws2 = struct {
    pub const INVALID_SOCKET: std.posix.fd_t = @ptrFromInt(std.math.maxInt(usize));
    pub const SOCKET_ERROR: c_int = -1;

    pub const SOL_SOCKET: c_int = 0xffff;
    pub const SO_REUSEADDR: c_int = 0x0004;
    pub const SO_RCVTIMEO: c_int = 0x1006;
    pub const SO_SNDTIMEO: c_int = 0x1005;

    pub extern "ws2_32" fn WSAStartup(wVersionRequired: u16, lpWSAData: *anyopaque) callconv(.winapi) c_int;
    pub extern "ws2_32" fn WSACleanup() callconv(.winapi) c_int;
    pub extern "ws2_32" fn socket(af: c_int, type_: c_int, protocol: c_int) callconv(.winapi) std.posix.fd_t;
    pub extern "ws2_32" fn connect(s: std.posix.fd_t, name: *const anyopaque, namelen: c_int) callconv(.winapi) c_int;
    pub extern "ws2_32" fn bind(s: std.posix.fd_t, name: *const anyopaque, namelen: c_int) callconv(.winapi) c_int;
    pub extern "ws2_32" fn listen(s: std.posix.fd_t, backlog: c_int) callconv(.winapi) c_int;
    pub extern "ws2_32" fn accept(s: std.posix.fd_t, addr: ?*anyopaque, addrlen: ?*c_int) callconv(.winapi) std.posix.fd_t;
    pub extern "ws2_32" fn closesocket(s: std.posix.fd_t) callconv(.winapi) c_int;
    pub extern "ws2_32" fn setsockopt(s: std.posix.fd_t, level: c_int, optname: c_int, optval: ?[*]const u8, optlen: c_int) callconv(.winapi) c_int;
    pub extern "ws2_32" fn ioctlsocket(s: std.posix.fd_t, cmd: i32, argp: *u32) callconv(.winapi) i32;
    pub extern "ws2_32" fn recv(s: std.posix.fd_t, buf: [*]u8, len: i32, flags: i32) callconv(.winapi) i32;
    pub extern "ws2_32" fn send(s: std.posix.fd_t, buf: [*]const u8, len: i32, flags: i32) callconv(.winapi) i32;
    pub extern "ws2_32" fn shutdown(s: std.posix.fd_t, how: i32) callconv(.winapi) i32;
    pub extern "ws2_32" fn WSAGetLastError() callconv(.winapi) c_int;
};

pub fn parseIpv4(s: []const u8) [4]u8 {
    var out = [4]u8{ 0, 0, 0, 0 };
    var idx: usize = 0;
    var it = std.mem.splitScalar(u8, s, '.');
    while (it.next()) |part| {
        if (idx < 4) {
            out[idx] = std.fmt.parseInt(u8, part, 10) catch 0;
            idx += 1;
        }
    }
    return out;
}

pub fn initNetworking() void {
    if (comptime builtin.os.tag == .windows) {
        var wsa_data: [512]u8 = undefined;
        _ = win_ws2.WSAStartup(0x0202, &wsa_data);
    }
}

pub fn closeSocket(s: std.posix.fd_t) void {
    if (comptime builtin.os.tag == .windows) {
        _ = win_ws2.closesocket(s);
    } else {
        _ = std.c.close(s);
    }
}

extern "c" fn fcntl(fd: c_int, cmd: c_int, ...) c_int;

pub fn setBlocking(s: std.posix.fd_t) void {
    if (comptime builtin.os.tag == .windows) {
        var mode: u32 = 0;
        _ = win_ws2.ioctlsocket(s, -2147195266, &mode);
    } else {
        const F_GETFL: c_int = 3;
        const F_SETFL: c_int = 4;
        const O_NONBLOCK: c_int = 0o4000;
        const flags = fcntl(s, F_GETFL, @as(c_int, 0));
        if (flags >= 0) {
            _ = fcntl(s, F_SETFL, flags & ~O_NONBLOCK);
        }
    }
}

extern "c" fn socket(domain: c_int, @"type": c_int, protocol: c_int) c_int;
extern "c" fn bind(sockfd: c_int, addr: *const anyopaque, addrlen: c_uint) c_int;
extern "c" fn connect(sockfd: c_int, addr: *const anyopaque, addrlen: c_uint) c_int;
extern "c" fn listen(sockfd: c_int, backlog: c_int) c_int;
extern "c" fn accept(sockfd: c_int, addr: ?*anyopaque, addrlen: ?*c_uint) c_int;
extern "c" fn setsockopt(sockfd: c_int, level: c_int, optname: c_int, optval: ?*const anyopaque, optlen: c_uint) c_int;

pub fn connectTcp(ip: [4]u8, port: u16) !std.posix.fd_t {
    initNetworking();
    if (comptime builtin.os.tag == .windows) {
        const s = win_ws2.socket(2, 1, 6); // AF_INET=2, SOCK_STREAM=1, IPPROTO_TCP=6
        if (s == win_ws2.INVALID_SOCKET) return error.SocketCreationFailed;
        errdefer closeSocket(s);

        const addr = SockAddrIn{
            .sin_port = std.mem.nativeToBig(u16, port),
            .sin_addr = ip,
        };

        if (win_ws2.connect(s, &addr, @sizeOf(SockAddrIn)) != 0) {
            return error.ConnectionRefused;
        }

        setBlocking(s);
        return s;
    } else {
        const fd = socket(2, 1, 0); // AF_INET=2, SOCK_STREAM=1
        if (fd < 0) return error.SocketCreationFailed;
        errdefer closeSocket(@intCast(fd));

        const sin_port = std.mem.nativeToBig(u16, port);
        const addr = SockAddrIn{
            .sin_family = 2,
            .sin_port = sin_port,
            .sin_addr = ip,
        };
        if (connect(fd, @ptrCast(&addr), @sizeOf(SockAddrIn)) != 0) {
            return error.ConnectionRefused;
        }
        return @intCast(fd);
    }
}

pub fn listenTcp(ip: [4]u8, port: u16) !std.posix.fd_t {
    initNetworking();
    if (comptime builtin.os.tag == .windows) {
        const s = win_ws2.socket(2, 1, 6);
        if (s == win_ws2.INVALID_SOCKET) return error.SocketCreationFailed;
        errdefer closeSocket(s);

        const reuse: c_int = 1;
        _ = win_ws2.setsockopt(s, win_ws2.SOL_SOCKET, win_ws2.SO_REUSEADDR, @ptrCast(&reuse), @sizeOf(c_int));

        const addr = SockAddrIn{
            .sin_port = std.mem.nativeToBig(u16, port),
            .sin_addr = ip,
        };

        if (win_ws2.bind(s, &addr, @sizeOf(SockAddrIn)) != 0) {
            return error.BindFailed;
        }

        if (win_ws2.listen(s, 128) != 0) {
            return error.ListenFailed;
        }

        return s;
    } else {
        const fd = socket(2, 1, 0);
        if (fd < 0) return error.SocketCreationFailed;
        errdefer closeSocket(@intCast(fd));

        const reuse: c_int = 1;
        _ = setsockopt(fd, 1, 2, @ptrCast(&reuse), @sizeOf(c_int)); // SOL_SOCKET=1, SO_REUSEADDR=2 on Linux

        const sin_port = std.mem.nativeToBig(u16, port);
        const addr = SockAddrIn{
            .sin_family = 2,
            .sin_port = sin_port,
            .sin_addr = ip,
        };
        if (bind(fd, @ptrCast(&addr), @sizeOf(SockAddrIn)) != 0) {
            return error.BindFailed;
        }
        if (listen(fd, 128) != 0) {
            return error.ListenFailed;
        }

        return @intCast(fd);
    }
}

pub fn acceptTcp(listener: std.posix.fd_t) !std.posix.fd_t {
    if (comptime builtin.os.tag == .windows) {
        const client = win_ws2.accept(listener, null, null);
        if (client == win_ws2.INVALID_SOCKET) return error.AcceptFailed;
        setBlocking(client);
        return client;
    } else {
        const client_fd = accept(listener, null, null);
        if (client_fd < 0) return error.AcceptFailed;
        return @intCast(client_fd);
    }
}

pub fn sendWsCloseFrame(fd: std.posix.fd_t, code: u16) void {
    // 0x88: FIN bit set, Opcode 8 (Connection Close)
    // 0x02: unmasked payload length 2
    const c_be = std.mem.nativeToBig(u16, code);
    const frame = [4]u8{
        0x88,
        0x02,
        @as(u8, @truncate(c_be >> 8)),
        @as(u8, @truncate(c_be & 0xFF)),
    };
    if (comptime builtin.os.tag == .windows) {
        _ = win_ws2.send(fd, &frame, frame.len, 0);
    } else {
        _ = std.c.send(fd, &frame, frame.len, 0);
    }
}

pub fn pipeDirect(in_fd: std.posix.fd_t, out_fd: std.posix.fd_t) void {
    var buf: [16384]u8 = undefined;
    while (true) {
        var bytes_read: isize = 0;
        if (comptime builtin.os.tag == .windows) {
            bytes_read = win_ws2.recv(in_fd, &buf, buf.len, 0);
        } else {
            bytes_read = std.c.recv(in_fd, &buf, buf.len, 0);
        }

        if (bytes_read <= 0) break;

        var total_sent: usize = 0;
        const to_send: usize = @intCast(bytes_read);
        while (total_sent < to_send) {
            var sent: isize = 0;
            if (comptime builtin.os.tag == .windows) {
                sent = win_ws2.send(out_fd, buf[total_sent..to_send].ptr, @intCast(to_send - total_sent), 0);
            } else {
                sent = std.c.send(out_fd, buf[total_sent..to_send].ptr, to_send - total_sent, 0);
            }
            if (sent <= 0) break;
            total_sent += @intCast(sent);
        }
        if (total_sent < to_send) break;
    }

    // Force shutdown on both send and recv to cleanly unblock any companion reader thread
    if (comptime builtin.os.tag == .windows) {
        _ = win_ws2.shutdown(out_fd, 2); // 2 = SD_BOTH
        _ = win_ws2.shutdown(in_fd, 2);
    } else {
        _ = std.c.shutdown(out_fd, 2);
        _ = std.c.shutdown(in_fd, 2);
    }
}

pub fn sendSocket(s: std.posix.fd_t, data: []const u8) bool {
    var total: usize = 0;
    while (total < data.len) {
        var sent: isize = 0;
        if (comptime builtin.os.tag == .windows) {
            sent = win_ws2.send(s, data[total..].ptr, @intCast(data.len - total), 0);
        } else {
            sent = std.c.send(s, data[total..].ptr, data.len - total, 0);
        }
        if (sent <= 0) return false;
        total += @intCast(sent);
    }
    return true;
}

pub fn recvSocket(s: std.posix.fd_t, buf: []u8) isize {
    if (comptime builtin.os.tag == .windows) {
        return win_ws2.recv(s, buf.ptr, @intCast(buf.len), 0);
    } else {
        return std.c.recv(s, buf.ptr, buf.len, 0);
    }
}

pub fn setSocketTimeouts(s: std.posix.fd_t, timeout_ms: u32) void {
    if (comptime builtin.os.tag == .windows) {
        var ms: u32 = timeout_ms;
        _ = win_ws2.setsockopt(s, win_ws2.SOL_SOCKET, win_ws2.SO_RCVTIMEO, @ptrCast(&ms), @sizeOf(u32));
        _ = win_ws2.setsockopt(s, win_ws2.SOL_SOCKET, win_ws2.SO_SNDTIMEO, @ptrCast(&ms), @sizeOf(u32));
    } else if (comptime builtin.os.tag == .macos or builtin.os.tag == .ios) {
        const TimeVal = extern struct { tv_sec: isize, tv_usec: i32 };
        const tv = TimeVal{
            .tv_sec = @intCast(timeout_ms / 1000),
            .tv_usec = @intCast((timeout_ms % 1000) * 1000),
        };
        const SOL_SOCKET_DARWIN: c_int = 0xffff;
        const SO_SNDTIMEO_DARWIN: c_int = 0x1005;
        const SO_RCVTIMEO_DARWIN: c_int = 0x1006;
        _ = setsockopt(s, SOL_SOCKET_DARWIN, SO_RCVTIMEO_DARWIN, @ptrCast(&tv), @sizeOf(TimeVal));
        _ = setsockopt(s, SOL_SOCKET_DARWIN, SO_SNDTIMEO_DARWIN, @ptrCast(&tv), @sizeOf(TimeVal));
    } else {
        const TimeVal = extern struct { tv_sec: isize, tv_usec: isize };
        const tv = TimeVal{
            .tv_sec = @intCast(timeout_ms / 1000),
            .tv_usec = @intCast((timeout_ms % 1000) * 1000),
        };
        const SOL_SOCKET_LINUX: c_int = 1;
        const SO_RCVTIMEO_LINUX: c_int = 20;
        const SO_SNDTIMEO_LINUX: c_int = 21;
        _ = setsockopt(s, SOL_SOCKET_LINUX, SO_RCVTIMEO_LINUX, @ptrCast(&tv), @sizeOf(TimeVal));
        _ = setsockopt(s, SOL_SOCKET_LINUX, SO_SNDTIMEO_LINUX, @ptrCast(&tv), @sizeOf(TimeVal));
    }
}

pub fn canBindPort(ip: [4]u8, port: u16) bool {
    initNetworking();
    if (comptime builtin.os.tag == .windows) {
        const s = win_ws2.socket(2, 1, 6);
        if (s == win_ws2.INVALID_SOCKET) return false;
        defer _ = win_ws2.closesocket(s);

        const sin_port = std.mem.nativeToBig(u16, port);
        const addr = SockAddrIn{
            .sin_family = 2,
            .sin_port = sin_port,
            .sin_addr = ip,
        };

        if (win_ws2.bind(s, @ptrCast(&addr), @sizeOf(SockAddrIn)) != 0) {
            return false;
        }
        return true;
    } else {
        const fd = socket(2, 1, 0); // AF_INET = 2, SOCK_STREAM = 1
        if (fd < 0) return false;
        defer closeSocket(@intCast(fd));

        const sin_port = std.mem.nativeToBig(u16, port);
        const addr = SockAddrIn{
            .sin_family = 2,
            .sin_port = sin_port,
            .sin_addr = ip,
        };
        if (bind(fd, @ptrCast(&addr), @sizeOf(SockAddrIn)) != 0) {
            return false;
        }
        return true;
    }
}

pub fn findNextAvailablePort(ip: [4]u8, start_port: u16, max_attempts: u16) ?u16 {
    var port = start_port;
    var attempts: u16 = 0;
    while (attempts < max_attempts) : ({
        attempts += 1;
        port += 1;
    }) {
        if (canBindPort(ip, port)) {
            return port;
        }
    }
    return null;
}

test "net_util basic types and port availability" {
    try std.testing.expectEqual(16, @sizeOf(SockAddrIn));
    const avail = findNextAvailablePort(.{ 127, 0, 0, 1 }, 19222, 50);
    try std.testing.expect(avail != null);
    try std.testing.expect(avail.? >= 19222);
}
