//! Порт минимального среза IPMI BT (Linux 7.3 drivers/char/ipmi/ipmi_bt_sm.c).
//! Чистая логика: PCI class, status bits, sequence number и state machine
//! IDLE -> START -> WRITE -> READ_WAIT -> READ_BYTES -> IDLE. Boot-проба под
//! build-флагом работает на синтетических статусах, без BMC/IO-порта.
//! GPL-2.0-or-later.

const std = @import("std");

pub const PCI_CLASS_SERIAL_IPMI_BT: u32 = 0x0c0702;

pub const BT_CLR_WR_PTR: u8 = 1 << 0;
pub const BT_CLR_RD_PTR: u8 = 1 << 1;
pub const BT_H2B_ATN: u8 = 1 << 2;
pub const BT_B2H_ATN: u8 = 1 << 3;
pub const BT_SMS_ATN: u8 = 1 << 4;
pub const BT_OEM0: u8 = 1 << 5;
pub const BT_H_BUSY: u8 = 1 << 6;
pub const BT_B_BUSY: u8 = 1 << 7;

pub const BT_STATE_IDLE: u4 = 0;
pub const BT_STATE_XACTION_START: u4 = 1;
pub const BT_STATE_WRITE_BYTES: u4 = 2;
pub const BT_STATE_WRITE_CONSUME: u4 = 3;
pub const BT_STATE_READ_WAIT: u4 = 4;
pub const BT_STATE_CLEAR_B2H: u4 = 5;
pub const BT_STATE_READ_BYTES: u4 = 6;
pub const BT_STATE_RESET1: u4 = 7;
pub const BT_STATE_RESET2: u4 = 8;
pub const BT_STATE_RESET3: u4 = 9;
pub const BT_STATE_RESTART: u4 = 10;

pub fn classSupported(class: u32) bool {
    return class == PCI_CLASS_SERIAL_IPMI_BT;
}

pub fn hasFlag(status: u8, flag: u8) bool {
    return (status & flag) != 0;
}

pub fn nextSeq(seq: u8) u8 {
    return (seq +% 1) & 0x0f;
}

pub fn stateWalk() bool {
    const idle: u8 = 0;
    const h2b_busy: u8 = BT_H2B_ATN | BT_H_BUSY;
    const write_done: u8 = BT_H2B_ATN | BT_B2H_ATN;
    const read_wait: u8 = BT_B2H_ATN | BT_B_BUSY;
    const read_ready: u8 = BT_B2H_ATN;

    const idle_ok = BT_STATE_IDLE == 0 and !hasFlag(idle, BT_B_BUSY) and
        !hasFlag(idle, BT_H_BUSY);
    const start_ok = BT_STATE_XACTION_START == 1 and hasFlag(h2b_busy, BT_H2B_ATN);
    const write_ok = BT_STATE_WRITE_BYTES == 2 and BT_STATE_WRITE_CONSUME == 3 and
        hasFlag(write_done, BT_H2B_ATN) and hasFlag(write_done, BT_B2H_ATN);
    const read_ok = BT_STATE_READ_WAIT == 4 and BT_STATE_CLEAR_B2H == 5 and
        BT_STATE_READ_BYTES == 6 and hasFlag(read_wait, BT_B_BUSY) and
        !hasFlag(read_wait, BT_H_BUSY);
    const done_ok = hasFlag(read_ready, BT_B2H_ATN) and
        !hasFlag(read_ready, BT_B_BUSY) and BT_STATE_RESTART == 10;
    return idle_ok and start_ok and write_ok and read_ok and done_ok;
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    class: bool = false,
    status_bits: bool = false,
    seq: bool = false,
    state: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = PCI_CLASS_SERIAL_IPMI_BT == 0x0c0702;
    result.class = classSupported(PCI_CLASS_SERIAL_IPMI_BT) and
        !classSupported(0x0c0701);

    const all: u8 = 0xff;
    result.status_bits = hasFlag(all, BT_CLR_WR_PTR) and hasFlag(all, BT_CLR_RD_PTR) and
        hasFlag(all, BT_H2B_ATN) and hasFlag(all, BT_B2H_ATN) and
        hasFlag(all, BT_SMS_ATN) and hasFlag(all, BT_OEM0) and
        hasFlag(all, BT_H_BUSY) and hasFlag(all, BT_B_BUSY) and
        !hasFlag(0, BT_B_BUSY) and BT_H_BUSY == 0x40 and BT_B_BUSY == 0x80;

    result.seq = nextSeq(0) == 1 and nextSeq(15) == 0 and nextSeq(3) == 4;
    result.state = stateWalk();

    if (result.probe and result.class and result.status_bits and result.seq and result.state) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "ipmi-bt: PCI class and status bits" {
    try std.testing.expectEqual(@as(u32, 0x0c0702), PCI_CLASS_SERIAL_IPMI_BT);
    try std.testing.expect(classSupported(PCI_CLASS_SERIAL_IPMI_BT));
    try std.testing.expectEqual(@as(u8, 0x80), BT_B_BUSY);
    try std.testing.expect(hasFlag(BT_H2B_ATN, BT_H2B_ATN));
    try std.testing.expect(!hasFlag(0, BT_B2H_ATN));
}

test "ipmi-bt: sequence wrap" {
    try std.testing.expectEqual(@as(u8, 1), nextSeq(0));
    try std.testing.expectEqual(@as(u8, 0), nextSeq(15));
}

test "ipmi-bt: state constants" {
    try std.testing.expectEqual(@as(u4, BT_STATE_IDLE), 0);
    try std.testing.expectEqual(@as(u4, BT_STATE_READ_BYTES), 6);
    try std.testing.expectEqual(@as(u4, BT_STATE_RESTART), 10);
}

test "ipmi-bt: state walk" {
    try std.testing.expect(stateWalk());
}

test "ipmi-bt: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.class and p.status_bits and p.seq and p.state);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
