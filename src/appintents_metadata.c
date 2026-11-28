// type metadata accessor for AppIntents.AppDependencyManager.
// Swift metadata accessors take a MetadataRequest and return a two-word
// MetadataResponse {metadata, state} in x0/x1, which matches a C function
// returning a 16-byte struct on arm64. State 0 = complete.
#include <stdint.h>

typedef struct {
    const void *metadata;
    uintptr_t state;
} MetadataResponse;

extern const void *spotifill_appdependencymanager_metadata(void);

__attribute__((visibility("default")))
MetadataResponse spotifill_AppDependencyManager_Ma(uintptr_t request)
    __asm__("_$s10AppIntents0A17DependencyManagerCMa");

MetadataResponse spotifill_AppDependencyManager_Ma(uintptr_t request) {
    return (MetadataResponse){spotifill_appdependencymanager_metadata(), 0};
}
