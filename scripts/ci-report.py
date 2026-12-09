#!/usr/bin/env python3
"""Generate GitHub Actions Step Summary with Mermaid charts, telemetry & diagnostics.

Zero external dependencies (Python 3 stdlib only). Works on both success and failure.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path


FLASH_TOTAL_BYTES = 8 * 1024 * 1024          # 8,388,608 B (W25Q64BV)
FIRMWARE_PART_BYTES = 7995392                # mtd1 (0x020000..0x7c0000)
FIXED_FLASH_BYTES = FLASH_TOTAL_BYTES - FIRMWARE_PART_BYTES  # 393,216 B (mtd0 128K + mtd5..8 256K)
MIN_JFFS2_MARGIN_KIB = 512


def sanitize_label(text: str, max_len: int = 18) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._+-]+", " ", text).strip()
    if len(cleaned) > max_len:
        cleaned = cleaned[: max_len - 1] + "."
    return cleaned or "item"


def read_timings(csv_path: Path) -> list[dict]:
    rows: list[dict] = []
    if not csv_path.is_file():
        return rows
    with csv_path.open(newline="") as f:
        for row in csv.DictReader(f):
            try:
                rows.append({
                    "stage": row["stage"].strip(),
                    "duration_sec": max(0, int(float(row["duration_sec"]))),
                    "status": row.get("status", "ok").strip(),
                })
            except (KeyError, ValueError):
                continue
    return rows


def read_telemetry(csv_path: Path) -> list[dict]:
    rows: list[dict] = []
    if not csv_path.is_file():
        return rows
    with csv_path.open(newline="") as f:
        for row in csv.DictReader(f):
            try:
                rows.append({
                    "timestamp": row["timestamp"].strip(),
                    "elapsed_sec": int(float(row["elapsed_sec"])),
                    "cpu_pct": float(row["cpu_pct"]),
                    "ram_used_gb": float(row["ram_used_gb"]),
                    "ram_total_gb": float(row["ram_total_gb"]),
                    "disk_free_gb": float(row["disk_free_gb"]),
                    "load_1m": float(row["load_1m"]),
                })
            except (KeyError, ValueError):
                continue
    return rows


def downsample(rows: list[dict], max_points: int = 24) -> list[dict]:
    if len(rows) <= max_points:
        return rows
    step = (len(rows) - 1) / (max_points - 1)
    indices = sorted({round(i * step) for i in range(max_points)})
    return [rows[i] for i in indices]


def collect_package_sizes(owrt_dir: Path, manifest_path: Path) -> list[dict]:
    if not manifest_path.is_file():
        return []
    pkgs: list[tuple[str, str]] = []
    for line in manifest_path.read_text().splitlines():
        if " - " in line:
            name, ver = line.split(" - ", 1)
            pkgs.append((name.strip(), ver.strip()))

    apk_sizes: dict[str, int] = {}
    bin_dir = owrt_dir / "bin"
    if bin_dir.is_dir():
        apk_files: list[tuple[str, int]] = []
        for root, _, files in os.walk(bin_dir):
            for fname in files:
                if fname.endswith(".apk") or fname.endswith(".ipk"):
                    full = os.path.join(root, fname)
                    try:
                        sz = os.path.getsize(full)
                        apk_sizes[fname] = sz
                        apk_files.append((fname, sz))
                    except OSError:
                        pass
        by_pkg: dict[str, int] = {}
        for name, ver in pkgs:
            exact_apk = f"{name}-{ver}.apk"
            if exact_apk in apk_sizes:
                by_pkg[name] = apk_sizes[exact_apk]
                continue
            prefix = f"{name}-"
            matches = [
                sz for fn, sz in apk_files
                if fn.startswith(prefix) and len(fn) > len(prefix) and fn[len(prefix)].isdigit()
            ]
            if matches:
                by_pkg[name] = max(matches)
    else:
        by_pkg = {}

    def categorize(name: str) -> str:
        if any(k in name for k in ("usb", "acm", "cp210x", "ch341", "ftdi", "nls-base")):
            return "USB & Serial"
        if any(k in name for k in ("apk", "mbedtls", "ca-bundle", "uclient", "usign", "keyring", "zlib")):
            return "TLS & apk"
        if any(k in name for k in ("switch", "swconfig", "libphy", "netifd", "odhcp6c", "umdns", "libnl")):
            return "Switch & Net"
        if any(k in name for k in ("dropbear", "busybox", "libc", "libgcc", "base-files", "procd", "fstools", "mtd", "uci", "ubus", "ubox", "ucode", "logd", "fwtool", "kernel")):
            return "Core & System"
        return "Other"

    result = []
    for name, ver in pkgs:
        sz = by_pkg.get(name, 0)
        result.append({
            "name": name,
            "version": ver,
            "size_bytes": sz,
            "size_kib": round(sz / 1024.0, 1),
            "category": categorize(name),
        })
    result.sort(key=lambda x: (-x["size_bytes"], x["name"]))
    return result


def collect_squashfs_info(root_sqfs: Path, dump_path: Path | None) -> dict:
    info = {"available": False, "file_count": 0, "overlay_entries": [], "usb_kmods": []}
    if not root_sqfs.is_file() or not shutil.which("unsquashfs"):
        return info
    proc = subprocess.run(["unsquashfs", "-ll", str(root_sqfs)], capture_output=True, text=True)
    if proc.returncode != 0:
        return info
    lines = proc.stdout.splitlines()
    if dump_path:
        dump_path.parent.mkdir(parents=True, exist_ok=True)
        dump_path.write_text(proc.stdout)
    info["available"] = True
    file_lines = [ln for ln in lines if ln.startswith(("-", "l", "d"))]
    info["file_count"] = len(file_lines)
    overlay_targets = (
        "etc/uci-defaults/99-c5v4-dumb-switch",
        "etc/sysctl.d/99-c5v4.conf",
        "etc/crontabs/root",
    )
    usb_targets = (
        "ehci-platform.ko",
        "ohci-platform.ko",
        "cdc-acm.ko",
        "cp210x.ko",
        "ch341.ko",
        "ftdi_sio.ko",
    )
    for ln in file_lines:
        for t in overlay_targets:
            if ln.endswith(f"squashfs-root/{t}"):
                info["overlay_entries"].append(ln)
        for ko in usb_targets:
            if ln.endswith(ko):
                info["usb_kmods"].append(ln)
    return info


def check_invariants(
    owrt_dir: Path,
    manifest_pkgs: list[dict],
    sysup_size: int | None,
    sqfs_info: dict,
    sha_ok: bool,
) -> list[tuple[str, str, bool]]:
    cfg_text = (owrt_dir / ".config").read_text() if (owrt_dir / ".config").is_file() else ""
    pkg_names = {p["name"] for p in manifest_pkgs}

    perf_ok = "CONFIG_KERNEL_CC_OPTIMIZE_FOR_PERFORMANCE=y" in cfg_text
    no_swap_ok = bool(cfg_text) and ("CONFIG_KERNEL_SWAP=y" not in cfg_text) and ("zram-swap" not in pkg_names)
    forbid = {"kmod-mt76x2", "kmod-rt2800-soc", "wpad-basic-mbedtls", "ksmbd-server", "tc-tiny", "kmod-usb-storage", "kmod-fs-ext4"}
    zero_bloat_ok = bool(pkg_names) and not (pkg_names & forbid)
    req_usb = {"kmod-usb2", "kmod-usb-ohci", "kmod-usb-acm", "kmod-usb-serial-cp210x", "kmod-usb-serial-ch341", "kmod-usb-serial-ftdi"}
    usb_ok = req_usb.issubset(pkg_names)
    overlay_ok = len(sqfs_info["overlay_entries"]) >= 3
    margin_kib = ((FIRMWARE_PART_BYTES - sysup_size) // 1024) if sysup_size else -1
    margin_ok = sysup_size is not None and margin_kib >= MIN_JFFS2_MARGIN_KIB

    return [
        ("O2", "-O2 Kernel & MIPS32r2", perf_ok),
        ("NOSWAP", "No Swap / ZRAM", no_swap_ok),
        ("NOBLOAT", "Zero Wi-Fi/NAS/QoS", zero_bloat_ok),
        ("USBSER", "USB OHCI + ACM + UART", usb_ok),
        ("OVL", "Overlay + Cron Baked", overlay_ok),
        ("FLASH", f"JFFS2 Margin ({margin_kib} KiB)" if sysup_size else "JFFS2 Margin Check", margin_ok),
        ("SHA", "SHA-256 Verified", sha_ok),
    ]


def build_markdown(args: argparse.Namespace) -> tuple[str, dict]:
    owrt_dir = Path(args.openwrt_dir)
    metrics_dir = Path(args.metrics_dir)
    out_dir = owrt_dir / "bin" / "targets" / args.target / args.subtarget
    prefix = f"openwrt-{args.target}-{args.subtarget}-{args.device_profile}"

    sysup = out_dir / f"{prefix}-squashfs-sysupgrade.bin"
    manifest = out_dir / f"{prefix}.manifest"
    sha_file = out_dir / "sha256sums"
    root_sqfs = owrt_dir / "build_dir" / "target-mipsel_24kc_musl" / f"linux-{args.target}_{args.subtarget}" / "root.squashfs"

    sysup_size = sysup.stat().st_size if sysup.is_file() else None
    sqfs_size = root_sqfs.stat().st_size if root_sqfs.is_file() else None
    kernel_size = (sysup_size - sqfs_size) if (sysup_size and sqfs_size and sysup_size > sqfs_size) else None
    margin_bytes = (FIRMWARE_PART_BYTES - sysup_size) if sysup_size is not None else None

    sha_ok = False
    if sha_file.is_file():
        p = subprocess.run(["sha256sum", "-c", "sha256sums", "--ignore-missing"], cwd=out_dir, capture_output=True)
        sha_ok = p.returncode == 0

    timings = read_timings(metrics_dir / "stage_timings.csv")
    telemetry = read_telemetry(metrics_dir / "telemetry.csv")
    pkgs = collect_package_sizes(owrt_dir, manifest)
    sqfs_info = collect_squashfs_info(root_sqfs, Path(args.squashfs_dump) if args.squashfs_dump else None)
    invariants = check_invariants(owrt_dir, pkgs, sysup_size, sqfs_info, sha_ok)

    ccache_stats = ""
    ccache_file = metrics_dir / "ccache-stats.txt"
    if ccache_file.is_file():
        ccache_stats = ccache_file.read_text().strip()

    md: list[str] = []
    md.append(f"## Build Telemetry & Diagnostics Dashboard (`{args.tag}` — `{args.verbosity}`)")
    md.append("")

    total_dur = sum(t["duration_sec"] for t in timings)
    peak_cpu = max((r["cpu_pct"] for r in telemetry), default=0.0)
    avg_cpu = (sum(r["cpu_pct"] for r in telemetry) / len(telemetry)) if telemetry else 0.0
    peak_ram = max((r["ram_used_gb"] for r in telemetry), default=0.0)
    ram_total = telemetry[0]["ram_total_gb"] if telemetry else 0.0
    min_disk = min((r["disk_free_gb"] for r in telemetry), default=0.0)

    md.append("| Metric | Value |")
    md.append("|---|---|")
    md.append(f"| **OpenWrt Tag / Build Verbosity** | `{args.tag}` / `{args.verbosity}` (per-package logs: `{args.per_package_logs}`) |")
    md.append(f"| **Total Tracked Build Time** | `{total_dur // 60}m {total_dur % 60}s` (`{total_dur}s`) |")
    if sysup_size is not None and margin_bytes is not None:
        md.append(
            f"| **sysupgrade.bin / Free JFFS2** | `{sysup_size:,}` B (`{sysup_size/1024:.1f} KiB`) / **`{margin_bytes/1024:.1f} KiB`** free (`{margin_bytes/FIRMWARE_PART_BYTES*100:.1f}%` of `mtd1`) |"
        )
    else:
        md.append("| **sysupgrade.bin** | *Not produced (build failed before image assembly)* |")
    md.append(f"| **Baked Packages / SquashFS Entries** | `{len(pkgs)}` packages / `{sqfs_info['file_count']}` SquashFS entries |")
    if telemetry:
        md.append(f"| **Runner CPU (Avg / Peak)** | `{avg_cpu:.1f}%` / `{peak_cpu:.1f}%` ({len(telemetry)} samples) |")
        md.append(f"| **Runner Peak RAM / Min Free Disk** | `{peak_ram:.2f} / {ram_total:.2f} GB` RAM — `{min_disk:.2f} GB` min free disk |")
    md.append("")

    # Chart 1: 8 MiB SPI-NOR Flash Budget Pie Chart
    if sysup_size is not None and margin_bytes is not None:
        md.append("### 1. 8 MiB SPI-NOR Flash Layout Breakdown (KiB)")
        md.append("```mermaid")
        md.append("pie showData")
        md.append(f'    title "8 MiB W25Q64BV SPI-NOR Flash Budget ({args.tag})"')
        md.append(f'    "Bootloader + EEPROM (mtd0 + mtd5..8)" : {round(FIXED_FLASH_BYTES / 1024, 1)}')
        if kernel_size is not None and sqfs_size is not None:
            md.append(f'    "Linux Kernel (uImage)" : {round(kernel_size / 1024, 1)}')
            md.append(f'    "RootFS (SquashFS XZ)" : {round(sqfs_size / 1024, 1)}')
        else:
            md.append(f'    "Firmware Image (sysupgrade.bin)" : {round(sysup_size / 1024, 1)}')
        if margin_bytes > 0:
            md.append(f'    "Free JFFS2 /overlay Headroom" : {round(margin_bytes / 1024, 1)}')
        md.append("```")
        md.append("")

    # Chart 2: Build Stage Duration Breakdown
    if timings:
        md.append("### 2. Build Stage Duration Breakdown (Seconds)")
        labels = [f'"{sanitize_label(t["stage"], 16)}"' for t in timings]
        vals = [str(max(1, t["duration_sec"])) for t in timings]
        max_v = max(max(t["duration_sec"] for t in timings), 10)
        y_max = int(max_v * 1.15) + 5
        md.append("```mermaid")
        md.append("xychart-beta")
        md.append('    title "Stage Duration (seconds)"')
        md.append(f'    x-axis [{", ".join(labels)}]')
        md.append(f'    y-axis "Seconds" 0 --> {y_max}')
        md.append(f'    bar [{", ".join(vals)}]')
        md.append("```")
        md.append("")
        md.append("| Stage | Duration | Status |")
        md.append("|---|---:|---|")
        for t in timings:
            m, s = divmod(t["duration_sec"], 60)
            dur_str = f"{m}m {s:02d}s" if m else f"{s}s"
            icon = "PASS" if t["status"] == "ok" else "FAIL"
            md.append(f"| {t['stage']} | `{dur_str}` (`{t['duration_sec']}s`) | `{icon}` |")
        md.append("")

    # Chart 3: Top 15 Largest Packages + Category Pie
    sized_pkgs = [p for p in pkgs if p["size_bytes"] > 0]
    if sized_pkgs:
        top15 = sized_pkgs[:15]
        md.append("### 3. Package Size Analysis (Top 15 `.apk` Sizes & Categories)")
        labels = [f'"{sanitize_label(p["name"], 16)}"' for p in top15]
        vals = [str(p["size_kib"]) for p in top15]
        y_max = int(max(p["size_kib"] for p in top15) * 1.15) + 10
        md.append("```mermaid")
        md.append("xychart-beta")
        md.append('    title "Top 15 Largest Baked Packages (KiB .apk)"')
        md.append(f'    x-axis [{", ".join(labels)}]')
        md.append(f'    y-axis "KiB" 0 --> {y_max}')
        md.append(f'    bar [{", ".join(vals)}]')
        md.append("```")
        md.append("")

        cat_totals: dict[str, float] = {}
        for p in sized_pkgs:
            cat_totals[p["category"]] = cat_totals.get(p["category"], 0.0) + p["size_kib"]
        md.append("```mermaid")
        md.append("pie showData")
        md.append('    title "Baked Package Footprint by Category (KiB .apk)"')
        for cat, val in sorted(cat_totals.items(), key=lambda kv: -kv[1]):
            if val > 0:
                md.append(f'    "{cat}" : {round(val, 1)}')
        md.append("```")
        md.append("")

    # Chart 4: Live Runner Telemetry (CPU %, RAM GB & Disk Free GB)
    if len(telemetry) >= 2:
        pts = downsample(telemetry, max_points=24)
        x_labels = [f'"{round(p["elapsed_sec"] / 60.0, 1)}m"' for p in pts]
        cpu_vals = [f'{p["cpu_pct"]:.1f}' for p in pts]
        ram_vals = [f'{p["ram_used_gb"]:.2f}' for p in pts]
        disk_vals = [f'{p["disk_free_gb"]:.1f}' for p in pts]
        disk_ymax = int(max(max(p["disk_free_gb"] for p in pts), max(p["ram_used_gb"] for p in pts)) * 1.15) + 2

        md.append("### 4. Runner Resource Telemetry Over Build Time")
        md.append("```mermaid")
        md.append("xychart-beta")
        md.append('    title "Runner CPU Utilization (%)"')
        md.append(f'    x-axis [{", ".join(x_labels)}]')
        md.append('    y-axis "CPU %" 0 --> 105')
        md.append(f'    line [{", ".join(cpu_vals)}]')
        md.append("```")
        md.append("")
        md.append("```mermaid")
        md.append("xychart-beta")
        md.append('    title "Runner Free Disk (top line, GB) & Used RAM (bottom line, GB)"')
        md.append(f'    x-axis [{", ".join(x_labels)}]')
        md.append(f'    y-axis "GB" 0 --> {disk_ymax}')
        md.append(f'    line [{", ".join(disk_vals)}]')
        md.append(f'    line [{", ".join(ram_vals)}]')
        md.append("```")
        md.append("")

    # Chart 5: Verification & Hard-Invariant Pipeline Flowchart
    md.append("### 5. Guardrail & Verification Pipeline")
    md.append("```mermaid")
    md.append("flowchart LR")
    md.append("    classDef pass fill:#1f6f3d,stroke:#144d2a,color:#ffffff")
    md.append("    classDef fail fill:#a12622,stroke:#6e1714,color:#ffffff")
    ids = [node_id for node_id, _, _ in invariants]
    for node_id, label, ok in invariants:
        mark = "PASS" if ok else "FAIL"
        cls = "pass" if ok else "fail"
        md.append(f'    {node_id}["{mark}: {label}"]:::{cls}')
    md.append("    " + " --> ".join(ids))
    md.append("```")
    md.append("")

    # Collapsible Deep Diagnostics
    if sqfs_info["available"]:
        md.append("<details>")
        md.append(f"<summary>Baked-In Overlay & USB Serial Kernel Modules in root.squashfs ({len(sqfs_info['overlay_entries'])} overlay files, {len(sqfs_info['usb_kmods'])} USB kmods)</summary>")
        md.append("")
        md.append("```text")
        for ln in sqfs_info["overlay_entries"] + sqfs_info["usb_kmods"]:
            md.append(ln)
        md.append("```")
        md.append("</details>")
        md.append("")

    if pkgs:
        md.append("<details>")
        md.append(f"<summary>Full Baked Package Manifest ({len(pkgs)} packages, sorted by .apk size)</summary>")
        md.append("")
        md.append("| Package | Version | Category | `.apk` Size (KiB) |")
        md.append("|---|---|---|---:|")
        for p in pkgs:
            sz = f"{p['size_kib']:.1f}" if p["size_bytes"] > 0 else "—"
            md.append(f"| `{p['name']}` | `{p['version']}` | {p['category']} | `{sz}` |")
        md.append("</details>")
        md.append("")

    if ccache_stats:
        md.append("<details>")
        md.append("<summary>ccache Hit Rate & Storage Statistics</summary>")
        md.append("")
        md.append("```text")
        md.append(ccache_stats)
        md.append("```")
        md.append("</details>")
        md.append("")

    metrics_obj = {
        "tag": args.tag,
        "verbosity": args.verbosity,
        "sysupgrade_bytes": sysup_size,
        "kernel_bytes": kernel_size,
        "rootfs_squashfs_bytes": sqfs_size,
        "free_jffs2_bytes": margin_bytes,
        "package_count": len(pkgs),
        "total_tracked_duration_sec": total_dur,
        "stage_timings": timings,
        "telemetry_summary": {
            "samples": len(telemetry),
            "avg_cpu_pct": round(avg_cpu, 1),
            "peak_cpu_pct": round(peak_cpu, 1),
            "peak_ram_used_gb": round(peak_ram, 2),
            "ram_total_gb": round(ram_total, 2),
            "min_disk_free_gb": round(min_disk, 2),
        },
        "invariants": [{"id": i, "label": l, "passed": ok} for i, l, ok in invariants],
    }

    return "\n".join(md) + "\n", metrics_obj


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--tag", required=True)
    ap.add_argument("--target", default="ramips")
    ap.add_argument("--subtarget", default="mt7620")
    ap.add_argument("--device-profile", default="tplink_archer-c5-v4")
    ap.add_argument("--openwrt-dir", default="openwrt")
    ap.add_argument("--metrics-dir", default="ci-metrics")
    ap.add_argument("--verbosity", default="normal")
    ap.add_argument("--per-package-logs", default="true")
    ap.add_argument("--summary-out", default="")
    ap.add_argument("--json-out", default="")
    ap.add_argument("--squashfs-dump", default="")
    args = ap.parse_args()

    markdown, metrics = build_markdown(args)
    if args.summary_out:
        with open(args.summary_out, "a", encoding="utf-8") as f:
            f.write("\n---\n\n")
            f.write(markdown)
    else:
        sys.stdout.write(markdown)

    if args.json_out:
        out_p = Path(args.json_out)
        out_p.parent.mkdir(parents=True, exist_ok=True)
        out_p.write_text(json.dumps(metrics, indent=2) + "\n", encoding="utf-8")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
