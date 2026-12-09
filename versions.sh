#!/usr/bin/env bash
# Pinned build provenance for TP-Link Archer C5 v4 (ramips/mt7620)
# Sourced by rebuild.sh and verification scripts.

export OPENWRT_REPO="${OPENWRT_REPO:-https://git.openwrt.org/openwrt/openwrt.git}"
export OPENWRT_TAG="v25.12.6"
export OPENWRT_COMMIT="64900e756efa667774214f9c6b17c113222e01f7"
export OPENWRT_REVISION="r33311-981c978eff"
export KERNEL_VERSION="6.12.112"

export TARGET="ramips"
export SUBTARGET="mt7620"
export DEVICE_PROFILE="tplink_archer-c5-v4"
export ARCH="mipsel_24kc"

# 8 MiB W25Q64BV SPI-NOR firmware partition (0x020000..0x7c0000)
export FIRMWARE_PARTITION_BYTES=7995392
export MIN_JFFS2_MARGIN_KIB=512

# Default deterministic MAC (locally administered, unicast)
export DEFAULT_BASE_MAC="02:c5:04:13:09:69"
export DEFAULT_5G_MAC="02:c5:04:13:09:6b"

# Restored partition checksums (with DEFAULT_BASE_MAC)
export EXPECTED_MTD6_SHA256="a5d6d8a01067abfe87d668746cd66d7f383c69ea6afad26ccf09e5b6d80bd312"
export EXPECTED_MTD8_SHA256="e1de51b77a358b08ae91d5cd3cc3b25da09fedbbd202b3d7e54edcb8d0a47a47"
export EXPECTED_MTD0_UBOOT_SHA256="b4aa1bb37942980e0ec28492775a564596aff5a0f2119a70daaeaac0efa66278"
