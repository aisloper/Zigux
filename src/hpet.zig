//! Порт минимального среза HPET (Linux 7.3 arch/x86/include/asm/hpet.h,
//! arch/x86/kernel/hpet.c, include/linux/hpet.h). Чистая логика: ID/period,
//! general config, timer config/compare/route и 32-bit wrapping delta.
//! Boot-проба работает на синтетических регистрах, без реального MMIO.
//! GPL-2.0-or-later.

const std = @import("std");

pub const HPET_ID: u16 = 0x000;
pub const HPET_PERIOD: u16 = 0x004;
pub const HPET_CFG: u16 = 0x010;
pub const HPET_STATUS: u16 = 0x020;
pub const HPET_COUNTER: u16 = 0x0f0;

pub const HPET_ID_REV: u32 = 0x0000_00ff;
pub const HPET_ID_NUMBER: u32 = 0x0000_1f00;
pub const HPET_ID_NUMBER_SHIFT: u5 = 8;
pub const HPET_ID_64BIT: u32 = 0x0000_2000;
pub const HPET_ID_LEGSUP: u32 = 0x0000_8000;
pub const HPET_ID_VENDOR: u32 = 0xffff_0000;
pub const HPET_ID_VENDOR_SHIFT: u5 = 16;

pub const HPET_CFG_ENABLE: u32 = 0x001;
pub const HPET_CFG_LEGACY: u32 = 0x002;

pub const HPET_TN_LEVEL: u32 = 0x0002;
pub const HPET_TN_ENABLE: u32 = 0x0004;
pub const HPET_TN_PERIODIC: u32 = 0x0008;
pub const HPET_TN_PERIODIC_CAP: u32 = 0x0010;
pub const HPET_TN_64BIT_CAP: u32 = 0x0020;
pub const HPET_TN_SETVAL: u32 = 0x0040;
pub const HPET_TN_32BIT: u32 = 0x0100;
pub const HPET_TN_ROUTE: u32 = 0x3e00;
pub const HPET_TN_FSB: u32 = 0x4000;
pub const HPET_TN_FSB_CAP: u32 = 0x8000;
pub const HPET_TN_ROUTE_SHIFT: u5 = 9;

pub const HPET_MIN_CYCLES: u32 = 128;

pub fn timerCfg(n: u5) u16 {
    return 0x100 + @as(u16, n) * 0x20;
}

pub fn timerCmp(n: u5) u16 {
    return 0x108 + @as(u16, n) * 0x20;
}

pub fn timerRoute(n: u5) u16 {
    return 0x110 + @as(u16, n) * 0x20;
}

pub fn revision(id: u32) u8 {
    return @truncate(id & HPET_ID_REV);
}

pub fn timerCount(id: u32) u5 {
    return @truncate((id & HPET_ID_NUMBER) >> HPET_ID_NUMBER_SHIFT);
}

pub fn vendor(id: u32) u16 {
    return @truncate((id & HPET_ID_VENDOR) >> HPET_ID_VENDOR_SHIFT);
}

pub fn has64Bit(id: u32) bool {
    return (id & HPET_ID_64BIT) != 0;
}

pub fn hasLegacyRoute(id: u32) bool {
    return (id & HPET_ID_LEGSUP) != 0;
}

pub fn routeIrq(cfg: u32) u5 {
    return @truncate((cfg & HPET_TN_ROUTE) >> HPET_TN_ROUTE_SHIFT);
}

pub fn delta32(now: u32, start: u32) u32 {
    return now -% start;
}

pub fn periodicDelta(delta: u32) u32 {
    return @max(delta, HPET_MIN_CYCLES + (HPET_MIN_CYCLES >> 1));
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    id: bool = false,
    cfg: bool = false,
    timer: bool = false,
    counter: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = HPET_ID == 0x000 and HPET_PERIOD == 0x004 and HPET_CFG == 0x010 and
        HPET_STATUS == 0x020 and HPET_COUNTER == 0x0f0 and
        timerCfg(0) == 0x100 and timerCmp(0) == 0x108 and timerRoute(0) == 0x110 and
        timerCfg(2) == 0x140 and timerCmp(2) == 0x148 and timerRoute(2) == 0x150 and
        HPET_ID_NUMBER_SHIFT == 8 and HPET_ID_VENDOR_SHIFT == 16 and
        HPET_TN_ROUTE_SHIFT == 9;

    const id: u32 = 0x0102_a201;
    result.id = revision(id) == 1 and timerCount(id) == 2 and vendor(id) == 0x0102 and
        has64Bit(id) and hasLegacyRoute(id) and
        timerCount(0) == 0 and !has64Bit(0) and !hasLegacyRoute(0);

    result.cfg = (HPET_CFG_ENABLE | HPET_CFG_LEGACY) == 3 and
        (HPET_CFG_ENABLE & HPET_CFG_LEGACY) == 0 and
        (HPET_CFG_LEGACY & 0x0000_0001) == 0;

    const tcfg: u32 = HPET_TN_ENABLE | HPET_TN_PERIODIC | HPET_TN_32BIT |
        (10 << HPET_TN_ROUTE_SHIFT);
    result.timer = (tcfg & HPET_TN_ENABLE) != 0 and
        (tcfg & HPET_TN_PERIODIC) != 0 and
        (tcfg & HPET_TN_32BIT) != 0 and
        routeIrq(tcfg) == 10 and routeIrq(0) == 0 and
        (tcfg & HPET_TN_FSB) == 0 and HPET_TN_FSB_CAP != 0 and
        HPET_TN_PERIODIC_CAP != 0 and (HPET_TN_FSB_CAP & HPET_TN_PERIODIC_CAP) == 0;

    result.counter = delta32(0x0000_0100, 0xffff_ff00) == 0x200 and
        delta32(0, 0) == 0 and periodicDelta(0) == 192 and
        periodicDelta(0x200) == 0x200 and HPET_MIN_CYCLES == 128;

    if (result.probe and result.id and result.cfg and result.timer and result.counter) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "hpet: register offsets" {
    try std.testing.expectEqual(@as(u16, 0x000), HPET_ID);
    try std.testing.expectEqual(@as(u16, 0x0f0), HPET_COUNTER);
    try std.testing.expectEqual(@as(u16, 0x100), timerCfg(0));
    try std.testing.expectEqual(@as(u16, 0x108), timerCmp(0));
    try std.testing.expectEqual(@as(u16, 0x120), timerCfg(1));
    try std.testing.expectEqual(@as(u16, 0x150), timerRoute(2));
}

test "hpet: capability decode" {
    const id: u32 = 0x0102_a201;
    try std.testing.expectEqual(@as(u8, 1), revision(id));
    try std.testing.expectEqual(@as(u5, 2), timerCount(id));
    try std.testing.expectEqual(@as(u16, 0x0102), vendor(id));
    try std.testing.expect(has64Bit(id));
    try std.testing.expect(hasLegacyRoute(id));
}

test "hpet: timer config and route" {
    const cfg: u32 = HPET_TN_ENABLE | HPET_TN_PERIODIC | (10 << HPET_TN_ROUTE_SHIFT);
    try std.testing.expect((cfg & HPET_TN_ENABLE) != 0);
    try std.testing.expect((cfg & HPET_TN_PERIODIC) != 0);
    try std.testing.expectEqual(@as(u5, 10), routeIrq(cfg));
}

test "hpet: counter delta" {
    try std.testing.expectEqual(@as(u32, 0x200), delta32(0x0000_0100, 0xffff_ff00));
    try std.testing.expectEqual(@as(u32, 192), periodicDelta(0));
}

test "hpet: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.id and p.cfg and p.timer and p.counter);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
