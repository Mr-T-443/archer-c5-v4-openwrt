# `eeprom-work/` — Hardware-Matched Wi-Fi Calibration & MAC Images

This directory contains the 512-byte factory EEPROM binaries, MediaTek reference templates, and the synthesized 64 KiB `mtd6` (`rom`) and `mtd8` (`radio`) partition images used to resurrect dual-band Wi-Fi on an Archer C5 v4 whose OEM `mtd5..mtd8` (`0x7c0000–0x800000`) partitions were completely blank (`0xFF`).

---

## Files

| File | Size | SHA-256 / Purpose |
|---|---:|---|
| `mer1200g_mt7620.bin` | `512 B` | Factory 2.4 GHz `MT7620A` EEPROM (`iPA + eLNA`) from hardware-twin **Mercury MER1200G v1** (`claw6148/MER1200Gv1`). |
| `mer1200g_mt7612e.bin` | `512 B` | Factory 5 GHz `MT7612E` EEPROM (`iPA + iLNA`, TSSI ALC) from **Mercury MER1200G v1**. |
| `ref_mt7612e_iPAiLNA.bin` | `512 B` | Official MediaTek `MT7612E` reference EEPROM (`iPA + iLNA`) from `openwrt/mtk-wifi-gpl` (kept for comparison/reference). |
| `ref_mt7612e_ePAeLNA.bin` | `512 B` | Official MediaTek `MT7612E` reference EEPROM (`ePA + eLNA`) from `openwrt/mtk-wifi-gpl` (kept for comparison/reference). |
| `mtd6-rom.bin` | `64 KiB` | Synthesized `mtd6` (`rom`) image with base MAC `02:c5:04:13:09:69` at `0xf100`. SHA-256: `a5d6d8a01067abfe87d668746cd66d7f383c69ea6afad26ccf09e5b6d80bd312`. |
| `mtd8-radio.bin` | `64 KiB` | Synthesized `mtd8` (`radio`) image (`mer1200g_mt7620.bin` @ `0x0000` with MAC `02:c5:04:13:09:69` + `mer1200g_mt7612e.bin` @ `0x8000` with MAC `02:c5:04:13:09:6b`). SHA-256: `e1de51b77a358b08ae91d5cd3cc3b25da09fedbbd202b3d7e54edcb8d0a47a47`. |
| `mer1200g_README.md`, `padavan_c5v4_*` | — | Saved provenance docs proving the Mercury MER1200G v1 hardware twin & `CONFIG_INTERNAL_PA_EXTERNAL_LNA=y` (2.4 GHz) RF front-end match. |

---

## Regenerating With Your Own MAC Address

Never share duplicate MAC addresses if you restore more than one unit on the same LAN. Regenerate with any locally-administered unicast MAC (byte 0 bit 1 = `1`, bit 0 = `0`, e.g., `02:xx:xx:xx:xx:xx`):

```bash
./scripts/synthesize-eeprom.py --mac 02:c5:04:13:09:69 --out-dir ./eeprom-work
```

See [../docs/05-blank-eeprom-and-wifi-recovery.md](../docs/05-blank-eeprom-and-wifi-recovery.md) for the complete forensics and live `mtd-rw.ko` flashing procedure.
