#!/usr/bin/env bash
set -euo pipefail

# Live health & regression check for TP-Link Archer C5 v4 running OpenWrt 25.12.6
# Usage: ./scripts/verify-router.sh [root@archer-c5.local | root@192.168.5.154]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../versions.sh
source "$ROOT_DIR/versions.sh"

TARGET_SSH="${1:-root@archer-c5.local}"

echo "==> Checking mDNS resolution for archer-c5.local..."
getent hosts archer-c5.local || echo "WARN: archer-c5.local did not resolve via NSS/mDNS"

echo "==> Running live verification on $TARGET_SSH..."
ssh -o ConnectTimeout=8 "$TARGET_SSH" "
set -e
echo '--- SYSTEM ---'
cat /proc/sys/kernel/hostname
uname -a
cat /etc/openwrt_release | grep -E 'DISTRIB_(RELEASE|REVISION|TARGET)'

echo '--- STORAGE & SWAP ---'
df -h / /overlay /tmp
free -m
cat /proc/swaps

echo '--- SWITCH (RTL8367S VLAN 1) ---'
swconfig dev switch1 vlan 1 show
swconfig dev switch1 show | grep -E '^\s*link:' || true

echo '--- NETWORKING (IPv4 + IPv6 + INTERNET) ---'
ip -br addr show br-lan
ping -c 2 -W 3 1.1.1.1

echo '--- WI-FI (2.4 GHz HT20 + 5 GHz VHT80) ---'
iw dev

echo '--- DAEMONS (MUST BE RUNNING: dropbear, umdns, ksmbd; ABSENT: dnsmasq, firewall, odhcpd) ---'
ps | grep -E 'dropbear|umdns|ksmbd|hostapd|dnsmasq|odhcpd|uhttpd' | grep -v grep || true

echo '--- MTD INTEGRITY (mtd6 rom & mtd8 radio) ---'
sha256sum /dev/mtd6 /dev/mtd8
"

echo "==> Expected mtd6 SHA-256: $EXPECTED_MTD6_SHA256"
echo "==> Expected mtd8 SHA-256: $EXPECTED_MTD8_SHA256"
