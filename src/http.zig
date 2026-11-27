const std = @import("std");
const main = @import("main.zig");

pub const HttpResponse = struct {
    status_code: u16,
    body: []const u8,
    allocator: std.mem.Allocator,
    raw_buffer: []const u8,

    pub fn deinit(self: *HttpResponse) void {
        self.allocator.free(self.raw_buffer);
    }
};

pub fn request(allocator: std.mem.Allocator, host: []const u8, port: u16, method: std.http.Method, path: []const u8) !HttpResponse {
    var client = std.http.Client{
        .allocator = allocator,
        .io = main.io,
    };
    defer client.deinit();

    var url_buf: [1024]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buf, "http://{s}:{d}{s}", .{ host, port, path });

    var resp_buf: [64 * 1024]u8 = undefined;
    var writer = std.Io.Writer.fixed(&resp_buf);

    const has_body = (method == .PUT or method == .POST or method == .PATCH);
    const payload: ?[]const u8 = if (has_body) "" else null;

    const res = try client.fetch(.{
        .location = .{ .url = url },
        .method = method,
        .payload = payload,
        .keep_alive = false,
        .response_writer = &writer,
    });

    const body_copy = try allocator.dupe(u8, resp_buf[0..writer.end]);
    const status_val: u16 = @intFromEnum(res.status);

    return HttpResponse{
        .status_code = status_val,
        .body = body_copy,
        .allocator = allocator,
        .raw_buffer = body_copy,
    };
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
    const net = std.Io.net;
    const addr = net.IpAddress.parse("127.0.0.1", port) catch return false;
    const stream = addr.connect(main.io, .{ .mode = .stream }) catch return false;
    _ = std.c.close(stream.socket.handle);
    return true;
}
