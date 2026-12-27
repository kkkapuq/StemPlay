SWIFTC = xcrun swiftc
SDK = $(shell xcrun --sdk macosx --show-sdk-path)
FLAGS = -sdk $(SDK) -module-cache-path .build/ModuleCache -target $(shell uname -m)-apple-macos15.0 -parse-as-library
SRC = Sources/StemPlay
CORE = $(wildcard $(SRC)/Domain/*.swift $(SRC)/Application/*.swift $(SRC)/Infrastructure/*/*.swift)
APP = $(CORE) $(wildcard $(SRC)/Presentation/*.swift)

# Some Command Line Tools installations include both versions of SwiftBridging.
SWIFT_INCLUDE := $(abspath $(dir $(shell xcrun -f swiftc))/../include/swift)
ifneq ($(shell grep -l '^module SwiftBridging ' "$(SWIFT_INCLUDE)/module.modulemap" 2>/dev/null),)
ifneq ($(wildcard $(SWIFT_INCLUDE)/bridging.modulemap),)
OVERLAY := .build/swift-module-overlay.json
FLAGS += -vfsoverlay $(OVERLAY) -Xcc -ivfsoverlay -Xcc $(OVERLAY)
endif
endif

BUNDLE = .build/StemPlay.app
BINARY = $(BUNDLE)/Contents/MacOS/StemPlay

.PHONY: build run test
build: $(BINARY)
	codesign --verify --strict $(BUNDLE)

$(BINARY): .build/StemPlay Resources/Info.plist Makefile
	@mkdir -p $(@D)
	cp Resources/Info.plist $(BUNDLE)/Contents/Info.plist
	# Replace the inode so macOS cannot reuse a previous executable's cached signature.
	cp $< $@.new
	mv -f $@.new $@
	codesign --force --sign - $(BUNDLE)

run: build
	$(BINARY)

test: .build/StemMixerTests
	.build/StemMixerTests

.build/StemPlay: Resources/Info.plist $(APP) | $(OVERLAY)
	@mkdir -p .build
	$(SWIFTC) $(FLAGS) -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Resources/Info.plist $(filter %.swift,$^) -o $@

.build/StemMixerTests: $(CORE) $(wildcard Tests/StemPlayTests/*.swift) | $(OVERLAY)
	@mkdir -p .build
	$(SWIFTC) $(FLAGS) $^ -o $@


.build/swift-module-overlay.json: Makefile
	@mkdir -p .build
	@touch .build/empty.modulemap
	@printf '%s\n' '{"version":0,"roots":[{"type":"file","name":"$(SWIFT_INCLUDE)/module.modulemap","external-contents":"$(CURDIR)/.build/empty.modulemap"}]}' > $@

# Runs the real SwiftUI timeline in an offscreen macOS window.
.PHONY: test-song-switch
test-song-switch: .build/SongSwitchTests
	.build/SongSwitchTests

.build/SongSwitchTests: $(APP) Tests/UI/SongSwitchTests.swift Makefile | $(OVERLAY)
	@mkdir -p $(@D)
	$(SWIFTC) $(FLAGS) -D STEMPLAY_UI_TEST $(filter %.swift,$^) -o $@

# Free, offline personal distribution. Keep the development bundle intact.
RELEASE = .build/personal
.PHONY: dmg test-dmg
$(RELEASE)/Info.plist: Resources/Info.plist Makefile
	@mkdir -p $(@D)
	cp $< $@
	plutil -replace CFBundleShortVersionString -string 1.0.0 $@
	plutil -replace LSMinimumSystemVersion -string 26.2 $@
	plutil -replace CFBundleIconFile -string StemPlay.icns $@
	plutil -replace StemPlayStandalone -bool true $@

$(RELEASE)/StemPlay: $(RELEASE)/Info.plist $(APP) Makefile | $(OVERLAY)
	$(SWIFTC) $(subst arm64-apple-macos15.0,arm64-apple-macos26.2,$(FLAGS)) -O -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $< $(APP) -o $@

dmg: $(RELEASE)/StemPlay
	.build/m03-env/bin/python -I -B Tools/Package/build.py

test-dmg: .build/StemMixerTests
	python3 Tests/check_dmg.py
