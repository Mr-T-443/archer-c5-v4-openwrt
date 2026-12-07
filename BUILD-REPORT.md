# TP-Link Archer C5 (ACT) v4 — Full Engineering Report & Operations Manual

Complete record of the source build, UART bring-up, second-hand blank-calibration (`mtd5..mtd8`) root cause & hardware-twin EEPROM recovery, live dual-band (`802.11n` + `802.11ac VHT80`) validation, and future rebuild/upgrade procedures.

---

## 1. Hardware & Flash Memory Map

- **Device:** TP-Link Archer C5 v4 (second-hand ACT Fibernet India unit)
- **SoC / 2.4 GHz Radio:** MediaTek `MT7620A` ver 2 eco 6 (580 MHz MIPS 24KEc, 2T2R iPA + eLNA)
- **5 GHz Radio:** MediaTek `MT7612E` (`14c3:7662`, ASIC `76120044`, PCIe `0000:01:00.0`, 2T2R iPA + iLNA)
- **Gigabit Switch:** Realtek `RTL8367S` (`num:6367 ver:00a0`, CPU RGMII `port 7t`, 5 user ports `0..4`)
- **RAM / Flash:** `64 MiB` DDR2 / `8 MiB` Winbond `W25Q64BV` SPI-NOR (`0x000000–0x800000`)
- **Pinned Hostnames & Deterministic MACs:**
  - `eth0` / `br-lan`: `02:c5:04:13:09:69` (`archer-c5.local` via `umdns`, DHCP IPv4 `192.168.5.154/24` + native SLAAC/DHCPv6)
  - `phy1` (`2.4 GHz` `rt2800soc`): `02:c5:04:13:09:69`
  - `phy0` (`5 GHz` `mt76x2e`): `00:c5:04:13:09:6b` (derived from `mtd6` `0xf100` `+ 2`)

### MTD Partition Layout (`/proc/mtd`)

| MTD | Offset Range | Size | Name | Contents / Status |
|---|---|---:|---|---|
| `mtd0` | `0x000000–0x020000` | `128 KiB` | `u-boot` | ACT/Ralink `U-Boot 1.1.3` (`5.0.0.0`, Mar 11 2020) — backed up at `backup-mtd0-uboot.bin` |
| `mtd1` | `0x020000–0x7c0000` | `7,808 KiB` | `firmware` | OpenWrt `25.12.6` (`kernel` + `rootfs` + `rootfs_data`) |
| `mtd4` | `0x5e0000–0x7c0000` | `1.8 MiB` | `rootfs_data` | Writable JFFS2 `/overlay` (`1.8M` total, `1.5M` free with dual-band Wi-Fi active) |
| `mtd5` | `0x7c0000–0x7d0000` | `64 KiB` | `config` | All `0xFF` (pre-existing on this unit) |
| `mtd6` | `0x7d0000–0x7e0000` | `64 KiB` | `rom` | Restored (`mtd6-rom.bin`): `02:c5:04:13:09:69` at `0xf100` (flash `0x7df100`) |
| `mtd7` | `0x7e0000–0x7f0000` | `64 KiB` | `romfile` | All `0xFF` (pre-existing on this unit) |
| `mtd8` | `0x7f0000–0x800000` | `64 KiB` | `radio` | Restored (`mtd8-radio.bin`): `MT7620A` EEPROM at `0x0000`, `MT7612E` EEPROM at `0x8000` |

> **Hardware Note:** On this unit, the 12V DC barrel jack is physically loose—handle power carefully during physical moves, and prefer `sysupgrade -v` over SSH rather than UART recovery unless unbricking.

---

## 2. Chronicle of Root Causes & Fixes Applied

### Issue 1: Stock Web UI Blocked + Boot Hang (`mt76x2e` on Blank `mtd8`)
1. ACT Fibernet's bootloader/firmware blocks stock web UI uploads, and TFTP auto-recovery (`Reset` held) was bypassed cleanly using **3.3V UART (`115200 8N1` on `/dev/ttyUSB0`)**: spamming `4` enters `MT7620 #`, allowing `tftpboot 0x80060000 test.bin`, `erase tplink 0x20000 0x7a0000`, `cp.b 0x80060000 0x20000 0x7a0000`, `reset`.
2. Initial OpenWrt boot hung immediately after `mt76x2e` logged `EEPROM data check failed: ffff` -> `Build Time: 201607111443____`.
3. Inspecting `mtd5..mtd8` in Failsafe showed **all four OEM partitions (`0x7c0000–0x800000`) had `0` non-`0xFF` bytes** prior to our flash (`U-Boot` itself failed reading `0x7df100` and fell back to `00:0A:EB:13:09:69`).
   - `rt2800soc` (2.4 GHz) failed safely with `Invalid RF chipset 0xffff detected`.
   - `mt76x2e` (`mt76x2/eeprom.c`) fell back to unprogrammed chip eFuse (`found = true`) and hung MCU init / UART clocking.
4. **Fix Phase A (Clean Wired Bring-Up):** Temporarily excluded `kmod-mt76x2*` in `diffconfig`, pinned deterministic MAC `02:c5:04:13:09:69` in `files/etc/uci-defaults/99-c5v4-dumb-ap`, flashed cleanly via U-Boot UART TFTP, verified persistent JFFS2 `/overlay` and wired Gigabit switch (`0 1 2 3 4 7t`), and backed up `/dev/mtd0`.

### Issue 2: Recovering Both Wi-Fi Radios Without a Private Donor Unit
1. Official TP-Link firmware `.bin` files only contain `kernel` + `rootfs` (`0x020000–0x7c0000`) and never restore `mtd8` (`radio`).
2. Cross-checking `mt7620a_tplink_archer-c5-v4.dts`, `hadzhioglu/padavan-ng` (`TL_C5-V4`), and the **Mercury MER1200G v1** hardware twin (`MT7620A` + `MT7612EN` + `RTL8367S`, identical `0x7f0000` / `0x7f8000` calibration offsets) yielded hardware-matched 512-byte factory EEPROMs (`eeprom-work/mer1200g_mt7620.bin` and `eeprom-work/mer1200g_mt7612e.bin`).
3. Synthesized clean 64 KiB images in `eeprom-work/`:
   - `mtd6-rom.bin` (SHA-256 `a5d6d8a01067abfe87d668746cd66d7f383c69ea6afad26ccf09e5b6d80bd312`): MAC `02:c5:04:13:09:69` at `0xf100`.
   - `mtd8-radio.bin` (SHA-256 `e1de51b77a358b08ae91d5cd3cc3b25da09fedbbd202b3d7e54edcb8d0a47a47`): `mer1200g_mt7620.bin` at `0x0000` (MAC `02:c5:04:13:09:69`) + `mer1200g_mt7612e.bin` at `0x8000` (MAC `02:c5:04:13:09:6b`).
4. Compiled `mtd-rw.ko` against `6.12.112`, loaded `insmod /tmp/mtd-rw.ko i_want_a_brick=1`, flashed `rom` (`mtd6`) and `radio` (`mtd8`) live over SSH, and verified exact SHA-256 readbacks.
5. Reloaded `rt2800soc` (2.4 GHz scan saw nearby SSIDs immediately) and manually tested `mt76x2e.ko` in RAM (`/tmp/mt76-test/` + `/sys/module/firmware_class/parameters/path`) while watching `/dev/ttyUSB0`—booted straight to `Firmware running!`.

### Issue 3: `VHT80` (`802.11ac`) Missing When `hostapd` Built Without `kmod-mt76x2`
1. During live `hostapd` testing with `HT20`/`HT40`, `VHT80` failed with `unknown configuration item 'ieee80211ac'`.
2. OpenWrt compiles `wpad-basic-mbedtls` (`hostapd`) with `CONFIG_IEEE80211AC=y` only when `CONFIG_DRIVER_11AC_SUPPORT=y` (selected by `kmod-mt76x2`).
3. Re-enabled `CONFIG_PACKAGE_kmod-mt76x2=y` in `diffconfig`, cleaned `package/network/services/hostapd`, rebuilt OpenWrt `25.12.6`, and flashed `sysupgrade -v /tmp/sysupgrade.bin`.

---

## 3. Verified Live Production State (Post-`sysupgrade`)

- **Firmware:** `OpenWrt 25.12.6 r33311-981c978eff` (`Linux archer-c5 6.12.112`, tag `v25.12.6` commit `64900e756e`)
- **Host / Overlay / Swap:** `archer-c5.local` (`192.168.5.154/24` + IPv6 SLAAC/DHCPv6), `/overlay` JFFS2 (`1.8M` total, `1.5M` free), `zram0` swap (`28,668 KiB`)
- **Switch:** `switch1` (`RTL8367S`) VLAN 1 `0 1 2 3 4 7t` (`1000baseT full-duplex` verified on LAN ports 2, 4, and CPU port 7)
- **Wi-Fi Radios:**
  - `phy1-ap0` (`radio0`, 2.4 GHz `MT7620A`): `channel 1 (2412 MHz)`, `width: 20 MHz`, `txpower 30.00 dBm`, `AP-ENABLED`, test SSID `C5V4-2G-TEST` (`psk2+ccmp`)
  - `phy0-ap0` (`radio1`, 5 GHz `MT7612E`): `channel 36 (5180 MHz)`, `width: 80 MHz (center1: 5210 MHz)`, `txpower 22.00 dBm`, `AP-ENABLED`, test SSID `C5V4-5G-TEST` (`psk2+ccmp`)
- **Partition Integrity Across `sysupgrade`:** `sha256sum /dev/mtd6` (`a5d6d8a0...`) and `sha256sum /dev/mtd8` (`e1de51b7...`) preserved byte-for-byte.

---

## 4. Workspace Layout & Backups

```text
/home/shuhaib/archer-c5-v4-work/
├── BUILD-REPORT.md                   # This full engineering report & runbook
├── README.md                         # Quick overview, flash guide, HDD/Extroot, live artifact checksums
├── diffconfig                        # Canonical minimal OpenWrt config (source of truth for rebuilds)
├── rebuild.sh                        # One-command rebuild / OpenWrt version-upgrade / --flash helper
├── backup-mtd0-uboot.bin             # Original 128 KiB u-boot backup (SHA-256: b4aa1bb3...)
├── build.log                         # Latest full compilation log
├── files/                            # Rootfs overlay baked into root.squashfs (symlinked via openwrt/files)
│   └── etc/
│       ├── config/port_ssid_limit    # tc TBF + IFB per-SSID / per-VLAN-port bandwidth limit config
│       ├── init.d/port-ssid-limit    # Lightweight QoS init script
│       ├── ksmbd/ksmbd.conf.template # 64 MiB RAM-tuned SMB2 config
│       ├── sysctl.d/99-c5v4.conf     # Writeback caps (4 MB), ASLR=0 (rt2800soc DMA), panic=10
│       └── uci-defaults/99-c5v4-dumb-ap # First-boot Dumb AP, VLAN 1, MAC pin, umdns, dhcpv6, ksmbd
├── eeprom-work/                      # Hardware-matched MER1200G v1 EEPROMs & synthesized mtd6/mtd8 images
│   ├── mer1200g_mt7620.bin           # 2.4 GHz MT7620A iPA+eLNA EEPROM (512 B)
│   ├── mer1200g_mt7612e.bin          # 5 GHz MT7612E iPA+iLNA EEPROM (512 B)
│   ├── ref_mt7612e_*.bin             # Official MediaTek reference templates
│   ├── mtd6-rom.bin                  # Synthesized 64 KiB rom image (SHA-256: a5d6d8a0...)
│   └── mtd8-radio.bin                # Synthesized 64 KiB radio image (SHA-256: e1de51b7...)
└── openwrt/                          # OpenWrt git working tree (dl -> /home/shuhaib/openwrt/dl)
```

---

## 5. Runbooks for Future Builds, Upgrades & Operation

### A. Quick Rebuild (Same OpenWrt Release / Config Tweaks)
Edit `/home/shuhaib/archer-c5-v4-work/diffconfig` or `/home/shuhaib/archer-c5-v4-work/files/...`, then run:
```bash
cd /home/shuhaib/archer-c5-v4-work
./rebuild.sh                 # Builds & checks size/SHA-256
# Or build + flash directly over SSH:
./rebuild.sh --flash
```

### B. Upgrading to a Newer OpenWrt Release (e.g., `v25.12.7` or Newer)
`rebuild.sh` automatically updates the OpenWrt repo & feeds, re-applies the single `ksmbd-tools` `wsdd2`-removal patch, restores `files -> ../files`, verifies `kmod-mt76x2=y` and `DRIVER_11AC_SUPPORT=y`, checks the `7,995,392` B flash limit, and compiles cleanly:
```bash
cd /home/shuhaib/archer-c5-v4-work
./rebuild.sh --tag v25.12.7          # Review diff/checksums first
./rebuild.sh --tag v25.12.7 --flash  # Or build and sysupgrade immediately
```
> **Never erase `mtd6` or `mtd8` during upgrades:** `sysupgrade -v` only overwrites `mtd1` (`0x020000–0x7c0000`) and keeps your restored `mtd6` (`rom`) and `mtd8` (`radio`) intact.

### C. Manual `sysupgrade` Over SSH
```bash
SYSUP=/home/shuhaib/archer-c5-v4-work/openwrt/bin/targets/ramips/mt7620/openwrt-ramips-mt7620-tplink_archer-c5-v4-squashfs-sysupgrade.bin
scp "$SYSUP" root@archer-c5.local:/tmp/sysupgrade.bin
ssh root@archer-c5.local 'sysupgrade -v /tmp/sysupgrade.bin'
```

### D. Re-Flashing `mtd6` / `mtd8` If Ever Needed (e.g., After Full Programmer Erase)
1. Copy `eeprom-work/mtd6-rom.bin` and `eeprom-work/mtd8-radio.bin` to `/tmp/` on the router.
2. Build or load `mtd-rw.ko` matching the running kernel: `insmod mtd-rw.ko i_want_a_brick=1`.
3. Write partitions: `mtd write /tmp/mtd6-rom.bin rom && mtd write /tmp/mtd8-radio.bin radio`.
4. Verify `sha256sum /dev/mtd6 /dev/mtd8` matches `a5d6d8a0...` and `e1de51b7...`, then `reboot`.

### E. Immediate Router Security & Wi-Fi Personalization
Currently active test SSIDs on `archer-c5.local` are `C5V4-2G-TEST` and `C5V4-5G-TEST` (WPA2-PSK passphrase `testpass1234`), with no root password set yet:
```sh
ssh root@archer-c5.local
passwd

# Replace test SSIDs & passphrases:
uci set wireless.default_radio0.ssid='Your2G_SSID'
uci set wireless.default_radio0.key='YourStrongPassphrase'
uci set wireless.default_radio1.ssid='Your5G_SSID'
uci set wireless.default_radio1.key='YourStrongPassphrase'
uci commit wireless
wifi reload
```

### F. External USB 2.0 HDD/SSD + `ksmbd` + Extroot
- Always use an **externally powered** enclosure/hub.
- Partition drive as `sda1` (`512 MB–2 GB` ext4 for Extroot `/overlay`), `sda2` (`256–512 MB` swap, priority `10`), `sda3` (ext4 shared data at `/mnt/share` with `rw,noatime,nodiratime,commit=60`).
- Enable `hd-idle` (`/etc/config/hd-idle`) if using a spinning mechanical HDD.
- Configure `ksmbd` shares in `/etc/config/ksmbd` and add SMB users with `ksmbd.adduser`.

### G. Per-SSID / Per-Port Speed Limits (`tc TBF` + `IFB`)
Edit `/etc/config/port_ssid_limit` (Note: `phy0-ap0` = 5 GHz, `phy1-ap0` = 2.4 GHz; verify exact interface names via `iw dev`):
```sh
/etc/init.d/port-ssid-limit enable
/etc/init.d/port-ssid-limit start
```
