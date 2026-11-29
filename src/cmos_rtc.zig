//! Порт минимального среза mc146818rtc/CMOS RTC (Linux 7.3
//! drivers/rtc/rtc-mc146818-lib.c, drivers/rtc/rtc-cmos.c).
//! Чистая логика: регистры 0..13, биты UIP/DM_BINARY/24H/VRT, BCD-преобразование
//! и нормализация времени. Boot-проба под build-флагом проверяет только
//! host-тестируемую логику, без реального CMOS/IO-порта.
//! GPL-2.0-or-later.

const std = @import("std");

pub const RTC_SECONDS: usize = 0;
pub const RTC_MINUTES: usize = 2;
pub const RTC_HOURS: usize = 4;
pub const RTC_DAY_OF_MONTH: usize = 7;
pub const RTC_MONTH: usize = 8;
pub const RTC_YEAR: usize = 9;
pub const RTC_REG_A: usize = 10;
pub const RTC_REG_B: usize = 11;
pub const RTC_REG_C: usize = 12;
pub const RTC_REG_D: usize = 13;

pub const RTC_UIP: u8 = 1 << 7;
pub const RTC_DM_BINARY: u8 = 1 << 2;
pub const RTC_24H: u8 = 1 << 1;
pub const RTC_VRT: u8 = 1 << 7;

pub const Time = struct {
    sec: u8 = 0,
    min: u8 = 0,
    hour: u8 = 0,
    mday: u8 = 0,
    mon: u8 = 0,
    year: u8 = 0,
};

pub fn bcdValid(value: u8) bool {
    return (value >> 4) <= 9 and (value & 0x0f) <= 9;
}

pub fn bcdToBin(value: u8) u8 {
    return (value >> 4) * 10 + (value & 0x0f);
}

pub fn binToBcd(value: u8) u8 {
    return ((value / 10) << 4) | (value % 10);
}

pub fn busy(regs: *const [14]u8) bool {
    return (regs[RTC_REG_A] & RTC_UIP) != 0;
}

pub fn validRam(regs: *const [14]u8) bool {
    return (regs[RTC_REG_D] & RTC_VRT) != 0;
}

pub fn binaryMode(regs: *const [14]u8) bool {
    return (regs[RTC_REG_B] & RTC_DM_BINARY) != 0;
}

pub fn hour24Mode(regs: *const [14]u8) bool {
    return (regs[RTC_REG_B] & RTC_24H) != 0;
}

pub fn decodeTime(regs: *const [14]u8) Time {
    var result = Time{
        .sec = regs[RTC_SECONDS],
        .min = regs[RTC_MINUTES],
        .hour = regs[RTC_HOURS],
        .mday = regs[RTC_DAY_OF_MONTH],
        .mon = regs[RTC_MONTH],
        .year = regs[RTC_YEAR],
    };
    if (!binaryMode(regs)) {
        result.sec = bcdToBin(result.sec);
        result.min = bcdToBin(result.min);
        result.hour = bcdToBin(result.hour);
        result.mday = bcdToBin(result.mday);
        result.mon = bcdToBin(result.mon);
        result.year = bcdToBin(result.year);
    }
    if (result.year <= 69) result.year += 100;
    if (result.mon > 0) result.mon -= 1;
    return result;
}

pub fn timeValid(t: Time) bool {
    return t.sec <= 59 and t.min <= 59 and t.hour <= 23 and
        t.mday >= 1 and t.mday <= 31 and t.mon <= 11;
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    bcd: bool = false,
    bits: bool = false,
    time: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = RTC_SECONDS == 0 and RTC_MINUTES == 2 and RTC_HOURS == 4 and
        RTC_DAY_OF_MONTH == 7 and RTC_MONTH == 8 and RTC_YEAR == 9 and
        RTC_REG_A == 10 and RTC_REG_B == 11 and RTC_REG_C == 12 and RTC_REG_D == 13;

    result.bcd = bcdValid(0x59) and !bcdValid(0x5a) and
        bcdToBin(0x34) == 34 and binToBcd(56) == 0x56;

    var regs: [14]u8 = std.mem.zeroes([14]u8);
    regs[RTC_SECONDS] = 0x34;
    regs[RTC_MINUTES] = 0x56;
    regs[RTC_HOURS] = 0x12;
    regs[RTC_DAY_OF_MONTH] = 0x29;
    regs[RTC_MONTH] = 0x11;
    regs[RTC_YEAR] = 0x26;
    regs[RTC_REG_A] = 0x20;
    regs[RTC_REG_B] = RTC_24H;
    regs[RTC_REG_D] = RTC_VRT;
    const zero_regs: [14]u8 = std.mem.zeroes([14]u8);
    result.bits = validRam(&regs) and !busy(&regs) and hour24Mode(&regs) and
        !binaryMode(&regs) and !validRam(&zero_regs);

    const decoded = decodeTime(&regs);
    result.time = timeValid(decoded) and decoded.sec == 34 and decoded.min == 56 and
        decoded.hour == 12 and decoded.mday == 29 and decoded.mon == 10 and
        decoded.year == 126;

    var binary_regs: [14]u8 = std.mem.zeroes([14]u8);
    binary_regs[RTC_SECONDS] = 5;
    binary_regs[RTC_MINUTES] = 6;
    binary_regs[RTC_HOURS] = 7;
    binary_regs[RTC_DAY_OF_MONTH] = 8;
    binary_regs[RTC_MONTH] = 9;
    binary_regs[RTC_YEAR] = 99;
    binary_regs[RTC_REG_A] = 0x20;
    binary_regs[RTC_REG_B] = RTC_DM_BINARY | RTC_24H;
    binary_regs[RTC_REG_D] = RTC_VRT;
    const binary = decodeTime(&binary_regs);
    result.time = result.time and binaryMode(&binary_regs) and binary.sec == 5 and
        binary.mon == 8 and binary.year == 99;

    if (result.probe and result.bcd and result.bits and result.time) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "cmos-rtc: register offsets and bits" {
    try std.testing.expectEqual(@as(u8, 0x80), RTC_UIP);
    try std.testing.expectEqual(@as(u8, 0x04), RTC_DM_BINARY);
    try std.testing.expectEqual(@as(u8, 0x02), RTC_24H);
    try std.testing.expectEqual(@as(u8, 0x80), RTC_VRT);
}

test "cmos-rtc: bcd conversion" {
    try std.testing.expect(bcdValid(0x59));
    try std.testing.expect(!bcdValid(0x5a));
    try std.testing.expectEqual(@as(u8, 34), bcdToBin(0x34));
    try std.testing.expectEqual(@as(u8, 0x56), binToBcd(56));
}

test "cmos-rtc: status bits" {
    var regs: [14]u8 = std.mem.zeroes([14]u8);
    regs[RTC_REG_A] = RTC_UIP;
    regs[RTC_REG_B] = RTC_24H;
    regs[RTC_REG_D] = RTC_VRT;
    try std.testing.expect(busy(&regs));
    try std.testing.expect(validRam(&regs));
    try std.testing.expect(hour24Mode(&regs));
    try std.testing.expect(!binaryMode(&regs));
}

test "cmos-rtc: time decode" {
    var regs: [14]u8 = std.mem.zeroes([14]u8);
    regs[RTC_SECONDS] = 0x12;
    regs[RTC_MINUTES] = 0x34;
    regs[RTC_HOURS] = 0x09;
    regs[RTC_DAY_OF_MONTH] = 0x01;
    regs[RTC_MONTH] = 0x12;
    regs[RTC_YEAR] = 0x26;
    regs[RTC_REG_B] = RTC_24H;
    const t = decodeTime(&regs);
    try std.testing.expectEqual(@as(u8, 12), t.sec);
    try std.testing.expectEqual(@as(u8, 34), t.min);
    try std.testing.expectEqual(@as(u8, 9), t.hour);
    try std.testing.expectEqual(@as(u8, 11), t.mon);
    try std.testing.expectEqual(@as(u8, 126), t.year);
    try std.testing.expect(timeValid(t));
}

test "cmos-rtc: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.bcd and p.bits and p.time);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
