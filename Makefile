VERSION := 1.0.0
APP := SplitBar.app
BIN := $(APP)/Contents/MacOS/SplitBar
PLIST := $(APP)/Contents/Info.plist
ICNS := Resources/AppIcon.icns
BUNDLE_ICNS := $(APP)/Contents/Resources/AppIcon.icns
DMG := dist/SplitBar-$(VERSION)-universal.dmg

C_SRCS := src/SBEngine.c
OBJC_SRCS := src/SBHotKey.m src/SBWindowManager.m src/SBDividerOverlay.m src/SBStatusDisplay.m src/SBPopover.m src/SBAppDelegate.m src/main.m
HEADERS := src/SBEngine.h src/SBHotKey.h src/SBWindowManager.h src/SBDividerOverlay.h src/SBStatusDisplay.h src/SBPopover.h src/SBAppDelegate.h

CFLAGS := -Oz -flto -fvisibility=hidden -Wall -Wextra -Werror -Wno-unused-parameter -mmacosx-version-min=13.0
OBJC_FLAGS := -fobjc-arc
TEST_CFLAGS := -Os -Wall -Wextra -Werror -Wno-unused-parameter -mmacosx-version-min=13.0
LDFLAGS := -Wl,-dead_strip \
           -framework AppKit \
           -framework ApplicationServices \
           -framework Carbon \
           -framework CoreText \
           -framework QuartzCore \
           -framework ServiceManagement

.PHONY: all universal test icon preview dmg install run clean

all: $(BIN) $(PLIST) $(BUNDLE_ICNS)
	codesign --force --deep --sign - $(APP)

$(BIN): $(C_SRCS) $(OBJC_SRCS) $(HEADERS)
	@mkdir -p $(APP)/Contents/MacOS /tmp/sb-build
	clang $(CFLAGS) -c src/SBEngine.c -o /tmp/sb-build/SBEngine.o
	clang $(CFLAGS) $(OBJC_FLAGS) $(LDFLAGS) /tmp/sb-build/SBEngine.o $(OBJC_SRCS) -o $(BIN)
	strip -x $(BIN)
	rm -rf /tmp/sb-build

universal: $(PLIST) $(BUNDLE_ICNS)
	@mkdir -p $(APP)/Contents/MacOS /tmp/sb-build
	clang $(CFLAGS) -arch arm64 -c src/SBEngine.c -o /tmp/sb-build/SBEngine-arm64.o
	clang $(CFLAGS) -arch arm64 $(OBJC_FLAGS) $(LDFLAGS) /tmp/sb-build/SBEngine-arm64.o $(OBJC_SRCS) -o /tmp/sb-build/SplitBar-arm64
	clang $(CFLAGS) -arch x86_64 -c src/SBEngine.c -o /tmp/sb-build/SBEngine-x86_64.o
	clang $(CFLAGS) -arch x86_64 $(OBJC_FLAGS) $(LDFLAGS) /tmp/sb-build/SBEngine-x86_64.o $(OBJC_SRCS) -o /tmp/sb-build/SplitBar-x86_64
	lipo -create /tmp/sb-build/SplitBar-arm64 /tmp/sb-build/SplitBar-x86_64 -output $(BIN)
	strip -x $(BIN)
	rm -rf /tmp/sb-build
	codesign --force --deep --sign - $(APP)

test: src/SBEngine.c src/SBEngine.h tests/test_splitbar.m
	@mkdir -p /tmp/sb-build
	clang $(TEST_CFLAGS) -c src/SBEngine.c -o /tmp/sb-build/SBEngine-test.o
	clang $(TEST_CFLAGS) $(OBJC_FLAGS) /tmp/sb-build/SBEngine-test.o tests/test_splitbar.m -lm -o /tmp/sb-build/test_splitbar
	/tmp/sb-build/test_splitbar
	rm -rf /tmp/sb-build

$(ICNS): scripts/make_icon.m
	@mkdir -p Resources docs /tmp/SplitBar.iconset
	clang -Os -fobjc-arc -framework AppKit -framework CoreGraphics scripts/make_icon.m -o /tmp/sb_make_icon
	/tmp/sb_make_icon /tmp/SplitBar.iconset docs/icon.png
	iconutil -c icns /tmp/SplitBar.iconset -o $(ICNS)
	rm -rf /tmp/SplitBar.iconset /tmp/sb_make_icon

icon: $(ICNS)

preview: scripts/make_preview.m src/SBEngine.c src/SBWindowManager.m src/SBPopover.m
	@mkdir -p docs /tmp/sb-build
	clang -Os -c src/SBEngine.c -o /tmp/sb-build/SBEngine-prev.o
	clang -Os -fobjc-arc -framework AppKit -framework ApplicationServices -framework CoreGraphics -framework CoreText -framework QuartzCore /tmp/sb-build/SBEngine-prev.o src/SBWindowManager.m src/SBPopover.m scripts/make_preview.m -o /tmp/sb-build/sb_make_preview
	/tmp/sb-build/sb_make_preview docs/preview.png
	rm -rf /tmp/sb-build

$(BUNDLE_ICNS): $(ICNS)
	@mkdir -p $(APP)/Contents/Resources
	cp $(ICNS) $(BUNDLE_ICNS)

$(PLIST): Info.plist
	@mkdir -p $(APP)/Contents
	cp Info.plist $(PLIST)

dmg: universal
	@mkdir -p dist
	rm -rf /tmp/sb-dmg-stage $(DMG)
	mkdir -p /tmp/sb-dmg-stage
	cp -R $(APP) /tmp/sb-dmg-stage/
	ln -s /Applications /tmp/sb-dmg-stage/Applications
	hdiutil create -volname "SplitBar" -srcfolder /tmp/sb-dmg-stage -ov -format UDZO $(DMG)
	rm -rf /tmp/sb-dmg-stage
	@ls -lh $(DMG)

install: universal
	rm -rf /Applications/$(APP)
	cp -R $(APP) /Applications/$(APP)

run: all
	open $(APP)

clean:
	rm -rf $(APP) dist /tmp/sb-build
