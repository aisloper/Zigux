//! Порт минимального среза pvpanic-pci (Linux 7.3 drivers/misc/pvpanic/pvpanic-pci.c).
//! Чистая логика: PCI ID, capability register, events mask и решение об отправке
//! события PANICKED/CRASH_LOADED/SHUTDOWN. Boot-проба под build-флагом проверяет
//! только host-тестируемую логику, без реальной записи в MMIO-регистр.
//! Источник: drivers/misc/pvpanic/pvpanic.c, include/uapi/misc/pvpanic.h,
//!drivers/misc/pvpanic/pvpanic-pci.c.
//! GPL-2.0+.

const std = @import("std");

pub const PCI_VENDOR_REDHAT: u16 = 0x1b36;
pub const PCI_DEVICE_PVPANIC: u16 = 0x0011;

pub const PVPANIC_PANICKED: u8 = 1 << 0;
pub const PVPANIC_CRASH_LOADED: u8 = 1 << 1;
pub const PVPANIC_SHUTDOWN: u8 = 1 << 2;
pub const CAPABILITY_MASK: u8 = 0x07;

pub const Instance = struct {
    capability: u8 = 0,
    events: u8 = 0,

    pub fn init(raw_capability: u8) Instance {
        const capability = CAPABILITY_MASK & raw_capability;
        return .{ .capability = capability, .events = capability };
    }
};

pub fn isSupported(vendor: u16, device: u16) bool {
    return vendor == PCI_VENDOR_REDHAT and device == PCI_DEVICE_PVPANIC;
}

pub fn validEvent(event: u8) bool {
    return event != 0 and (event & ~CAPABILITY_MASK) == 0;
}

pub fn panicEvent(crash_loaded: bool) u8 {
    return if (crash_loaded) PVPANIC_CRASH_LOADED else PVPANIC_PANICKED;
}

pub fn shutdownEvent() u8 {
    return PVPANIC_SHUTDOWN;
}

pub fn shouldSend(instance: Instance, event: u8) bool {
    return validEvent(event) and (event & instance.capability & instance.events) != 0;
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    id: bool = false,
    cap: bool = false,
    events: bool = false,
    send: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = isSupported(PCI_VENDOR_REDHAT, PCI_DEVICE_PVPANIC);
    result.id = PCI_VENDOR_REDHAT == 0x1b36 and PCI_DEVICE_PVPANIC == 0x0011;

    const instance = Instance.init(CAPABILITY_MASK);
    result.cap = instance.capability == CAPABILITY_MASK and
        Instance.init(CAPABILITY_MASK | (1 << 3)).capability == CAPABILITY_MASK;
    result.events = instance.events == instance.capability and
        Instance.init(0).events == 0;

    const panic = panicEvent(false);
    const crash = panicEvent(true);
    const shutdown = shutdownEvent();
    result.send = shouldSend(instance, panic) and shouldSend(instance, crash) and
        shouldSend(instance, shutdown) and !shouldSend(instance, 1 << 3) and
        !shouldSend(Instance.init(0), panic) and
        !shouldSend(Instance.init(PVPANIC_PANICKED), shutdown);

    if (result.probe and result.id and result.cap and result.events and result.send) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "pvpanic: PCI ID and event constants" {
    try std.testing.expect(isSupported(0x1b36, 0x0011));
    try std.testing.expect(!isSupported(0x1b36, 0x0012));
    try std.testing.expectEqual(@as(u8, 0x07), CAPABILITY_MASK);
    try std.testing.expect(validEvent(PVPANIC_PANICKED));
    try std.testing.expect(!validEvent(1 << 3));
}

test "pvpanic: capability register decode" {
    const full = Instance.init(0x07);
    try std.testing.expectEqual(@as(u8, 0x07), full.capability);
    const partial = Instance.init(0x05);
    try std.testing.expectEqual(@as(u8, 0x05), partial.capability);
    const unknown = Instance.init(0x80);
    try std.testing.expectEqual(@as(u8, 0), unknown.capability);
}

test "pvpanic: events mirror capability" {
    const instance = Instance.init(0x03);
    try std.testing.expectEqual(instance.capability, instance.events);
    try std.testing.expectEqual(@as(u8, 0), Instance.init(0).events);
}

test "pvpanic: send decision" {
    const instance = Instance.init(CAPABILITY_MASK);
    try std.testing.expectEqual(@as(u8, PVPANIC_PANICKED), panicEvent(false));
    try std.testing.expectEqual(@as(u8, PVPANIC_CRASH_LOADED), panicEvent(true));
    try std.testing.expectEqual(@as(u8, PVPANIC_SHUTDOWN), shutdownEvent());
    try std.testing.expect(shouldSend(instance, panicEvent(false)));
    try std.testing.expect(!shouldSend(Instance.init(PVPANIC_PANICKED), shutdownEvent()));
}

test "pvpanic: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.id and p.cap and p.events and p.send);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
