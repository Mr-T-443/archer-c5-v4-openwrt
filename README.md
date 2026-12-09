# TP-Link Archer C5 v4 (ACT) — Reproducible Ultra-Lean OpenWrt 25.12.6 Build

[![OpenWrt](https://img.shields.io/badge/OpenWrt-v25.12.6-00B5E2.svg)](https://openwrt.org)
[![Kernel](https://img.shields.io/badge/Linux-6.12.112-blue.svg)](https://kernel.org)
[![Target](https://img.shields.io/badge/Target-ramips%2Fmt7620-green.svg)](#1-hardware--locked-feature-stack)
[![Flash](https://img.shields.io/badge/Flash-8%20MiB%20W25Q64BV-orange.svg)](docs/01-hardware-and-flash.md)
[![Stable Release CI](https://github.com/Mr-T-443/archer-c5-v4-openwrt/actions/workflows/release.yml/badge.svg)](https://github.com/Mr-T-443/archer-c5-v4-openwrt/actions/workflows/release.yml)

Reproducible from-source **OpenWrt v25.12.6** (`Linux 6.12.112`) firmware build system, baked-in `files/` overlay, feed patch, blank-EEPROM Wi-Fi recovery kit, and complete engineering documentation for the **TP-Link Archer C5 v4** (including the **ACT Fibernet India ISP-locked V4.0** unit: `MT7620A` + `MT7612E` + `RTL8367S`, `8 MiB` Flash / `64 MiB` RAM, USB 2.0).

Built as a hardened, unattended **Dumb AP + 5-Port Gigabit Switch + External USB HDD/SSD Storage & Extroot + Kernel SMB (`ksmbd`) + Per-SSID/Per-Port `tc TBF` Speed Limiting** appliance.

---

## Quick Start (Build From Scratch on Any Linux Host)

```bash
git clone https://github.com/Mr-T-443/archer-c5-v4-openwrt.git archer-c5-v4-work
cd archer-c5-v4-work

# 1. Clone OpenWrt v25.12.6, apply feeds/patches/files/diffconfig & build:
./rebuild.sh

# 2. Or upgrade to a newer OpenWrt tag (e.g. v25.12.7) and flash live via SSH:
./rebuild.sh --tag v25.12.7 --flash

# 3. Verify live router health after reboot:
./scripts/verify-router.sh
```

> **Automated GitHub Releases:** [`.github/workflows/release.yml`](.github/workflows/release.yml) checks upstream OpenWrt tags daily (`03:15 UTC`), automatically compiles and verifies any new stable release (`v*.*.*`, skipping `-rc*`), and publishes `sysupgrade.bin`, `factory.bin`, `tftp-recovery.bin`, `initramfs-kernel.bin`, manifest, and `sha256sums.txt` under **GitHub Releases**. You can also trigger builds manually via **Actions → Run workflow**.
>
> **AI / LLM Contributors:** Start with [AGENTS.md](AGENTS.md) for all invariants, file maps, and historical gotchas.

---

## Documentation Index

| Document | Contents |
|---|---|
| [AGENTS.md](AGENTS.md) | Concise machine/human handoff: ground truth, hard safety invariants, file map, and pitfalls |
| [BUILD-REPORT.md](BUILD-REPORT.md) | Complete executive engineering report & bring-up chronicle |
| [docs/01-hardware-and-flash.md](docs/01-hardware-and-flash.md) | SoC, radios, `RTL8367S` port map, GPIOs/LEDs, full 8 MiB SPI MTD layout, MAC derivation, UART |
| [docs/02-build-environment-and-from-scratch.md](docs/02-build-environment-and-from-scratch.md) | Host prerequisites, clean from-scratch builds, `rebuild.sh` flags, upgrading to future OpenWrt tags/series |
| [docs/03-config-patches-and-files-overlay.md](docs/03-config-patches-and-files-overlay.md) | Line-by-line breakdown of `diffconfig`, `ksmbd` `wsdd2` patch, and every file in `files/` |
| [docs/04-flashing-upgrading-and-recovery.md](docs/04-flashing-upgrading-and-recovery.md) | SSH `sysupgrade`, ACT UART U-Boot TFTP (`test.bin`), Auto-TFTP, Failsafe & `fstools` `FS_NONE` pitfall |
| [docs/05-blank-eeprom-and-wifi-recovery.md](docs/05-blank-eeprom-and-wifi-recovery.md) | Blank `mtd5..mtd8` forensics, `mt76x2e` hang root cause, MER1200G v1 twin EEPROMs, `mtd-rw.ko` live restore, VHT80 `hostapd` fix |
| [docs/06-dumb-ap-wifi-qos-and-usb-storage.md](docs/06-dumb-ap-wifi-qos-and-usb-storage.md) | First-boot security, dual-band Wi-Fi/802.11r, `tc TBF + IFB` per-SSID/port shaping, USB Extroot + swap + `ksmbd` + `hd-idle` |
| [docs/07-live-verification-and-troubleshooting.md](docs/07-live-verification-and-troubleshooting.md) | Live post-`sysupgrade` hardware verification matrix & symptom -> root cause -> fix guide |
| [eeprom-work/README.md](eeprom-work/README.md) | Inventory of Mercury MER1200G v1 & MediaTek reference EEPROMs and MAC regeneration |

---

## 1. Hardware & Locked Feature Stack

| Component | Included | Stripped / Nuked |
|---|---|---|
| **Core & Recovery** | `base-files`, `dropbear`, `fstools`, `mtd`, `netifd`, `uci`, `logd`, `urandom-seed`, `urngd`, `kmod-gpio-button-hotplug`, `kmod-leds-gpio` (native `sysupgrade`, Reset button, Failsafe preserved) | `luci*`, `uhttpd*`, `rpcd*`, `procd-ujail`, `procd-seccomp` |
| **Networking (IPv4 + IPv6)** | Pure L2 bridge (`br-lan`) across all 5 Gigabit ports (`switch1` VLAN 1: `0 1 2 3 4 7t`, `igmp_snooping=0`), DHCPv4 (`lan`) + SLAAC/DHCPv6 (`lan6` via `odhcp6c`), `umdns` (`archer-c5.local` with `_ssh._tcp` & `_smb._tcp`) | `firewall4`, `nftables`, `kmod-nft-*`, `kmod-nf-conntrack*`, `dnsmasq`, `odhcpd-ipv6only`, `ppp*`, `wsdd2` |
| **Switch & Dual-Band Wi-Fi** | `swconfig`, `kmod-switch-rtl8367b`, `kmod-rt2800-soc` (2.4 GHz `HT20`), `kmod-mt76x2` (5 GHz `802.11ac VHT80`), `wpad-basic-mbedtls` (country `IN`, 2.4 GHz `legacy_rates=0`) | — |
| **Speed Limiting (Option A)** | `tc-tiny`, `ip-tiny`, `kmod-sched-core`, `kmod-ifb`, `/etc/init.d/port-ssid-limit` (`TBF` + `ifb` per-SSID & per-VLAN-isolated port) | `sqm-scripts`, `kmod-sched-cake`, `qosify` |
| **External HDD/SSD & Extroot** | `kmod-usb2`, `kmod-usb-storage` (BOT), `block-mount`, `kmod-fs-ext4`, `e2fsprogs`, `swap-utils`, `zram-swap`, `hd-idle` (disabled by default) | `kmod-usb-ohci`, `kmod-usb-storage-uas`, `kmod-usb-ledtrig-usbport` |
| **File Sharing** | `ksmbd-server` (`kmod-fs-ksmbd`) + `openssh-sftp-server` | `samba4-server` |
| **Extroot Package Manager** | `apk-mbedtls`, `ca-bundle`, `libustream-mbedtls`, `uclient-fetch` | — |

---

## 2. Repository Layout

```text
archer-c5-v4-openwrt/
├── .github/workflows/
│   └── release.yml                            # Daily stable OpenWrt release poller, builder, verifier & GitHub Release publisher
├── README.md                                  # Master overview, quickstart, docs index & checksums
├── AGENTS.md                                  # LLM / AI agent & engineer invariant reference
├── BUILD-REPORT.md                            # Complete engineering bring-up chronicle
├── versions.sh                                # Pinned OpenWrt tag/commit, target, flash ceiling & MTD hashes
├── diffconfig                                 # Canonical stripped OpenWrt v25.12.6 config (135 packages)
├── rebuild.sh                                 # From-scratch bootstrap, tag-upgrade, guardrail & --flash script
├── patches/
│   └── 001-ksmbd-tools-drop-wsdd2.patch       # Strips select PACKAGE_wsdd2 from ksmbd-tools feed Makefile
├── files/                                     # Baked-in rootfs overlay (symlinked into openwrt/files)
│   └── etc/
│       ├── config/port_ssid_limit             # UCI template for per-SSID / per-VLAN-port tc TBF + IFB limits
│       ├── init.d/port-ssid-limit             # Lightweight tc TBF + IFB speed-limiting init service
│       ├── ksmbd/ksmbd.conf.template          # 64 MiB RAM-tuned SMB2/3 global config (128 KiB max frames)
│       ├── sysctl.d/99-c5v4.conf              # 4 MiB dirty writeback cap, DMA headroom, ASLR=0, panic=10
│       └── uci-defaults/99-c5v4-dumb-ap       # First-boot Dumb AP, 5-port switch1, MAC pin, eth0.2 cleanup, umdns, dhcpv6
├── scripts/
│   ├── verify-artifacts.sh                    # Post-build size, manifest, .config, SquashFS overlay & SHA-256 verifier
│   ├── synthesize-eeprom.py                   # Generates 64 KiB mtd6-rom.bin & mtd8-radio.bin for any unicast MAC
│   ├── verify-router.sh                       # One-command SSH health check for live Archer C5 v4
│   └── serial-catch-uboot.py                  # Automated /dev/ttyUSB0 U-Boot ('4') / Failsafe ('f') catcher
├── eeprom-work/                               # MER1200G v1 hardware-twin EEPROMs, MediaTek refs & mtd6/mtd8 images
├── reference/                                 # Frozen buildinfo, profiles.json, manifest & sha256sums.txt
└── docs/                                      # Modular 7-part engineering manual (01 through 07)
```

---

## 3. Verified Live Status & Build Artifacts (`v25.12.6`)

- **Build Target:** `OpenWrt 25.12.6` (`r33311-981c978eff`, kernel `6.12.112`, commit `64900e756e`), `135` packages.
- **Flash Budget (`IMAGE_SIZE := 7808k` = `7,995,392` B):**
  - `kernel`: `2,094,767` B | `rootfs` (`root.squashfs`, 1 MiB XZ): `4,008,104` B
  - `sysupgrade.bin`: **`6,160,663` B** (**`1,791` KiB** margin; live `/overlay` JFFS2 `1.8M` total / `1.5M` free)
- **Live Hardware Verified:**
  - `br-lan` (`02:c5:04:13:09:69`): IPv4 + IPv6, `umdns` (`archer-c5.local`), `switch1` VLAN 1 `0 1 2 3 4 7t` @ `1000baseT full-duplex`.
  - **2.4 GHz (`phy1-ap0` / `rt2800soc`):** `ch 1 (2412 MHz)`, `HT20`, `30 dBm`, `AP-ENABLED`.
  - **5 GHz (`phy0-ap0` / `mt76x2e`):** `ch 36 (5180 MHz)`, `80 MHz VHT80 (center1: 5210 MHz)`, `22 dBm`, `AP-ENABLED`.
  - `zram0` swap (`28,668` KiB), `mtd6` (`a5d6d8a0...`) and `mtd8` (`e1de51b7...`) preserved across `sysupgrade -v`.

| Artifact | Size (Bytes) | SHA-256 |
|---|---:|---|
| `openwrt-ramips-mt7620-tplink_archer-c5-v4-squashfs-sysupgrade.bin` | `6,160,663` | `3b3d0124d8679b2a808267dbaf211efc21c418e170b893583c8380ffc4de94a1` |
| `openwrt-ramips-mt7620-tplink_archer-c5-v4-squashfs-factory.bin` | `7,995,392` | `d450e3881fd1a0a6aa0ee626077ce545db92edfd67b664d2cfc11c3bae01f30e` |
| `openwrt-ramips-mt7620-tplink_archer-c5-v4-squashfs-tftp-recovery.bin` | `8,126,464` | `196c4c91f3fc9be7d9a6aec9fffbc0b8d167d8e5cb84154581b08e20f3d8e448` |
| `openwrt-ramips-mt7620-tplink_archer-c5-v4-initramfs-kernel.bin` | `6,061,257` | `79b1a7dcd567833fbfa0b46e2a48ce01b187d0a6fc854f85af26b4cae549e6da` |
| `openwrt-ramips-mt7620-tplink_archer-c5-v4.manifest` | `4,216` | `63bf0b792c53654dd547b987f493008ddbe2621cafc4c225f941088006ef2e8c` |

> **Safety Reminder:** Never erase or overwrite `mtd0` (`0x000000–0x020000`, `u-boot`). Always use an **externally powered** enclosure or hub when connecting a 2.5" USB HDD/SSD.
