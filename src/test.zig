comptime {
    _ = @import("main.zig");
    _ = @import("util.zig");
    _ = @import("socket.zig");
    _ = @import("ipc.zig");
    _ = @import("label.zig");
    _ = @import("signal.zig");
    _ = @import("loop.zig");
    _ = @import("terminal.zig");
    _ = @import("cfg.zig");
    _ = @import("daemonize.zig");
    _ = @import("lib.zig");
    _ = @import("client.zig");
    _ = @import("role.zig");
    if (@import("builtin").os.tag == .windows) {
        _ = @import("win/conpty.zig");
        _ = @import("win/stdio.zig");
    }
}
