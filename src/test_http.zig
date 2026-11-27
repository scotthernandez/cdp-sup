const std = @import("std");
const http = @import("http.zig");
const testing = std.testing;

test "HTTP: parseResponse correctly parses status 200 OK and body" {
    const raw_response =
        "HTTP/1.1 200 OK\r\n" ++
        "Content-Type: application/json; charset=UTF-8\r\n" ++
        "Content-Length: 42\r\n" ++
        "\r\n" ++
        "{\"Browser\":\"Chrome/155.0\",\"status\":\"ok\"}";

    const parsed = http.parseResponse(raw_response);
    try testing.expectEqual(@as(u16, 200), parsed.status_code);
    try testing.expectEqualStrings("{\"Browser\":\"Chrome/155.0\",\"status\":\"ok\"}", parsed.body);
}

test "HTTP: parseResponse correctly parses 404 Not Found" {
    const raw_response =
        "HTTP/1.1 404 Not Found\r\n" ++
        "Connection: close\r\n" ++
        "\r\n" ++
        "Target not found";

    const parsed = http.parseResponse(raw_response);
    try testing.expectEqual(@as(u16, 404), parsed.status_code);
    try testing.expectEqualStrings("Target not found", parsed.body);
}

test "HTTP: parseResponse correctly handles newline-only headers" {
    const raw_response =
        "HTTP/1.1 500 Internal Server Error\n" ++
        "Server: cdp-sup\n\n" ++
        "internal error";

    const parsed = http.parseResponse(raw_response);
    try testing.expectEqual(@as(u16, 500), parsed.status_code);
    try testing.expectEqualStrings("internal error", parsed.body);
}

test "HTTP: parseResponse handles malformed or incomplete payload" {
    const malformed = "GARBAGE DATA NO HTTP";
    const parsed = http.parseResponse(malformed);
    try testing.expectEqual(@as(u16, 0), parsed.status_code);
    try testing.expectEqualStrings("", parsed.body);
}


test "HTTP: decodeChunked handles multi-chunk payload cleanly" {
    const allocator = testing.allocator;
    const chunked = "5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n";
    const decoded = try http.decodeChunked(allocator, chunked);
    defer allocator.free(decoded);
    try testing.expectEqualStrings("hello world", decoded);
}

test "HTTP: parseResponse handles payloads exceeding 64 KiB" {
    const allocator = testing.allocator;
    const header = "HTTP/1.1 200 OK\r\nContent-Length: 80000\r\n\r\n";
    const total_len = header.len + 80000;
    const buf = try allocator.alloc(u8, total_len);
    defer allocator.free(buf);
    @memcpy(buf[0..header.len], header);
    @memset(buf[header.len..], 'x');

    const parsed = http.parseResponse(buf);
    try testing.expectEqual(@as(u16, 200), parsed.status_code);
    try testing.expectEqual(@as(usize, 80000), parsed.body.len);
}
