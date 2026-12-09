# AGENTS.md — AI / LLM & Engineer Complete Handoff Reference

Read this file first when resuming work on this TP-Link Archer C5 v4 repository from any new session or host.

---

## 1. Mission & Current Ground Truth

- **Hardware:** TP-Link Archer C5 v4 (ACT Fibernet India unit), `ramips/mt7620` (`MT7620A` + `MT7612E` + `RTL8367S`), **8 MiB SPI-NOR (`W25Q64BV`) / 64 MiB RAM**, USB 2.0.
- **Role:** Ultra-lean headless **Dumb AP + 5-Port Gigabit Switch + USB HDD/SSD Extroot & `ksmbd` NAS + Per-SSID/Port `tc TBF` QoS** (no LuCI, no firewall/NAT, no dnsmasq/odhcpd, no wsdd2).
- **Live Status:** Flashed and verified on **OpenWrt `25.12.6`** (`r33311-981c978eff`, Linux `6.12.112`, commit `64900e756efa667774214f9c6b17c113222e01f7`). Both wired Gigabit (`switch1` VLAN 1 `0 1 2 3 4 7t`) and dual-band Wi-Fi (`2.4 GHz HT20` + `5 GHz 802.11ac VHT80`) work cleanly across cold reboots.
- **Live Reachability (on home LAN):** `ssh root@archer-c5.local` (DHCPv4 `192.168.5.154/24` + IPv6 SLAAC/DHCPv6, pinned MAC `02:c5:04:13:09:69`).

---

## 2. Hard Invariants (NEVER Violate)

1. **NEVER erase or write `mtd0` (`0x000000–0x020000`, `u-boot`).** Local backup exists off-git at `backup-mtd0-uboot.bin` (SHA-256 `b4aa1bb37942980e0ec28492775a564596aff5a0f2119a70daaeaac0efa66278`).
2. **NEVER overwrite `mtd5..mtd8` (`0x7c0000–0x800000`) during firmware flashing.** Firmware lives strictly in `mtd1` (`0x020000–0x7c0000`, `7,995,392` B max). `sysupgrade -v` preserves `mtd6` and `mtd8`.
3. **Keep `sysupgrade.bin` well below `7,995,392` B** (leave `>= 512 KiB` JFFS2 headroom; currently `6,160,663` B = `1,791 KiB` margin).
4. **Never break 802.11ac VHT80:** Both `CONFIG_PACKAGE_kmod-mt76x2=y` and `CONFIG_DRIVER_11AC_SUPPORT=y` MUST be present in `openwrt/.config`. If `kmod-mt76x2` was ever toggled off, run `./rebuild.sh --clean-hostapd`.
5. **Keep `wsdd2` stripped:** `patches/001-ksmbd-tools-drop-wsdd2.patch` must stay applied to `openwrt/feeds/packages/net/ksmbd-tools/Makefile` after any `./scripts/feeds update -a`. `rebuild.sh` automates this.
6. **Keep `umdns` `jail='0'` and `br-lan` `igmp_snooping='0'`:** `procd-ujail` is stripped from `diffconfig`, so `umdns` will refuse to start if `jail='1'`.
7. **Keep `kernel.randomize_va_space = 0` in `files/etc/sysctl.d/99-c5v4.conf`:** Required to avoid MT7620A `rt2800soc` DMA watchdog stalls.
8. **Physical hardware caveat (this unit):** The 12V DC barrel jack is physically loose — prefer SSH `sysupgrade -v` over power-cycling, and warn the user before requesting a physical reboot.

---

## 3. Repository File Map

| Path | Role |
|---|---|
| `versions.sh` | Single source of truth for OpenWrt tag/commit, target, flash ceiling, MACs, and expected `mtd6`/`mtd8` SHA-256s. |
| `diffconfig` | Canonical minimal OpenWrt config (`135` packages). Always edit this (never only `openwrt/.config`). |
| `rebuild.sh` | End-to-end build, OpenWrt tag upgrade (`--tag v25.12.x`), guardrail check, and verified SSH `--flash`. Auto-clones `openwrt/` if absent. |
| `files/` | Rootfs overlay symlinked into `openwrt/files` and baked into `root.squashfs`: `99-c5v4-dumb-ap`, `99-c5v4.conf`, `ksmbd.conf.template`, `port-ssid-limit`, `port_ssid_limit`. |
| `patches/001-ksmbd-tools-drop-wsdd2.patch` | Removes `select PACKAGE_wsdd2` from `feeds/packages/net/ksmbd-tools/Makefile`. |
| `eeprom-work/` | Mercury MER1200G v1 factory EEPROMs (`mer1200g_mt7620.bin`, `mer1200g_mt7612e.bin`), MediaTek refs, and synthesized `mtd6-rom.bin` / `mtd8-radio.bin`. |
| `.github/workflows/release.yml` | Daily CI workflow: detects new stable upstream OpenWrt tags, runs `rebuild.sh --strict-margin` + `scripts/verify-artifacts.sh`, publishes GitHub Releases, and opens an issue if a scheduled build fails. |
| `scripts/verify-artifacts.sh` | Post-build verifier checking image sizes, JFFS2 margin, manifest packages, 802.11ac `.config` flags, `root.squashfs` overlay/kmods, and `sha256sums`. |
| `scripts/synthesize-eeprom.py` | Reproducibly builds `mtd6-rom.bin` and `mtd8-radio.bin` for any unicast MAC. |
| `scripts/verify-router.sh` | Non-destructive SSH health check verifying kernel, RAM/zram, `/overlay`, `switch1`, IPv4/IPv6, both Wi-Fi APs, daemons, and `mtd6`/`mtd8` hashes. |
| `scripts/serial-catch-uboot.py` | Automated `/dev/ttyUSB0` catcher (`4` for U-Boot `MT7620 #`, `f` for OpenWrt Failsafe). |
| `reference/` | Frozen `config.buildinfo`, `feeds.buildinfo`, `version.buildinfo`, `profiles.json`, `.manifest`, and `sha256sums.txt` from the verified `v25.12.6` build. |
| `docs/01..07-*.md` | Deep modular manuals covering hardware, build/upgrades, config/overlay, flashing/recovery, blank-EEPROM recovery, daily ops/QoS/USB, and troubleshooting. |

---

## 4. Known Historical Pitfalls (Do Not Repeat)

- **Blank `mtd8` + `mt76x2e` hang:** On a unit with blank `0xFF` `mtd8`, booting an image with `kmod-mt76x2` baked in hangs at `Build Time: 201607111443____`. Recover using `./rebuild.sh --no-mt76x2` -> UART U-Boot flash -> restore `mtd6`/`mtd8` via `mtd-rw.ko` -> flash full image.
- **`fstools` Failsafe `FS_NONE` overlay bug:** Writing files to `/dev/mtdblock4` in Failsafe before `mtd4` offset `0` has JFFS2 magic `85 19` (`0x1985`) causes `mount_root` to ignore `/overlay` and mount `tmpfs` instead.
- **Interface numbering quirk:** `radio0` (`wmac`, 2.4 GHz) creates `phy1-ap0`; `radio1` (`pci`, 5 GHz) creates `phy0-ap0`.
- **Host `openwrt` remote quirk on `minipc`:** The local `openwrt/` clone's `origin` pointed to `/home/shuhaib/openwrt-25.12.6`; `rebuild.sh` now detects non-URL origins and fetches tags from `https://git.openwrt.org/openwrt/openwrt.git` via remote `upstream`.

---

## 5. Fast Commands for Common Agent Tasks

```bash
# Verify live router health
./scripts/verify-router.sh

# Incremental rebuild after editing diffconfig or files/
./rebuild.sh

# Upgrade to a newer OpenWrt release tag & flash over SSH
./rebuild.sh --tag v25.12.7 --flash

# Regenerate mtd6/mtd8 images with a new base MAC
./scripts/synthesize-eeprom.py --mac 02:c5:04:13:09:69
```
