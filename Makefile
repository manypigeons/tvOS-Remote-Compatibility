TARGET = appletv:clang:latest:13.0
ARCHS = arm64
PACKAGE_FORMAT = deb

DEBUG = 0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TVOSRemoteCompatibility

TVOSRemoteCompatibility_FILES = Tweak.xm
TVOSRemoteCompatibility_CFLAGS = -fobjc-arc
TVOSRemoteCompatibility_FRAMEWORKS = Foundation UIKit

# Don't hard-link against CydiaSubstrate.
# The jailbreak's tweak loader still performs injection,
# but our Logos hooks use the Objective-C runtime internally.
TVOSRemoteCompatibility_LOGOS_DEFAULT_GENERATOR = internal

INSTALL_TARGET_PROCESSES = PineBoard

include $(THEOS_MAKE_PATH)/tweak.mk
