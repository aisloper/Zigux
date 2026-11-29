//! Порт минимального среза IO-APIC (Linux 7.3
//! arch/x86/include/asm/io_apic.h, arch/x86/kernel/apic/io_apic.c).
//! Чистая логика: ID/version registers и 64-bit route entry (vector, delivery,
//! polarity, trigger, mask, destination). Boot-проба работает на синтетических
//! регистрах, без реального MMIO IO-APIC.
//! GPL-2.0-or-later.

const std = @import("std");

pub const IOAPIC_REG_ID: u32 = 0x00;
pub const IOAPIC_REG_VER: u32 = 0x01;
pub const IOAPIC_REG_ARB: u32 = 0x02;
pub const IOAPIC_REG_BOOT_DT: u32 = 0x03;
pub const IOAPIC_REG_TABLE: u32 = 0x10;

pub const Route = struct {
    vector: u8 = 0,
    delivery_mode: u3 = 0,
    dest_mode_logical: bool = false,
    delivery_status: bool = false,
    active_low: bool = false,
    irr: bool = false,
    is_level: bool = false,
    masked: bool = false,
    destination: u8 = 0,
};

pub fn apicId(raw: u32) u8 {
    return @truncate(raw);
}

pub fn apicVersion(raw: u32) u8 {
    return @truncate(raw);
}

pub fn apicEntries(raw: u32) u8 {
    return @truncate(raw >> 16);
}

pub fn decodeRoute(w1: u32, w2: u32) Route {
    return .{
        .vector = @truncate(w1),
        .delivery_mode = @truncate(w1 >> 8),
        .dest_mode_logical = ((w1 >> 11) & 1) != 0,
        .delivery_status = ((w1 >> 12) & 1) != 0,
        .active_low = ((w1 >> 13) & 1) != 0,
        .irr = ((w1 >> 14) & 1) != 0,
        .is_level = ((w1 >> 15) & 1) != 0,
        .masked = ((w1 >> 16) & 1) != 0,
        .destination = @truncate(w2),
    };
}

pub fn maskRoute(w1: u32) u32 {
    return w1 | (@as(u32, 1) << 16);
}

pub fn unmaskRoute(w1: u32) u32 {
    return w1 & ~(@as(u32, 1) << 16);
}

pub fn routeEntry(index: u8) u32 {
    return IOAPIC_REG_TABLE + @as(u32, index) * 2;
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    id: bool = false,
    version: bool = false,
    route: bool = false,
    mask: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = IOAPIC_REG_ID == 0x00 and IOAPIC_REG_VER == 0x01 and
        IOAPIC_REG_ARB == 0x02 and IOAPIC_REG_BOOT_DT == 0x03 and
        IOAPIC_REG_TABLE == 0x10;

    const id_raw: u32 = 0x0000_0002;
    result.id = apicId(id_raw) == 2 and apicId(0x0000_00ff) == 0xff and
        routeEntry(0) == 0x10 and routeEntry(1) == 0x12 and routeEntry(23) == 0x3e;

    const ver_raw: u32 = 0x0001_0020;
    result.version = apicVersion(ver_raw) == 0x20 and apicEntries(ver_raw) == 1 and
        apicVersion(0) == 0 and apicEntries(0) == 0;

    const w1: u32 = 0x0001_f062;
    const w2: u32 = 0x0000_0007;
    const route = decodeRoute(w1, w2);
    result.route = route.vector == 0x62 and route.delivery_mode == 0 and
        !route.dest_mode_logical and route.delivery_status and route.active_low and
        route.irr and route.is_level and route.masked and route.destination == 7;

    result.mask = unmaskRoute(w1) == 0x0000_f062 and
        maskRoute(0x0000_f062) == w1 and
        !decodeRoute(unmaskRoute(w1), w2).masked and
        decodeRoute(maskRoute(0x0000_f062), w2).masked;

    if (result.probe and result.id and result.version and result.route and result.mask) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "ioapic: register offsets" {
    try std.testing.expectEqual(@as(u32, 0x10), IOAPIC_REG_TABLE);
    try std.testing.expectEqual(@as(u32, 0x12), routeEntry(1));
    try std.testing.expectEqual(@as(u32, 0x3e), routeEntry(23));
}

test "ioapic: ID and version decode" {
    try std.testing.expectEqual(@as(u8, 2), apicId(0x0000_0002));
    try std.testing.expectEqual(@as(u8, 0x20), apicVersion(0x0001_0020));
    try std.testing.expectEqual(@as(u8, 1), apicEntries(0x0001_0020));
}

test "ioapic: route entry decode" {
    const route = decodeRoute(0x0001_e062, 0x0000_0007);
    try std.testing.expectEqual(@as(u8, 0x62), route.vector);
    try std.testing.expect(route.masked);
    try std.testing.expect(route.is_level);
    try std.testing.expect(route.active_low);
    try std.testing.expectEqual(@as(u8, 7), route.destination);
}

test "ioapic: mask and unmask" {
    try std.testing.expectEqual(@as(u32, 0x0000_e062), unmaskRoute(0x0001_e062));
    try std.testing.expectEqual(@as(u32, 0x0001_e062), maskRoute(0x0000_e062));
}

test "ioapic: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.id and p.version and p.route and p.mask);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
