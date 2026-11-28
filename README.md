# spotifill

Patch a decrypted Spotify IPA built for iOS 16.1+ so it installs and launches on iOS 15.
No jailbreak tweak: everything happens offline to the IPA.

```sh
make                                   # builds build/libspotifill.dylib
python3 tools/spotifill.py in.ipa -o out.ipa [--dry-run] [--sign] [--keep-extensions]
```

Install the result with TrollStore or a sideloader (both re-sign it). `--sign` re-signs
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
- removes `PlugIns/` and `Watch/` (widgets, notification and Siri extensions).

## What libspotifill provides

| | |
|---|---|
| `src/objc_runtime.s` | `objc_retain_xN` / `objc_release_xN`, `objc_claimAutoreleasedReturnValue` |
| `src/swift_existential.c` | `swift_getExtendedExistentialTypeMetadata`, mapped to the plain existential with the same layout |
| `src/constants.m`, `src/methods.m` | iOS 16 UIKit/StoreKit constants and ~20 ObjC methods (added only where missing) |
| `src/appintents*.{swift,c}` | `AppDependencyManager` (registrations are dropped) |
| `src/duration.c`, `src/clock.swift` | `Duration` arithmetic, `ContinuousClock` |
| `src/foundation16.swift` | new `URL`/`Locale` APIs, `CMTime: Hashable`, UIKit overlay bits, `UIHostingControllerSizingOptions` |
| `src/duration_format.swift` | `Duration.formatted`, `.units(...)` / `.time(pattern:)` styles |
| `src/regex.swift` | Swift `Regex` (literals, `firstMatch`, `matches(of:)`, `contains`, captures) on NSRegularExpression |
| `src/swiftui16.swift` | `AnyShape` |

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

## Known gaps (Spotify 9.1.82)

Still unresolved: SwiftUI 4 layout (`Layout`, `LayoutSubview(s)`, `ViewThatFits`,
`ProposedViewSize`), `UnevenRoundedRectangle`/`RectangleCornerRadii`, `ImageRenderer`,
`UIHostingConfiguration`, `LocalizedStringResource`, a few modifiers (`underline(_:pattern:color:)`,
`lineLimit(_:reservesSpace:)`), and 5 multi-protocol extended-existential names that don't fit
in place. These crash only if the code using them runs;
`spotifill.py --dry-run` prints every import left without a polyfill.
