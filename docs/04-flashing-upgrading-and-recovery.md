# 04 — Flashing, Upgrading, Unbricking & Recovery Runbooks

Covers all four ways to flash or recover the TP-Link Archer C5 v4 (ACT Fibernet V4.0), plus the exact `fstools` JFFS2 magic gotcha discovered during bring-up.

> **ABSOLUTE SAFETY RULES**
> 1. **NEVER erase or write `mtd0` (`0x000000–0x020000`, `u-boot`).** If U-Boot is corrupted, recovery requires desoldering or SOIC-8 clipping the `W25Q64BV` SPI chip with an external CH341A/Raspberry Pi programmer.
> 2. **NEVER overwrite `mtd5..mtd8` (`0x7c0000–0x800000`) during normal firmware flashing.** Firmware images always belong strictly inside `0x020000–0x7c0000` (`0x7a0000` bytes).
> 3. **Loose 12V DC Jack (this unit):** Prefer SSH `sysupgrade -v` over physical power-cycling.

---

## Method 1 — Routine Upgrades Over SSH (`sysupgrade`, Preferred)

Once OpenWrt is already running, **always** upgrade via `sysupgrade -v` using the `*-squashfs-sysupgrade.bin` image. This preserves `/etc/config/*` (unless `-n` is passed) and **never touches `mtd0` or `mtd5..mtd8`**.

### Automated via `rebuild.sh`
```bash
./rebuild.sh --flash                  # Uses archer-c5.local
./rebuild.sh --flash 192.168.5.154    # Explicit IP
```

### Manual Over SSH
```bash
SYSUP=openwrt/bin/targets/ramips/mt7620/openwrt-ramips-mt7620-tplink_archer-c5-v4-squashfs-sysupgrade.bin

# 1. Verify local hash
sha256sum "$SYSUP"

# 2. Upload to RAM (/tmp) and verify hash on router
scp "$SYSUP" root@archer-c5.local:/tmp/sysupgrade.bin
ssh root@archer-c5.local 'sha256sum /tmp/sysupgrade.bin'

# 3. Flash and reboot (~90 seconds total)
ssh root@archer-c5.local 'sysupgrade -v /tmp/sysupgrade.bin'
```
*(Add `-n` before `/tmp/sysupgrade.bin` ONLY if you want to wipe `/overlay` settings and re-run `99-c5v4-dumb-ap` cleanly.)*

---

## Method 2 — UART Serial U-Boot TFTP Flash (Works Even on ACT Stock & Bricks)

ACT Fibernet's stock web UI rejects OpenWrt images and some ACT bootloaders ignore the Reset-button TFTP shortcut. **UART U-Boot TFTP always works** as long as `mtd0` is intact.

### Step 1: Stage `factory.bin` as `test.bin` and Start TFTP on Host
Connect PC Ethernet (`enx1c860b363c3c` on `minipc`) to **LAN port 2** (any LAN port works) and attach the 3.3V USB-TTL adapter to `/dev/ttyUSB0`.

```bash
mkdir -p /tmp/c5v4-tftp
cp openwrt/bin/targets/ramips/mt7620/openwrt-ramips-mt7620-tplink_archer-c5-v4-squashfs-factory.bin \
   /tmp/c5v4-tftp/test.bin

# ACT U-Boot defaults: serverip=192.168.0.225, ipaddr=192.168.0.1
sudo ip addr replace 192.168.0.225/24 dev enx1c860b363c3c
sudo dnsmasq --port=0 --enable-tftp --tftp-root=/tmp/c5v4-tftp \
  --interface=enx1c860b363c3c --bind-interfaces \
  --pid-file=/tmp/c5v4-tftp-dnsmasq.pid --log-facility=/tmp/c5v4-tftp-dnsmasq.log
```

### Step 2: Catch the `MT7620 #` Prompt
Start the automated catcher **before** powering on the router:
```bash
python3 ./scripts/serial-catch-uboot.py --port /dev/ttyUSB0 --mode uboot
```
Power-cycle the router. The script automatically sends `4` during the Ralink U-Boot countdown and parks at `MT7620 #`.

### Step 3: Download, Erase & Flash Strictly `0x20000..0x7c0000`
Open a serial terminal (`picocom -b 115200 /dev/ttyUSB0` or `screen /dev/ttyUSB0 115200`) and run:
```text
tftp 0x80060000 test.bin
```
Verify U-Boot prints `Bytes transferred = 7995392 (7a0000 hex)`! **Do NOT proceed to `erase` unless the transfer completed cleanly with `0x7a0000` bytes.** Then run:
```text
erase tplink 0x20000 0x7a0000
cp.b 0x80060000 0x20000 0x7a0000
reset
```
Wait ~60–90 seconds for first-boot JFFS2 formatting and `99-c5v4-dumb-ap` execution.

> **Cleanup host TFTP afterward:**
> ```bash
> sudo kill "$(cat /tmp/c5v4-tftp-dnsmasq.pid)"
> sudo ip addr del 192.168.0.225/24 dev enx1c860b363c3c
> ```

---

## Method 3 — Case-Closed Auto-TFTP Recovery (Try Before Opening Case)

On stock units where U-Boot's Reset-button recovery is enabled:
1. Copy `*-squashfs-tftp-recovery.bin` (`8,126,464` B) into `/tmp/c5v4-tftp/` under **both** names:
   - `tp_recovery.bin`
   - `ArcherC5v4_tp_recovery.bin`
2. Set PC Ethernet IP to **`192.168.0.66/24`** (plugged into **LAN port 1**) and start `dnsmasq` TFTP on that interface.
3. Power off router, hold **Reset**, power on, keep holding **8–10 seconds** until the **WPS LED** lights up, then release.
4. Wait 2–3 minutes for flash + reboot.

---

## Method 4 — OpenWrt Failsafe Mode & The `fstools` JFFS2 `FS_NONE` Gotcha

### Entering Failsafe
During OpenWrt boot, when the Power LED starts flashing rapidly (or UART prints `Press the [f] key and hit [enter] to enter failsafe mode`):
- Via UART: press `f` + `Enter` (or run `python3 ./scripts/serial-catch-uboot.py --mode failsafe`).
- Via Ethernet: set PC IP to `192.168.1.2/24`, connect to any LAN port, and `ssh root@192.168.1.1`.

### Standard Failsafe Commands
```sh
mount_root                  # Mount existing JFFS2 /overlay
firstboot -y && reboot -f   # Factory reset /overlay back to baked-in files/ defaults
```

### Critical Pitfall Discovered During Bring-Up (`FS_NONE` vs `FS_JFFS2`)
If you ever try to edit `/overlay` from Failsafe **before** first-boot has cleanly formatted `rootfs_data` (`mtd4`), `mount_root` (`fstools/libfstools/mtd.c:mtd_volume_identify()`) inspects offset `0` of `/dev/mtd4` for JFFS2 magic `0x1985` (`85 19` LE) or `0xdeadc0de`:
- If offset `0` is still `0xFF`, `mtd_volume_identify()` returns **`FS_NONE`**.
- On the next normal boot, `mount_root` logs `no usable overlay filesystem found, using tmpfs overlay`, mounts `/tmp/root` instead of `/dev/mtdblock4`, and **completely ignores any files or whiteouts you wrote into `/dev/mtdblock4`**!

**Fix if formatting `mtd4` manually from Failsafe:**
```sh
mtd erase rootfs_data
mkdir -p /tmp/ovl
mount -t jffs2 /dev/mtdblock4 /tmp/ovl
mkdir -p /tmp/ovl/upper /tmp/ovl/work
sync
# VERIFY offset 0 of /dev/mtd4 starts with "85 19" (JFFS2 magic 0x1985):
hexdump -n 16 -C /dev/mtd4
umount /tmp/ovl
```
If `hexdump` shows `85 19`, `mount_root` will identify `FS_JFFS2` on the next boot.
