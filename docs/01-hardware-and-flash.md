# 01 — Hardware Architecture, Flash Map & Physical Notes

Complete hardware reference for the **TP-Link Archer C5 v4** (specifically the **ACT Fibernet India ISP-locked V4.0** variant), verified from live kernel `dmesg`, OpenWrt DTS (`mt7620a_tplink_archer-c5-v4.dts` + `mt7620a_tplink_8m.dtsi`), `/proc/mtd`, `swconfig`, and `iw dev`.

---

## 1. Core Silicon & Hardware Specifications

| Subsystem | Component / Value | Verified Driver / OpenWrt Identity |
|---|---|---|
| **SoC / CPU** | MediaTek `MT7620A` ver `2` eco `6` (`580 MHz`, MIPS32r2 `24KEc` LE, 64 KiB I-cache / 32 KiB D-cache) | `ramips/mt7620` (`mipsel_24kc`), `tplink,archer-c5-v4` |
| **RAM** | `64 MiB` DDR2 (~`58.1 MiB` usable by Linux) | Backed by `zram-swap` (`28,668 KiB` `lzo-rle`, priority `100`) |
| **SPI-NOR Flash** | `8 MiB` Winbond `W25Q64BV` (`0x000000–0x800000`, `64 KiB` erase block) | `jedec,spi-nor` @ `30 MHz` |
| **5-Port Gigabit Switch** | Realtek `RTL8367S` (`num:6367 ver:00a0`, MDIO `phy-id 29`, RGMII fixed-link `1000` full-duplex) | `kmod-switch-rtl8367b` (`switch1`, CPU port `7t`, user ports `0..4`) |
| **2.4 GHz Wi-Fi** | Integrated `MT7620A` WMAC (`10180000.wmac`), 2T2R 802.11b/g/n (`300 Mbps`), **iPA + eLNA** | `kmod-rt2800-soc` (`phy1` / `radio0`), PA pins via DTS `pa_pins` |
| **5 GHz Wi-Fi** | Discrete PCIe `MT7612E` (`14c3:7662`, ASIC `76120044`, `0000:01:00.0`), 2T2R 802.11a/n/ac (`867 Mbps`), **iPA + iLNA** | `kmod-mt76x2` (`phy0` / `radio1`), VHT80 (`ieee80211-freq-limit 5000–6000 MHz`) |
| **USB** | 1× USB 2.0 Host (`ehci` + `ohci`; `ohci` stripped in our build to save flash) | `kmod-usb2`, `kmod-usb-storage` (BOT; use externally powered HDD/SSD enclosure!) |
| **Bootloader** | ACT/TP-Link `Ralink UBoot Version: 5.0.0.0` (U-Boot `1.1.3`, Mar 11 2020) | UART menu key `4` -> `MT7620 #` |
| **Hardware Twin** | **Mercury MER1200G v1** (`MT7620A` + `MT7612EN` + `RTL8367S`, 64 MiB RAM, 16 MiB flash) | Shares identical RF front-end & `0x0000`/`0x8000` EEPROM layout |

---

## 2. 8 MiB SPI-NOR Flash Partition Map (`/proc/mtd`)

Defined in OpenWrt `target/linux/ramips/dts/mt7620a_tplink_8m.dtsi`:

| MTD | Hex Offset | Size | Erase | Name | Kernel Access | Purpose & Safety Rules |
|---|---|---|---|---|---|---|
| `mtd0` | `0x000000–0x020000` | `128 KiB` (`0x20000`) | `64 KiB` | `u-boot` | `read-only` | **NEVER ERASE OR OVERWRITE.** Contains ACT/Ralink U-Boot. Local backup SHA-256: `b4aa1bb37942980e0ec28492775a564596aff5a0f2119a70daaeaac0efa66278`. |
| `mtd1` | `0x020000–0x7c0000` | `7,808 KiB` (`0x7a0000`) | `64 KiB` | `firmware` | `read-write` | OpenWrt `tplink,firmware` super-partition (`7,995,392` B max). Flashed by `sysupgrade` and U-Boot `cp.b`. |
| `mtd2` | `0x020000–~0x21f8af` | `~2.0 MiB` | `64 KiB` | `kernel` | split of `mtd1` | LZMA-compressed Linux `6.12.112` + DTB (`2,094,767` B in v25.12.6 build). |
| `mtd3` | `~0x21f8af–0x7c0000` | `~5.6 MiB` | `64 KiB` | `rootfs` | split of `mtd1` | SquashFS XZ (`1024 KiB` block size, `4,008,104` B) + trailing JFFS2 split. |
| `mtd4` | `~0x5e0000–0x7c0000` | `1.8 MiB` (`0x1e0000`) | `64 KiB` | `rootfs_data` | split of `mtd3` | Writable JFFS2 `/overlay` (`1.5 MiB` free after boot with dual-band Wi-Fi active). |
| `mtd5` | `0x7c0000–0x7d0000` | `64 KiB` (`0x10000`) | `64 KiB` | `config` | `read-only` | Stock TP-Link config block (all `0xFF` on this unit; unused by OpenWrt). |
| `mtd6` | `0x7d0000–0x7e0000` | `64 KiB` (`0x10000`) | `64 KiB` | `rom` | `read-only` | Contains `macaddr_rom_f100` at offset `0xf100` (SPI address `0x7df100`). Read by **both U-Boot and OpenWrt DTS**! |
| `mtd7` | `0x7e0000–0x7f0000` | `64 KiB` (`0x10000`) | `64 KiB` | `romfile` | `read-only` | Stock TP-Link default config (all `0xFF` on this unit; unused by OpenWrt). |
| `mtd8` | `0x7f0000–0x800000` | `64 KiB` (`0x10000`) | `64 KiB` | `radio` | `read-only` | **CRITICAL Wi-Fi EEPROM calibration partition:** `eeprom_radio_0` (`0x0000..0x01ff`) for 2.4 GHz `MT7620A`; `eeprom_radio_8000` (`0x8000..0x81ff`) for 5 GHz `MT7612E`. |

> **Important Upgrade Guarantee:** OpenWrt `sysupgrade` ONLY touches `mtd1` (`0x020000–0x7c0000`). Both `mtd0` (`u-boot`) and `mtd5..mtd8` (`0x7c0000–0x800000`) remain completely untouched across upgrades and factory resets (`firstboot`).

---

## 3. Switch Port & MAC Address Mapping

### RTL8367S Switch (`switch1`) Port Map

The MT7620A internal switch (`switch0`) is bypassed (`enable_vlan='0'`); all 5 physical Gigabit ports connect through the external Realtek `RTL8367S` (`switch1`) attached to `eth0` via RGMII on switch port `7`:

| `switch1` Port | Physical Chassis Label | Stock Role | Our Dumb AP Role (`switch1` VLAN 1) |
|---|---|---|---|
| `0` | **LAN 4** | LAN | Bridged in `br-lan` (`eth0.1`) |
| `1` | **LAN 3** | LAN | Bridged in `br-lan` (`eth0.1`) |
| `2` | **LAN 2** | LAN | Bridged in `br-lan` (`eth0.1`) |
| `3` | **LAN 1** | LAN | Bridged in `br-lan` (`eth0.1`) |
| `4` | **WAN (Blue)** | WAN (`VLAN 2`) | **Merged into `VLAN 1` (`0 1 2 3 4 7t`)** — acts as a 5th Gigabit LAN port |
| `7t` | Internal RGMII to `MT7620A` `eth0` | Tagged CPU port | Tagged CPU port (`eth0.1`) |

### Deterministic MAC Derivation (`mtd6` `0xf100`)

In `mt7620a_tplink_archer-c5-v4.dts` + `mt7620a_tplink_8m.dtsi`:
- `&ethernet` reads `<&macaddr_rom_f100 0>` -> `02:c5:04:13:09:69`
- `&wmac` (2.4 GHz `phy1`) reads `<&macaddr_rom_f100 0>` -> `02:c5:04:13:09:69`
- `&wifi` (5 GHz `phy0`) reads `<&macaddr_rom_f100 2>` -> `02:c5:04:13:09:6b`, and `mt76x2_eeprom_init()` clears bit 1 (`macaddr[0] &= ~BIT(1)`) -> **`00:c5:04:13:09:6b`**.

Additionally, `files/etc/uci-defaults/99-c5v4-dumb-ap` pins `eth0` and `br-lan` to `02:c5:04:13:09:69` in UCI as belt-and-suspenders protection in case the image is ever booted on a unit whose `mtd6` is blank.

---

## 4. GPIOs, Buttons & LEDs

From `mt7620a_tplink_archer-c5-v4.dts`:

| Function | GPIO | Polarity | Notes |
|---|---|---|---|
| **Reset button** | `gpio0 13` | Active LOW | `KEY_RESTART` (hold ~10s at boot for TFTP recovery; press during OpenWrt preinit for Failsafe) |
| **Wi-Fi / WPS button** | `gpio0 2` | Active LOW | `KEY_RFKILL` |
| **Power LED (green)** | `gpio2 2` | Active LOW | `led-boot`, `led-failsafe`, `led-running`, `led-upgrade` |
| **2.4 GHz LED (green)** | `gpio0 14` | Active LOW | `phy1tpt` (traffic trigger for `rt2800soc`) |
| **5 GHz LED (green)** | `gpio0 12` | Active LOW | `phy0tpt` (traffic trigger for `mt76x2e`) |
| **WAN LED (green / orange)** | `gpio0 10` / `gpio0 9` | Active LOW | `switch1` port mask `0x10` (port 4) |
| **LAN LED (green)** | `gpio0 8` | Active **HIGH** | `switch1` port mask `0x0f` (ports 0..3) |
| **USB LED (green)** | `gpio0 7` | Active LOW | `usbport` trigger (`kmod-usb-ledtrig-usbport` stripped in lean build) |
| **WPS LED (green)** | `gpio0 1` | Active LOW | Lights solid during TFTP recovery trigger |
| **RTL8367S MDIO Reset** | `gpio2 20` | Active LOW | 10 ms reset pulse on boot |

---

## 5. UART Serial Console & Physical Cautions

- **Header:** 4-pin 3.3V TTL UART header inside the case (`VCC`, `GND`, `TX`, `RX` — **never connect `VCC`**, only `GND`, `TX->RX`, `RX->TX`).
- **Serial parameters:** `115200 8N1`, no hardware/software flow control.
- **Linux host device:** `/dev/ttyUSB0`.
- **Unit-specific physical caveat:** On this specific second-hand unit, the **12V DC barrel jack is physically loose**. Avoid bumping the power plug and prefer live `sysupgrade -v` over SSH instead of physical power cycles whenever possible.
- **Antennas:** Never transmit at full power for long durations without antennas properly attached/terminated (especially 2.4 GHz @ `30 dBm` and 5 GHz @ `22 dBm`).
