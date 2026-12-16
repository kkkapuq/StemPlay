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

.PHONY: build run test
build: .build/StemPlay.app/Contents/MacOS/StemPlay

.build/StemPlay.app/Contents/MacOS/StemPlay: .build/StemPlay Resources/Info.plist
	@mkdir -p $(@D)
	cp Resources/Info.plist .build/StemPlay.app/Contents/Info.plist
	cp $< $@

run: build
	.build/StemPlay.app/Contents/MacOS/StemPlay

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
