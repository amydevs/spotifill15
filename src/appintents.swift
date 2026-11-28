// AppIntents (iOS 16+) stand-ins.
//
// Spotify weak-links AppIntents but registers its App Intent dependencies in
// application(_:didFinishLaunchingWithOptions:) without an availability check:
//
//     AppDependencyManager.shared.add(key:dependency:)
//
// On iOS 15 those imports are NULL and launch crashes. App Intents can never be
// invoked on iOS 15 (no Shortcuts/Siri integration for them), so a manager that
// accepts and drops registrations is the correct behaviour.
//
// The functions below are exported under AppIntents' mangled names; the patcher
// binds Spotify's imports of those names to libspotifill.

final class SpotifillAppDependencyManager {}

private let sharedManager = SpotifillAppDependencyManager()

/// Class metadata for the stand-in, used by the C metadata accessor.
@_cdecl("spotifill_appdependencymanager_metadata")
func spotifillAppDependencyManagerMetadata() -> UnsafeRawPointer {
    unsafeBitCast(SpotifillAppDependencyManager.self as AnyClass, to: UnsafeRawPointer.self)
}

// static AppDependencyManager.shared.getter
// (the real one takes the class metadata in the self register; we ignore it)
@_silgen_name("$s10AppIntents0A17DependencyManagerC6sharedACvgZ")
public func spotifill_AppDependencyManager_shared() -> AnyObject {
    sharedManager
}

// AppDependencyManager.add<A: Sendable>(key: AnyHashable?, dependency: @escaping @Sendable () -> A)
// Arguments are borrowed (+0), so a no-op leaves ownership balanced.
@_silgen_name("$s10AppIntents0A17DependencyManagerC3add3key10dependencyys11AnyHashableVSg_xyXAts8SendableRzlF")
public func spotifill_AppDependencyManager_add<A>(key: AnyHashable?, dependency: @escaping @Sendable () -> A) {}
