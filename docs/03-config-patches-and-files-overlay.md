# 03 — Configuration (`diffconfig`), Feed Patch & `files/` Overlay Breakdown

Every compiler flag, package inclusion/exclusion, feed patch, and baked-in file in `files/` is explained below so future edits never accidentally break 8 MiB flash fit, 64 MiB RAM stability, VHT80 Wi-Fi, or Dumb AP switching.

---

## 1. `diffconfig` Architecture (135 Packages, `6.16 MB` Sysupgrade)

### Target & Compiler Optimizations
- `CONFIG_TARGET_ramips=y`, `CONFIG_TARGET_ramips_mt7620=y`, `CONFIG_TARGET_ramips_mt7620_DEVICE_tplink_archer-c5-v4=y`
- `CONFIG_DEVEL=y` + `CONFIG_CCACHE=y` — enables compiler caching across incremental rebuilds.
- `CONFIG_TARGET_OPTIMIZATION="-Os -pipe -mno-branch-likely -mips32r2 -mtune=24kc -fno-caller-saves -fomit-frame-pointer"` + `CONFIG_USE_MIPS16=y` + `CONFIG_USE_GC_SECTIONS=y` + `CONFIG_USE_SSTRIP=y` + `CONFIG_SSTRIP_DISCARD_TRAILING_ZEROES=y` — shrinks userspace binaries significantly and improves hit rate in the MT7620A's 64 KiB instruction cache.
- `CONFIG_TARGET_SQUASHFS_BLOCK_SIZE=1024` — 1 MiB XZ SquashFS blocks save hundreds of KiB on the 8 MiB SPI flash.
- `CONFIG_KERNEL_CC_OPTIMIZE_FOR_SIZE=y` + `CONFIG_KERNEL_SWAP=y` — optimizes kernel for size and enables swap (`zram0` + optional USB disk swap).
  - *Note:* `CONFIG_STRIP_KERNEL_EXPORTS` depends on `BROKEN` in v25.12.6 and is automatically ignored by `defconfig`; `CONFIG_KERNEL_DEBUG_FS` is auto-selected by `mac80211`.
- **Disabled kernel bloat:** `KALLSYMS`, `DEBUG_INFO`, `CRASHLOG`, `ELF_CORE`, `PRINTK_TIME`, `MAGIC_SYSRQ`, `CGROUPS`, `NAMESPACES`.

### Stripped Router/Web/Firewall Bloat
Because this appliance is a pure **L2 Dumb AP + Gigabit Switch + NAS**, the entire L3 routing/firewall/web stack is excluded:
- Web UI: `luci*`, `uhttpd`, `rpcd`
- Firewall / NAT / Conntrack: `firewall4`, `nftables*`, `kmod-nft-*`, `kmod-nf-conntrack*`
- DHCP/DNS servers & PPPoE: `dnsmasq`, `odhcpd-ipv6only`, `ppp*`
- Sandboxing / Discovery bloat: `procd-ujail`, `procd-seccomp`, `wsdd2`
- Unused USB 1.1 / LED triggers: `kmod-usb-ohci`, `kmod-usb-ledtrig-usbport`

### Included Feature Stack
| Group | Packages | Why Included |
|---|---|---|
| **Core & Recovery** | `base-files`, `dropbear`, `fstools`, `mtd`, `netifd`, `uci`, `logd`, `urandom-seed`, `urngd`, `kmod-gpio-button-hotplug`, `kmod-leds-gpio` | SSH management, native `sysupgrade`, Reset button, Failsafe mode, hardware LEDs. |
| **IPv6 & mDNS** | `odhcp6c`, `umdns` | Native SLAAC/DHCPv6 client + zero-config `archer-c5.local` (`_ssh._tcp`, `_smb._tcp`). |
| **Extroot Package Mgmt** | `apk-mbedtls`, `ca-bundle`, `libustream-mbedtls`, `uclient-fetch` | OpenWrt 25.12 `apk` package manager for installing extra packages once USB Extroot is attached. |
| **Switch & Dual-Band Wi-Fi** | `swconfig`, `kmod-switch-rtl8367b`, `kmod-rt2800-soc`, `kmod-mt76x2`, `wpad-basic-mbedtls` | RTL8367S 5-port Gigabit switch + 2.4 GHz HT20/40 + 5 GHz 802.11ac VHT80 (`kmod-mt76x2` also triggers `CONFIG_DRIVER_11AC_SUPPORT=y` in `hostapd`!). |
| **QoS / Speed Limiting** | `tc-tiny`, `ip-tiny`, `kmod-sched-core`, `kmod-ifb` | Provides `sch_tbf`, `sch_ingress`, `cls_u32`, `act_mirred`, `ifb` for lightweight per-SSID / per-VLAN-port shaping without `cake`/`sqm` RAM/CPU overhead. |
| **USB 2.0 HDD/SSD & Swap** | `kmod-usb2`, `kmod-usb-storage`, `block-mount`, `kmod-fs-ext4`, `e2fsprogs`, `swap-utils`, `zram-swap`, `hd-idle` | External powered USB drive, Extroot `/overlay`, `e2fsck`, disk swap + `zram0` swap, HDD spindown. |
| **File Sharing** | `ksmbd-server`, `openssh-sftp-server` | In-kernel SMB2/3 server (tiny RAM footprint vs Samba4) + SFTP support. |

---

## 2. Feed Patch: `patches/001-ksmbd-tools-drop-wsdd2.patch`

Upstream `feeds/packages/net/ksmbd-tools/Makefile` hard-selects `PACKAGE_wsdd2` inside `Package/ksmbd-server/config`, which wastes flash/RAM when `umdns` already provides mDNS discovery.

```diff
diff --git a/net/ksmbd-tools/Makefile b/net/ksmbd-tools/Makefile
index 0f09c1c..111e6a9 100644
--- a/net/ksmbd-tools/Makefile
+++ b/net/ksmbd-tools/Makefile
@@ -45,7 +45,6 @@ define Package/ksmbd-server/description
 endef
 
 define Package/ksmbd-server/config
-  select PACKAGE_wsdd2
 endef
```

`rebuild.sh` automatically re-applies this patch after every `./scripts/feeds update -a`.

---

## 3. Complete `files/` Rootfs Overlay Inventory

`openwrt/files` is symlinked to `../files`. Every file below is compiled directly into `root.squashfs` and therefore survives `firstboot` / factory resets!

### A. `files/etc/uci-defaults/99-c5v4-dumb-ap` (`0755`)
Runs **once on first boot** (and after any factory reset), then deletes itself from `/overlay` upon returning `exit 0`:
1. **System identity:** Sets hostname `archer-c5`, RAM-only ring log buffer `64 KiB`, timezone `Asia/Kolkata` (`IST-5:30`), and `zram_comp_algo='lzo-rle'`.
2. **5-Port Gigabit Switch Unification (`switch1`):**
   - Deletes `network.wan` and `network.wan6`.
   - Removes `switch1` VLAN `2` and any leftover `eth0.2` `@device` section.
   - Merges all 5 physical Gigabit ports (`0 1 2 3 4`) plus CPU port `7t` onto `switch1` VLAN `1` (`eth0.1`).
3. **Bridge Multicast & Deterministic MAC Pinning:**
   - Sets `igmp_snooping=0` on `br-lan` so upstream IPv6 Router Advertisements (RAs) and mDNS (`224.0.0.251` / `ff02::fb`) pass cleanly without snooping drops.
   - Pins `eth0` and `br-lan` to `02:c5:04:13:09:69` (guarantees stable upstream DHCP leases even if `mtd6` were ever blank).
4. **Upstream Dual-Stack Client (`lan` + `lan6`):**
   - Switches `network.lan` from static `192.168.1.1` to `proto='dhcp'` (`hostname='archer-c5'`).
   - Adds `network.lan6` (`proto='dhcpv6'`, `device='@lan'`, `reqaddress='try'`, `reqprefix='no'`) for native IPv6 management/SLAAC.
5. **`umdns` Configuration:**
   - Sets `jail='0'` (**critical** because `procd-ujail` is stripped from this build — without `jail='0'`, `umdns` fails to start!) and binds exclusively to `lan`.
6. **Wireless Defaults:**
   - Sets `country=IN` on `radio0`/`radio1` and disables 802.11b `legacy_rates=0` on the `2g` band.
7. **`ksmbd` & `hd-idle` Defaults:**
   - Binds `ksmbd` (`archer-c5`, `Archer C5 v4 Share`) to `lan`.
   - Leaves `hd-idle` disabled (`enabled='0'`) until a spinning USB HDD is attached.

### B. `files/etc/sysctl.d/99-c5v4.conf` (`0644`)
Applied every boot by `/etc/init.d/sysctl` — specifically tuned for **64 MiB RAM + USB 2.0 HDD + MT7620A**:
- `vm.dirty_background_bytes = 2097152` (2 MiB) & `vm.dirty_bytes = 4194304` (4 MiB): Caps kernel dirty writeback pages so sustained `ksmbd` writes to a slow USB 2.0 HDD cannot starve Wi-Fi/Ethernet DMA memory.
- `vm.min_free_kbytes = 4096`: Reserves 4 MiB of atomic/DMA free RAM to prevent `mt76x2e` / `mtk_soc_eth` allocation failures under load.
- `vm.vfs_cache_pressure = 150` & `vm.swappiness = 60`: Reclaims dentry/inode caches aggressively and pushes idle userspace pages into `zram0` before DMA memory runs low.
- `net.core.rmem_max = 524288`, `net.core.wmem_max = 524288`, `net.core.default_qdisc = fq_codel`: Keeps socket buffers bounded for 64 MiB RAM while saturating USB 2.0 + Gigabit LAN with low bufferbloat.
- **`kernel.randomize_va_space = 0`**: Prevents the well-known `rt2800soc` 2.4 GHz DMA watchdog stall on `MT7620A`.
- `kernel.panic = 10`, `kernel.panic_on_oops = 1`, `vm.panic_on_oom = 0`: Automatic 10-second reboot on kernel oops for unattended 24/7 AP operation.

### C. `files/etc/ksmbd/ksmbd.conf.template` (`0644`)
Overrides the default `ksmbd` global template to keep memory usage tight on 64 MiB RAM:
- `bind interfaces only = yes` (LAN-only, no exposure on unexpected interfaces).
- `max connections = 8`, `deadtime = 15`, `ipc timeout = 20`.
- `smb2 max read/write/trans = 131072` (128 KiB SMB2 frame ceiling prevents multi-MB slab spikes on 64 MiB RAM while still saturating USB 2.0 ~25–30 MB/s).

### D. `files/etc/init.d/port-ssid-limit` (`0755`) & `files/etc/config/port_ssid_limit` (`0644`)
Lightweight per-interface bandwidth shaper (`START=95`, `STOP=10`) using `tc tbf` (egress = download to client) and `ingress` + `u32` + `act_mirred` -> `ifb_<name>` + `tc tbf` (ingress = upload from client).
- Dynamic burst calculation: `clamp(kbit / 8, 16, 128)` KiB, `latency 50ms`.
- Supports any AP interface (`phy0-ap0`, `phy1-ap0`, guest `phy1-ap1`) or VLAN-isolated Ethernet port (`eth0.11`).
- Disabled by default (`port_ssid_limit` ships with commented examples) so it consumes zero CPU/RAM until enabled.
