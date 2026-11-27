const std = @import("std");

extern "c" fn usleep(usec: c_uint) c_int;
extern "c" fn time(tloc: ?*anyopaque) i64;

pub fn sleepUs(usec: u64) void {
    _ = usleep(@intCast(usec));
}

pub fn sleepMs(ms: u64) void {
    sleepUs(ms * 1000);
}

pub fn getTimestamp() i64 {
    return time(null);
}
