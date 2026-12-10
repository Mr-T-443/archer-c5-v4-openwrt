#!/usr/bin/env bash
set -euo pipefail

# Live health & regression check for TP-Link Archer C5 v4 Wired-Only Gigabit Switch + Bare USB Serial
# Usage: ./scripts/verify-router.sh [root@archer-c5.local | root@<IP>]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../versions.sh
source "$ROOT_DIR/versions.sh"

TARGET_SSH="${1:-root@archer-c5.local}"

echo "==> Checking mDNS resolution for archer-c5.local..."
getent hosts archer-c5.local || echo "WARN: archer-c5.local did not resolve via NSS/mDNS"

echo "==> Running live verification on $TARGET_SSH..."
ssh -o ConnectTimeout=8 "$TARGET_SSH" "
set -e
echo \"--- SYSTEM ---\"
cat /proc/sys/kernel/hostname
uname -a
cat /etc/openwrt_release | grep -E \"DISTRIB_(RELEASE|REVISION|TARGET)\"

echo \"--- STORAGE & RAM (NO SWAP) ---\"
df -h / /overlay /tmp
free -m

echo \"--- SWITCH (RTL8367S VLAN 1: 0 1 2 3 4 7t) ---\"
swconfig dev switch1 vlan 1 show
swconfig dev switch1 show | grep -E \"^[[:space:]]*link:\" || true

echo \"--- NETWORKING (DIRECT eth0.1 IPv4 + IPv6 + INTERNET) ---\"
ip -o addr show dev eth0.1 2>/dev/null || ip -o addr show dev br-lan
ping -c 2 -W 3 1.1.1.1

echo \"--- USB CONTROLLERS & SERIAL KMODS (Pi Pico / ACM / UART) ---\"
lsmod | grep -E \"ehci|ohci|usbcore|cdc_acm|usbserial|cp210x|ch341|ftdi_sio\" || true
ls -l /dev/ttyACM* /dev/ttyUSB* 2>/dev/null || echo \"(no USB serial device currently attached)\"

echo \"--- LEDS & APK ---\"
ls /sys/class/leds/
apk --version

echo \"--- TIME, NTP & CRON ---\"
date
uci show system.ntp
crontab -l 2>/dev/null || echo NO_CRONTAB
cat /tmp/wan-led-watch.state 2>/dev/null || echo NO_WAN_LED_STATE

echo \"--- DAEMONS (RUNNING: dropbear, umdns, ntpd, crond; ABSENT: hostapd, ksmbd, dnsmasq, firewall, odhcpd, uhttpd) ---\"
ps w | grep -E \"dropbear|umdns|ntpd|crond|wan-led-watch|hostapd|wpa_supplicant|ksmbd|dnsmasq|odhcpd|uhttpd\" | grep -v grep || true

echo \"--- MTD INTEGRITY (mtd6 rom & mtd8 radio) ---\"
sha256sum /dev/mtd6 /dev/mtd8
"

echo "==> Expected mtd6 SHA-256: $EXPECTED_MTD6_SHA256"
echo "==> Expected mtd8 SHA-256: $EXPECTED_MTD8_SHA256"
