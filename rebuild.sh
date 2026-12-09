#!/usr/bin/env bash
set -euo pipefail

# Reproducible from-scratch build, OpenWrt release upgrade & flash helper
# for TP-Link Archer C5 v4 (ramips/mt7620, 8 MiB Flash / 64 MiB RAM).
#
# Usage:
#   ./rebuild.sh                         # Clone OpenWrt (if missing) & build using ./diffconfig
#   ./rebuild.sh --tag v25.12.7          # Switch/upgrade to a specific OpenWrt tag, update feeds & build
#   ./rebuild.sh --branch openwrt-25.12  # Track a release branch & update feeds, then build
#   ./rebuild.sh --update                # Pull current branch/tag & update feeds, then build
#   ./rebuild.sh --clean-hostapd         # Force hostapd/wpad recompile (needed if 802.11ac flags changed)
#   ./rebuild.sh --strict-margin         # Fail if JFFS2 overlay margin is below MIN_JFFS2_MARGIN_KIB (CI default)
#   ./rebuild.sh --flash [host]          # After building, scp & run sysupgrade -v on router (default: archer-c5.local)
#   ./rebuild.sh --no-mt76x2             # EMERGENCY ONLY: build wired+2.4G recovery image without kmod-mt76x2
#   ./rebuild.sh -j N                    # Override parallel make jobs (default: nproc)
#
# Optional environment variables:
#   OPENWRT_REPO   Override OpenWrt git URL (default: https://git.openwrt.org/openwrt/openwrt.git)
#   SHARED_DL      Path to shared OpenWrt dl/ tarball cache directory (symlinked into openwrt/dl)
#   SHARED_CCACHE  Path to shared .ccache directory (symlinked into openwrt/.ccache)

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=versions.sh
source "$ROOT_DIR/versions.sh"

OWRT_DIR="$ROOT_DIR/openwrt"
DIFFCONFIG="$ROOT_DIR/diffconfig"
PATCH_KSMBD="$ROOT_DIR/patches/001-ksmbd-tools-drop-wsdd2.patch"
JOBS="$(nproc)"
TAG=""
BRANCH=""
DO_UPDATE=0
DO_FLASH=0
FLASH_HOST="archer-c5.local"
CLEAN_HOSTAPD=0
NO_MT76X2=0
STRICT_MARGIN=0
FRESH_CLONE=0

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
    --clean-hostapd)
      CLEAN_HOSTAPD=1
      shift
      ;;
    --strict-margin)
      STRICT_MARGIN=1
      shift
      ;;
    --no-mt76x2)
      NO_MT76X2=1
      shift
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
      sed -n '4,21p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

# 1. Bootstrap OpenWrt source tree from scratch if absent
if [[ ! -d "$OWRT_DIR/.git" ]]; then
  TARGET_REF="${TAG:-${BRANCH:-$OPENWRT_TAG}}"
  echo "==> Cloning OpenWrt ($OPENWRT_REPO @ $TARGET_REF) into $OWRT_DIR..."
  git clone --branch "$TARGET_REF" --depth 1 "$OPENWRT_REPO" "$OWRT_DIR" || {
    git clone "$OPENWRT_REPO" "$OWRT_DIR"
    git -C "$OWRT_DIR" checkout "$TARGET_REF"
  }
  FRESH_CLONE=1
  DO_UPDATE=1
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
    echo "==> Updating OpenWrt repository..."
    # Ensure we fetch from upstream OpenWrt even if 'origin' points to a local mirror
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
  fi

  echo "==> Updating and installing OpenWrt feeds..."
  ./scripts/feeds update -a
  ./scripts/feeds install -a
fi

# 3. Re-apply feed patch: prevent ksmbd-server from pulling wsdd2 bloat
KSMBD_MK="$OWRT_DIR/feeds/packages/net/ksmbd-tools/Makefile"
if [[ -f "$KSMBD_MK" ]] && grep -qE '^\s*select PACKAGE_wsdd2\b' "$KSMBD_MK"; then
  echo "==> Patching $KSMBD_MK to remove wsdd2 dependency..."
  if [[ -f "$PATCH_KSMBD" ]] && git -C "$OWRT_DIR/feeds/packages" apply --check "$PATCH_KSMBD" 2>/dev/null; then
    git -C "$OWRT_DIR/feeds/packages" apply "$PATCH_KSMBD"
  else
    sed -i '/select PACKAGE_wsdd2/d' "$KSMBD_MK"
  fi
fi

# 4. Ensure baked-in rootfs overlay symlink exists
if [[ ! -L "$OWRT_DIR/files" ]]; then
  rm -rf "$OWRT_DIR/files"
  ln -s ../files "$OWRT_DIR/files"
fi

# 5. Apply canonical diffconfig
echo "==> Applying diffconfig..."
cp "$DIFFCONFIG" "$OWRT_DIR/.config"
if [[ "$NO_MT76X2" -eq 1 ]]; then
  echo "==> WARNING: --no-mt76x2 set; disabling kmod-mt76x2* for blank-EEPROM recovery build!"
  sed -i 's/^CONFIG_PACKAGE_kmod-mt76x2=y$/# CONFIG_PACKAGE_kmod-mt76x2 is not set/' "$OWRT_DIR/.config"
  cat >> "$OWRT_DIR/.config" <<'EOF'
# CONFIG_PACKAGE_kmod-mt76x2-common is not set
# CONFIG_PACKAGE_kmod-mt76x02-common is not set
# CONFIG_PACKAGE_kmod-mt76-core is not set
EOF
fi
make defconfig

# 6. Guardrails: verify critical flags
if [[ "$NO_MT76X2" -eq 0 ]]; then
  grep -q '^CONFIG_PACKAGE_kmod-mt76x2=y$' .config || { echo "ERROR: kmod-mt76x2 not enabled!"; exit 1; }
  grep -q '^CONFIG_DRIVER_11AC_SUPPORT=y$' .config || { echo "ERROR: DRIVER_11AC_SUPPORT not enabled (VHT80 will fail)!"; exit 1; }
fi
if grep -q '^CONFIG_PACKAGE_wsdd2=y$' .config; then
  echo "ERROR: wsdd2 snuck back into .config! Check $KSMBD_MK." >&2
  exit 1
fi

if [[ "$CLEAN_HOSTAPD" -eq 1 ]]; then
  echo "==> Cleaning hostapd/wpad to guarantee fresh 802.11ac capability flags..."
  make package/network/services/hostapd/clean
fi

# 7. Download & build
echo "==> Downloading sources & building (-j$JOBS)..."
make download -j"$JOBS"
make -j"$JOBS" 2>&1 | tee "$ROOT_DIR/build.log"

# 8. Verify output artifacts & flash budget
OUT_DIR="$OWRT_DIR/bin/targets/$TARGET/$SUBTARGET"
SYSUP="$OUT_DIR/openwrt-$TARGET-$SUBTARGET-$DEVICE_PROFILE-squashfs-sysupgrade.bin"

echo "==> Build outputs:"
ls -lh "$OUT_DIR"/openwrt-"$TARGET"-"$SUBTARGET"-"$DEVICE_PROFILE"-*
cat "$OUT_DIR/sha256sums"

VERIFY_ARGS=()
[[ "$STRICT_MARGIN" -eq 1 ]] && VERIFY_ARGS+=(--strict)
[[ "$NO_MT76X2" -eq 1 ]] && VERIFY_ARGS+=(--no-mt76x2)
"$ROOT_DIR/scripts/verify-artifacts.sh" "${VERIFY_ARGS[@]}" "$OWRT_DIR"

# 9. Optional live sysupgrade
if [[ "$DO_FLASH" -eq 1 ]]; then
  LOCAL_SHA="$(sha256sum "$SYSUP" | awk '{print $1}')"
  echo "==> Uploading $SYSUP (SHA-256: $LOCAL_SHA) to root@$FLASH_HOST:/tmp/sysupgrade.bin..."
  scp "$SYSUP" "root@$FLASH_HOST:/tmp/sysupgrade.bin"
  REMOTE_SHA="$(ssh "root@$FLASH_HOST" 'sha256sum /tmp/sysupgrade.bin' | awk '{print $1}')"
  if [[ "$LOCAL_SHA" != "$REMOTE_SHA" ]]; then
    echo "ERROR: SHA-256 mismatch on router (local=$LOCAL_SHA remote=$REMOTE_SHA)! Aborting flash." >&2
    exit 1
  fi
  echo "==> Checksum verified on router. Executing sysupgrade -v..."
  ssh "root@$FLASH_HOST" "sysupgrade -v /tmp/sysupgrade.bin" || true
fi
