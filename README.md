# spotifill

Patch a decrypted Spotify IPA built for iOS 16.1+ so it installs and launches on iOS 15.
No jailbreak tweak: everything happens offline to the IPA.

```sh
make                                   # builds build/libspotifill.dylib
python3 tools/spotifill.py in.ipa -o out.ipa [--dry-run] [--sign] [--keep-extensions]
```

Install the result with TrollStore or a sideloader (both re-sign it). `--file-sharing` exposes
the app's Documents folder in the Files app so `spotifill.log` (see below) can be read.
`--no-constrained-casts` disables the constrained-existential cast checking. `--sign` re-signs
with ldid instead, keeping the app's entitlements. Paths default to `$THEOS` (`~/git/theos`):
`sdks/iPhoneOS15.6.sdk` for symbol lists, `toolchain/linux/iphone/bin/ldid` for `--sign`.

## What the patcher does

For every Mach-O in the app it:

- lowers `minos` to 15.0, and sets `MinimumOSVersion` in every Info.plist,
- rewrites the chained-fixup import table in place:
  - imports `libspotifill.dylib` provides are bound to it,
  - imports that live in a different library on iOS 15 are rebound there, loading that
    library if needed (Swift Foundation → `/usr/lib/swift/libswiftFoundation.dylib`,
    `NSMachPort` → Foundation, CGFloat bits → `libswiftCoreGraphics`),
  - anything else missing is marked weak, so it resolves to NULL instead of dyld aborting,
- weak-links libraries iOS 15 doesn't have (`libswift_StringProcessing`, `_AppIntents_UIKit`, …),
- rewrites Swift 5.7 extended-existential type names (`<shape> <args> Xj`, e.g. `any P<T>`) in
  `__swift5_typeref` to the plain `<proto>_p` form the iOS 15 demangler understands (same
  layout as libspotifill's `swift_getExtendedExistentialTypeMetadata`), fixing up explicit-length
  name records in `__TEXT,__const`,
- saves the originals of `any P<X>` names resolved via `swift_getTypeByMangledNameInContext`
  in the Mach-O header padding (magic `SPFLXJ01`), so libspotifill can still see `X`,
- redirects `swift_dynamicCast` and `swift_getTypeByMangledNameInContext[InMetadataState]` to
  libspotifill even though iOS 15 has them (they forward to the originals),
- removes `PlugIns/` and `Watch/` (widgets, notification and Siri extensions).

## What libspotifill provides

| | |
|---|---|
| `src/objc_runtime.s` | `objc_retain_xN` / `objc_release_xN`, `objc_claimAutoreleasedReturnValue` |
| `src/swift_existential.c` | extended existentials: plain-existential layout, distinct metadata per `any P<X>`, and a `swift_dynamicCast` override that checks `X == Self.Assoc` like iOS 16 |
| `src/crashlog.m` | logs fatal signals (with Swift's fatal-error text and a frame-pointer backtrace) and ObjC exceptions to `Documents/spotifill.log` |
| `src/constants.m`, `src/methods.m` | iOS 16 UIKit/StoreKit constants and ~20 ObjC methods (added only where missing) |
| `src/appintents*.{swift,c}` | `AppDependencyManager` (registrations are dropped) |
| `src/duration.c`, `src/clock.swift` | `Duration` arithmetic, `ContinuousClock` |
| `src/foundation16.swift` | new `URL`/`Locale` APIs, `CMTime: Hashable`, UIKit overlay bits, `UIHostingControllerSizingOptions` |
| `src/duration_format.swift` | `Duration.formatted`, `.units(...)` / `.time(pattern:)` styles |
| `src/regex.swift` | Swift `Regex` (literals, `firstMatch`, `matches(of:)`, `contains`, captures) on NSRegularExpression |
| `src/swiftui16.swift` | `AnyShape`, `_GeometryActionModifier` (`onGeometryChange`), `UnevenRoundedRectangle`, iOS 16 modifiers returning opaque types |
| `src/hosting_configuration.swift` | `UIHostingConfiguration` (SwiftUI in UIKit cells) |
| `src/os16.swift` | `OSAllocatedUnfairLock` |

Swift stand-ins are exported under the original mangled names with `@_silgen_name`, or via
`src/aliases.txt` for initializers (where `@_silgen_name` is ignored) and for type metadata
accessors, descriptors and conformances of the `SF*` stand-in types. `tools/check_exports.sh`
runs after every link and fails the build if an intended export is missing.

## Analysis tools

- `tools/missing_symbols.py SDK BINARY…`: imports an SDK doesn't export (uses `llvm-nm`,
  which undercounts binaries flagged `NLIST_OUTOFSYNC_WITH_DYLDINFO`; `spotifill.py --dry-run`
  reads the real import table).
- `tools/new_selectors.py OLD_SDK NEW_SDK BINARY…`: ObjC selectors the app uses that only the newer SDK declares.
- `tools/dump_ext_shape.py BINARY VMADDR…`: decodes extended existential shapes.
- `tools/crash_lookup.py CRASH.ips BINARY`: for a "jumped to NULL" crash, names the
  unresolved import that was called (follows lr → branch trampoline → stub → GOT → bind).

## Debugging on device

iOS stops writing crash reports for an app after a number of crashes per day. libspotifill
writes `Documents/spotifill.log` instead (cleared at each launch): constrained-existential
lookups and casts, and any crash with its message and backtrace. Build with `--file-sharing`
and open it from Files → On My iPhone → Spotify. `tools/crash_lookup.py` explains
jump-to-NULL crashes from `.ips` reports.

## Known gaps (Spotify 9.1.82)

Still unresolved: SwiftUI 4 layout (`Layout`, `LayoutSubview(s)`, `ViewThatFits`, `Grid`,
`ProposedViewSize`), `ContentTransition`, `ImageRenderer`, `LocalizedStringResource`, and 7
extended-existential names left unrewritten (multi-protocol ones that don't fit in place, and
names whose substitutions can't be renumbered safely). These crash only if the code using them runs;
`spotifill.py --dry-run` prints every import left without a polyfill.
