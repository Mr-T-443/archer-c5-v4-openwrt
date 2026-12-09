# 02 — Build Environment, From-Scratch Compilation & OpenWrt Upgrades

Everything needed for a human or an LLM to clone this repository on a **brand-new Linux machine** (or update an existing workspace on `minipc`) and produce a bit-compatible OpenWrt firmware image — today on `v25.12.6`, or in the future on `v25.12.7+` / `26.xx`.

---

## 1. Host Prerequisites (Ubuntu / Debian / Mint)

Install OpenWrt's standard build prerequisites plus `python3-serial` (only needed if using UART recovery):

```bash
sudo apt update
sudo apt install -y \
  build-essential clang flex bison g++ gawk gcc-multilib g++-multilib \
  gettext git libncurses5-dev libssl-dev python3-setuptools rsync swig \
  unzip zlib1g-dev file wget curl ccache zstd squashfs-tools \
  python3-serial dnsmasq
```

**Host Requirements:**
- **OS:** 64-bit Linux (do **not** build as `root`; OpenWrt refuses root builds).
- **Disk:** `~12–15 GiB` free for a full clean toolchain + kernel + package build (incremental rebuilds reuse `staging_dir/` and `ccache`).
- **RAM:** `4 GiB+` recommended (`-j$(nproc)`).
- **Path rule:** Never put spaces in the workspace path.

---

## 2. One-Command Build From Scratch (Fresh Machine)

```bash
git clone https://github.com/Mr-T-443/archer-c5-v4-openwrt.git archer-c5-v4-work
cd archer-c5-v4-work
./rebuild.sh
```

What `./rebuild.sh` does automatically, step by step:
1. Sources `versions.sh` (pinned `OPENWRT_TAG=v25.12.6`, target `ramips/mt7620`, profile `tplink_archer-c5-v4`, `FIRMWARE_PARTITION_BYTES=7995392`).
2. If `./openwrt/.git` does not exist, clones `https://git.openwrt.org/openwrt/openwrt.git` at `v25.12.6` and runs `./scripts/feeds update -a && ./scripts/feeds install -a`.
3. Applies `patches/001-ksmbd-tools-drop-wsdd2.patch` to `openwrt/feeds/packages/net/ksmbd-tools/Makefile` so `ksmbd-server` does not pull `wsdd2`.
4. Creates the symlink `openwrt/files -> ../files` so all custom configs/scripts in `files/` are baked directly into `root.squashfs`.
5. Copies `diffconfig` to `openwrt/.config` and runs `make defconfig`.
6. Enforces **hard safety guardrails** before compiling:
   - `CONFIG_PACKAGE_kmod-mt76x2=y` is set (unless `--no-mt76x2` emergency mode was explicitly passed).
   - `CONFIG_DRIVER_11AC_SUPPORT=y` is set (prevents the `hostapd` missing-VHT80 regression).
   - `CONFIG_PACKAGE_wsdd2=y` is NOT set.
7. Runs `make download -j$(nproc)` followed by `make -j$(nproc)` (logging to `build.log`).
8. Verifies `sysupgrade.bin` is strictly smaller than `7,995,392` B (`7,808 KiB`), checks that at least `512 KiB` of JFFS2 `/overlay` margin remains, verifies `wsdd2` is absent from the manifest, and prints sizes + `sha256sums`.

### Optional: Share an Existing OpenWrt `dl/` Download Cache
If you already have an OpenWrt download directory (e.g. `/home/shuhaib/openwrt/dl`), symlink it before running `./rebuild.sh` to avoid re-downloading tarballs:
```bash
mkdir -p openwrt
ln -s /home/shuhaib/openwrt/dl openwrt/dl
```

---

## 3. Common `rebuild.sh` Workflows

| Goal | Command | Notes |
|---|---|---|
| **Standard rebuild** (after editing `diffconfig` or `files/`) | `./rebuild.sh` | Uses `ccache`; incremental rebuild takes ~2–4 min on a 4-core box. |
| **Rebuild + live flash via SSH** | `./rebuild.sh --flash` | Copies to `archer-c5.local:/tmp/sysupgrade.bin`, verifies SHA-256 on-router before calling `sysupgrade -v`. |
| **Rebuild + flash to explicit IP** | `./rebuild.sh --flash 192.168.5.154` | Useful when mDNS is unavailable. |
| **Upgrade to a newer OpenWrt tag** (e.g. `v25.12.7`) | `./rebuild.sh --tag v25.12.7` | Automatically adds/uses upstream `git.openwrt.org` remote even if `origin` is a local mirror, checks out tag, updates feeds, re-applies `wsdd2` patch, and builds. |
| **Upgrade & flash in one command** | `./rebuild.sh --tag v25.12.7 --flash` | Only flashes if build + size check + on-router SHA-256 check all pass. |
| **Track a maintenance branch** | `./rebuild.sh --branch openwrt-25.12` | Pulls latest commits on `openwrt-25.12`. |
| **Force `hostapd` / `wpad` rebuild** | `./rebuild.sh --clean-hostapd` | Use whenever toggling `kmod-mt76x2` or 802.11ac/WPA3 flags so `wpad-basic-mbedtls` picks up new compile-time macros. |
| **Emergency wired-only build** (blank `mtd8` router) | `./rebuild.sh --no-mt76x2` | Disables `kmod-mt76x2*` so a router with blank `mtd8` boots cleanly without hanging during `mt76x2e` probe. |

---

## 4. Upgrading to a Future Major OpenWrt Series (e.g. `26.xx`)

When upgrading across a major OpenWrt release (beyond `25.12.x`):

1. **Check target & DTS compatibility first:**
   ```bash
   cd openwrt
   git fetch --tags upstream
   git checkout v26.xx.0
   ls target/linux/ramips/dts/mt7620a_tplink_archer-c5-v4.dts
   ```
2. **Update feeds and test the `ksmbd-tools` patch:**
   ```bash
   ./scripts/feeds update -a && ./scripts/feeds install -a
   grep -n "wsdd2" feeds/packages/net/ksmbd-tools/Makefile || true
   ```
   If `select PACKAGE_wsdd2` still exists, `rebuild.sh` removes it automatically via `patches/001-ksmbd-tools-drop-wsdd2.patch` (with `sed` fallback).
3. **Check `diffconfig` symbol renames:**
   OpenWrt occasionally renames packages (for example `opkg` -> `apk-mbedtls` happened in 25.12). Run:
   ```bash
   cp ../diffconfig .config
   make defconfig
   ./scripts/diffconfig.sh > /tmp/new-diffconfig
   diff -u ../diffconfig /tmp/new-diffconfig
   ```
   Review any dropped/renamed symbols (especially `kmod-mt76x2`, `kmod-rt2800-soc`, `wpad-basic-mbedtls`, `ksmbd-server`, `umdns`, `tc-tiny`, `kmod-switch-rtl8367b`).
4. **Watch the `8 MiB` flash ceiling!**
   Newer Linux kernels grow by `100–250 KiB` per LTS bump. Current `v25.12.6` leaves **`1,791 KiB`** of JFFS2 headroom (`6,160,663` B vs `7,995,392` B max). Always keep at least **`512 KiB`** free (so JFFS2 can format and mount `/overlay` reliably — ideally `>= 1,024 KiB`).
5. **If a major upgrade breaks compilation due to stale build artifacts:**
   ```bash
   cd openwrt
   make dirclean   # Wipes build_dir/ & staging_dir/, keeps dl/
   cd ..
   ./rebuild.sh --tag v26.xx.0
   ```
6. **Update provenance after verifying on live hardware:**
   - Update `versions.sh` (`OPENWRT_TAG`, `OPENWRT_COMMIT`, `OPENWRT_REVISION`, `KERNEL_VERSION`).
   - Copy fresh `reference/*` buildinfo/manifest/sha256sums from `openwrt/bin/targets/ramips/mt7620/`.
   - Update `README.md` checksum table and commit to git.

---

## 5. Manual Compilation (Without `rebuild.sh`)

If you prefer running OpenWrt commands directly:
```bash
git clone --branch v25.12.6 https://git.openwrt.org/openwrt/openwrt.git openwrt
cd openwrt
./scripts/feeds update -a
./scripts/feeds install -a
git -C feeds/packages apply ../../patches/001-ksmbd-tools-drop-wsdd2.patch
ln -s ../files files
cp ../diffconfig .config
make defconfig
make download -j$(nproc)
make -j$(nproc) 2>&1 | tee ../build.log
```

**Compiled artifacts appear in:**
`openwrt/bin/targets/ramips/mt7620/`
- `openwrt-ramips-mt7620-tplink_archer-c5-v4-squashfs-sysupgrade.bin` — for live OpenWrt upgrades (`sysupgrade -v`).
- `openwrt-ramips-mt7620-tplink_archer-c5-v4-squashfs-factory.bin` — exact `7,995,392` B (`0x7a0000`) image for U-Boot UART `tftp` + `cp.b` (`test.bin`).
- `openwrt-ramips-mt7620-tplink_archer-c5-v4-squashfs-tftp-recovery.bin` — `8,126,464` B (`128 KiB` padded) image for Reset-button Auto-TFTP (`tp_recovery.bin` / `ArcherC5v4_tp_recovery.bin`).
- `openwrt-ramips-mt7620-tplink_archer-c5-v4-initramfs-kernel.bin` — RAM-only diagnostic boot image (never writes to flash).

---

## 6. Automated GitHub Actions Releases (`.github/workflows/release.yml`)

This repository includes a fully automated CI/CD release pipeline on GitHub-hosted `ubuntu-24.04` runners:

1. **Daily Upstream Tag Check (`check-release`, `03:15 UTC`):** Queries `git ls-remote --tags` on upstream OpenWrt, resolves the latest stable `v*.*.*` tag (excluding `-rc*`), and exits immediately in ~10 seconds if that GitHub Release already exists.
2. **Cached Build & Strict Verification (`build-and-release`):**
   - Frees ~30+ GiB of runner disk space before cloning.
   - Restores `dl/` and `ccache` (`2 GiB` cap) via `actions/cache@v4` outside `openwrt/` (`SHARED_DL` / `SHARED_CCACHE`).
   - Runs `./rebuild.sh --tag "$TARGET_TAG" --strict-margin`, which enforces `kmod-mt76x2=y`, `DRIVER_11AC_SUPPORT=y`, `wsdd2` exclusion, `>= 512 KiB` JFFS2 headroom, SquashFS overlay/kmod presence, and `sha256sums` integrity via `scripts/verify-artifacts.sh`.
3. **GitHub Release Publishing:** Publishes `sysupgrade.bin`, `factory.bin`, `tftp-recovery.bin`, `initramfs-kernel.bin`, `.manifest`, `config/feeds/version.buildinfo`, `profiles.json`, and `sha256sums.txt` with auto-generated release notes and SSH upgrade instructions.
4. **Failure Alerts:** Uploads `build.log` as a 14-day artifact and, on scheduled runs, opens a GitHub Issue pointing to the failed run.

**Manual trigger (`Actions → Build & Publish Stable OpenWrt Release → Run workflow`):**
- `openwrt_tag`: Optional explicit tag (e.g. `v25.12.6`); leave blank to auto-detect latest stable.
- `track_series`: `all-stable` (default) or `v25.12.*`.
- `force_rebuild`: Overwrite assets on an existing release after editing `diffconfig` or `files/`.
- `clean_cache`: Skip restored `ccache`.

---

## 7. Building On-Demand Out-of-Tree Modules (e.g., `kmod-mtd-rw`)

Whenever you need a diagnostic kernel module matching the exact running kernel magic without baking it into SquashFS (such as `mtd-rw.ko` for writing `mtd6`/`mtd8`):
```bash
cd openwrt
echo 'CONFIG_PACKAGE_kmod-mtd-rw=m' >> .config
make defconfig
make package/feeds/packages/mtd-rw/compile -j$(nproc)
# Resulting .ko:
# build_dir/target-mipsel_24kc_musl/linux-ramips_mt7620/mtd-rw-*/mtd-rw.ko
```
Copy the `.ko` to `/tmp/` on the router via `scp` and load with `insmod /tmp/mtd-rw.ko i_want_a_brick=1`. Because it sits in `/tmp`, a reboot cleanly removes it.
