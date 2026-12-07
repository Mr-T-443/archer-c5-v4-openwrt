#!/usr/bin/env python3
"""
Synthesize 64 KiB mtd6 (rom) and mtd8 (radio) SPI-NOR partition images
for a TP-Link Archer C5 v4 with blank/erased OEM calibration partitions.

Layout from OpenWrt DTS (mt7620a_tplink_8m.dtsi + mt7620a_tplink_archer-c5-v4.dts):
  - mtd6 ("rom",   0x7d0000..0x7e0000, 64 KiB):
      0xf100..0xf105 : base MAC address (macaddr_rom_f100)
                       U-Boot reads 0x7df100; DTS assigns:
                         eth0 = base + 0
                         wmac = base + 0 (2.4 GHz)
                         wifi = base + 2 (5 GHz, bit 1 cleared by mt76x2_eeprom_init)
  - mtd8 ("radio", 0x7f0000..0x800000, 64 KiB):
      0x0000..0x01ff : 512 B MT7620A 2.4 GHz EEPROM (iPA + eLNA, chip ID 0x7620 LE)
      0x8000..0x81ff : 512 B MT7612E 5 GHz EEPROM   (iPA + iLNA, chip ID 0x7662 LE, PCI ID 0x7612 LE)

Usage:
  ./scripts/synthesize-eeprom.py
  ./scripts/synthesize-eeprom.py --mac 02:c5:04:13:09:69 --out-dir ./eeprom-work
"""

import argparse
import hashlib
import os
import struct
import sys


def parse_mac(mac_str: str) -> bytes:
    parts = mac_str.strip().split(":")
    if len(parts) != 6:
        raise ValueError(f"Invalid MAC address: {mac_str}")
    raw = bytes(int(p, 16) for p in parts)
    if raw[0] & 0x01:
        raise ValueError(f"MAC {mac_str} has multicast bit set (LSB of byte 0 must be 0)")
    if raw == b"\x00" * 6 or raw == b"\xff" * 6:
        raise ValueError(f"MAC {mac_str} cannot be all-zero or broadcast")
    return raw


def add_mac(mac: bytes, offset: int) -> bytes:
    val = (int.from_bytes(mac, "big") + offset) & 0xFFFFFFFFFFFF
    return val.to_bytes(6, "big")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def main() -> int:
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ap = argparse.ArgumentParser(description="Synthesize Archer C5 v4 mtd6 (rom) and mtd8 (radio) images")
    ap.add_argument("--mac", default="02:c5:04:13:09:69", help="Base unicast MAC for mtd6@0xf100 & 2.4G EEPROM")
    ap.add_argument("--mt7620-bin", default=os.path.join(root, "eeprom-work", "mer1200g_mt7620.bin"))
    ap.add_argument("--mt7612e-bin", default=os.path.join(root, "eeprom-work", "mer1200g_mt7612e.bin"))
    ap.add_argument("--out-dir", default=os.path.join(root, "eeprom-work"))
    args = ap.parse_args()

    base_mac = parse_mac(args.mac)
    mac_5g = add_mac(base_mac, 2)

    e2g = bytearray(open(args.mt7620_bin, "rb").read())
    e5g = bytearray(open(args.mt7612e_bin, "rb").read())

    if len(e2g) != 512 or len(e5g) != 512:
        raise ValueError(f"Expected 512-byte EEPROM inputs, got 2.4G={len(e2g)} B, 5G={len(e5g)} B")

    chip_2g = struct.unpack_from("<H", e2g, 0x00)[0]
    chip_5g = struct.unpack_from("<H", e5g, 0x00)[0]
    pci_5g = struct.unpack_from("<H", e5g, 0x0A)[0]
    if chip_2g not in (0x7620, 0x6352):
        raise ValueError(f"Invalid MT7620A chip ID at 0x00: 0x{chip_2g:04x}")
    if chip_5g not in (0x7662, 0x7612) or pci_5g not in (0x7662, 0x7612):
        raise ValueError(f"Invalid MT7612E header: chip=0x{chip_5g:04x}, pci=0x{pci_5g:04x}")

    # Patch embedded EEPROM MAC fields (offset 0x04..0x09)
    e2g[0x04:0x0A] = base_mac
    e5g[0x04:0x0A] = mac_5g

    # Build 64 KiB mtd6 ("rom")
    mtd6 = bytearray(b"\xff" * 65536)
    mtd6[0xF100:0xF106] = base_mac

    # Build 64 KiB mtd8 ("radio")
    mtd8 = bytearray(b"\xff" * 65536)
    mtd8[0x0000:0x0200] = e2g
    mtd8[0x8000:0x8200] = e5g

    os.makedirs(args.out_dir, exist_ok=True)
    mtd6_path = os.path.join(args.out_dir, "mtd6-rom.bin")
    mtd8_path = os.path.join(args.out_dir, "mtd8-radio.bin")

    with open(mtd6_path, "wb") as f:
        f.write(mtd6)
    with open(mtd8_path, "wb") as f:
        f.write(mtd8)

    print(f"Base MAC (eth0 / 2.4 GHz): {':'.join(f'{b:02x}' for b in base_mac)}")
    print(f"5 GHz MAC (base + 2)     : {':'.join(f'{b:02x}' for b in mac_5g)}")
    print(f"Wrote {mtd6_path} ({len(mtd6)} B) SHA-256: {sha256_bytes(bytes(mtd6))}")
    print(f"Wrote {mtd8_path} ({len(mtd8)} B) SHA-256: {sha256_bytes(bytes(mtd8))}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
