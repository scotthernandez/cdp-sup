const std = @import("std");
const builtin = @import("builtin");

/// Blocking OS mutual-exclusion lock.
/// Uses Win32 SRWLOCK on Windows and pthread_mutex_t on POSIX platforms.
pub const Mutex = if (builtin.os.tag == .windows) struct {
    srw: usize = 0,

    extern "kernel32" fn AcquireSRWLockExclusive(SRWLock: *usize) callconv(.winapi) void;
    extern "kernel32" fn ReleaseSRWLockExclusive(SRWLock: *usize) callconv(.winapi) void;

    pub fn lock(self: *@This()) void {
        AcquireSRWLockExclusive(&self.srw);
    }

    pub fn unlock(self: *@This()) void {
        ReleaseSRWLockExclusive(&self.srw);
    }
} else struct {
    inner: std.c.pthread_mutex_t = std.c.PTHREAD_MUTEX_INITIALIZER,

    pub fn lock(self: *@This()) void {
        _ = std.c.pthread_mutex_lock(&self.inner);
    }

    pub fn unlock(self: *@This()) void {
        _ = std.c.pthread_mutex_unlock(&self.inner);
    }
};
