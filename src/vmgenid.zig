//! Порт минимального среза vmgenid (Linux 7.3 drivers/virt/vmgenid.c).
//! Чистая логика: канонический GUID на 16 байт, ADDR low/high, состояние
//! this_id/next_id и notify только при изменении ID. Boot-проба под build-флагом
//! проверяет только host-тестируемую логику, без ACPI/GPE и random.c.
//! GPL-2.0.

const std = @import("std");

pub const VMGENID_SIZE: usize = 16;
pub const ACPI_VMGENCTR: []const u8 = "VMGENCTR";
pub const ACPI_VM_GEN_COUNTER: []const u8 = "VM_GEN_COUNTER";
pub const TEST_GUID: []const u8 = "324e6eaf-d1d1-4bf6-bf41-b9bb6c91fb87";

pub const State = struct {
    this_id: [VMGENID_SIZE]u8 = std.mem.zeroes([VMGENID_SIZE]u8),
    next_id: [VMGENID_SIZE]u8 = std.mem.zeroes([VMGENID_SIZE]u8),

    pub fn init(next: [VMGENID_SIZE]u8) State {
        return .{ .this_id = next, .next_id = next };
    }

    pub fn updateNext(self: *State, next: [VMGENID_SIZE]u8) void {
        self.next_id = next;
    }

    pub fn notify(self: *State) bool {
        const old = self.this_id;
        self.this_id = self.next_id;
        return !std.mem.eql(u8, old[0..], self.this_id[0..]);
    }
};

fn hexNibble(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

pub fn parseGuid(text: []const u8) ![VMGENID_SIZE]u8 {
    if (text.len != 36) return error.InvalidGuid;
    var result: [VMGENID_SIZE]u8 = undefined;
    var byte_index: usize = 0;
    var high: ?u8 = null;
    for (text, 0..) |c, i| {
        if (c == '-') {
            if (i != 8 and i != 13 and i != 18 and i != 23) return error.InvalidGuid;
            if (high != null) return error.InvalidGuid;
            continue;
        }
        const nibble = hexNibble(c) orelse return error.InvalidGuid;
        if (high) |h| {
            result[byte_index] = (h << 4) | nibble;
            byte_index += 1;
            high = null;
        } else {
            high = nibble;
        }
    }
    if (byte_index != VMGENID_SIZE or high != null) return error.InvalidGuid;
    return result;
}

pub fn validGuid(text: []const u8) bool {
    _ = parseGuid(text) catch return false;
    return true;
}

pub fn combineAddr(low: u64, high: u64) u64 {
    return (low & 0xffff_ffff) | ((high & 0xffff_ffff) << 32);
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    guid: bool = false,
    addr: bool = false,
    notify: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = VMGENID_SIZE == 16 and
        std.mem.eql(u8, ACPI_VMGENCTR, "VMGENCTR") and
        std.mem.eql(u8, ACPI_VM_GEN_COUNTER, "VM_GEN_COUNTER");

    const guid = parseGuid(TEST_GUID) catch return result;
    result.guid = validGuid(TEST_GUID) and !validGuid("324e6eaf-d1d1-4bf6-bf41-b9bb6c91fb8") and
        guid[0] == 0x32 and guid[15] == 0x87;

    result.addr = combineAddr(0x1000, 0x20) == 0x0000_0020_0000_1000 and
        combineAddr(0xffffffff, 0x1) == 0x0000_0001_ffff_ffff;

    var state = State.init(guid);
    const unchanged = state.notify();
    var changed = guid;
    changed[0] ^= 0xff;
    state.updateNext(changed);
    const changed_first = state.notify();
    const changed_again = state.notify();
    result.notify = !unchanged and changed_first and !changed_again and
        std.mem.eql(u8, state.this_id[0..], changed[0..]);

    if (result.probe and result.guid and result.addr and result.notify) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "vmgenid: constants and GUID parse" {
    try std.testing.expectEqual(@as(usize, 16), VMGENID_SIZE);
    const guid = try parseGuid(TEST_GUID);
    try std.testing.expectEqual(@as(u8, 0x32), guid[0]);
    try std.testing.expectEqual(@as(u8, 0x87), guid[15]);
}

test "vmgenid: invalid GUID rejected" {
    try std.testing.expect(!validGuid("324e6eaf-d1d1-4bf6-bf41-b9bb6c91fb8"));
    try std.testing.expect(!validGuid("324e6eafd1d14bf6bf41b9bb6c91fb87"));
    try std.testing.expect(!validGuid("324e6eaf-d1d1-4bf6-bf41-b9bb6c91fb8z"));
}

test "vmgenid: ADDR low and high combine" {
    try std.testing.expectEqual(@as(u64, 0x0000_0020_0000_1000), combineAddr(0x1000, 0x20));
    try std.testing.expectEqual(@as(u64, 0x0000_0001_ffff_ffff), combineAddr(0xffffffff, 0x1));
}

test "vmgenid: notify on change" {
    const guid = try parseGuid(TEST_GUID);
    var state = State.init(guid);
    try std.testing.expect(!state.notify());
    var changed = guid;
    changed[3] ^= 0x01;
    state.updateNext(changed);
    try std.testing.expect(state.notify());
    try std.testing.expect(!state.notify());
    try std.testing.expect(std.mem.eql(u8, state.this_id[0..], changed[0..]));
}

test "vmgenid: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.guid and p.addr and p.notify);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
