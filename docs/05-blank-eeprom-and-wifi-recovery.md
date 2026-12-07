# 05 — Blank Calibration (`mtd5..mtd8`) Forensics & Dual-Band Wi-Fi Recovery

Complete technical record of why this second-hand ACT Fibernet Archer C5 v4 hung on initial OpenWrt boot, how we proved the hardware-twin EEPROM match, how we restored `mtd6` and `mtd8` live over SSH, and how we solved the missing `802.11ac` (`VHT80`) `hostapd` bug.

---

## 1. Root Cause Forensics

### Finding A: Pre-Existing Blank OEM Partitions (`0x7c0000–0x800000`)
Inspecting `/dev/mtd5` (`config`), `/dev/mtd6` (`rom`), `/dev/mtd7` (`romfile`), and `/dev/mtd8` (`radio`) in Failsafe revealed **all 256 KiB (`0x7c0000–0x800000`) were completely `0xFF`** (`0` non-`FF` bytes):
- U-Boot itself failed reading the factory MAC at `0x7df100` (`mtd6 + 0xf100`) and fell back to `00:0A:EB:13:09:69`.
- Linux `mtk_soc_eth` generated a random `eth0` MAC on every boot.
- Stock TP-Link firmware `.bin` upgrades only flash `0x020000–0x7c0000` (`mtd1`) and never restore `mtd6` or `mtd8`.

### Finding B: Why `rt2800soc` Failed Gracefully While `mt76x2e` Hung the Router
1. **2.4 GHz (`rt2800soc`):** Reads `eeprom_radio_0` (`mtd8 + 0x0000`). Sees `0xFFFF` as RF chipset ID -> logs `ieee80211 phy0: rt2800_init_eeprom: Error - Invalid RF chipset 0xffff detected` -> returns `-ENODEV` cleanly without crashing.
2. **5 GHz (`mt76x2e`, `mt76/mt76x2/eeprom.c`):**
   - Reads `eeprom_radio_8000` (`mtd8 + 0x8000`).
   - `mt76x2_check_eeprom()` requires LE `u16` at offset `0x00` (or `0x0A` `MT_EE_PCI_ID`) to equal `0x7662` or `0x7612`. Seeing `0xFFFF`, it logs `EEPROM data check failed: ffff`.
   - `mt76x2_eeprom_load()` then falls back to `mt76x02_get_efuse_data()` (`found = true; memcpy(eeprom, efuse, 512)`), copying blank/unprogrammed chip eFuse data (`NIC_CONF_2` XTAL option / RF registers invalid) into the active EEPROM buffer.
   - During `mt76x2_mcu_init()`, after printing `Build Time: 201607111443____`, the MCU/clock init locks up the router and corrupts UART!

---

## 2. Proving the Hardware-Twin EEPROM Match

Before flashing any foreign calibration data, we verified exact RF front-end (PA/LNA) compatibility from three independent sources:
1. **OpenWrt DTS (`mt7620a_tplink_archer-c5-v4.dts` + `mt7620a_tplink_8m.dtsi`):**
   - `MT7620A` (`wmac`) with `pa_pins` + `eeprom_radio_0` (`0x0000`, `512 B`)
   - `MT7612E` (`14c3:7662`, `wifi@0,0`) with `eeprom_radio_8000` (`0x8000`, `512 B`), 5 GHz only (`ieee80211-freq-limit = <5000000 6000000>`)
2. **`hadzhioglu/padavan-ng` (`trunk/configs/boards/TPLINK/TL_C5-V4/kernel-3.4.x.config`):**
   - `CONFIG_RT_FIRST_IF_RF_OFFSET=0x7f0000`, `CONFIG_RT_SECOND_IF_RF_OFFSET=0x7f8000`
   - 2.4 GHz RF front-end: **`CONFIG_INTERNAL_PA_EXTERNAL_LNA=y`** (`iPA + eLNA`, 2T2R)
   - 5 GHz RF front-end: `MT7612E`, 2T2R, `iPA + iLNA` (TSSI ALC enabled)
3. **Mercury MER1200G v1 Hardware Twin (`claw6148/MER1200Gv1`):**
   - Identical silicon (`MT7620A` + `MT7612EN` + `RTL8367S` + `64 MiB RAM`) and PCB RF front-end — Archer C5 v4 stock firmware is routinely cross-flashed directly onto MER1200G v1 hardware.
   - Decoded headers of `eeprom-work/mer1200g_mt7620.bin` (`512 B`):
     - `0x00`: `0x7620` (`MT7620`), `0x02`: `0x0108`
     - `0x34` `NIC_CONF0`: `0x0c22` (`rx=2`, `tx=2`, `RF=0x0c` / `RF7620`)
     - `0x36` `NIC_CONF1`: `0xc004` (`ePA_2G=0`, **`eLNA_2G=1`** -> exact `iPA + eLNA` match!)
     - `0x44` `LNA_GAIN`: `0x0a`, valid 2.4 GHz per-channel TX power table (`0x52..0x6d`)
   - Decoded headers of `eeprom-work/mer1200g_mt7612e.bin` (`512 B`):
     - `0x00`: `0x7662`, `0x0a`: `0x7612` (passes `mt76x2_check_eeprom()`)
     - `0x34` `NIC_CONF0`: `0xff22` (`rx=2`, `tx=2`, `pa_type=3` = `iPA`)
     - `0x36` `NIC_CONF1`: `0x2000` (`iLNA`, `TSSI_ALC=1`)
     - `0x3a` `XTAL_TRIM_1`: `0xb7`, `0x42` `NIC_CONF2`: `0xd3ff` (`xtal_opt=1`)
     - Populated 5 GHz 6-group TSSI slope/offset/target power calibration (`0x62..0x9d`)

---

## 3. Step-by-Step Safe Live Restoration Procedure

Use this exact sequence if restoring another Archer C5 v4 with blank `mtd6`/`mtd8` (or after a full SPI programmer wipe):

### Step 1: Boot Wired-Only Recovery Firmware (If Router Currently Hangs on `mt76x2e`)
```bash
./rebuild.sh --no-mt76x2
# Flash the resulting factory.bin via UART U-Boot TFTP (see docs/04-flashing-upgrading-and-recovery.md)
```

### Step 2: Synthesize `mtd6-rom.bin` & `mtd8-radio.bin`
```bash
./scripts/synthesize-eeprom.py --mac 02:c5:04:13:09:69 --out-dir ./eeprom-work
```
*(Use a unique locally-administered unicast MAC if restoring a second router on the same LAN.)*

### Step 3: Build Matching `mtd-rw.ko` & Flash `rom` + `radio` Live Over SSH
```bash
cd openwrt
echo 'CONFIG_PACKAGE_kmod-mtd-rw=m' >> .config
make defconfig
make package/feeds/packages/mtd-rw/compile -j$(nproc)
cd ..

# Upload to router /tmp (RAM only)
scp openwrt/build_dir/target-mipsel_24kc_musl/linux-ramips_mt7620/mtd-rw-*/mtd-rw.ko \
    eeprom-work/mtd6-rom.bin \
    eeprom-work/mtd8-radio.bin \
    root@archer-c5.local:/tmp/

# Unlock read-only MTDs, write strictly mtd6 (rom) and mtd8 (radio), verify SHA-256
ssh root@archer-c5.local '
  insmod /tmp/mtd-rw.ko i_want_a_brick=1
  mtd write /tmp/mtd6-rom.bin rom
  mtd write /tmp/mtd8-radio.bin radio
  sha256sum /dev/mtd6 /dev/mtd8
'
```
Expected SHA-256 readback (with default MAC `02:c5:04:13:09:69`):
- `/dev/mtd6`: `a5d6d8a01067abfe87d668746cd66d7f383c69ea6afad26ccf09e5b6d80bd312`
- `/dev/mtd8`: `e1de51b77a358b08ae91d5cd3cc3b25da09fedbbd202b3d7e54edcb8d0a47a47`

### Step 4: Verify 2.4 GHz (`rt2800soc`) Immediately
```sh
ssh root@archer-c5.local 'rmmod rt2800soc; modprobe rt2800soc; dmesg | tail -n 20; iw phy'
```
You should see `phy0` registered cleanly without `Invalid RF chipset`.

### Step 5: Test 5 GHz (`mt76x2e`) Safely Without Auto-Load Risk (Optional Before Full Rebuild)
When testing an unverified 5 GHz EEPROM, **never** put `mt76x2e` into `/etc/modules.d/` first. Extract the `.ko` files (`mt76.ko`, `mt76x02-lib.ko`, `mt76x2-common.ko`, `mt76x2e.ko`) and firmware (`mt7662_rom_patch.bin`, `mt7662.bin`) into `/tmp/mt76-test/` on the router, point `/sys/module/firmware_class/parameters/path` to `/tmp/mt76-test`, and `insmod` them in order while watching `/dev/ttyUSB0`. If it prints `Firmware running!`, the EEPROM is 100% safe to bake into the final firmware.

---

## 4. The `VHT80` (`802.11ac`) `hostapd` Compile-Time Gotcha

During testing on the `--no-mt76x2` image (with `mt76x2e.ko` loaded manually from `/tmp`), `hostapd` rejected `htmode='VHT80'` with:
```text
unknown configuration item 'ieee80211ac'
```
**Why:** OpenWrt only enables `CONFIG_DRIVER_11AC_SUPPORT=y` (which adds `CONFIG_IEEE80211AC=y` to `wpad-basic-mbedtls` / `hostapd`) when at least one 802.11ac kernel driver package such as `CONFIG_PACKAGE_kmod-mt76x2=y` is enabled at compile time!

**Fix (enforced permanently in `rebuild.sh`):**
1. Keep `CONFIG_PACKAGE_kmod-mt76x2=y` enabled in `diffconfig`.
2. If you ever toggle `kmod-mt76x2` off and back on in the same build tree, run `./rebuild.sh --clean-hostapd` so `wpad-basic-mbedtls` recompiles with `CONFIG_IEEE80211AC=y`.
3. `rebuild.sh` aborts before building if `CONFIG_DRIVER_11AC_SUPPORT=y` is missing from `.config`.
