# spotifill

Patch a decrypted Spotify 9.0.58 – 9.1.98 IPA (built for iOS 16.1+) so it installs and launches
on iOS 15.6 – 15.8. No jailbreak tweak: everything happens offline to the IPA. See
[Supported versions](#supported-versions) for which versions have been tested on device.

## Why

Spotify's lossless tier (up to 24-bit/44.1 kHz FLAC) only exists in the current app line,
which is built against the iOS 16 SDK with `MinimumOSVersion` 16.1. But the devices whose
hardware can play lossless perfectly well — the **iPod touch (7th gen)**, **iPhone 7 / 7
Plus**, **iPhone 6s / 6s Plus** and **iPhone SE (1st gen)** — are stuck on iOS 15.6 – 15.8,
so they can't install or launch that app at all.

The patch removes only those install and launch barriers; lossless playback itself needs no
patch. The supported range starts at **9.0.58**, the first build with lossless and the
minimum mobile version Spotify documents for the feature — older builds have no lossless
code path to preserve. The reference device is an iPod touch 7 on iOS 15.8.8 (see
[Supported versions](#supported-versions)).

## Usage

```sh
make                                   # builds build/libspotifill.dylib
python3 tools/spotifill.py in.ipa -o out.ipa [--dry-run] [--file-sharing] [--sign]
                           [--keep-extensions] [--no-constrained-casts]
```

Building needs the theos SDKs (`iPhoneOS15.6.sdk`) and its Linux iOS toolchain for `swiftc`;
C/Objective-C is built with the system clang and `ld64.lld`.

Install the result with TrollStore or a sideloader (both re-sign it). `--file-sharing` exposes
the app's Documents folder in the Files app so `spotifill.log` (see below) can be read.
`--no-constrained-casts` disables the constrained-existential cast checking. `--sign` re-signs
with ldid instead, keeping the app's entitlements. Paths default to `$THEOS` (`~/git/theos`):
`sdks/iPhoneOS15.6.sdk` for symbol lists, `toolchain/linux/iphone/bin/ldid` for `--sign`.

## How to build a spotifill IPA using GitHub Actions

> [!NOTE]
> If this is your first time, complete these steps before starting:
>
> 1. Fork this repository using the **Fork** button on the top right.
> 2. On your fork, open the **Actions** tab and click **I understand my workflows, go ahead and
>    enable them** (GitHub disables workflows on new forks).

<details>
  <summary>How to build the spotifill IPA</summary>
  <ol>
    <li>Click on <strong>Sync fork</strong>, and if your branch is out-of-date, click on <strong>Update branch</strong>.</li>
    <li>Navigate to the <strong>Actions tab</strong> in your fork and select <strong>Build IPA</strong> if you're on desktop/widescreen. Tap on <strong>All workflows</strong> and select <strong>Build IPA</strong> if you're on mobile/portrait.</li>
    <li>Click the <strong>Run workflow</strong> button located on the right side.</li>
    <li>Prepare a decrypted Spotify .ipa (9.0.58 – 9.1.98, see <a href="#supported-versions">Supported versions</a>) <em>(we cannot provide this due to legal reasons)</em>, then upload it to a file provider (e.g. filebin.net, filemail.com or Dropbox). Paste the URL of the decrypted IPA in the provided field. The URL is masked in the build logs.</li>
    <li><strong>NOTE:</strong> Make sure to provide a direct download link to the file, not a link to a webpage. Otherwise, the process will fail.</li>
    <li>Leave <strong>file sharing</strong> on if you want to be able to read <code>spotifill.log</code> from the Files app (see <a href="#debugging-on-device">Debugging on device</a>).</li>
    <li>Choose where the IPA should go: <strong>artifacts</strong> (attached to the workflow run), <strong>filebin</strong> (a filebin.net link) or <strong>both</strong>.</li>
    <li>Make sure all inputs are correct, then click <strong>Run workflow</strong> to start the process.</li>
    <li>Wait for the build to finish (a few minutes; the first run downloads the toolchain and is slower). Open the finished run: the IPA is under <strong>Artifacts</strong> at the bottom (GitHub downloads it as a .zip, unzip it to get the .ipa), and the filebin link is in the run summary. The summary also shows what was patched.</li>
  </ol>
</details>

The workflow (`.github/workflows/build-ipa.yml`) builds libspotifill with the same theos
Swift 5.8 Linux toolchain used locally, then runs `tools/spotifill.py` on the IPA.

## Installation

Install the patched IPA with [**TrollStore**](https://github.com/opa334/TrollStore) (what it's
been tested with), or a sideloader such as [**SideStore**](https://sidestore.io). Both re-sign it.
The app needs iOS 15.6 – 15.8 on an arm64 device.

## Supported versions

| Spotify        | Status                                                                                                                                         |
| -------------- | ---------------------------------------------------------------------------------------------------------------------------------------------- |
| 9.1.98         | Patches cleanly; not yet tested on device. Adds `RiveRuntime`, the generic `Clock` API, more of the iOS 16 `Locale` API and Regex `wholeMatch` |
| 9.1.82         | Tested on device                                                                                                                               |
| 9.1.60, 9.1.58 | Tested on device                                                                                                                               |
| 9.0.58         | Tested on device; **recommended for older devices** (see below). Doesn't use SwiftUI's `Layout`, `ViewThatFits` or `Grid`, so the layout approximations don't apply |

All of these require iOS 16.1 unpatched. The patched IPA targets **iOS 15** (`MinimumOSVersion`
15.0); it has been run on an iPod touch (7th generation) with **iOS 15.8.8**. Missing APIs are
checked against the iOS 15.6 SDK, so iOS 15.6 – 15.8 is what's covered; earlier iOS 15 releases
may lack APIs the check assumes are present. arm64 only; the IPA must be decrypted.

For older devices such as the iPod touch (7th generation), **9.0.58** is the recommended
version: newer builds have song playback performance issues on them.

Other Spotify versions built for iOS 16 will likely need new stand-ins: run
`spotifill.py --dry-run` and look at what it reports as weakened.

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
  name records in `__TEXT,__const` and renumbering substitution references (`AA`, `AB`, …) that
  the rewrite shifts (names whose references can't be renumbered are rewritten whole, with each
  reference replaced by a literal copy of its target). The numbering rule — symbolic type
  references, `Sg` and `G` get numbers, existentials (`_p`, `Xj`) and identifiers don't — was
  checked against names swiftc 5.8 emits for iOS 16. Where the plain form doesn't fit in place (multi-protocol `any P & Q<X>`),
  the piece becomes an accessor-function symbolic reference (`0x09`) to a small ARM64 stub in the
  header padding returning the plain existential's metadata: through the binary's import of
  `swift_getExtendedExistentialTypeMetadata` (libspotifill) if it has one, otherwise by passing
  a plain name stored next to the stub to `swift_getTypeByMangledNameInContext`,
- saves the originals of `any P<X>` names resolved via `swift_getTypeByMangledNameInContext`
  in the Mach-O header padding (magic `SPFLXJ01`), so libspotifill can still see `X`,
- redirects `swift_dynamicCast` and `swift_getTypeByMangledNameInContext[InMetadataState]` to
  libspotifill even though iOS 15 has them (they forward to the originals),
- removes `PlugIns/` and `Watch/` (widgets, notification and Siri extensions).

## What libspotifill provides

|                                     |                                                                                                                                                                                                                                                                                                                                                         |
| ----------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `src/objc_runtime.s`                | `objc_retain_xN` / `objc_release_xN`, `objc_claimAutoreleasedReturnValue`                                                                                                                                                                                                                                                                               |
| `src/swift_existential.c`           | extended existentials: plain-existential layout, distinct metadata per `any P<X>`, and a `swift_dynamicCast` override that checks `X == Self.Assoc` like iOS 16                                                                                                                                                                                         |
| `src/crashlog.m`                    | logs fatal signals (with Swift's fatal-error text and a frame-pointer backtrace) and ObjC exceptions to `Documents/spotifill.log`                                                                                                                                                                                                                       |
| `src/constants.m`, `src/methods.m`  | iOS 16 UIKit/StoreKit constants and ~20 ObjC methods (added only where missing)                                                                                                                                                                                                                                                                         |
| `src/appintents*.{swift,c}`         | `AppDependencyManager` (registrations are dropped)                                                                                                                                                                                                                                                                                                      |
| `src/duration.c`, `src/clock.swift` | `Duration` arithmetic, `ContinuousClock`, and the `Clock` / `InstantProtocol` API it's used through (`now`, `sleep(until:tolerance:)`, `advanced(by:)`, `.continuous`)                                                                                                                                                                                  |
| `src/foundation16.swift`            | new `URL`/`Locale` APIs, `CMTime: Hashable`, UIKit overlay bits, `UIHostingControllerSizingOptions`                                                                                                                                                                                                                                                     |
| `src/duration_format.swift`         | `Duration.formatted`, `.units(...)` / `.time(pattern:)` styles                                                                                                                                                                                                                                                                                          |
| `src/regex.swift`                   | Swift `Regex` (literals, `firstMatch`, `matches(of:)`, `contains`, captures) on NSRegularExpression                                                                                                                                                                                                                                                     |
| `src/swiftui16.swift`               | `AnyShape`, `_GeometryActionModifier` (`onGeometryChange`), `UnevenRoundedRectangle`, iOS 16 modifiers returning opaque types (`scrollIndicators` / `scrollDismissesKeyboard` applied to the enclosing `UIScrollView`), `_Overlay/_BackgroundPreferenceModifier` (`overlayPreferenceValue(_:alignment:_:)`)                                             |
| `src/hosting_configuration.swift`   | `UIHostingConfiguration` (SwiftUI in UIKit cells)                                                                                                                                                                                                                                                                                                       |
| `src/os16.swift`                    | `OSAllocatedUnfairLock`                                                                                                                                                                                                                                                                                                                                 |
| `src/misc16.swift`                  | `Font.system(size:weight:design:)` with optionals, `AnyTransition.push`, `ContentTransition` and `EnvironmentValues.tint`/`.contentTransition` (stored only), `SpatialTapGesture`, `ImageRenderer`, `CGPath.subtracting`/`.flattened` (approximations), `LocalizedStringResource`, StoreKit `AppTransaction`/`ExternalLinkAccount` (report unavailable) |
| `src/layout16.swift`                | SwiftUI `Layout` with a small engine (children measured at their ideal size, then placed by the app's `placeSubviews`), `LayoutSubview(s)`, `ProposedViewSize`, `LayoutValueKey`/`layoutValue`, `ViewThatFits` (first child that fits the screen width), `Grid`/`GridRow` (rows of cells with columns aligned across rows)                              |

Swift stand-ins are exported under the original mangled names with `@_silgen_name`, or via
`src/aliases.txt` for initializers (where `@_silgen_name` is ignored) and for type metadata
accessors, descriptors, conformances, property descriptors (key paths), opaque type descriptors,
protocol requirement descriptors and async function pointers of the `SF*` stand-in types.
Types Spotify builds inline (`@frozen` in the iOS 16 SDK) use the same field layout as the
original; resilient ones can use their own. `tools/check_exports.sh`
runs after every link and fails the build if an intended export is missing.

## Analysis tools

- `tools/missing_symbols.py SDK BINARY…`: imports an SDK doesn't export (uses `llvm-nm`,
  which undercounts binaries flagged `NLIST_OUTOFSYNC_WITH_DYLDINFO`; `spotifill.py --dry-run`
  reads the real import table).
- `tools/new_selectors.py OLD_SDK NEW_SDK BINARY…`: ObjC selectors the app uses that only the newer SDK declares.
- `tools/dump_ext_shape.py BINARY VMADDR…`: decodes extended existential shapes.
- `tools/crash_lookup.py CRASH.ips BINARY`: for a "jumped to NULL" crash, names the
  unresolved import that was called (follows lr → branch trampoline → stub → GOT → bind).

## Tests

`make test` (run on every push by `.github/workflows/test.yml`) checks the behaviour and bugs
fixed so far, without needing a Spotify IPA:

- **Type-name rewriting** against real Swift 5.8 output: `tests/fixture/fixture.swift` is built
  for iOS 16.1 with `any P<X>` fields, and again with plain `any P`; every rewritten field type
  must decode to the same type as the plain build (substitution references resolved, so `AA` →
  `AB` renumbering, literal copies, word substitutions, generics and functions are all covered).
  A deliberately wrong `AA` must fail that comparison.
- **The saved-originals table** (found the way libspotifill finds it) and **accessor stubs**, both
  variants: through `swift_getExtendedExistentialTypeMetadata`, and through
  `swift_getTypeByMangledNameInContext` for binaries without that import (Spotify 9.0.58).
- **The patcher end to end** on an IPA wrapping the fixture: nothing weakened, imports bound to
  libspotifill (including the cast/lookup overrides), minos and `MinimumOSVersion` 15.0,
  extensions and Watch app removed, file sharing, plist format kept, `--dry-run`.
- **libspotifill**: no import iOS 15.6 lacks, every intended export present, no accidental
  shadowing of system symbols, install name and minos.
- **The per-image table scan** (`src/originals_scan.h`) compiled natively and run on fake images
  that end at a guard page, including a shared-cache library (the launch crash).
- Patcher building blocks: load-command insertion, the substitution model, zip extraction
  safety, plist handling, repacking.

Tests that need the theos toolchain (Swift 5.8 + iPhoneOS15.6/16.5 SDKs) or llvm tools skip
with the reason when they're missing. What still needs a device: libspotifill's runtime
behaviour (casts, lookups, stand-ins) inside Spotify.

## Debugging on device

iOS stops writing crash reports for an app after a number of crashes per day. libspotifill
writes `Documents/spotifill.log` instead (cleared at each launch): any crash with its message
and backtrace, and Objective-C exceptions. Build with `--file-sharing`
and open it from Files → On My iPhone → Spotify. `tools/crash_lookup.py` explains
jump-to-NULL crashes from `.ips` reports.

## Known gaps (Spotify 9.0.58 – 9.1.98)

Everything Spotify imports unguarded now resolves, and every extended-existential type name is
rewritten. What remains are approximations:

- `ViewThatFits` picks the first child that fits the screen width (measuring the space actually
  offered would mean expanding the view); custom `Layout`s see children at their ideal size only.
- `EnvironmentValues.tint` / `.contentTransition` are stored but have no visual effect, and
  `underline(_:pattern:color:)` only affects `Text` (iOS 15 can't underline other views).
- `LocalizedStringResource`'s `String.LocalizationValue` initializers produce an empty key (the
  value is private); they're only used by App Intents.
- Unresolved imports left over are default implementations and descriptors for iOS 16 protocol
  requirements that iOS 15 never calls.

`spotifill.py --dry-run` prints every import left without a polyfill.
