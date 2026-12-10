#!/usr/bin/env bash
set -euo pipefail

# Reproducible from-scratch build, OpenWrt release upgrade & flash helper
# for TP-Link Archer C5 v4 (ramips/mt7620, 8 MiB Flash / 64 MiB RAM).
# Profile: Ultra-Lean Wired-Only 5-Port Gigabit Switch + Bare USB Serial (Pi Pico / ACM / UART) + apk
#
# Usage:
#   ./rebuild.sh                         # Clone OpenWrt (if missing) & build using ./diffconfig
#   ./rebuild.sh --tag v25.12.7          # Switch/upgrade to a specific OpenWrt tag, update feeds & build
#   ./rebuild.sh --branch openwrt-25.12  # Track a release branch & update feeds, then build
#   ./rebuild.sh --update                # Pull current branch/tag & update feeds, then build
#   ./rebuild.sh --strict-margin         # Fail if JFFS2 overlay margin is below MIN_JFFS2_MARGIN_KIB (CI default)
#   ./rebuild.sh --verbose <normal|V=s|V=sc>  # Control OpenWrt make verbosity (default: normal)
#   ./rebuild.sh --build-log             # Enable CONFIG_BUILD_LOG=y (per-package logs under openwrt/logs/)
#   ./rebuild.sh --metrics-dir <dir>     # Record per-stage durations into <dir>/stage_timings.csv
#   ./rebuild.sh --flash [host]          # After building, scp -O & run sysupgrade -v on router (default: archer-c5.local)
#   ./rebuild.sh -j N                    # Override parallel make jobs (default: nproc)
#
# Optional environment variables:
#   OPENWRT_REPO      Override OpenWrt git URL (default: https://git.openwrt.org/openwrt/openwrt.git)
#   SHARED_DL         Path to shared OpenWrt dl/ tarball cache directory (symlinked into openwrt/dl)
#   SHARED_CCACHE     Path to shared .ccache directory (symlinked into openwrt/.ccache)
#   BUILD_VERBOSITY   Default for --verbose (normal | V=s | V=sc)
#   ENABLE_BUILD_LOG  Set to 1 to enable CONFIG_BUILD_LOG=y
#   METRICS_DIR       Default for --metrics-dir

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=versions.sh
source "$ROOT_DIR/versions.sh"

OWRT_DIR="$ROOT_DIR/openwrt"
DIFFCONFIG="$ROOT_DIR/diffconfig"
JOBS="$(nproc)"
TAG=""
BRANCH=""
DO_UPDATE=0
DO_FLASH=0
FLASH_HOST="archer-c5.local"
STRICT_MARGIN=0
FRESH_CLONE=0
VERBOSITY="${BUILD_VERBOSITY:-normal}"
ENABLE_BUILD_LOG="${ENABLE_BUILD_LOG:-0}"
METRICS_DIR="${METRICS_DIR:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag)
      TAG="${2:?Missing tag argument after --tag}"
      DO_UPDATE=1
      shift 2
      ;;
    --branch)
      BRANCH="${2:?Missing branch argument after --branch}"
      DO_UPDATE=1
      shift 2
      ;;
    --update)
      DO_UPDATE=1
      shift
      ;;
    --strict-margin)
      STRICT_MARGIN=1
      shift
      ;;
    --verbose)
      VERBOSITY="${2:?Missing verbosity level (normal|V=s|V=sc)}"
      shift 2
      ;;
    --build-log)
      ENABLE_BUILD_LOG=1
      shift
      ;;
    --metrics-dir)
      METRICS_DIR="${2:?Missing directory after --metrics-dir}"
      shift 2
      ;;
    --flash)
      DO_FLASH=1
      if [[ $# -ge 2 && "$2" != -* ]]; then
        FLASH_HOST="$2"
        shift 2
      else
        shift
      fi
      ;;
    -j|--jobs)
      JOBS="${2:?Missing job count}"
      shift 2
      ;;
    -j[0-9]*)
      JOBS="${1#-j}"
      shift
      ;;
    --jobs=*)
      JOBS="${1#--jobs=}"
      shift
      ;;
    -h|--help)
      sed -n "4,26p" "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

case "$VERBOSITY" in
  normal|V=s|V=sc) ;;
  *)
    echo "Invalid --verbose value \"$VERBOSITY\" (expected: normal, V=s, or V=sc)" >&2
    exit 1
    ;;
esac

if [[ -n "$METRICS_DIR" ]]; then
  mkdir -p "$METRICS_DIR"
  TIMINGS_CSV="$METRICS_DIR/stage_timings.csv"
  [[ -f "$TIMINGS_CSV" ]] || echo "stage,duration_sec,status" > "$TIMINGS_CSV"
else
  TIMINGS_CSV=""
fi

CURRENT_STAGE=""
STAGE_START=0

stage_begin() {
  CURRENT_STAGE="$1"
  STAGE_START="$(date +%s)"
  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    echo "::group::[$(date -u +%H:%M:%S)] ${CURRENT_STAGE}"
  else
    echo "==> [$(date +%H:%M:%S)] ${CURRENT_STAGE}..."
  fi
}

stage_end() {
  local st="${1:-ok}"
  if [[ -n "$CURRENT_STAGE" ]]; then
    local now dur
    now="$(date +%s)"
    dur=$((now - STAGE_START))
    if [[ -n "$TIMINGS_CSV" ]]; then
      echo "${CURRENT_STAGE},${dur},${st}" >> "$TIMINGS_CSV"
    fi
    echo "==> Finished \"${CURRENT_STAGE}\" in ${dur}s (${st})"
    if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
      echo "::endgroup::"
    fi
    CURRENT_STAGE=""
  fi
}

on_error() {
  local rc=$?
  stage_end "failed"
  exit "$rc"
}
trap on_error ERR

# 1. Bootstrap OpenWrt source tree from scratch if absent
if [[ ! -d "$OWRT_DIR/.git" ]]; then
  stage_begin "Clone OpenWrt"
  TARGET_REF="${TAG:-${BRANCH:-$OPENWRT_TAG}}"
  echo "Cloning OpenWrt ($OPENWRT_REPO @ $TARGET_REF) into $OWRT_DIR..."
  git clone --branch "$TARGET_REF" --depth 1 "$OPENWRT_REPO" "$OWRT_DIR" || {
    git clone "$OPENWRT_REPO" "$OWRT_DIR"
    git -C "$OWRT_DIR" checkout "$TARGET_REF"
  }
  FRESH_CLONE=1
  DO_UPDATE=1
  stage_end "ok"
fi

cd "$OWRT_DIR"

# 1b. Optional shared dl/ and .ccache symlinks (useful for CI and multi-tree hosts)
if [[ -n "${SHARED_DL:-}" ]]; then
  mkdir -p "$SHARED_DL"
  rm -rf "$OWRT_DIR/dl"
  ln -sfn "$SHARED_DL" "$OWRT_DIR/dl"
fi
if [[ -n "${SHARED_CCACHE:-}" ]]; then
  mkdir -p "$SHARED_CCACHE"
  rm -rf "$OWRT_DIR/.ccache"
  ln -sfn "$SHARED_CCACHE" "$OWRT_DIR/.ccache"
fi

# 2. Update OpenWrt & feeds if requested
if [[ "$DO_UPDATE" -eq 1 ]]; then
  if [[ "$FRESH_CLONE" -eq 0 ]]; then
    stage_begin "Update OpenWrt Git"
    REMOTE_URL="$(git remote get-url origin 2>/dev/null || echo "")"
    if [[ "$REMOTE_URL" != http* && "$REMOTE_URL" != git@* && "$REMOTE_URL" != ssh://* ]]; then
      git remote add upstream "$OPENWRT_REPO" 2>/dev/null || git remote set-url upstream "$OPENWRT_REPO"
      FETCH_REMOTE="upstream"
    else
      FETCH_REMOTE="origin"
    fi

    git fetch --tags "$FETCH_REMOTE"
    if [[ -n "$TAG" ]]; then
      git checkout "$TAG"
    elif [[ -n "$BRANCH" ]]; then
      git checkout -B "$BRANCH" "$FETCH_REMOTE/$BRANCH"
    else
      git pull --ff-only 2>/dev/null || true
    fi
    stage_end "ok"
  fi

  stage_begin "Feeds Update & Install"
  ./scripts/feeds update -a
  ./scripts/feeds install -a
  stage_end "ok"
fi

# 3. Ensure baked-in rootfs overlay & custom package symlinks exist
if [[ ! -L "$OWRT_DIR/files" ]]; then
  rm -rf "$OWRT_DIR/files"
  ln -s ../files "$OWRT_DIR/files"
fi
if [[ -d "$ROOT_DIR/package/wan-led-watch" ]]; then
  rm -rf "$OWRT_DIR/package/wan-led-watch"
  ln -sfn "$ROOT_DIR/package/wan-led-watch" "$OWRT_DIR/package/wan-led-watch"
fi

# 4. Apply canonical diffconfig & verify guardrails
stage_begin "Defconfig & Guardrails"
cp "$DIFFCONFIG" "$OWRT_DIR/.config"
if [[ "$ENABLE_BUILD_LOG" -eq 1 ]]; then
  echo "Enabling CONFIG_BUILD_LOG=y for per-package build logs under openwrt/logs/"
  echo "CONFIG_BUILD_LOG=y" >> "$OWRT_DIR/.config"
fi
make defconfig

for req in \
  CONFIG_KERNEL_CC_OPTIMIZE_FOR_PERFORMANCE \
  CONFIG_PACKAGE_swconfig \
  CONFIG_PACKAGE_kmod-switch-rtl8367b \
  CONFIG_PACKAGE_kmod-leds-gpio \
  CONFIG_PACKAGE_wan-led-watch \
  CONFIG_PACKAGE_kmod-gpio-button-hotplug \
  CONFIG_PACKAGE_apk-mbedtls \
  CONFIG_PACKAGE_kmod-usb2 \
  CONFIG_PACKAGE_kmod-usb-ohci \
  CONFIG_PACKAGE_kmod-usb-acm \
  CONFIG_PACKAGE_kmod-usb-serial-cp210x \
  CONFIG_PACKAGE_kmod-usb-serial-ch341 \
  CONFIG_PACKAGE_kmod-usb-serial-ftdi; do
  grep -q "^${req}=y$" .config || { echo "ERROR: Required option missing in .config: $req" >&2; exit 1; }
done

for forbid in \
  CONFIG_KERNEL_SWAP \
  CONFIG_PACKAGE_kmod-mt76x2 \
  CONFIG_PACKAGE_kmod-rt2800-soc \
  CONFIG_PACKAGE_wpad-basic-mbedtls \
  CONFIG_PACKAGE_ksmbd-server \
  CONFIG_PACKAGE_wsdd2 \
  CONFIG_PACKAGE_tc-tiny \
  CONFIG_PACKAGE_kmod-usb-storage \
  CONFIG_PACKAGE_kmod-fs-ext4 \
  CONFIG_PACKAGE_zram-swap; do
  if grep -q "^${forbid}=y$" .config; then
    echo "ERROR: Stripped/forbidden option snuck back into .config: $forbid" >&2
    exit 1
  fi
done
echo "All .config guardrails passed."
stage_end "ok"

# 5. Download source tarballs
stage_begin "Download Sources"
MAKE_DL_ARGS=()
[[ "$VERBOSITY" == "V=sc" ]] && MAKE_DL_ARGS+=("V=s")
make download -j"$JOBS" "${MAKE_DL_ARGS[@]}"
stage_end "ok"

# 6. Compile firmware
stage_begin "Compile Firmware"
MAKE_ARGS=()
if [[ "$VERBOSITY" != "normal" ]]; then
  MAKE_ARGS+=("$VERBOSITY")
fi
echo "Running: make -j$JOBS ${MAKE_ARGS[*]:-(default quiet)}"
set +e
make -j"$JOBS" "${MAKE_ARGS[@]}" 2>&1 | tee "$ROOT_DIR/build.log"
MAKE_RC="${PIPESTATUS[0]}"
set -e

if [[ "$MAKE_RC" -ne 0 ]]; then
  echo "ERROR: Parallel make failed (exit $MAKE_RC)." >&2
  if [[ "$VERBOSITY" != "V=sc" ]]; then
    echo "==> Re-running single-threaded diagnostic pass (make -j1 V=sc) to isolate exact error..." >&2
    make -j1 V=sc 2>&1 | tee "$ROOT_DIR/build-error-j1.log" || true
  fi
  stage_end "failed"
  exit "$MAKE_RC"
fi
stage_end "ok"

# 7. Verify output artifacts & flash budget
stage_begin "Verify Artifacts"
OUT_DIR="$OWRT_DIR/bin/targets/$TARGET/$SUBTARGET"
SYSUP="$OUT_DIR/openwrt-$TARGET-$SUBTARGET-$DEVICE_PROFILE-squashfs-sysupgrade.bin"

echo "==> Build outputs:"
ls -lh "$OUT_DIR"/openwrt-"$TARGET"-"$SUBTARGET"-"$DEVICE_PROFILE"-*
cat "$OUT_DIR/sha256sums"

VERIFY_ARGS=()
[[ "$STRICT_MARGIN" -eq 1 ]] && VERIFY_ARGS+=(--strict)
"$ROOT_DIR/scripts/verify-artifacts.sh" "${VERIFY_ARGS[@]}" "$OWRT_DIR"
stage_end "ok"

# 8. Optional live sysupgrade (uses scp -O since openssh-sftp-server is stripped)
if [[ "$DO_FLASH" -eq 1 ]]; then
  LOCAL_SHA="$(sha256sum "$SYSUP" | awk '{print $1}')"
  echo "==> Uploading $SYSUP (SHA-256: $LOCAL_SHA) to root@$FLASH_HOST:/tmp/sysupgrade.bin..."
  scp -O "$SYSUP" "root@$FLASH_HOST:/tmp/sysupgrade.bin"
  REMOTE_SHA="$(ssh "root@$FLASH_HOST" "sha256sum /tmp/sysupgrade.bin" | awk '{print $1}')"
  if [[ "$LOCAL_SHA" != "$REMOTE_SHA" ]]; then
    echo "ERROR: SHA-256 mismatch on router (local=$LOCAL_SHA remote=$REMOTE_SHA)! Aborting flash." >&2
    exit 1
  fi
  echo "==> Checksum verified on router. Executing sysupgrade -v..."
  ssh "root@$FLASH_HOST" "sysupgrade -v /tmp/sysupgrade.bin" || true
fi
