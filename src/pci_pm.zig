//! Порт минимального среза PCI Power Management (Linux 7.3
//! include/uapi/linux/pci_regs.h, drivers/pci/pci.c: pci_pm_init).
//! Чистая логика: capability ID 0x01, PMC version/D1/D2/PME, control state,
//! PME enable/status. Boot-проба работает на синтетическом конфиге.
//! GPL-2.0-or-later.

const std = @import("std");

pub const PCI_CAPABILITY_LIST: usize = 0x34;
pub const PCI_CAP_ID_PM: u8 = 0x01;
pub const PCI_CAP_LIST_NEXT: usize = 1;

pub const PCI_PM_PMC: usize = 2;
pub const PCI_PM_CAP_VER_MASK: u16 = 0x0007;
pub const PCI_PM_CAP_D1: u16 = 0x0200;
pub const PCI_PM_CAP_D2: u16 = 0x0400;
pub const PCI_PM_CAP_PME: u16 = 0x0800;
pub const PCI_PM_CAP_PME_MASK: u16 = 0xf800;
pub const PCI_PM_CAP_PME_D0: u16 = 0x0800;
pub const PCI_PM_CAP_PME_D1: u16 = 0x1000;
pub const PCI_PM_CAP_PME_D2: u16 = 0x2000;
pub const PCI_PM_CAP_PME_D3HOT: u16 = 0x4000;
pub const PCI_PM_CAP_PME_D3COLD: u16 = 0x8000;
pub const PCI_PM_CAP_PME_SHIFT: u5 = 11;

pub const PCI_PM_CTRL: usize = 4;
pub const PCI_PM_CTRL_STATE_MASK: u16 = 0x0003;
pub const PCI_PM_CTRL_PME_ENABLE: u16 = 0x0100;
pub const PCI_PM_CTRL_PME_STATUS: u16 = 0x8000;
pub const PCI_PM_SIZEOF: usize = 8;

pub fn findPmCap(config: []const u8) ?usize {
    if (config.len < 0x40) return null;
    var pos: usize = config[PCI_CAPABILITY_LIST];
    var steps: usize = 0;
    while (pos != 0 and pos + 2 <= config.len and steps < 64) : (steps += 1) {
        if (config[pos] == PCI_CAP_ID_PM) return pos;
        pos = config[pos + PCI_CAP_LIST_NEXT];
    }
    return null;
}

pub fn getLe16(config: []const u8, at: usize) u16 {
    return @as(u16, config[at]) | (@as(u16, config[at + 1]) << 8);
}

pub fn setLe16(config: []u8, at: usize, value: u16) void {
    config[at] = @truncate(value);
    config[at + 1] = @truncate(value >> 8);
}

pub fn versionSupported(pmc: u16) bool {
    return (pmc & PCI_PM_CAP_VER_MASK) <= 3;
}

pub fn powerState(ctrl: u16) u2 {
    return @truncate(ctrl & PCI_PM_CTRL_STATE_MASK);
}

pub fn pmeStates(pmc: u16) u5 {
    return @truncate((pmc & PCI_PM_CAP_PME_MASK) >> 11);
}

pub const Probe = struct {
    status: []const u8 = "failed",
    probe: bool = false,
    cap: bool = false,
    pmc: bool = false,
    ctl: bool = false,
    pme: bool = false,
    errno: u8 = 1,
};

pub fn probe() Probe {
    var result = Probe{};
    result.probe = PCI_CAP_ID_PM == 0x01 and PCI_PM_PMC == 2 and PCI_PM_CTRL == 4 and
        PCI_PM_SIZEOF == 8 and PCI_PM_CAP_VER_MASK == 7 and
        PCI_PM_CTRL_STATE_MASK == 3;

    var config: [0x60]u8 = std.mem.zeroes([0x60]u8);
    config[PCI_CAPABILITY_LIST] = 0x40;
    config[0x40] = 0x09;
    config[0x41] = 0x50;
    config[0x50] = PCI_CAP_ID_PM;
    config[0x51] = 0;
    const cap = findPmCap(&config);
    result.cap = cap != null and cap.? == 0x50;

    if (cap == null) return result;
    const pmc: u16 = PCI_PM_CAP_VER_MASK & 3;
    setLe16(&config, cap.? + PCI_PM_PMC, pmc | PCI_PM_CAP_D1 | PCI_PM_CAP_D2 |
        PCI_PM_CAP_PME | PCI_PM_CAP_PME_D0 | PCI_PM_CAP_PME_D3COLD);
    const decoded_pmc = getLe16(&config, cap.? + PCI_PM_PMC);
    result.pmc = versionSupported(decoded_pmc) and
        (decoded_pmc & PCI_PM_CAP_D1) != 0 and
        (decoded_pmc & PCI_PM_CAP_D2) != 0 and
        (decoded_pmc & PCI_PM_CAP_PME) != 0 and
        versionSupported(0x0007 | 0x0004) == false and
        versionSupported(0x0002);

    const ctrl: u16 = 0x0002 | PCI_PM_CTRL_PME_ENABLE | PCI_PM_CTRL_PME_STATUS;
    setLe16(&config, cap.? + PCI_PM_CTRL, ctrl);
    const decoded_ctrl = getLe16(&config, cap.? + PCI_PM_CTRL);
    result.ctl = powerState(decoded_ctrl) == 2 and powerState(0) == 0 and
        (decoded_ctrl & PCI_PM_CTRL_PME_ENABLE) != 0 and
        (decoded_ctrl & PCI_PM_CTRL_PME_STATUS) != 0 and
        (decoded_ctrl & 0x0001) == 0;

    result.pme = pmeStates(decoded_pmc) == 0b10001 and
        pmeStates(PCI_PM_CAP_PME_D1 | PCI_PM_CAP_PME_D2) == 0b0110 and
        pmeStates(0) == 0 and
        PCI_PM_CAP_PME_SHIFT == 11;

    if (result.probe and result.cap and result.pmc and result.ctl and result.pme) {
        result.status = "ok";
        result.errno = 0;
    }
    return result;
}

test "pci-pm: constants" {
    try std.testing.expectEqual(@as(u8, 0x01), PCI_CAP_ID_PM);
    try std.testing.expectEqual(@as(usize, 8), PCI_PM_SIZEOF);
    try std.testing.expectEqual(@as(u16, 0xf800), PCI_PM_CAP_PME_MASK);
}

test "pci-pm: capability walk" {
    var config: [0x60]u8 = std.mem.zeroes([0x60]u8);
    config[PCI_CAPABILITY_LIST] = 0x40;
    config[0x40] = 0x09;
    config[0x41] = 0x50;
    config[0x50] = PCI_CAP_ID_PM;
    try std.testing.expectEqual(@as(?usize, 0x50), findPmCap(&config));
}

test "pci-pm: PMC decode" {
    try std.testing.expect(versionSupported(PCI_PM_CAP_VER_MASK & 3));
    try std.testing.expect(!versionSupported(7));
    try std.testing.expectEqual(@as(u5, 0b10001), pmeStates(PCI_PM_CAP_PME_D0 | PCI_PM_CAP_PME_D3COLD));
}

test "pci-pm: control decode" {
    try std.testing.expectEqual(@as(u2, 2), powerState(0x0002));
    try std.testing.expectEqual(@as(u2, 0), powerState(0));
    try std.testing.expect((0x0100 & PCI_PM_CTRL_PME_ENABLE) != 0);
    try std.testing.expect((0x8000 & PCI_PM_CTRL_PME_STATUS) != 0);
}

test "pci-pm: boot probe" {
    const p = probe();
    try std.testing.expectEqualStrings("ok", p.status);
    try std.testing.expect(p.probe and p.cap and p.pmc and p.ctl and p.pme);
    try std.testing.expectEqual(@as(u8, 0), p.errno);
}
