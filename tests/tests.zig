// SPDX-License-Identifier: GPL-2.0-or-later
test {
    _ = @import("choices.zig");
    _ = @import("disk_test.zig");
    _ = @import("changes");
    _ = @import("store_test.zig");
    _ = @import("counts.zig");
    _ = @import("life_test.zig");
    _ = @import("reductions_test.zig");
}
