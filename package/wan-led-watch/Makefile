include $(TOPDIR)/rules.mk

PKG_NAME:=wan-led-watch
PKG_VERSION:=1.0.0
PKG_RELEASE:=1
PKG_LICENSE:=MIT

include $(INCLUDE_DIR)/package.mk

define Package/wan-led-watch
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Ultra-lightweight intelligent orange:wan internet quality LED monitor
endef

define Package/wan-led-watch/description
  Native raw-ICMP procd daemon for TP-Link Archer C5 v4 that drives orange:wan
  via the kernel timer trigger: 2 Hz blink on true internet outage and ~8 Hz
  fast blink on degraded quality (high RTT, jitter, or packet loss).
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) ./src/* $(PKG_BUILD_DIR)/
endef

define Build/Compile
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) \
		-Wall -Wextra -O2 \
		-o $(PKG_BUILD_DIR)/wan-led-watch \
		$(PKG_BUILD_DIR)/wan-led-watch.c
endef

define Package/wan-led-watch/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/wan-led-watch $(1)/usr/sbin/wan-led-watch
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/wan-led-watch.init $(1)/etc/init.d/wan-led-watch
endef

$(eval $(call BuildPackage,wan-led-watch))
