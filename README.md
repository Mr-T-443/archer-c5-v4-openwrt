# TP-Link Archer C5 v4 (ACT) — Ultra-Lean OpenWrt Wired Switch + Bare USB Serial

[![OpenWrt](https://img.shields.io/badge/OpenWrt-v25.12.6-00B5E2.svg)](https://openwrt.org)
[![Kernel](https://img.shields.io/badge/Linux-6.12.112-blue.svg)](https://kernel.org)
[![Target](https://img.shields.io/badge/Target-ramips%2Fmt7620-green.svg)](#1-hardware--locked-feature-stack)
[![Flash](https://img.shields.io/badge/Flash-8%20MiB%20W25Q64BV-orange.svg)](docs/01-hardware-and-flash.md)
[![Stable Release CI](https://github.com/Mr-T-443/archer-c5-v4-openwrt/actions/workflows/release.yml/badge.svg)](https://github.com/Mr-T-443/archer-c5-v4-openwrt/actions/workflows/release.yml)

Reproducible from-source **OpenWrt v25.12.x** (`Linux 6.12.112`) firmware build system, baked-in `files/` overlay, automated GitHub Actions release pipeline, blank-EEPROM recovery kit, and engineering documentation for the **TP-Link Archer C5 v4** (including the **ACT Fibernet India ISP-locked V4.0** unit: `MT7620A` + `RTL8367S`, `8 MiB` Flash / `64 MiB` RAM, USB 2.0/1.1).

Built as a maximally stripped, high-performance **Wired-Only 5-Port Hardware Gigabit Switch + Bare USB Serial Controller Host (Raspberry Pi Pico CDC-ACM & CP210x/CH341/FTDI UART) + `apk`** appliance (`-O2` kernel & MIPS32r2 userspace, zero Wi-Fi, zero NAS/storage, zero QoS, zero ZRAM/swap).

---

## Quick Start (Build From Scratch on Any Linux Host)

```bash
git clone git@github.com:Mr-T-443/archer-c5-v4-openwrt.git archer-c5-v4-work
cd archer-c5-v4-work

# 1. Clone OpenWrt v25.12.6, apply feeds/files/diffconfig & build:
./rebuild.sh

# 2. Or upgrade to a newer OpenWrt tag (e.g. v25.12.7) and flash live via SSH:
./rebuild.sh --tag v25.12.7 --flash

# 3. Verify live switch health after reboot:
./scripts/verify-router.sh
```

> **Automated GitHub Releases:** [`.github/workflows/release.yml`](.github/workflows/release.yml) checks upstream OpenWrt tags daily (`03:15 UTC`), automatically compiles and verifies any new stable release (`v*.*.*`, skipping `-rc*`), and publishes `sysupgrade.bin`, `factory.bin`, `tftp-recovery.bin`, `initramfs-kernel.bin`, manifest, and `sha256sums.txt` under **GitHub Releases**. You can also trigger builds manually via **Actions -> Run workflow**.
>
> **AI / LLM Contributors:** Start with [AGENTS.md](AGENTS.md) for all invariants, file maps, and historical gotchas.

---

## 1. Hardware & Locked Feature Stack

| Component | Included | Stripped / Nuked |
|---|---|---|
| **Core, Recovery & Hardware** | `base-files`, `dropbear`, `fstools`, `mtd`, `netifd`, `uci`, `logd`, `urandom-seed`, `urngd`, `kmod-leds-gpio` (LEDs), `kmod-gpio-button-hotplug` (Reset/Failsafe), `wan-led-watch` (15 KB native C `orange:wan` outage 2 Hz / degraded ~8 Hz LED monitor) | `luci*`, `uhttpd*`, `rpcd*`, `procd-ujail`, `zram-swap`, `kmod-zram`, `swap-utils`, `CONFIG_KERNEL_SWAP` |
| **5-Port Gigabit Switch & L3 Mgmt** | `swconfig`, `kmod-switch-rtl8367b` (all 5 ports `0 1 2 3 4 7t` switched in `RTL8367S` hardware silicon), direct `eth0.1` management (no `br-lan` bridge overhead), DHCPv4 (`lan`) + DHCPv6/SLAAC (`lan6` via `odhcp6c`), `umdns` (`archer-c5.local`) | `firewall4`, `nftables`, `kmod-nft-*`, `kmod-nf-conntrack*`, `dnsmasq`, `odhcpd-ipv6only`, `ppp*`, `tc-tiny`, `ip-tiny`, `kmod-sched-core`, `kmod-ifb` |
| **Wi-Fi** | *None (wired-only)* | All Wi-Fi drivers & daemons (`kmod-mt76x2*`, `kmod-rt2800-*`, `kmod-mac80211`, `kmod-cfg80211`, `wpad-basic-mbedtls`, `hostapd-common`, `iw`, `wifi-scripts`, `wireless-regdb`) |
| **Bare USB & Serial Control** | `kmod-usb2` (`ehci`), `kmod-usb-ohci` (USB 1.1 full-speed for direct Pi Pico plug-in), `kmod-usb-acm` (`/dev/ttyACM0`), `kmod-usb-serial-cp210x`, `kmod-usb-serial-ch341`, `kmod-usb-serial-ftdi` (`/dev/ttyUSB0`) | `kmod-usb-storage`, `kmod-fs-ext4`, `e2fsprogs`, `block-mount`, `hd-idle`, `ksmbd-server`, `kmod-fs-ksmbd`, `wsdd2`, `openssh-sftp-server`, `kmod-usb-ledtrig-usbport`, USB tethering |
| **Runtime Userspace Packages** | `apk-mbedtls`, `ca-bundle`, `libustream-mbedtls`, `uclient-fetch` (install userspace tools like `picocom`, `socat`, `ser2net` into `~4+ MiB` free `/overlay`) | — |
| **Compiler & Kernel Tuning** | `CONFIG_KERNEL_CC_OPTIMIZE_FOR_PERFORMANCE=y` (`-O2`), `-O2 -mips32r2 -mtune=24kc` (no MIPS16), `1024 KiB` XZ SquashFS | Debug/kallsyms/cgroups/namespaces/swap |

> **Important Notes on `apk` & `scp`:**
> - **Userspace packages** (`picocom`, `socat`, `ser2net`, etc.) can be installed at runtime via `apk update && apk add <pkg>`. Custom kernel builds have a unique `vermagic`, so any `kmod-*` packages must be compiled via `rebuild.sh` / GitHub Actions.
> - **`openssh-sftp-server` is stripped**—always use `scp -O <file> root@archer-c5.local:/tmp/` (legacy SCP mode).

---

## 2. Repository Layout

```text
archer-c5-v4-openwrt/
├── .github/workflows/
│   └── release.yml                            # Daily stable OpenWrt release poller, builder, verifier & GitHub Release publisher
├── README.md                                  # Master overview, quickstart & feature stack
├── AGENTS.md                                  # LLM / AI agent & engineer invariant reference
├── BUILD-REPORT.md                            # Historical engineering bring-up chronicle
├── versions.sh                                # Pinned OpenWrt tag/commit, target, flash ceiling & MTD hashes
├── diffconfig                                 # Canonical ultra-lean wired switch + bare USB serial + apk config
├── rebuild.sh                                 # From-scratch bootstrap, tag-upgrade, guardrail & --flash script
├── package/wan-led-watch/                     # Native C raw-ICMP procd daemon (orange:wan 2 Hz outage / ~8 Hz degraded LED alert)
├── files/                                     # Baked-in rootfs overlay (symlinked into openwrt/files)
│   └── etc/
│       ├── sysctl.d/99-c5v4.conf              # 64 MiB RAM socket/DMA headroom, fq_codel, panic=10
│       ├── crontabs/root                      # Daily 06:00 IST auto-reboot & hourly multi-server NTP sync
│       └── uci-defaults/99-c5v4-dumb-switch   # First-boot 5-port switch1 VLAN 1, direct eth0.1, MAC pin, umdns, dhcpv6, wan-led-watch
├── scripts/
│   ├── verify-artifacts.sh                    # Post-build size, manifest, .config, SquashFS overlay/USB kmods & SHA-256 verifier
│   ├── verify-router.sh                       # One-command SSH health check for live Archer C5 v4
│   ├── synthesize-eeprom.py                   # Generates 64 KiB mtd6-rom.bin & mtd8-radio.bin for any unicast MAC
│   └── serial-catch-uboot.py                  # Automated /dev/ttyUSB0 U-Boot ('4') / Failsafe ('f') catcher
├── eeprom-work/                               # Historical MER1200G v1 EEPROMs & synthesized mtd6/mtd8 images
├── reference/                                 # Reference buildinfo & manifests
└── docs/                                      # Modular 7-part engineering manual (01 through 07)
```

> **Safety Reminder:** Never erase or overwrite `mtd0` (`0x000000–0x020000`, `u-boot`). For high-draw USB devices, use an externally powered USB hub.
