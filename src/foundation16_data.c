// Data symbols and trivial thunks that go with foundation16.swift.
#include <stdint.h>

#define EXPORT __attribute__((visibility("default"), used))
#define SWIFT_NAME(sym) __asm__("_" sym)

// "enum case for X" symbols hold the case's tag index, which callers pass to the
// enum's destructiveInjectEnumTag value witness. Indices follow declaration order
// in the SF* stand-in enums (which match Foundation's).
EXPORT const int32_t url_directoryhint_inferFromPath
    SWIFT_NAME("$s10Foundation3URLV13DirectoryHintO13inferFromPathyA2EmFWC") = 3;
EXPORT const int32_t locale_identifiertype_bcp47
    SWIFT_NAME("$s10Foundation6LocaleV14IdentifierTypeO5bcp47yA2EmFWC") = 1;

// dispatch thunk of UIHostingController.sizingOptions.setter.
// iOS 15's UIHostingController has no such property; the new value is a trivial
// OptionSet passed indirectly (nothing to release), so dropping it is safe.
// Effect: hosted SwiftUI views don't drive preferredContentSize/intrinsicContentSize.
EXPORT void hosting_sizingOptions_set(const void *newValue)
    SWIFT_NAME("$s7SwiftUI19UIHostingControllerC13sizingOptionsAA0cd6SizingF0VvsTj");
void hosting_sizingOptions_set(const void *newValue) {}
