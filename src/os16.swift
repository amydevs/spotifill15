// os.OSAllocatedUnfairLock (iOS 16). All of its methods are @_alwaysEmitIntoClient,
// so Spotify carries the code; only the type itself is missing, and Spotify's
// type names reference its nominal type descriptor (aliased in aliases.txt).
// Layout matches the @frozen original: one ManagedBuffer<State, os_unfair_lock>.

import Darwin

@frozen
public struct SFOSAllocatedUnfairLock<State>: @unchecked Sendable {
    @usableFromInline
    let __lock: ManagedBuffer<State, os_unfair_lock>
}
