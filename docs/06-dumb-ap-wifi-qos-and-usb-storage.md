# 06 — Production Dumb AP, Wi-Fi, `tc TBF` Speed Limits & USB Storage Guide

Operational runbooks for daily administration of `archer-c5.local` once OpenWrt 25.12.6 is running.

---

## 1. First-Time Security & Wi-Fi Personalization

Immediately after flashing (before connecting untrusted devices), set a root password and replace the bring-up test SSIDs (`C5V4-2G-TEST` / `C5V4-5G-TEST`):

```sh
ssh root@archer-c5.local

# 1. Set root SSH password
passwd

# 2. Configure 2.4 GHz (radio0 / phy1) and 5 GHz (radio1 / phy0)
uci set wireless.radio0.channel='1'            # Or '6' / '11' (20 MHz recommended in crowded 2.4 GHz)
uci set wireless.radio0.htmode='HT20'
uci set wireless.radio0.country='IN'
uci set wireless.radio0.legacy_rates='0'
uci set wireless.default_radio0.ssid='Your2G_SSID'
uci set wireless.default_radio0.encryption='psk2+ccmp'
uci set wireless.default_radio0.key='YourStrongPassphrase'
uci set wireless.default_radio0.disabled='0'

uci set wireless.radio1.channel='36'           # Non-DFS IN channels: 36, 40, 44, 48, 149, 153, 157, 161
uci set wireless.radio1.htmode='VHT80'         # 80 MHz 802.11ac (867 Mbps PHY)
uci set wireless.radio1.country='IN'
uci set wireless.default_radio1.ssid='Your5G_SSID'
uci set wireless.default_radio1.encryption='psk2+ccmp'
uci set wireless.default_radio1.key='YourStrongPassphrase'
uci set wireless.default_radio1.disabled='0'

uci commit wireless
wifi reload
```

> **Note on `phy` vs `radio` numbering:** Because PCIe `mt76x2e` probes before platform `rt2800soc` on cold boot:
> - `radio0` (`platform/10180000.wmac`, 2.4 GHz) maps to interface **`phy1-ap0`**
> - `radio1` (`pci0000:00/.../0000:01:00.0`, 5 GHz) maps to interface **`phy0-ap0`**
> Always verify live interface names with `iw dev`.

---

## 2. Optional 802.11r Fast Roaming (Multi-AP Homes)

If running alongside an upstream OpenWrt main router (same SSID + passphrase + mobility domain):
```sh
for iface in default_radio0 default_radio1; do
  uci set wireless.$iface.ieee80211r='1'
  uci set wireless.$iface.mobility_domain='4f57'
  uci set wireless.$iface.ft_over_ds='0'
  uci set wireless.$iface.ft_psk_generate_local='1'
done
uci commit wireless && wifi reload
```

---

## 3. Per-SSID & Per-Port Bandwidth Limiting (`tc TBF` + `IFB`)

Built-in service: `/etc/init.d/port-ssid-limit` configured by `/etc/config/port_ssid_limit`.

### A. Limit a Guest Wi-Fi SSID (e.g. `15 Mbps` Down / `10 Mbps` Up)
First check the guest AP interface name via `iw dev` (e.g., `phy1-ap1` on 2.4 GHz or `phy0-ap1` on 5 GHz):
```sh
cat <<'EOF' >> /etc/config/port_ssid_limit

config limit 'guest_2g'
	option enabled '1'
	option iface 'phy1-ap1'
	option down_kbit '15000'
	option up_kbit '10000'
EOF
/etc/init.d/port-ssid-limit enable
/etc/init.d/port-ssid-limit restart
```

### B. Limit a Specific Physical Ethernet Port (VLAN Isolation)
Hardware-switched frames between ports in VLAN 1 bypass the CPU completely. To rate-limit a single physical Ethernet port (e.g. **LAN 1 = switch1 port 3**):
1. Move port `3` out of `switch1` VLAN `1` (`0 1 2 4 7t`) into a dedicated VLAN `11` (`3 7t`).
2. Add `eth0.11` to `br-lan` ports (`eth0.1` + `eth0.11`) so the client still sits on the same flat LAN subnet.
3. Apply `port_ssid_limit` to `iface 'eth0.11'`.

### Verify Active `tc` Rules
```sh
tc -s qdisc show
tc -s filter show dev phy1-ap1 parent ffff:
```

---

## 4. External USB 2.0 HDD/SSD Provisioning (Extroot + Swap + `ksmbd`)

> **Power Warning:** Always use an **externally powered** USB enclosure or powered USB hub for a 2.5" HDD/SSD. The Archer C5 v4's USB 2.0 port cannot reliably supply spin-up current without browning out the MT7620A or the loose 12V DC barrel jack.

### Step 1: Partition the Drive on a Linux PC
Create three GPT/MBR partitions on `/dev/sdX`:
1. **`sdX1` (`512 MiB – 2 GiB`, `ext4` with journal):** Extroot `/overlay` (`mkfs.ext4 -L extroot /dev/sdX1`).
2. **`sdX2` (`256 – 512 MiB`, Linux swap):** Disk swap (`mkswap -L swap /dev/sdX2`).
3. **`sdX3` (remaining space, `ext4` with journal):** Shared NAS data (`mkfs.ext4 -L share /dev/sdX3`).

### Step 2: Configure `fstab` (`block-mount`) on the Router
Plug in the externally powered drive and inspect UUIDs with `block info`:
```sh
ssh root@archer-c5.local
block info

# Copy current /overlay onto sda1 before enabling Extroot
mkdir -p /mnt/extroot
mount /dev/sda1 /mnt/extroot
tar -C /overlay -cvf - . | tar -C /mnt/extroot -xf -
umount /mnt/extroot

# Generate & configure /etc/config/fstab
block detect > /etc/config/fstab
```
Edit `/etc/config/fstab` so:
- `sda1` -> `target '/overlay'`, `options 'rw,noatime'`, `enabled '1'`
- `sda2` -> `config swap`, `enabled '1'` (set priority `10`, keeping `zram0` at priority `100` so hot pages stay in RAM while `e2fsck` has disk swap headroom)
- `sda3` -> `target '/mnt/share'`, `options 'rw,noatime,nodiratime,commit=60'`, `enabled '1'`

Reboot and verify with `df -h / /overlay /mnt/share` and `cat /proc/swaps`.

### Step 3: Configure `ksmbd` File Sharing (SMB2/3)
```sh
mkdir -p /mnt/share
ksmbd.adduser -a myuser   # Prompts for SMB password

uci add ksmbd share
uci set ksmbd.@share[-1].name='Share'
uci set ksmbd.@share[-1].path='/mnt/share'
uci set ksmbd.@share[-1].users='myuser'
uci set ksmbd.@share[-1].read_only='no'
uci set ksmbd.@share[-1].guest_ok='no'
uci set ksmbd.@share[-1].create_mask='0664'
uci set ksmbd.@share[-1].dir_mask='0775'
uci commit ksmbd
/etc/init.d/ksmbd enable
/etc/init.d/ksmbd restart
```
Connect from Windows/Linux/macOS to `\\archer-c5.local\Share` (or `smb://archer-c5.local/Share`).

### Step 4: Enable `hd-idle` (Spinning Mechanical HDDs Only — Skip for SSDs)
```sh
uci set hd-idle.@hd-idle[0].enabled='1'
uci set hd-idle.@hd-idle[0].disk='sda'
uci set hd-idle.@hd-idle[0].idle_time_interval='10'
uci set hd-idle.@hd-idle[0].idle_time_unit='minutes'
uci commit hd-idle
/etc/init.d/hd-idle enable
/etc/init.d/hd-idle restart
```
