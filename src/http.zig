const std = @import("std");
const net_util = @import("net_util.zig");

pub const MAX_RESPONSE_BYTES: usize = 8 * 1024 * 1024;
pub const DEFAULT_TIMEOUT_MS: u32 = 4000;

pub const HttpResponse = struct {
    status_code: u16,
    body: []const u8,
    allocator: std.mem.Allocator,
    raw_buffer: []const u8,

    pub fn deinit(self: *HttpResponse) void {
        self.allocator.free(self.raw_buffer);
    }
};

const HeaderEnd = struct { end: usize, sep_len: usize };

fn findHeaderEnd(buf: []const u8) ?HeaderEnd {
    if (std.mem.indexOf(u8, buf, "\r\n\r\n")) |idx| {
        return .{ .end = idx, .sep_len = 4 };
    }
    if (std.mem.indexOf(u8, buf, "\n\n")) |idx| {
        return .{ .end = idx, .sep_len = 2 };
    }
    return null;
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (haystack.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) {
            return true;
        }
    }
    return false;
}

fn parseContentLength(headers: []const u8) ?usize {
    var lines = std.mem.splitScalar(u8, headers, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \r\t");
        const prefix = "content-length:";
        if (trimmed.len >= prefix.len and std.ascii.eqlIgnoreCase(trimmed[0..prefix.len], prefix)) {
            const val_str = std.mem.trim(u8, trimmed[prefix.len..], " \t");
            return std.fmt.parseInt(usize, val_str, 10) catch null;
        }
    }
    return null;
}

fn isChunked(headers: []const u8) bool {
    var lines = std.mem.splitScalar(u8, headers, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \r\t");
        const prefix = "transfer-encoding:";
        if (trimmed.len >= prefix.len and std.ascii.eqlIgnoreCase(trimmed[0..prefix.len], prefix)) {
            if (containsIgnoreCase(trimmed[prefix.len..], "chunked")) {
                return true;
            }
        }
    }
    return false;
}

pub fn decodeChunked(allocator: std.mem.Allocator, raw_body: []const u8) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);

    var pos: usize = 0;
    while (pos < raw_body.len) {
        const crlf = std.mem.indexOfPos(u8, raw_body, pos, "\r\n") orelse break;
        const size_line = raw_body[pos..crlf];
        const semi = std.mem.indexOfScalar(u8, size_line, ';') orelse size_line.len;
        const size_hex = std.mem.trim(u8, size_line[0..semi], " \t");
        const chunk_len = std.fmt.parseInt(usize, size_hex, 16) catch return error.InvalidChunkedEncoding;
        pos = crlf + 2;
        if (chunk_len == 0) {
            return try out.toOwnedSlice(allocator);
        }
        if (pos + chunk_len > raw_body.len) {
            return error.UnexpectedEndOfStream;
        }
        try out.appendSlice(allocator, raw_body[pos .. pos + chunk_len]);
        pos += chunk_len;
        if (pos + 2 <= raw_body.len and std.mem.eql(u8, raw_body[pos .. pos + 2], "\r\n")) {
            pos += 2;
        }
    }
    return try out.toOwnedSlice(allocator);
}

fn resolveHostIp(host: []const u8) [4]u8 {
    if (host.len == 0 or std.ascii.eqlIgnoreCase(host, "localhost")) {
        return .{ 127, 0, 0, 1 };
    }
    return net_util.parseIpv4(host);
}

fn methodName(method: std.http.Method) []const u8 {
    return switch (method) {
        .GET => "GET",
        .PUT => "PUT",
        .POST => "POST",
        .DELETE => "DELETE",
        .HEAD => "HEAD",
        .PATCH => "PATCH",
        else => @tagName(method),
    };
}

pub fn requestWithTimeout(
    allocator: std.mem.Allocator,
    host: []const u8,
    port: u16,
    method: std.http.Method,
    path: []const u8,
    timeout_ms: u32,
) !HttpResponse {
    const ip = resolveHostIp(host);
    const fd = try net_util.connectTcp(ip, port);
    defer net_util.closeSocket(fd);

    net_util.setSocketTimeouts(fd, timeout_ms);

    var req_buf: [2048]u8 = undefined;
    const req = try std.fmt.bufPrint(
        &req_buf,
        "{s} {s} HTTP/1.1\r\nHost: {s}:{d}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n",
        .{ methodName(method), path, if (host.len > 0) host else "127.0.0.1", port },
    );

    if (!net_util.sendSocket(fd, req)) {
        return error.HttpSendFailed;
    }

    var raw = std.ArrayList(u8).empty;
    defer raw.deinit(allocator);

    var chunk_buf: [16384]u8 = undefined;
    var header_info: ?HeaderEnd = null;
    var expected_content_len: ?usize = null;
    var chunked_mode = false;

    while (true) {
        const n = net_util.recvSocket(fd, &chunk_buf);
        if (n < 0) {
            if (header_info == null) return error.HttpRecvFailed;
            break;
        }
        if (n == 0) break;

        const got: usize = @intCast(n);
        if (raw.items.len + got > MAX_RESPONSE_BYTES) {
            return error.ResponseTooLarge;
        }
        try raw.appendSlice(allocator, chunk_buf[0..got]);

        if (header_info == null) {
            if (findHeaderEnd(raw.items)) |info| {
                header_info = info;
                const headers = raw.items[0..info.end];
                chunked_mode = isChunked(headers);
                if (!chunked_mode) {
                    expected_content_len = parseContentLength(headers);
                }
            }
        }

        if (header_info) |info| {
            const body_start = info.end + info.sep_len;
            if (expected_content_len) |clen| {
                if (raw.items.len >= body_start + clen) break;
            } else if (chunked_mode) {
                const body_slice = raw.items[body_start..];
                if (std.mem.endsWith(u8, body_slice, "\r\n0\r\n\r\n") or std.mem.eql(u8, body_slice, "0\r\n\r\n")) {
                    break;
                }
            }
        }
    }

    if (raw.items.len == 0) return error.EmptyResponse;

    const parsed = parseResponse(raw.items);
    if (parsed.status_code == 0) return error.InvalidHttpResponse;

    const final_body: []u8 = blk: {
        if (header_info) |info| {
            const headers = raw.items[0..info.end];
            if (isChunked(headers)) {
                break :blk try decodeChunked(allocator, parsed.body);
            }
            if (parseContentLength(headers)) |clen| {
                const actual_len = @min(clen, parsed.body.len);
                break :blk try allocator.dupe(u8, parsed.body[0..actual_len]);
            }
        }
        break :blk try allocator.dupe(u8, parsed.body);
    };

    return HttpResponse{
        .status_code = parsed.status_code,
        .body = final_body,
        .allocator = allocator,
        .raw_buffer = final_body,
    };
}

pub fn request(allocator: std.mem.Allocator, host: []const u8, port: u16, method: std.http.Method, path: []const u8) !HttpResponse {
    return requestWithTimeout(allocator, host, port, method, path, DEFAULT_TIMEOUT_MS);
}

pub fn getWithTimeout(allocator: std.mem.Allocator, host: []const u8, port: u16, path: []const u8, timeout_ms: u32) !HttpResponse {
    return requestWithTimeout(allocator, host, port, .GET, path, timeout_ms);
}

pub fn get(allocator: std.mem.Allocator, host: []const u8, port: u16, path: []const u8) !HttpResponse {
    return request(allocator, host, port, .GET, path);
}

pub const ParsedHttp = struct {
    status_code: u16,
    body: []const u8,
};

pub fn parseResponse(raw: []const u8) ParsedHttp {
    var status_code: u16 = 0;
    var body_slice: []const u8 = "";

    if (raw.len >= 12 and std.mem.startsWith(u8, raw, "HTTP/1.")) {
        const code_str = raw[9..12];
        status_code = std.fmt.parseInt(u16, code_str, 10) catch 0;

        if (std.mem.indexOf(u8, raw, "\r\n\r\n")) |header_end| {
            body_slice = raw[header_end + 4 ..];
        } else if (std.mem.indexOf(u8, raw, "\n\n")) |header_end| {
            body_slice = raw[header_end + 2 ..];
        }
    }

    return .{
        .status_code = status_code,
        .body = body_slice,
    };
}

pub fn checkPort(port: u16) bool {
    const fd = net_util.connectTcp(.{ 127, 0, 0, 1 }, port) catch return false;
    net_util.closeSocket(fd);
    return true;
}
