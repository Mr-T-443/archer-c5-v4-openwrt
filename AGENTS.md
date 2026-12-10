# AGENTS.md — AI / LLM & Engineer Complete Handoff Reference

Read this file first when resuming work on this TP-Link Archer C5 v4 repository from any new session or host.

---

## 1. Mission & Current Ground Truth

- **Hardware:** TP-Link Archer C5 v4 (ACT Fibernet India unit), `ramips/mt7620` (`MT7620A` + external `RTL8367S` 5-port Gigabit switch), **8 MiB SPI-NOR (`W25Q64BV`) / 64 MiB RAM**, USB 2.0/1.1 port.
- **Role:** Maximally stripped, high-performance **Wired-Only 5-Port Hardware Gigabit Switch + Bare USB Serial Host (Pi Pico CDC-ACM + CP210x/CH341/FTDI) + `apk`** appliance (`-O2` kernel & MIPS32r2 userspace, LEDs & Reset/Failsafe preserved; NO Wi-Fi, NO ZRAM/swap, NO NAS/ksmbd/SFTP/USB storage, NO tc QoS/IFB, NO LuCI/firewall/dnsmasq).
- **L2 Switching:** All 5 RJ45 ports (`0..4`) switch at hardware Gigabit wire speed inside `RTL8367S` (`switch1` VLAN 1 `0 1 2 3 4 7t`). CPU management binds directly to `eth0.1` (no `br-lan` software bridge overhead).
- **Live Reachability (on home LAN):** `ssh root@archer-c5.local` (pinned MAC `02:c5:04:13:09:69`, DHCPv4 + IPv6 SLAAC/DHCPv6).

---

## 2. Hard Invariants (NEVER Violate)

1. **NEVER erase or write `mtd0` (`0x000000–0x020000`, `u-boot`).** Local backup exists off-git at `backup-mtd0-uboot.bin` (SHA-256 `b4aa1bb37942980e0ec28492775a564596aff5a0f2119a70daaeaac0efa66278`).
2. **NEVER overwrite `mtd5..mtd8` (`0x7c0000–0x800000`) during firmware flashing.** Firmware lives strictly in `mtd1` (`0x020000–0x7c0000`, `7,995,392` B max).
3. **Keep `sysupgrade.bin` well below `7,995,392` B** (enforce `>= 512 KiB` JFFS2 headroom via `--strict-margin`).
4. **Keep `kmod-usb-ohci` + `kmod-usb-acm` + `kmod-usb-serial-{cp210x,ch341,ftdi}` baked into the image:** MT7620A has separate EHCI (USB 2.0) and OHCI (USB 1.1) controllers—a Raspberry Pi Pico plugged directly into the router requires OHCI + `cdc-acm`, and custom-kernel `vermagic` prevents installing `kmod-*` via `apk` from upstream repos.
5. **Keep Wi-Fi, ZRAM/swap, NAS/storage, and QoS stripped:** `rebuild.sh` and `scripts/verify-artifacts.sh` enforce zero Wi-Fi/ksmbd/tc/storage/swap packages and `CONFIG_KERNEL_CC_OPTIMIZE_FOR_PERFORMANCE=y`.
6. **Keep `umdns` `jail=0`:** `procd-ujail` is stripped from `diffconfig`, so `umdns` refuses to start if `jail=1`.
7. **Always use `scp -O`:** `openssh-sftp-server` is stripped to keep the image minimal.
8. **Keep `wan-led-watch` enabled:** Native C raw-ICMP `procd` package in `package/wan-led-watch/` drives `orange:wan` (2 Hz on true internet outage across 1.1.1.1/8.8.8.8/9.9.9.9, ~8.3 Hz on high RTT/jitter/loss) and restores `green:wan` (`switch1` `0x10`) when healthy.
9. **Physical hardware caveat (this unit):** The 12V DC barrel jack is physically loose — prefer SSH `sysupgrade` over power-cycling, and warn the user before requesting a physical reboot.

---

## 3. Repository File Map

| Path | Role |
|---|---|
| `versions.sh` | Single source of truth for OpenWrt tag/commit, target, flash ceiling, MACs, and expected `mtd6`/`mtd8` SHA-256s. |
| `diffconfig` | Canonical ultra-lean wired switch + bare USB serial + `apk` OpenWrt config. Always edit this (never only `openwrt/.config`). |
| `rebuild.sh` | End-to-end build, OpenWrt tag upgrade (`--tag v25.12.x`), guardrail check, and verified SSH `--flash` (`scp -O`). Auto-clones `openwrt/` if absent. |
| `files/` | Rootfs overlay symlinked into `openwrt/files` and baked into `root.squashfs`: `etc/uci-defaults/99-c5v4-dumb-switch`, `etc/sysctl.d/99-c5v4.conf`. |
| `.github/workflows/release.yml` | Daily CI workflow: detects new stable upstream OpenWrt tags, runs `rebuild.sh --strict-margin` + `scripts/verify-artifacts.sh`, publishes GitHub Releases, and opens an issue if a scheduled build fails. |
| `scripts/verify-artifacts.sh` | Post-build verifier checking image sizes, JFFS2 margin, manifest packages, `-O2`/no-swap `.config` flags, `root.squashfs` overlay/USB serial kmods, absence of stripped kmods, and `sha256sums`. |
| `scripts/verify-router.sh` | Non-destructive SSH health check verifying kernel, RAM (no swap), `/overlay`, `switch1`, direct `eth0.1` IPv4/IPv6, USB serial kmods & `/dev/ttyACM*`/`ttyUSB*`, LEDs, `apk`, daemons, and `mtd6`/`mtd8` hashes. |
| `scripts/synthesize-eeprom.py` | Reproducibly builds `mtd6-rom.bin` and `mtd8-radio.bin` for any unicast MAC (historical recovery tool). |
| `scripts/serial-catch-uboot.py` | Automated `/dev/ttyUSB0` catcher (`4` for U-Boot `MT7620 #`, `f` for OpenWrt Failsafe). |
| `eeprom-work/` & `docs/` | Hardware notes, build/flashing/recovery manuals, and historical EEPROM recovery assets. |

---

## 4. Fast Commands

```bash
# Verify live switch health
./scripts/verify-router.sh

# Trigger GitHub Actions build for v25.12.6 (overwriting release assets)
gh workflow run release.yml -f openwrt_tag=v25.12.6 -f force_rebuild=true

# Local build & verified SSH flash (scp -O)
./rebuild.sh --tag v25.12.6 --strict-margin --flash
```
