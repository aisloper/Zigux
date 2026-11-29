//! Порт минимального среза i6300ESB watchdog (Linux 7.3 drivers/watchdog/i6300esb.c).
//! Чистая логика: PCI ID, config/lock регистры, последовательность unlock,
//! кодирование heartbeat и reload register. Boot-проба под build-флагом
//! проверяет только host-тестируемую логику, без включения RealWatchdog.
//! Источник: drivers/watchdog/i6300esb.c, include/linux/pci_ids.h.
//! GPL-2.0-or-later.

const std = @import("std");

pub const PCI_VENDOR_INTEL: u16 = 0x8086;
pub const PCI_DEVICE_ESB9: u16 = 0x25ab;
pub const BAR_SIZE: u16 = 0x10;

pub const CONFIG_REG: u8 = 0x60;
pub const LOCK_REG: u8 = 0x68;
pub const TIMER1_REG: u8 = 0x00;
pub const TIMER2_REG: u8 = 0x04;
pub const GINT_STATUS_REG: u8 = 0x08;
pub const RELOAD_REG: u8 = 0x0c;

pub const WDT_FUNC: u8 = 1 << 2;
pub const WDT_ENABLE: u8 = 1 << 1;
pub const WDT_LOCK: u8 = 1 << 0;

pub const WDT_REBOOT: u16 = 1 << 5;
pub const WDT_FREQ: u16 = 1 << 2;
pub const WDT_INTTYPE_MASK: u16 = 0x03;
pub const WDT_INTTYPE_DISABLED: u16 = 0x03;

pub const WDT_TIMEOUT: u16 = 1 << 9;
pub const WDT_RELOAD: u16 = 1 << 8;

pub const UNLOCK1: u16 = 0x80;
pub const UNLOCK2: u16 = 0x86;

pub const HEARTBEAT_MIN: u32 = 1;
pub const HEARTBEAT_MAX: u32 = 2046;
pub const HEARTBEAT_DEFAULT: u32 = 30;
pub const HEARTBEAT_SHIFT: u5 = 9;

pub fn isSupported(vendor: u16, device: u16) bool {
    return vendor == PCI_VENDOR_INTEL and device == PCI_DEVICE_ESB9;
}

pub fn putLe16(out: []u8, value: u16) void {
    out[0] = @truncate(value);
    out[1] = @truncate(value >> 8);
}

pub fn getLe16(input: []const u8) u16 {
    return @as(u16, input[0]) | (@as(u16, input[1]) << 8);
}

pub fn encodeConfig(reboot: bool, freq: bool, int_type: u16) u16 {
    var value: u16 = int_type & WDT_INTTYPE_MASK;
    if (reboot) value |= WDT_REBOOT;
    if (freq) value |= WDT_FREQ;
    return value;
}

pub fn encodeLock(enable: bool, lock: bool, func: bool) u8 {
    var value: u8 = 0;
    if (enable) value |= WDT_ENABLE;
    if (lock) value |= WDT_LOCK;
    if (func) value |= WDT_FUNC;
    return value;
}

pub fn lockEnabled(value: u8) bool {
    return (value & WDT_ENABLE) != 0;
}

pub fn lockLocked(value: u8) bool {
    return (value & WDT_LOCK) != 0;
}

pub fn encodeUnlock(out: *[2]u16) void {
    out[0] = UNLOCK1;
    out[1] = UNLOCK2;
}

pub fn heartbeatValid(seconds: u32) bool {
    return seconds >= HEARTBEAT_MIN and seconds <= HEARTBEAT_MAX;
}

pub fn heartbeatTicks(seconds: u32) u32 {
    return seconds << HEARTBEAT_SHIFT;
}

pub fn reloadValue(timed_out: bool, reload: bool) u16 {
    var value: u16 = 0;
    if (timed_out) value |= WDT_TIMEOUT;
    if (reload) value |= WDT_RELOAD;
    return value;
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    bar: bool = false,
    cfg: bool = false,
    lock: bool = false,
    unlock: bool = false,
    heartbeat: bool = false,
    reload: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = isSupported(PCI_VENDOR_INTEL, PCI_DEVICE_ESB9);
    result.bar = BAR_SIZE == 0x10 and CONFIG_REG == 0x60 and LOCK_REG == 0x68 and
        TIMER1_REG == 0x00 and TIMER2_REG == 0x04 and GINT_STATUS_REG == 0x08 and
        RELOAD_REG == 0x0c;

    var cfg_raw: [2]u8 = std.mem.zeroes([2]u8);
    const cfg_word = encodeConfig(false, false, WDT_INTTYPE_DISABLED);
    putLe16(&cfg_raw, cfg_word);
    result.cfg = cfg_word == 0x0003 and getLe16(&cfg_raw) == 0x0003 and
        encodeConfig(true, true, 0x02) == (WDT_REBOOT | WDT_FREQ | 0x02);

    const disabled = encodeLock(false, false, false);
    const enabled = encodeLock(true, false, true);
    const locked = encodeLock(false, true, false);
    result.lock = disabled == 0 and lockEnabled(enabled) and
        !lockEnabled(disabled) and lockLocked(locked) and !lockLocked(disabled) and
        (enabled & WDT_FUNC) != 0;

    var unlock: [2]u16 = std.mem.zeroes([2]u16);
    encodeUnlock(&unlock);
    result.unlock = unlock[0] == UNLOCK1 and unlock[1] == UNLOCK2 and
        unlock[0] != unlock[1];

    result.heartbeat = heartbeatValid(HEARTBEAT_DEFAULT) and
        !heartbeatValid(HEARTBEAT_MIN - 1) and !heartbeatValid(HEARTBEAT_MAX + 1) and
        heartbeatTicks(HEARTBEAT_DEFAULT) == 0x3c00;

    result.reload = reloadValue(true, true) == 0x0300 and
        reloadValue(false, true) == 0x0100 and
        (reloadValue(true, false) & WDT_TIMEOUT) != 0;

    if (result.probe and result.bar and result.cfg and result.lock and
        result.unlock and result.heartbeat and result.reload)
    {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "i6300esb: PCI ID and bar" {
    try std.testing.expect(isSupported(0x8086, 0x25ab));
    try std.testing.expect(!isSupported(0x8086, 0x25aa));
    try std.testing.expectEqual(@as(u16, 0x10), BAR_SIZE);
}

test "i6300esb: config register encoding" {
    try std.testing.expectEqual(@as(u16, 0x0003), encodeConfig(false, false, WDT_INTTYPE_DISABLED));
    try std.testing.expectEqual(@as(u16, WDT_REBOOT | WDT_FREQ | 0x02), encodeConfig(true, true, 0x02));
    var raw: [2]u8 = std.mem.zeroes([2]u8);
    putLe16(&raw, encodeConfig(false, false, WDT_INTTYPE_DISABLED));
    try std.testing.expectEqual(@as(u16, 0x0003), getLe16(&raw));
}

test "i6300esb: lock register bits" {
    try std.testing.expectEqual(@as(u8, 0), encodeLock(false, false, false));
    try std.testing.expect(lockEnabled(encodeLock(true, false, true)));
    try std.testing.expect(lockLocked(encodeLock(false, true, false)));
    try std.testing.expect(!lockEnabled(encodeLock(false, true, true)));
}

test "i6300esb: unlock sequence and heartbeat" {
    var unlock: [2]u16 = std.mem.zeroes([2]u16);
    encodeUnlock(&unlock);
    try std.testing.expectEqual(@as(u16, 0x80), unlock[0]);
    try std.testing.expectEqual(@as(u16, 0x86), unlock[1]);
    try std.testing.expect(heartbeatValid(HEARTBEAT_DEFAULT));
    try std.testing.expect(!heartbeatValid(0));
    try std.testing.expect(!heartbeatValid(2047));
    try std.testing.expectEqual(@as(u32, 0x3c00), heartbeatTicks(HEARTBEAT_DEFAULT));
}

test "i6300esb: reload bits and boot probe" {
    try std.testing.expectEqual(@as(u16, 0x0300), reloadValue(true, true));
    try std.testing.expectEqual(@as(u16, 0x0100), reloadValue(false, true));
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.bar and p.cfg and p.lock and p.unlock and
        p.heartbeat and p.reload);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
