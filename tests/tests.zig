// SPDX-License-Identifier: GPL-2.0-or-later
test {
    _ = @import("choices.zig");
    _ = @import("disk_test.zig");
    _ = @import("changes");
    _ = @import("store_test.zig");
    _ = @import("cuts_test.zig");
    _ = @import("life_test.zig");
}
