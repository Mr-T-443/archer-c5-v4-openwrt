# 07 — Live Verification Record & Troubleshooting Matrix

---

## 1. Live Hardware Verification Snapshot (Post-`sysupgrade` Cold Reboot)

Verified directly on the TP-Link Archer C5 v4 (`ssh root@archer-c5.local` / `192.168.5.154`) using `./scripts/verify-router.sh`:

| Check | Live Observed Output | Status |
|---|---|---|
| **OpenWrt Release** | `OpenWrt 25.12.6 r33311-981c978eff` (`ramips/mt7620`, `mipsel_24kc`) | PASS |
| **Kernel** | `Linux archer-c5 6.12.112 #0 Sat Oct 17 21:45:38 2026 mips GNU/Linux` | PASS |
| **Memory & ZRAM** | `58,124 KiB` total, `23,940 KiB` available (`21.6 MiB` used with dual-band hostapd + ksmbd + umdns); `zram0` swap `28,668 KiB` (`0` used, priority `100`) | PASS |
| **Overlay Storage** | `/dev/mtdblock4` JFFS2 mounted on `/overlay`: `1.8M` total, `228.0K` used, **`1.5M` free** (`13%`) | PASS |
| **RTL8367S Switch** | `switch1` VLAN `1` ports `0 1 2 3 4 7t` (`1000baseT full-duplex`) | PASS |
| **IPv4 + IPv6 + mDNS** | `br-lan` (`02:c5:04:13:09:69`): `192.168.5.154/24` + upstream IPv6 (`fda3:...`, `2001:...`); `archer-c5.local` resolves; `ping -c 2 1.1.1.1` 0% loss | PASS |
| **2.4 GHz Wi-Fi (`rt2800soc`)** | `phy1-ap0` (`02:c5:04:13:09:69`): `ch 1 (2412 MHz)`, `width: 20 MHz`, `30.00 dBm`, `AP-ENABLED` | PASS |
| **5 GHz Wi-Fi (`mt76x2e`)** | `phy0-ap0` (`00:c5:04:13:09:6b`): `ch 36 (5180 MHz)`, `width: 80 MHz (center1: 5210 MHz)`, `22.00 dBm`, `AP-ENABLED` | PASS |
| **QoS Kernel Modules** | `sch_tbf`, `sch_ingress`, `cls_u32`, `act_mirred`, `ifb` all present in `/lib/modules/6.12.112/` | PASS |
| **Stripped Daemons** | `dropbear`, `umdns`, `ksmbd`, `hostapd` running; zero `dnsmasq`, `firewall4`, `odhcpd`, `uhttpd`, `wsdd2` | PASS |
| **Calibration Integrity** | `mtd6` = `a5d6d8a01067abfe...`, `mtd8` = `e1de51b77a358b08...` preserved identically across `sysupgrade -v` | PASS |

Re-run this check any time after changes or upgrades:
```bash
./scripts/verify-router.sh
```

---

## 2. Troubleshooting Matrix

| Symptom | Root Cause | Fix |
|---|---|---|
| **Boot hangs & UART stops after `EEPROM data check failed: ffff` -> `Build Time: 201607111443____`** | `mtd8` (`radio`) at `0x8000` is blank (`0xFF`), causing `mt76x2e` eFuse fallback lockup. | Catch U-Boot (`4`) over UART, flash a `./rebuild.sh --no-mt76x2` image to `0x20000..0x7c0000`, then restore `mtd6` + `mtd8` via `mtd-rw.ko` (see [05-blank-eeprom-and-wifi-recovery.md](05-blank-eeprom-and-wifi-recovery.md)). |
| **2.4 GHz missing; `dmesg` shows `Invalid RF chipset 0xffff detected`** | `mtd8` (`radio`) at `0x0000` is blank (`0xFF`). | Restore `mtd8` using `eeprom-work/mtd8-radio.bin` + `mtd-rw.ko`, then reload `rt2800soc`. |
| **5 GHz works on `HT20`/`HT40` but fails on `VHT80` with `unknown configuration item 'ieee80211ac'`** | `wpad-basic-mbedtls` (`hostapd`) was compiled while `kmod-mt76x2` was disabled, so `CONFIG_DRIVER_11AC_SUPPORT` was off. | Enable `CONFIG_PACKAGE_kmod-mt76x2=y` and run `./rebuild.sh --clean-hostapd --flash`. |
| **Changes made to `/dev/mtdblock4` in Failsafe disappear on reboot (`using tmpfs overlay`)** | `mtd4` (`rootfs_data`) offset `0` did not contain JFFS2 magic `0x1985` (`85 19`), so `fstools` detected `FS_NONE`. | Erase `rootfs_data`, mount `jffs2`, create `upper`/`work`, `sync`, and confirm `hexdump -n 16 -C /dev/mtd4` begins with `85 19` (see [04-flashing-upgrading-and-recovery.md](04-flashing-upgrading-and-recovery.md)). |
| **`archer-c5.local` does not resolve via mDNS** | `umdns` failed to start because `jail` defaulted to `1` while `procd-ujail` is stripped, OR `br-lan` has `igmp_snooping=1`. | Ensure `uci set umdns.@umdns[0].jail='0'`, `uci set network.@device[0].igmp_snooping='0'`, commit, and restart `umdns`/`network`. |
| **`eth0` MAC changes on every reboot** | `mtd6` (`rom`) at `0xf100` is blank (`0xFF`) and UCI `macaddr` isn't set. | Flash `eeprom-work/mtd6-rom.bin` to `mtd6` (fixes U-Boot + DTS) and keep `FIXED_MAC` in `files/etc/uci-defaults/99-c5v4-dumb-ap`. |
| **`ksmbd` writes stall Wi-Fi or cause OOM on 64 MiB RAM** | Missing `99-c5v4.conf` dirty-writeback caps or oversized SMB2 frame buffers. | Verify `sysctl vm.dirty_bytes` == `4194304` and `/etc/ksmbd/ksmbd.conf.template` has `smb2 max read/write/trans = 131072`. |
| **`sysupgrade.bin` approaches `7,995,392` B or `/overlay` fails to mount after adding packages** | 8 MiB SPI flash budget exceeded (JFFS2 needs `>= 512 KiB` free blocks after SquashFS). | Remove non-essential packages from `diffconfig` or move extra userspace packages onto USB Extroot (`apk add` after mounting `/overlay` on `sda1`). |
| **`rebuild.sh --tag v25.12.x` fails to fetch from local mirror** | Local `openwrt` clone had `origin` pointing to a local filesystem path. | Fixed in `rebuild.sh` (automatically configures `upstream` remote pointing to `https://git.openwrt.org/openwrt/openwrt.git`). |
| **USB HDD disconnects or router reboots when drive spins up** | Bus-powered 2.5" HDD draws >500 mA or bumps the loose 12V DC jack. | Always use an externally powered enclosure/hub; check 12V barrel plug seating. |
