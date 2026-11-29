//! Порт минимального среза IPMI KCS (Linux 7.3 drivers/char/ipmi/ipmi_kcs_sm.c).
//! Чистая логика: PCI class, control codes, status bits и переход
//! IDLE -> WRITE -> READ -> IDLE. Boot-проба под build-флагом проверяет только
//! host-тестируемую логику, без real BMC/IO-порта и preemption.
//! GPL-2.0-or-later.

const std = @import("std");

pub const PCI_CLASS_SERIAL_IPMI: u32 = 0x0c0700;
pub const PCI_CLASS_SERIAL_IPMI_SMIC: u32 = 0x0c0700;
pub const PCI_CLASS_SERIAL_IPMI_KCS: u32 = 0x0c0701;
pub const PCI_CLASS_SERIAL_IPMI_BT: u32 = 0x0c0702;

pub const KCS_GET_STATUS_ABORT: u8 = 0x60;
pub const KCS_WRITE_START: u8 = 0x61;
pub const KCS_WRITE_END: u8 = 0x62;
pub const KCS_READ_BYTE: u8 = 0x68;

pub const KCS_IDLE_STATE: u2 = 0;
pub const KCS_READ_STATE: u2 = 1;
pub const KCS_WRITE_STATE: u2 = 2;
pub const KCS_ERROR_STATE: u2 = 3;

pub const STATUS_ATN: u8 = 1 << 2;
pub const STATUS_IBF: u8 = 1 << 1;
pub const STATUS_OBF: u8 = 1 << 0;

pub fn classSupported(class: u32) bool {
    return class == PCI_CLASS_SERIAL_IPMI_KCS;
}

pub fn statusState(status: u8) u2 {
    return @truncate(status >> 6);
}

pub fn statusAtn(status: u8) bool {
    return (status & STATUS_ATN) != 0;
}

pub fn statusIbf(status: u8) bool {
    return (status & STATUS_IBF) != 0;
}

pub fn statusObf(status: u8) bool {
    return (status & STATUS_OBF) != 0;
}

pub fn validCommand(code: u8) bool {
    return code == KCS_GET_STATUS_ABORT or code == KCS_WRITE_START or
        code == KCS_WRITE_END or code == KCS_READ_BYTE;
}

pub fn stateWalk() bool {
    const idle_status: u8 = 0x00;
    const write_status: u8 = (@as(u8, KCS_WRITE_STATE) << 6) | STATUS_IBF;
    const read_status: u8 = (@as(u8, KCS_READ_STATE) << 6) | STATUS_OBF;
    const done_status: u8 = @as(u8, KCS_IDLE_STATE) << 6;

    const idle_ok = statusState(idle_status) == KCS_IDLE_STATE and
        !statusIbf(idle_status) and !statusObf(idle_status);
    const write_ok = KCS_WRITE_START == 0x61 and
        statusState(write_status) == KCS_WRITE_STATE and statusIbf(write_status);
    const read_ok = KCS_WRITE_END == 0x62 and
        statusState(read_status) == KCS_READ_STATE and statusObf(read_status);
    const done_ok = KCS_READ_BYTE == 0x68 and
        statusState(done_status) == KCS_IDLE_STATE and !statusObf(done_status);
    return idle_ok and write_ok and read_ok and done_ok;
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    class: bool = false,
    status_bits: bool = false,
    cmd: bool = false,
    state: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = PCI_CLASS_SERIAL_IPMI == 0x0c0700 and
        PCI_CLASS_SERIAL_IPMI_KCS == 0x0c0701 and PCI_CLASS_SERIAL_IPMI_BT == 0x0c0702;
    result.class = classSupported(PCI_CLASS_SERIAL_IPMI_KCS) and
        !classSupported(PCI_CLASS_SERIAL_IPMI_BT) and
        !classSupported(PCI_CLASS_SERIAL_IPMI_SMIC);

    const error_status: u8 = (@as(u8, KCS_ERROR_STATE) << 6) | STATUS_ATN;
    result.status_bits = statusState(error_status) == KCS_ERROR_STATE and
        statusAtn(error_status) and statusIbf(0x02) and statusObf(0x01) and
        statusState(0x80) == KCS_WRITE_STATE;

    result.cmd = validCommand(KCS_GET_STATUS_ABORT) and validCommand(KCS_WRITE_START) and
        validCommand(KCS_WRITE_END) and validCommand(KCS_READ_BYTE) and
        !validCommand(0x00) and KCS_GET_STATUS_ABORT == 0x60;
    result.state = stateWalk();

    if (result.probe and result.class and result.status_bits and result.cmd and result.state) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "ipmi-kcs: PCI class and constants" {
    try std.testing.expectEqual(@as(u32, 0x0c0701), PCI_CLASS_SERIAL_IPMI_KCS);
    try std.testing.expect(classSupported(PCI_CLASS_SERIAL_IPMI_KCS));
    try std.testing.expect(!classSupported(PCI_CLASS_SERIAL_IPMI_BT));
    try std.testing.expectEqual(@as(u8, 0x60), KCS_GET_STATUS_ABORT);
}

test "ipmi-kcs: status decode" {
    try std.testing.expectEqual(@as(u2, KCS_IDLE_STATE), statusState(0x00));
    try std.testing.expectEqual(@as(u2, KCS_READ_STATE), statusState(0x40));
    try std.testing.expectEqual(@as(u2, KCS_WRITE_STATE), statusState(0x80));
    try std.testing.expectEqual(@as(u2, KCS_ERROR_STATE), statusState(0xc0));
    try std.testing.expect(statusAtn(STATUS_ATN));
    try std.testing.expect(statusIbf(STATUS_IBF));
    try std.testing.expect(statusObf(STATUS_OBF));
}

test "ipmi-kcs: command codes" {
    try std.testing.expect(validCommand(KCS_WRITE_START));
    try std.testing.expect(validCommand(KCS_WRITE_END));
    try std.testing.expect(validCommand(KCS_READ_BYTE));
    try std.testing.expect(!validCommand(0x01));
}

test "ipmi-kcs: state walk" {
    try std.testing.expect(stateWalk());
}

test "ipmi-kcs: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.class and p.status_bits and p.cmd and p.state);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
