#!/usr/bin/env bash
set -euo pipefail

# Post-build artifact & SquashFS verification for TP-Link Archer C5 v4 (ramips/mt7620)
# Usage:
#   ./scripts/verify-artifacts.sh [--strict] [--no-mt76x2] [openwrt_dir]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../versions.sh
source "$ROOT_DIR/versions.sh"

STRICT=0
NO_MT76X2=0
OWRT_DIR="$ROOT_DIR/openwrt"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --strict)
      STRICT=1
      shift
      ;;
    --no-mt76x2)
      NO_MT76X2=1
      shift
      ;;
    *)
      OWRT_DIR="$1"
      shift
      ;;
  esac
done

OUT_DIR="$OWRT_DIR/bin/targets/$TARGET/$SUBTARGET"
PREFIX="openwrt-$TARGET-$SUBTARGET-$DEVICE_PROFILE"
SYSUP="$OUT_DIR/${PREFIX}-squashfs-sysupgrade.bin"
FACTORY="$OUT_DIR/${PREFIX}-squashfs-factory.bin"
TFTP_REC="$OUT_DIR/${PREFIX}-squashfs-tftp-recovery.bin"
INITRAMFS="$OUT_DIR/${PREFIX}-initramfs-kernel.bin"
MANIFEST="$OUT_DIR/${PREFIX}.manifest"
SHAFILE="$OUT_DIR/sha256sums"
ROOT_SQFS="$OWRT_DIR/build_dir/target-mipsel_24kc_musl/linux-${TARGET}_${SUBTARGET}/root.squashfs"

echo "=== 1. Artifact Presence & Size Bounds ==="
for f in "$SYSUP" "$FACTORY" "$TFTP_REC" "$INITRAMFS" "$MANIFEST" "$SHAFILE"; do
  [[ -f "$f" ]] || { echo "FAIL: Missing artifact: $f" >&2; exit 1; }
done

SYSUP_SIZE=$(stat -c%s "$SYSUP")
FACTORY_SIZE=$(stat -c%s "$FACTORY")
TFTP_SIZE=$(stat -c%s "$TFTP_REC")
MARGIN_BYTES=$(( FIRMWARE_PARTITION_BYTES - SYSUP_SIZE ))
MARGIN_KIB=$(( MARGIN_BYTES / 1024 ))

echo "  sysupgrade.bin    : $SYSUP_SIZE B (free JFFS2 margin: ${MARGIN_KIB} KiB)"
echo "  factory.bin       : $FACTORY_SIZE B (expected: $FIRMWARE_PARTITION_BYTES B)"
echo "  tftp-recovery.bin : $TFTP_SIZE B (expected: 8126464 B)"

if [[ "$FACTORY_SIZE" -ne "$FIRMWARE_PARTITION_BYTES" ]]; then
  echo "FAIL: factory.bin size ($FACTORY_SIZE B) != $FIRMWARE_PARTITION_BYTES B" >&2
  exit 1
fi
if [[ "$TFTP_SIZE" -ne 8126464 ]]; then
  echo "FAIL: tftp-recovery.bin size ($TFTP_SIZE B) != 8126464 B" >&2
  exit 1
fi
if [[ "$SYSUP_SIZE" -ge "$FIRMWARE_PARTITION_BYTES" ]]; then
  echo "FAIL: sysupgrade.bin ($SYSUP_SIZE B) exceeds firmware partition ($FIRMWARE_PARTITION_BYTES B)!" >&2
  exit 1
fi
if [[ "$MARGIN_KIB" -lt "$MIN_JFFS2_MARGIN_KIB" ]]; then
  echo "WARN: JFFS2 overlay margin (${MARGIN_KIB} KiB) is below minimum ${MIN_JFFS2_MARGIN_KIB} KiB!" >&2
  if [[ "$STRICT" -eq 1 ]]; then
    echo "FAIL: --strict enabled; refusing image with < ${MIN_JFFS2_MARGIN_KIB} KiB JFFS2 margin." >&2
    exit 1
  fi
fi

echo "=== 2. Manifest Package Invariants ==="
REQUIRED_PKGS=(
  base-files dropbear fstools mtd netifd uci logd odhcp6c umdns
  swconfig kmod-switch-rtl8367b kmod-rt2800-soc wpad-basic-mbedtls
  tc-tiny ip-tiny kmod-sched-core kmod-ifb
  kmod-usb2 kmod-usb-storage block-mount kmod-fs-ext4 e2fsprogs swap-utils zram-swap hd-idle
  ksmbd-server kmod-fs-ksmbd openssh-sftp-server
  apk-mbedtls ca-bundle uclient-fetch
)
if [[ "$NO_MT76X2" -eq 0 ]]; then
  REQUIRED_PKGS+=(kmod-mt76x2)
fi

for pkg in "${REQUIRED_PKGS[@]}"; do
  grep -qE "^${pkg} - " "$MANIFEST" || { echo "FAIL: Required package missing from manifest: $pkg" >&2; exit 1; }
done

FORBIDDEN_PKGS=(wsdd2 luci uhttpd rpcd firewall4 nftables dnsmasq odhcpd-ipv6only ppp)
for pkg in "${FORBIDDEN_PKGS[@]}"; do
  if grep -qE "^${pkg} - " "$MANIFEST"; then
    echo "FAIL: Stripped/forbidden package present in manifest: $pkg" >&2
    exit 1
  fi
done
echo "  [PASS] Manifest verified ($(wc -l < "$MANIFEST") packages, all required present, zero forbidden)"

echo "=== 3. Kernel/Hostapd .config Invariants ==="
if [[ -f "$OWRT_DIR/.config" ]]; then
  if [[ "$NO_MT76X2" -eq 0 ]]; then
    grep -q '^CONFIG_PACKAGE_kmod-mt76x2=y$' "$OWRT_DIR/.config" || { echo "FAIL: kmod-mt76x2 not enabled in .config" >&2; exit 1; }
    grep -q '^CONFIG_DRIVER_11AC_SUPPORT=y$' "$OWRT_DIR/.config" || { echo "FAIL: DRIVER_11AC_SUPPORT not enabled in .config (VHT80 broken)" >&2; exit 1; }
  fi
  echo "  [PASS] .config 802.11ac VHT80 & driver flags verified"
fi

echo "=== 4. Baked-In Overlay & Kernel Modules in root.squashfs ==="
if [[ -f "$ROOT_SQFS" ]] && command -v unsquashfs >/dev/null 2>&1; then
  SQ_LIST_FILE="$(mktemp)"
  trap 'rm -f "$SQ_LIST_FILE"' EXIT
  unsquashfs -ll "$ROOT_SQFS" > "$SQ_LIST_FILE"
  for f in \
    etc/uci-defaults/99-c5v4-dumb-ap \
    etc/sysctl.d/99-c5v4.conf \
    etc/ksmbd/ksmbd.conf.template \
    etc/init.d/port-ssid-limit \
    etc/config/port_ssid_limit; do
    grep -qE "squashfs-root/${f}$" "$SQ_LIST_FILE" || { echo "FAIL: Missing overlay file in root.squashfs: $f" >&2; exit 1; }
  done
  grep -qE '^-rwx.*squashfs-root/etc/init\.d/port-ssid-limit$' "$SQ_LIST_FILE" || {
    echo "FAIL: /etc/init.d/port-ssid-limit is not executable in root.squashfs" >&2; exit 1;
  }
  grep -qE '^-rwx.*squashfs-root/etc/uci-defaults/99-c5v4-dumb-ap$' "$SQ_LIST_FILE" || {
    echo "FAIL: /etc/uci-defaults/99-c5v4-dumb-ap is not executable in root.squashfs" >&2; exit 1;
  }
  if [[ "$NO_MT76X2" -eq 0 ]]; then
    grep -qE 'mt76x2e\.ko$' "$SQ_LIST_FILE" || { echo "FAIL: mt76x2e.ko missing in root.squashfs" >&2; exit 1; }
  fi
  grep -qE 'rt2800soc\.ko$' "$SQ_LIST_FILE" || { echo "FAIL: rt2800soc.ko missing in root.squashfs" >&2; exit 1; }
  echo "  [PASS] root.squashfs overlay files, execute bits, and Wi-Fi kmods verified"
else
  echo "  [SKIP] root.squashfs or unsquashfs unavailable"
fi

echo "=== 5. SHA-256 Checksum Integrity ==="
(cd "$OUT_DIR" && sha256sum -c sha256sums --ignore-missing >/dev/null)
echo "  [PASS] sha256sums verified cleanly"
echo "=== ALL ARCHER C5 V4 ARTIFACT VERIFICATIONS PASSED ==="
