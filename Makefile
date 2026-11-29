THEOS ?= $(HOME)/git/theos
SDK   ?= $(THEOS)/sdks/iPhoneOS15.6.sdk
TOOLCHAIN := $(THEOS)/toolchain/linux/iphone
# `make SIGN=1` re-signs with ldid (lld already ad-hoc signs the dylib).
LDID  ?= $(firstword $(wildcard $(TOOLCHAIN)/bin/ldid) $(shell command -v ldid))
# Swift sources need the theos toolchain: its bin/ first on PATH (so swiftc's
# clang driver finds ld64) and its iOS resource dir (not the Linux host one).
SWIFTC := PATH=$(TOOLCHAIN)/bin:$$PATH swiftc

TARGET := arm64-apple-ios15.0
CFLAGS := -target $(TARGET) -isysroot $(SDK) -O2 -Wall -Wextra -Wno-unused-parameter \
          -fvisibility=hidden -fobjc-arc
SWIFTFLAGS := -target $(TARGET) -sdk $(SDK) -resource-dir $(TOOLCHAIN)/lib/swift \
              -parse-as-library -module-name Spotifill -O -wmo -enable-library-evolution
LDFLAGS := -dynamiclib -fuse-ld=lld \
           -install_name @executable_path/Frameworks/libspotifill.dylib \
           -framework Foundation -framework UIKit -framework SwiftUI -framework StoreKit \
           -L$(SDK)/usr/lib/swift -L$(TOOLCHAIN)/lib/swift/iphoneos -lswiftCore \
           -Wl,@build/aliases.rsp

SRCS := src/objc_runtime.s src/swift_existential.c src/constants.m src/methods.m \
        src/appintents_metadata.c src/duration.c src/foundation16_data.c src/crashlog.m
SWIFT_SRCS := src/appintents.swift src/clock.swift src/foundation16.swift src/duration_format.swift \
              src/regex.swift src/swiftui16.swift src/os16.swift src/hosting_configuration.swift src/misc16.swift \
              src/layout16.swift
SWIFT_OBJ := build/swift.o
OUT  := build/libspotifill.dylib

all: $(OUT)

$(SWIFT_OBJ): $(SWIFT_SRCS) Makefile
	@mkdir -p build
	$(SWIFTC) $(SWIFTFLAGS) -c $(SWIFT_SRCS) -o $@

# lld lacks -alias_list; turn src/aliases.txt into -alias flags in a response
# file (keeps the `$` in Swift symbol names away from make and the shell).
build/aliases.rsp: src/aliases.txt
	@mkdir -p build
	awk 'NF == 2 { print "-alias", $$1, $$2 }' $< > $@

$(OUT): $(SRCS) $(SWIFT_OBJ) build/aliases.rsp Makefile src/originals_scan.h
	clang $(CFLAGS) $(LDFLAGS) -o $@ $(SRCS) $(SWIFT_OBJ)
	tools/check_exports.sh $@
	$(if $(SIGN),$(LDID) -S $@)

# Unit tests run anywhere; the fixture/dylib tests need the theos toolchain,
# iPhoneOS15.6 + 16.5 SDKs and llvm tools (they skip, saying why, without).
test: $(OUT)
	THEOS=$(THEOS) python3 -m unittest discover -s tests -v

clean:
	rm -rf build

.PHONY: all clean test
